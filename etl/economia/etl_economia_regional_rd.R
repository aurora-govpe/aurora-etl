# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# PIPELINE ETL - ECONOMIA REGIONAL POR RD (QL, HHI E SHIFT-SHARE)
# ==============================================================================
# Extrai vínculos ativos em 31/12 e massa salarial da RAIS (Base dos Dados /
# BigQuery) por município (PE) e Brasil (referência), desagregados por CNAE 2.0
# Divisão (2 dígitos), agrega nas 12 Regiões de Desenvolvimento (RDs) de PE e
# calcula:
#   1. Base consolidada RD x Setor (vínculos ativos, massa salarial nominal/real)
#   2. Quociente Locacional (QL) com flag de massa crítica
#   3. Índice de Hirschman-Herfindahl (HHI simples e normalizado)
#   4. Shift-Share (Estrutural-Diferencial) em janelas móveis de 2, 3, 4 e 5 anos
#
# Saídas aditivas em DIR_OUT_AURORA/parquet/:
#   - df_base_rd_setor.parquet
#   - df_ql_rd.parquet
#   - df_hhi_rd.parquet
#   - df_shift_share_rd.parquet
# ==============================================================================

suppressPackageStartupMessages({
  library(arrow)
  library(bigrquery)
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(readxl)
  library(jsonlite)
  library(purrr)
})

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_out_pqt <- file.path(DIR_OUT_AURORA, "parquet")
if (!dir.exists(dir_out_pqt)) dir.create(dir_out_pqt, recursive = TRUE, showWarnings = FALSE)

cat("==============================================================================\n")
cat("Iniciando ETL: Economia Regional por RD (QL, HHI e Shift-Share - RAIS)\n")
cat("==============================================================================\n")

# ------------------------------------------------------------------------------
# 1. Autenticação BigQuery e Dry Run
# ------------------------------------------------------------------------------
candidatos_json <- c(
  file.path(DIR_RAW_AURORA, "r-sheets-hugo-5cbf046d3e22.json"),
  "data/r-sheets-hugo-5cbf046d3e22.json"
)
json_path <- candidatos_json[file.exists(candidatos_json)][1]
if (is.na(json_path)) {
  stop("Credencial BigQuery (r-sheets-hugo-5cbf046d3e22.json) não encontrada.")
}

bq_auth(path = json_path)
gcp_project_id <- fromJSON(json_path)[["project_id"]]

q_pe <- "
SELECT
  ano,
  CAST(id_municipio AS STRING) AS id_municipio,
  LPAD(SUBSTR(TRIM(cnae_2), 1, 2), 2, '0') AS cnae_divisao,
  COUNT(1) AS vinculos_ativos,
  SUM(CAST(valor_remuneracao_media AS FLOAT64)) AS massa_salarial
FROM `basedosdados.br_me_rais.microdados_vinculos`
WHERE sigla_uf = 'PE'
  AND ano >= 2015
  AND vinculo_ativo_3112 = '1'
  AND cnae_2 IS NOT NULL
  AND LENGTH(TRIM(cnae_2)) >= 2
GROUP BY ano, id_municipio, cnae_divisao
"

q_br <- "
SELECT
  ano,
  LPAD(SUBSTR(TRIM(cnae_2), 1, 2), 2, '0') AS cnae_divisao,
  COUNT(1) AS vinculos_ativos,
  SUM(CAST(valor_remuneracao_media AS FLOAT64)) AS massa_salarial
FROM `basedosdados.br_me_rais.microdados_vinculos`
WHERE ano >= 2015
  AND vinculo_ativo_3112 = '1'
  AND cnae_2 IS NOT NULL
  AND LENGTH(TRIM(cnae_2)) >= 2
GROUP BY ano, cnae_divisao
"

bytes_pe <- as.numeric(bq_perform_query_dry_run(q_pe, billing = gcp_project_id))
bytes_br <- as.numeric(bq_perform_query_dry_run(q_br, billing = gcp_project_id))
cat(sprintf("Dry run PE: %.2f MB (%s bytes)\n", bytes_pe / 1024^2, format(bytes_pe, big.mark = ".")))
cat(sprintf("Dry run BR: %.2f GB (%s bytes)\n", bytes_br / 1024^3, format(bytes_br, big.mark = ".")))

