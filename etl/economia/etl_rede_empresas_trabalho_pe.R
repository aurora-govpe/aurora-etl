# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: FASE 3 - EMPRESAS (REDE MATRIZ x FILIAL), CAGED, RAIS E PIB POR REDE
# ==============================================================================

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(cli)
})

options(scipen = 999)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

norm_mun <- function(x) {
  x <- iconv(as.character(x), from = "UTF-8", to = "ASCII//TRANSLIT")
  x <- toupper(str_squish(x))
  dplyr::case_when(
    x == "IGUARACI" ~ "IGUARACY",
    x == "SAO CAETANO" ~ "SAO CAITANO",
    x == "LAGOA DO ITAENGA" ~ "LAGOA DE ITAENGA",
    TRUE ~ x
  )
}

# 1. Base territorial REGIC (185 municípios)
path_part <- out_path("parquet/regic_redes_particao_pe.parquet")
if (exists("s3_ensure_path")) try(s3_ensure_path(path_part), silent = TRUE)
if (!file.exists(path_part)) cli_abort("Arquivo não encontrado: {.path {path_part}}")

df_part <- read_parquet(path_part, mmap = FALSE) %>%
  mutate(mun_norm = norm_mun(municipio))

mun_lookup <- df_part %>% select(ibge7, ibge6, municipio, mun_norm, rede_imediata, rede_regional)

# 2. Rede Matriz x Filial via CNPJ (df_SEPLAG_EMPRESAS_ATIVAS.parquet)
path_emp_raw <- raw_path("economia/df_SEPLAG_EMPRESAS_ATIVAS.parquet")
if (!file.exists(path_emp_raw)) path_emp_raw <- raw_path("empresas/df_SEPLAG_EMPRESAS_ATIVAS.parquet")
if (exists("s3_ensure_path")) try(s3_ensure_path(path_emp_raw), silent = TRUE)
if (!file.exists(path_emp_raw)) cli_abort("Base de empresas ativas não encontrada: {.path {path_emp_raw}}")

cli_alert_info("Lendo empresas ativas para extração da rede Matriz x Filial...")
df_emp_raw <- read_parquet(
  path_emp_raw,
  col_select = c("cnpj", "uf", "municipio", "porte", "cnae", "vl_capital"),
  mmap = FALSE
) %>%
  mutate(
    cnpj_num  = if_else(!is.na(cnpj), sprintf("%014.0f", as.numeric(cnpj)), NA_character_),
    cnpj_raiz = substr(cnpj_num, 1, 8),
    ordem     = substr(cnpj_num, 9, 12),
    mun_norm  = norm_mun(municipio),
    vl_cap    = suppressWarnings(as.numeric(vl_capital))
  ) %>%
  filter(!is.na(cnpj_raiz), nchar(cnpj_raiz) == 8)

df_matriz <- df_emp_raw %>%
  filter(ordem == "0001") %>%
  distinct(cnpj_raiz, .keep_all = TRUE) %>%
  select(cnpj_raiz, uf_matriz = uf, mun_norm_matriz = mun_norm)

df_filiais <- df_emp_raw %>%
  filter(ordem != "0001") %>%
  select(cnpj_raiz, uf_filial = uf, mun_norm_filial = mun_norm, vl_cap)

