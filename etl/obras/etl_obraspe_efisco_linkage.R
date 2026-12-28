# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# RECORD LINKAGE: OBRASPE (contratos_obraspe) <-> E-FISCO (ef_contratos)
# ==============================================================================
# Estratégia em 3 camadas:
#   1. Padronização de chaves (nº atribuído pela UG, CNPJ raiz, valores, datas,
#      de-para de siglas como SES -> FESPE e texto normalizado)
#   2. Cascata determinística (T1 a T5) de alta precisão -> match automático
#   3. Bloqueio por (cnpj_raiz, ano ± 1) + score composto para os restantes ->
#      match automático de alta confiança (T6) ou fila de revisão semiautomática
# ==============================================================================

# 1. Pacotes ----
library(arrow)
library(cli)
library(dplyr)
library(lubridate)
library(purrr)
library(readr)
library(stringr)
library(tidyr)
library(writexl)

# 2. Paths e Setup ----
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_obras   <- file.path(DIR_RAW_AURORA, "obras")
dir_efisco  <- file.path(DIR_RAW_AURORA, "efisco")
dir_out_pq  <- file.path(DIR_OUT_AURORA, "parquet")

walk(list(dir_obras, dir_out_pq), ~ if (!dir.exists(.x)) dir.create(.x, recursive = TRUE, showWarnings = FALSE))

path_obras_ct <- file.path(dir_obras, "contratos_obraspe.parquet")
path_efisco   <- file.path(dir_efisco, "ef_contratos_2026_bdpe.parquet")

if (!file.exists(path_obras_ct)) stop("Arquivo não encontrado: ", path_obras_ct)
if (!file.exists(path_efisco))   stop("Arquivo não encontrado: ", path_efisco)

# 3. Funções Auxiliares ----
parse_br <- function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  s <- str_trim(as.character(x))
  s[s == ""] <- NA_character_
  has_comma <- str_detect(coalesce(s, ""), ",")
  out <- rep(NA_real_, length(s))
  out[has_comma]  <- suppressWarnings(parse_number(s[has_comma], locale = locale(decimal_mark = ",", grouping_mark = ".")))
  out[!has_comma] <- suppressWarnings(as.numeric(s[!has_comma]))
  out
}

extrair_num_ano_obras <- function(x) {
  m <- str_match(as.character(x), "(\\d{1,6})\\s*/\\s*(\\d{4})")
  tibble(
    num_int = suppressWarnings(as.character(as.integer(m[, 2]))),
    ano_num = m[, 3]
  )
}

extrair_num_ano_efisco <- function(x, ano_fallback) {
  s <- str_to_upper(str_trim(as.character(x)))
  s[s == ""] <- NA_character_

  # Padrão 1: com barra (ex: 012/2023)
  m1 <- str_match(s, "(\\d{1,6})\\s*/\\s*(\\d{4})")
  # Padrão 2: dígitos seguidos de ano 19xx/20xx (ex: 0062025, 2332025SEE)
  m2 <- str_match(s, "(\\d{1,5})(20\\d{2}|19\\d{2})")
  # Padrão 3: apenas dígitos usando ano_fallback
  m3 <- str_match(s, "(\\d+)")

  num <- coalesce(m1[, 2], m2[, 2], m3[, 2])
  ano <- coalesce(m1[, 3], m2[, 3], ifelse(!is.na(m3[, 2]), as.character(ano_fallback), NA_character_))

  tibble(
    ug_num_int = suppressWarnings(as.character(as.integer(num))),
    ug_ano     = str_trim(ano)
  )
}

normalizar_texto <- function(x) {
  x %>%
    coalesce("") %>%
    iconv(from = "UTF-8", to = "ASCII//TRANSLIT") %>%
    coalesce("") %>%
    str_to_upper() %>%
    str_replace_all("[^A-Z0-9 ]", " ") %>%
    str_squish()
}

STOPWORDS_PT <- c(
  "PARA", "COM", "DOS", "DAS", "NOS", "NAS", "PELA", "PELO", "PELAS", "PELOS",
  "EMPRESA", "ESPECIALIZADA", "CONTRATACAO", "EXECUCAO", "SERVICOS", "SERVICO",
  "OBRA", "OBRAS", "ESTADO", "PERNAMBUCO", "SISTEMA", "PRESTACAO"
)