# ------------------------------------------------------------------------------
# 2. Extração RAIS (PE municipal x CNAE 2d e BR x CNAE 2d)
# ------------------------------------------------------------------------------
cat("Consultando RAIS PE (2015+) no BigQuery...\n")
df_rais_pe_raw <- bq_table_download(bq_project_query(gcp_project_id, q_pe)) %>%
  mutate(
    ano = as.integer(ano),
    id_municipio = str_trim(as.character(id_municipio)),
    setor = str_pad(str_trim(as.character(cnae_divisao)), 2, pad = "0"),
    vinculos_ativos = as.numeric(vinculos_ativos),
    massa_salarial = coalesce(as.numeric(massa_salarial), 0)
  ) %>%
  filter(str_detect(setor, "^[0-9]{2}$"))

cat("Consultando RAIS BR (2015+) no BigQuery...\n")
df_rais_br_raw <- bq_table_download(bq_project_query(gcp_project_id, q_br)) %>%
  mutate(
    ano = as.integer(ano),
    setor = str_pad(str_trim(as.character(cnae_divisao)), 2, pad = "0"),
    vinculos_ativos = as.numeric(vinculos_ativos),
    massa_salarial = coalesce(as.numeric(massa_salarial), 0)
  ) %>%
  filter(str_detect(setor, "^[0-9]{2}$"))

# Garante que só usamos anos completos comuns a PE e BR
anos_comuns <- intersect(unique(df_rais_pe_raw$ano), unique(df_rais_br_raw$ano))
ano_min <- min(anos_comuns)
ano_max <- max(anos_comuns)
cat(sprintf("Série comum PE/BR disponível: %d a %d (%d anos)\n", ano_min, ano_max, length(anos_comuns)))

df_rais_pe_raw <- df_rais_pe_raw %>% filter(ano %in% anos_comuns)
df_rais_br_raw <- df_rais_br_raw %>% filter(ano %in% anos_comuns)

# ------------------------------------------------------------------------------
# 3. De-para Município -> 12 RDs e Dicionário CNAE 2.0 (2 dígitos)
# ------------------------------------------------------------------------------
codificar_rd <- function(nm_rd) {
  x <- str_to_lower(iconv(str_trim(as.character(nm_rd)), from = "UTF-8", to = "ASCII//TRANSLIT"))
  case_when(
    str_detect(x, "metropolitana")       ~ "01",
    str_detect(x, "mata norte")          ~ "02",
    str_detect(x, "mata sul")            ~ "03",
    str_detect(x, "agreste setentrional") ~ "04",
    str_detect(x, "agreste central")     ~ "05",
    str_detect(x, "agreste meridional")  ~ "06",
    str_detect(x, "moxoto")              ~ "07",
    str_detect(x, "pajeu")               ~ "08",
    str_detect(x, "itaparica")           ~ "09",
    str_detect(x, "sertao central")      ~ "10",
    str_detect(x, "araripe")             ~ "11",
    str_detect(x, "sao francisco")       ~ "12",
    TRUE ~ NA_character_
  )
}

path_demo <- file.path(dir_out_pqt, "df_demografia_pe.parquet")
if (exists("s3_ensure_path")) s3_ensure_path(path_demo)
df_depara_rd <- arrow::read_parquet(path_demo) %>%
  transmute(
    id_municipio = str_trim(as.character(ibge7)),
    rd = str_trim(as.character(regiao_de_desenvolvimento)),
    cod_rd = codificar_rd(rd)
  ) %>%
  distinct()

stopifnot(nrow(df_depara_rd) == 185, !any(is.na(df_depara_rd$cod_rd)))

path_cnae <- file.path(DIR_RAW_AURORA, "indicadores", "dicionario_cnae_divisoes.xlsx")
if (exists("s3_ensure_path")) s3_ensure_path(path_cnae)
df_cnae_dict <- readxl::read_excel(path_cnae, col_types = c("text", "text")) %>%
  transmute(
    setor = str_pad(str_trim(as.character(cnae_divisao)), 2, pad = "0"),
    nm_setor = str_trim(as.character(nm_cnae_divisao))
  ) %>%
  distinct(setor, .keep_all = TRUE)