df_rede_mf <- df_filiais %>%
  inner_join(df_matriz, by = "cnpj_raiz") %>%
  left_join(mun_lookup %>% select(mun_norm, ibge7_matriz = ibge7, rede_matriz = rede_imediata), by = c("mun_norm_matriz" = "mun_norm")) %>%
  left_join(mun_lookup %>% select(mun_norm, ibge7_filial = ibge7, rede_filial = rede_imediata), by = c("mun_norm_filial" = "mun_norm")) %>%
  group_by(uf_matriz, mun_norm_matriz, ibge7_matriz, rede_matriz, uf_filial, mun_norm_filial, ibge7_filial, rede_filial) %>%
  summarise(
    n_filiais           = n(),
    n_grupos_economicos = n_distinct(cnpj_raiz),
    capital_total_filiais = sum(vl_cap, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(desc(n_filiais))

if (nrow(df_rede_mf) == 0) cli_abort("Rede Matriz x Filial resultou em 0 linhas.")
write_parquet(df_rede_mf, out_path("parquet/economia_rede_matriz_filial_pe.parquet"), compression = "snappy")

# 3. Perfil Produtivo Municipal e por Rede Urbana (Empresas + CAGED + RAIS + PIB)
path_emp_res <- out_path("parquet/df_empresas_resumo_municipal.parquet")
path_caged   <- out_path("parquet/df_caged_municipios_pe.parquet")
path_rais    <- out_path("parquet/df_rais_vocacoes.parquet")
path_ind     <- out_path("parquet/df_indicadores.parquet")

for (p in c(path_emp_res, path_caged, path_rais, path_ind)) {
  if (exists("s3_ensure_path")) try(s3_ensure_path(p), silent = TRUE)
  if (!file.exists(p)) cli_abort("Insumo Gold ausente: {.path {p}}")
}

df_emp_res <- read_parquet(path_emp_res, mmap = FALSE) %>%
  transmute(
    ibge6 = substr(str_pad(as.character(cod_ibge), 6, pad = "0"), 1, 6),
    total_ativas, total_mei, total_me, total_epp, total_outros_portes,
    capital_social_total, aberturas_12m, fechamentos_12m, saldo_12m_empresas = saldo_12m
  )

df_caged <- read_parquet(path_caged, mmap = FALSE)
ult_ano_caged <- max(df_caged$ano, na.rm = TRUE)
df_caged_mun <- df_caged %>%
  filter(ano == ult_ano_caged) %>%
  group_by(ibge6 = substr(str_pad(as.character(cod_mun_ibge), 6, pad = "0"), 1, 6)) %>%
  summarise(
    ano_caged          = ult_ano_caged,
    caged_admissoes    = sum(total_admissoes, na.rm = TRUE),
    caged_desligamentos = sum(total_desligamentos, na.rm = TRUE),
    caged_saldo        = sum(saldo_liquido_total, na.rm = TRUE),
    .groups = "drop"
  )

df_rais <- read_parquet(path_rais, mmap = FALSE)
ult_ano_rais <- max(df_rais$ano, na.rm = TRUE)
df_rais_mun <- df_rais %>%
  filter(ano == ult_ano_rais) %>%
  group_by(ibge7 = str_pad(as.character(id_municipio), 7, pad = "0")) %>%
  summarise(
    ano_rais            = ult_ano_rais,
    rais_empregos       = sum(emp_cnae, na.rm = TRUE),
    rais_estab          = sum(estab_cnae, na.rm = TRUE),
    rais_massa_salarial = sum(massa_salarial_cnae, na.rm = TRUE),
    rais_salario_medio  = if_else(rais_empregos > 0, rais_massa_salarial / rais_empregos, NA_real_),
    .groups = "drop"
  )

df_cred <- read_parquet(path_ind, mmap = FALSE) %>%
  filter(sigla_indicador == "credito_valor") %>%
  filter(ano == max(ano, na.rm = TRUE)) %>%
  transmute(ibge6 = str_pad(as.character(ibge6), 6, pad = "0"), credito_rural_valor = as.numeric(indicador))

df_mun_econ <- df_part %>%
  select(ibge7, ibge6, municipio, rede_imediata, rede_regional, regiao_de_desenvolvimento, pop_2022, pib_2023_mil) %>%
  left_join(df_emp_res, by = "ibge6") %>%
  left_join(df_caged_mun, by = "ibge6") %>%
  left_join(df_rais_mun, by = "ibge7") %>%
  left_join(df_cred, by = "ibge6")

df_redes_econ <- df_mun_econ %>%
  group_by(rede_imediata) %>%
  summarise(
    n_municipios         = n(),
    pop_2022             = sum(pop_2022, na.rm = TRUE),
    pib_2023_mil         = sum(pib_2023_mil, na.rm = TRUE),
    pib_per_capita_2023  = round((pib_2023_mil * 1000) / pop_2022, 2),
    total_ativas         = sum(total_ativas, na.rm = TRUE),
    total_mei            = sum(total_mei, na.rm = TRUE),
    total_epp_outros     = sum(total_epp + total_outros_portes, na.rm = TRUE),
    empresas_por_mil_hab = round((total_ativas / pop_2022) * 1000, 2),
    pct_mei              = round((total_mei / total_ativas) * 100, 2),
    saldo_12m_empresas   = sum(saldo_12m_empresas, na.rm = TRUE),
    rais_empregos        = sum(rais_empregos, na.rm = TRUE),
    rais_massa_salarial  = sum(rais_massa_salarial, na.rm = TRUE),
    rais_salario_medio   = round(if_else(rais_empregos > 0, rais_massa_salarial / rais_empregos, NA_real_), 2),
    caged_saldo          = sum(caged_saldo, na.rm = TRUE),
    credito_rural_valor  = sum(credito_rural_valor, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(desc(pib_2023_mil))

write_parquet(df_mun_econ, out_path("parquet/economia_perfil_mun_redes_pe.parquet"), compression = "snappy")
write_parquet(df_redes_econ, out_path("parquet/economia_perfil_redes_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 3 (Empresas Matriz x Filial, CAGED, RAIS e PIB por rede) concluída!")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