jaccard_tokens <- function(a, b) {
  map2_dbl(a, b, function(t1, t2) {
    w1 <- setdiff(str_split(t1, "\\s+")[[1]], STOPWORDS_PT)
    w2 <- setdiff(str_split(t2, "\\s+")[[1]], STOPWORDS_PT)
    w1 <- w1[nchar(w1) >= 3]
    w2 <- w2[nchar(w2) >= 3]
    if (length(w1) == 0 || length(w2) == 0) return(0)
    length(intersect(w1, w2)) / length(union(w1, w2))
  })
}

# De-para de órgãos ObrasPE -> UGEs possíveis no e-Fisco
orgao_equivalente <- function(sigla_ob, uge_sigla_ef) {
  (sigla_ob == uge_sigla_ef) |
    (sigla_ob == "SES" & uge_sigla_ef %in% c("SES", "FESPE", "HEMOPE")) |
    (sigla_ob == "SDS" & uge_sigla_ef %in% c("SDS", "PMPE", "PCPE", "CBMPE", "SDS_POL"))
}

# 4. Carga e Padronização ----
cli_alert_info("Carregando bases ObrasPE e e-Fisco...")

co_raw <- read_parquet(path_obras_ct, mmap = FALSE)
ef_raw <- read_parquet(path_efisco, mmap = FALSE)

co <- co_raw %>%
  bind_cols(extrair_num_ano_obras(.$numero_contrato)) %>%
  mutate(
    cnpj_14     = str_pad(str_replace_all(as.character(cnpj_fornecedor), "\\D", ""), 14, "left", "0"),
    cnpj_raiz   = str_sub(cnpj_14, 1, 8),
    sigla_clean = str_to_upper(str_trim(as.character(sigla_orgao))),
    val_ini     = parse_br(valor_inicial_contratado),
    val_glob    = parse_br(valor_global_atualizado),
    dt_ini_ob   = suppressWarnings(dmy(data_inicio_vigencia)),
    ano_ob_int  = suppressWarnings(as.integer(ano_num)),
    obj_ob_norm = normalizar_texto(descricao_objeto)
  )

ef <- ef_raw %>%
  bind_cols(extrair_num_ano_efisco(.$codigo_do_contrato_atribuido_pela_ug, .$ano_do_contrato)) %>%
  mutate(
    cnpj_14         = str_pad(str_replace_all(as.character(cnpj_ou_cpf), "\\D", ""), 14, "left", "0"),
    cnpj_raiz       = str_sub(cnpj_14, 1, 8),
    uge_sigla_clean = str_to_upper(str_trim(as.character(uge_sigla))),
    val_ef          = parse_br(valor_do_contrato),
    dt_ini_ef       = suppressWarnings(dmy(data_de_inicio_da_vigencia_do_contrato)),
    ano_ef_int      = suppressWarnings(as.integer(ano_do_contrato)),
    obj_ef_norm     = normalizar_texto(paste(objeto_da_licitacao, observacao_do_contrato))
  )

cli_alert_info("ObrasPE: {nrow(co)} contratos | e-Fisco: {nrow(ef)} linhas")

# 5. Camada 2: Cascata Determinística (T1 a T5) ----
ef_cols_sel <- c(
  "contrato", "uge_sigla_clean", "uge_cod", "codigo_do_contrato_atribuido_pela_ug",
  "cnpj_14", "credor", "ano_do_contrato", "val_ef", "dt_ini_ef", "objeto_da_licitacao"
)

# T1: (num_int, ano, sigla, cnpj_raiz)
t1 <- co %>%
  filter(!is.na(num_int), !is.na(ano_num)) %>%
  inner_join(
    ef %>% filter(!is.na(ug_num_int), !is.na(ug_ano)) %>% select(all_of(ef_cols_sel), ug_num_int, ug_ano, cnpj_raiz),
    by = c("num_int" = "ug_num_int", "ano_num" = "ug_ano", "sigla_clean" = "uge_sigla_clean", "cnpj_raiz" = "cnpj_raiz"),
    relationship = "many-to-many"
  ) %>%
  mutate(uge_sigla_clean = sigla_clean, tier = "T1_NUM_ANO_SIGLA_CNPJ", score_total = 100)

ids_matched <- unique(t1$id_contrato)

# T2: (num_int, ano, cnpj_raiz) sem exigir sigla igual
t2 <- co %>%
  filter(!id_contrato %in% ids_matched, !is.na(num_int), !is.na(ano_num)) %>%
  inner_join(
    ef %>% filter(!is.na(ug_num_int), !is.na(ug_ano)) %>% select(all_of(ef_cols_sel), ug_num_int, ug_ano, cnpj_raiz),
    by = c("num_int" = "ug_num_int", "ano_num" = "ug_ano", "cnpj_raiz" = "cnpj_raiz"),
    relationship = "many-to-many"
  ) %>%
  mutate(tier = "T2_NUM_ANO_CNPJ", score_total = 95)