# ------------------------------------------------------------------------------
# 4. Deflator IPCA (fatores_ipca.json + extensão 2015-2017 via SIDRA se disponível)
# ------------------------------------------------------------------------------
path_ipca_json <- file.path(DIR_OUT_AURORA, "json", "fatores_ipca.json")
if (exists("s3_ensure_path")) s3_ensure_path(path_ipca_json)
df_ipca <- fromJSON(path_ipca_json) %>%
  as_tibble() %>%
  transmute(
    ano = as.integer(ano),
    indice_ipca = as.numeric(indice_ipca),
    fator_atualizacao = as.numeric(fator_atualizacao)
  )

anos_faltantes_ipca <- setdiff(anos_comuns, df_ipca$ano)
if (length(anos_faltantes_ipca) > 0 && requireNamespace("ibger", quietly = TRUE)) {
  tryCatch({
    ipca_sidra <- ibger::ibge_variables(
      aggregate = 1737,
      variable = 2266,
      periods = "all",
      localities = "BR"
    ) %>%
      mutate(
        valor_num = ibger::parse_ibge_value(value),
        ano = as.integer(str_sub(period, 1, 4))
      ) %>%
      filter(ano %in% anos_faltantes_ipca) %>%
      arrange(ano, period) %>%
      group_by(ano) %>%
      slice_tail(n = 1) %>%
      ungroup()

    indice_base_2026 <- df_ipca$indice_ipca[df_ipca$ano == 2026][1]
    if (!is.na(indice_base_2026) && nrow(ipca_sidra) > 0) {
      df_ipca_ext <- ipca_sidra %>%
        transmute(
          ano,
          indice_ipca = valor_num,
          fator_atualizacao = indice_base_2026 / valor_num
        )
      df_ipca <- bind_rows(df_ipca, df_ipca_ext) %>% arrange(ano)
      cat(sprintf("Deflator IPCA estendido para anos: %s\n", paste(sort(df_ipca_ext$ano), collapse = ", ")))
    }
  }, error = function(e) {
    warning("Não foi possível estender IPCA via SIDRA para 2015-2017: ", e$message)
  })
}

# ------------------------------------------------------------------------------
# 5. Agregação por RD x Setor e Geração de df_base_rd_setor.parquet
# ------------------------------------------------------------------------------
df_rd_setor <- df_rais_pe_raw %>%
  inner_join(df_depara_rd, by = "id_municipio") %>%
  group_by(ano, rd, cod_rd, setor) %>%
  summarise(
    vinculos_ativos = sum(vinculos_ativos, na.rm = TRUE),
    massa_salarial = sum(massa_salarial, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  left_join(df_ipca %>% select(ano, fator_atualizacao), by = "ano") %>%
  mutate(
    massa_salarial_real = if_else(!is.na(fator_atualizacao), massa_salarial * fator_atualizacao, NA_real_)
  ) %>%
  left_join(df_cnae_dict, by = "setor") %>%
  mutate(nm_setor = coalesce(nm_setor, paste("CNAE Divisão", setor)))

df_base_rd_setor <- df_rd_setor %>%
  select(ano, rd, cod_rd, setor, nm_setor, vinculos_ativos, massa_salarial, massa_salarial_real) %>%
  pivot_longer(
    cols = c(vinculos_ativos, massa_salarial, massa_salarial_real),
    names_to = "variavel",
    values_to = "valor"
  ) %>%
  filter(!is.na(valor)) %>%
  mutate(fonte = "RAIS/MTE (Base dos Dados)") %>%
  select(ano, rd, cod_rd, setor, nm_setor, fonte, variavel, valor) %>%
  arrange(ano, cod_rd, setor, variavel)

# Base principal de trabalho (vínculos ativos)
df_vinc_rd <- df_rd_setor %>%
  select(ano, rd, cod_rd, setor, nm_setor, valor = vinculos_ativos) %>%
  filter(valor > 0)

# Referências PE e BR
df_ref_pe <- df_vinc_rd %>%
  group_by(ano, setor) %>%
  summarise(valor_ref = sum(valor, na.rm = TRUE), .groups = "drop") %>%
  mutate(referencia = "PE")

df_ref_br <- df_rais_br_raw %>%
  filter(vinculos_ativos > 0) %>%
  group_by(ano, setor) %>%
  summarise(valor_ref = sum(vinculos_ativos, na.rm = TRUE), .groups = "drop") %>%
  mutate(referencia = "BR")

df_refs <- bind_rows(df_ref_pe, df_ref_br) %>%
  group_by(referencia, ano) %>%
  mutate(
    total_ref_ano = sum(valor_ref, na.rm = TRUE),
    part_ref = valor_ref / total_ref_ano
  ) %>%
  ungroup()

# ------------------------------------------------------------------------------
# 6. Cálculo do QL (Quociente Locacional) -> df_ql_rd.parquet
# ------------------------------------------------------------------------------
df_vinc_rd_tot <- df_vinc_rd %>%
  group_by(ano, rd, cod_rd) %>%
  mutate(
    total_rd_ano = sum(valor, na.rm = TRUE),
    part_rd = valor / total_rd_ano
  ) %>%
  ungroup()

df_ql_rd <- df_vinc_rd_tot %>%
  inner_join(df_refs, by = c("ano", "setor"), relationship = "many-to-many") %>%
  mutate(
    ql = if_else(part_ref > 0, part_rd / part_ref, NA_real_),
    flag_massa_critica = (valor >= 100) & (part_rd >= 0.005)
  ) %>%
  select(ano, referencia, rd, cod_rd, setor, nm_setor, valor, part_rd, part_ref, ql, flag_massa_critica) %>%
  arrange(referencia, ano, cod_rd, desc(ql))

# ------------------------------------------------------------------------------
# 7. Cálculo do HHI (Simples e Normalizado) -> df_hhi_rd.parquet
# ------------------------------------------------------------------------------
df_hhi_rd <- df_vinc_rd_tot %>%
  group_by(ano, rd, cod_rd) %>%
  summarise(
    n_setores = n_distinct(setor),
    hhi = sum(part_rd^2, na.rm = TRUE),
    hhi_norm = if_else(n_setores > 1, (hhi - 1 / n_setores) / (1 - 1 / n_setores), 1),
    .groups = "drop"
  ) %>%
  arrange(ano, cod_rd)

# ------------------------------------------------------------------------------
# 8. Cálculo do Shift-Share (Janelas Móveis 2a, 3a, 4a, 5a) -> df_shift_share_rd.parquet
# ------------------------------------------------------------------------------
calcular_shift_share_janela <- function(k, ano_fim_val, ref_nome) {
  ano_ini_val <- ano_fim_val - k
  janela_lbl <- paste0(k, "a")

  rd_ini <- df_vinc_rd %>%
    filter(ano == ano_ini_val) %>%
    select(rd, cod_rd, setor, val_ini = valor)

  rd_fim <- df_vinc_rd %>%
    filter(ano == ano_fim_val) %>%
    select(rd, cod_rd, setor, val_fim = valor)

  rd_pair <- full_join(rd_ini, rd_fim, by = c("rd", "cod_rd", "setor")) %>%
    replace_na(list(val_ini = 0, val_fim = 0)) %>%
    filter(val_ini > 0 | val_fim > 0)

  ref_sub <- df_refs %>% filter(referencia == ref_nome)
  ref_ini <- ref_sub %>% filter(ano == ano_ini_val) %>% select(setor, val_ref_ini = valor_ref)
  ref_fim <- ref_sub %>% filter(ano == ano_fim_val) %>% select(setor, val_ref_fim = valor_ref)

  ref_tot_ini <- sum(ref_ini$val_ref_ini, na.rm = TRUE)
  ref_tot_fim <- sum(ref_fim$val_ref_fim, na.rm = TRUE)
  r_tot <- if (ref_tot_ini > 0) (ref_tot_fim - ref_tot_ini) / ref_tot_ini else 0

  ref_pair <- full_join(ref_ini, ref_fim, by = "setor") %>%
    replace_na(list(val_ref_ini = 0, val_ref_fim = 0)) %>%
    mutate(
      r_setor = if_else(val_ref_ini > 0, (val_ref_fim - val_ref_ini) / val_ref_ini, NA_real_)
    )

  rd_pair %>%
    left_join(ref_pair, by = "setor") %>%
    replace_na(list(val_ref_ini = 0, val_ref_fim = 0)) %>%
    left_join(df_cnae_dict, by = "setor") %>%
    mutate(
      nm_setor = coalesce(nm_setor, paste("CNAE Divisão", setor)),
      janela = janela_lbl,
      ano_ini = as.integer(ano_ini_val),
      ano_fim = as.integer(ano_fim_val),
      referencia = ref_nome,
      delta_total = val_fim - val_ini,
      flag_novo_setor = (val_ini == 0 & val_fim > 0),
      flag_setor_extinto = (val_ini > 0 & val_fim == 0),
      ef_estadual = case_when(
        val_ini == 0 ~ 0,
        TRUE ~ val_ini * r_tot
      ),
      ef_estrutural = case_when(
        val_ini == 0 ~ 0,
        val_ref_ini == 0 | is.na(r_setor) ~ 0,
        TRUE ~ val_ini * (r_setor - r_tot)
      ),
      ef_competitivo = case_when(
        val_ini == 0 ~ val_fim,
        TRUE ~ delta_total - (ef_estadual + ef_estrutural)
      )
    ) %>%
    select(
      janela, ano_ini, ano_fim, referencia, rd, cod_rd, setor, nm_setor,
      val_ini, val_fim, delta_total,
      ef_estadual, ef_estrutural, ef_competitivo,
      flag_novo_setor, flag_setor_extinto
    )
}

grid_janelas <- expand_grid(
  k = c(2L, 3L, 4L, 5L),
  ano_fim_val = anos_comuns,
  ref_nome = c("PE", "BR")
) %>%
  filter((ano_fim_val - k) %in% anos_comuns)

df_shift_share_rd <- pmap_dfr(
  list(grid_janelas$k, grid_janelas$ano_fim_val, grid_janelas$ref_nome),
  calcular_shift_share_janela
) %>%
  arrange(referencia, janela, ano_fim, cod_rd, setor)

# Validação da identidade contábil em 100% das linhas
erro_identidade <- abs((df_shift_share_rd$ef_estadual + df_shift_share_rd$ef_estrutural + df_shift_share_rd$ef_competitivo) - df_shift_share_rd$delta_total)
max_erro <- max(erro_identidade, na.rm = TRUE)
n_na_ss <- sum(is.na(erro_identidade) | is.infinite(df_shift_share_rd$ef_estadual) | is.infinite(df_shift_share_rd$ef_estrutural) | is.infinite(df_shift_share_rd$ef_competitivo))
cat(sprintf("Validação Shift-Share: max(|soma_efeitos - delta_total|) = %.3e | NAs/Inf = %d\n", max_erro, n_na_ss))
if (n_na_ss > 0 || max_erro > 1e-6) {
  stop("Falha na validação da identidade contábil do Shift-Share!")
}

# ------------------------------------------------------------------------------
# 9. Exportação Aditiva dos 4 Parquets
# ------------------------------------------------------------------------------
p_base <- file.path(dir_out_pqt, "df_base_rd_setor.parquet")
p_ql   <- file.path(dir_out_pqt, "df_ql_rd.parquet")
p_hhi  <- file.path(dir_out_pqt, "df_hhi_rd.parquet")
p_ss   <- file.path(dir_out_pqt, "df_shift_share_rd.parquet")

arrow::write_parquet(df_base_rd_setor, p_base)
arrow::write_parquet(df_ql_rd, p_ql)
arrow::write_parquet(df_hhi_rd, p_hhi)
arrow::write_parquet(df_shift_share_rd, p_ss)

cat(sprintf("💾 %s (%d linhas)\n", p_base, nrow(df_base_rd_setor)))
cat(sprintf("💾 %s (%d linhas)\n", p_ql, nrow(df_ql_rd)))
cat(sprintf("💾 %s (%d linhas)\n", p_hhi, nrow(df_hhi_rd)))
cat(sprintf("💾 %s (%d linhas)\n", p_ss, nrow(df_shift_share_rd)))
cat("✅ Pipeline de Economia Regional por RD finalizado com sucesso!\n")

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