ids_matched <- union(ids_matched, unique(t2$id_contrato))

# T3: (cnpj_raiz, órgão equivalente) + valor <= 1%
t3 <- co %>%
  filter(!id_contrato %in% ids_matched) %>%
  inner_join(
    ef %>% select(all_of(ef_cols_sel), cnpj_raiz),
    by = "cnpj_raiz",
    suffix = c("_ob", "_ef"),
    relationship = "many-to-many"
  ) %>%
  filter(orgao_equivalente(sigla_clean, uge_sigla_clean)) %>%
  mutate(
    diff_ini  = if_else(val_ini > 0, abs(val_ini - val_ef) / val_ini, NA_real_),
    diff_glob = if_else(val_glob > 0, abs(val_glob - val_ef) / val_glob, NA_real_)
  ) %>%
  filter(coalesce(diff_ini, 99) <= 0.01 | coalesce(diff_glob, 99) <= 0.01) %>%
  mutate(tier = "T3_CNPJ_ORGAO_VALOR_1PCT", score_total = 90)

ids_matched <- union(ids_matched, unique(t3$id_contrato))

# T4: (cnpj_raiz) + valor <= 1% (qualquer órgão)
t4 <- co %>%
  filter(!id_contrato %in% ids_matched) %>%
  inner_join(
    ef %>% select(all_of(ef_cols_sel), cnpj_raiz),
    by = "cnpj_raiz",
    suffix = c("_ob", "_ef"),
    relationship = "many-to-many"
  ) %>%
  mutate(
    diff_ini  = if_else(val_ini > 0, abs(val_ini - val_ef) / val_ini, NA_real_),
    diff_glob = if_else(val_glob > 0, abs(val_glob - val_ef) / val_glob, NA_real_)
  ) %>%
  filter(coalesce(diff_ini, 99) <= 0.01 | coalesce(diff_glob, 99) <= 0.01) %>%
  mutate(tier = "T4_CNPJ_VALOR_1PCT", score_total = 85)

ids_matched <- union(ids_matched, unique(t4$id_contrato))

# T5: (cnpj_raiz, órgão equivalente) + data_inicio_vigencia <= 7 dias
t5 <- co %>%
  filter(!id_contrato %in% ids_matched, !is.na(dt_ini_ob)) %>%
  inner_join(
    ef %>% filter(!is.na(dt_ini_ef)) %>% select(all_of(ef_cols_sel), cnpj_raiz),
    by = "cnpj_raiz",
    suffix = c("_ob", "_ef"),
    relationship = "many-to-many"
  ) %>%
  filter(orgao_equivalente(sigla_clean, uge_sigla_clean)) %>%
  filter(abs(as.numeric(dt_ini_ob - dt_ini_ef)) <= 7) %>%
  mutate(tier = "T5_CNPJ_ORGAO_DATA_7D", score_total = 82)

ids_matched <- union(ids_matched, unique(t5$id_contrato))

auto_det <- bind_rows(t1, t2, t3, t4, t5) %>%
  mutate(status_linkage = "automatico")

cli_alert_success("Cascata determinística (T1-T5): {n_distinct(auto_det$id_contrato)} / {nrow(co)} contratos pareados")

# 6. Camada 3: Bloqueio (cnpj_raiz, ano ± 1) + Score para Restantes ----
rem_co <- co %>% filter(!id_contrato %in% ids_matched)

cand_l3 <- rem_co %>%
  inner_join(
    ef %>% select(all_of(ef_cols_sel), cnpj_raiz, ano_ef_int, obj_ef_norm),
    by = "cnpj_raiz",
    suffix = c("_ob", "_ef"),
    relationship = "many-to-many"
  ) %>%
  filter(is.na(ano_ob_int) | is.na(ano_ef_int) | abs(ano_ob_int - ano_ef_int) <= 1) %>%
  mutate(
    org_eq     = orgao_equivalente(sigla_clean, uge_sigla_clean),
    diff_val   = if_else(val_ini > 0, abs(val_ini - val_ef) / val_ini, NA_real_),
    diff_dias  = abs(as.numeric(dt_ini_ob - dt_ini_ef)),
    sim_texto  = jaccard_tokens(obj_ob_norm, obj_ef_norm),
    score_org  = if_else(org_eq, 20, 0),
    score_val  = case_when(
      coalesce(diff_val, 99) <= 0.05 ~ 30,
      coalesce(diff_val, 99) <= 0.15 ~ 15,
      TRUE ~ 0
    ),
    score_dt   = case_when(
      coalesce(diff_dias, 9999) <= 30 ~ 20,
      coalesce(diff_dias, 9999) <= 90 ~ 10,
      TRUE ~ 0
    ),
    score_txt  = round(30 * sim_texto, 1),
    score_total = score_org + score_val + score_dt + score_txt
  ) %>%
  arrange(id_contrato, desc(score_total)) %>%
  group_by(id_contrato) %>%
  mutate(
    rank_cand = row_number(),
    n_cands   = n(),
    score_2   = nth(score_total, 2, default = 0)
  ) %>%
  ungroup()

# Promoção automática T6: candidato 1:1 no órgão equivalente com score >= 50,
# ou líder isolado com score >= 60 e margem >= 20 pontos sobre o 2º colocado
auto_l3 <- cand_l3 %>%
  filter(
    rank_cand == 1,
    org_eq,
    (n_cands == 1 & score_total >= 50) | (score_total >= 60 & (score_total - score_2) >= 20)
  ) %>%
  mutate(
    tier           = "T6_AUTO_SCORE_BLOCO",
    status_linkage = "automatico"
  )

ids_matched_all <- union(ids_matched, unique(auto_l3$id_contrato))

revisao_humana <- cand_l3 %>%
  filter(!id_contrato %in% ids_matched_all, rank_cand <= 3) %>%
  mutate(
    tier           = "L3_REVISAO_TOP3",
    status_linkage = "revisao_humana",
    aprovado_manual = ""
  )

sem_candidato <- co %>%
  filter(!id_contrato %in% union(ids_matched_all, unique(revisao_humana$id_contrato))) %>%
  mutate(
    tier           = "SEM_CANDIDATO_EFISCO",
    status_linkage = "sem_candidato"
  )

# 7. Consolidação e Exportação ----
cols_finais <- c(
  "id_contrato", "numero_contrato", "sigla_clean", "cnpj_14_ob", "nome_fornecedor",
  "val_ini", "dt_ini_ob", "descricao_objeto",
  "contrato", "uge_sigla_clean", "uge_cod", "codigo_do_contrato_atribuido_pela_ug",
  "cnpj_14_ef", "credor", "val_ef", "dt_ini_ef", "objeto_da_licitacao",
  "tier", "status_linkage", "score_total"
)

normalizar_saida <- function(df) {
  if (!"cnpj_14_ob" %in% names(df) && "cnpj_14" %in% names(df)) df$cnpj_14_ob <- df$cnpj_14
  if (!"cnpj_14_ef" %in% names(df)) df$cnpj_14_ef <- NA_character_
  df %>% select(any_of(cols_finais), any_of(c("rank_cand", "n_cands", "aprovado_manual")))
}

tabela_ponte <- bind_rows(
  normalizar_saida(auto_det),
  normalizar_saida(auto_l3),
  normalizar_saida(revisao_humana),
  normalizar_saida(sem_candidato)
)

resumo_tiers <- tabela_ponte %>%
  distinct(id_contrato, tier, status_linkage) %>%
  count(status_linkage, tier, name = "qtd_contratos_obraspe") %>%
  arrange(status_linkage, tier)

print(resumo_tiers)

out_pq_raw <- file.path(dir_obras, "obraspe_efisco_linkage.parquet")
out_pq_cur <- file.path(dir_out_pq, "obraspe_efisco_linkage.parquet")
out_xlsx   <- file.path(dir_obras, "obraspe_efisco_revisao.xlsx")

write_parquet(tabela_ponte, out_pq_raw)
write_parquet(tabela_ponte, out_pq_cur)

write_xlsx(
  list(
    resumo_tiers  = resumo_tiers,
    revisao_pares = normalizar_saida(revisao_humana),
    sem_candidato = sem_candidato %>% select(id_contrato, numero_contrato, sigla_clean, cnpj_14, nome_fornecedor, val_ini, dt_ini_ob, descricao_objeto)
  ),
  path = out_xlsx
)

cli_alert_success("Tabela-ponte salva em {.path {out_pq_cur}}")
cli_alert_success("Planilha de revisão semiautomática salva em {.path {out_xlsx}}")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(
      if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_,
      if (exists("DIR_RAW_AURORA")) DIR_RAW_AURORA else NA_character_,
      if (exists("DIR_MULUNGU"))    DIR_MULUNGU    else NA_character_
    ),
    since = .garage_t0
  )
}
