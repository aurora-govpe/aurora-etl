# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: FASE 3 - EDUCAÇÃO BÁSICA (IDEB E REDES URBANAS vs GRE)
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

path_part <- out_path("parquet/regic_redes_particao_pe.parquet")
path_ind  <- out_path("parquet/df_indicadores.parquet")

for (p in c(path_part, path_ind)) {
  if (exists("s3_ensure_path")) try(s3_ensure_path(p), silent = TRUE)
  if (!file.exists(p)) cli_abort("Insumo Gold ausente: {.path {p}}")
}

df_part <- read_parquet(path_part, mmap = FALSE) %>%
  select(ibge7, ibge6, municipio, rede_imediata, rede_regional, gerencia_regional_de_educacao, pop_2022)

df_ind <- read_parquet(path_ind, mmap = FALSE) %>%
  filter(sigla_indicador %in% c("ideb_5ano", "ideb_9ano")) %>%
  group_by(ibge6 = str_pad(as.character(ibge6), 6, pad = "0"), sigla_indicador) %>%
  filter(ano == max(ano, na.rm = TRUE)) %>%
  summarise(valor = mean(as.numeric(indicador), na.rm = TRUE), ano_ref = max(ano, na.rm = TRUE), .groups = "drop") %>%
  pivot_wider(id_cols = ibge6, names_from = sigla_indicador, values_from = c(valor, ano_ref))

df_mun_edu <- df_part %>%
  left_join(df_ind, by = "ibge6")

df_redes_edu <- df_mun_edu %>%
  group_by(rede_imediata) %>%
  summarise(
    n_municipios      = n(),
    n_gres_atendidas  = n_distinct(gerencia_regional_de_educacao, na.rm = TRUE),
    ideb_5ano_medio   = round(mean(valor_ideb_5ano, na.rm = TRUE), 2),
    ideb_5ano_pond    = round(weighted.mean(valor_ideb_5ano, pop_2022, na.rm = TRUE), 2),
    ideb_9ano_medio   = round(mean(valor_ideb_9ano, na.rm = TRUE), 2),
    ideb_9ano_pond    = round(weighted.mean(valor_ideb_9ano, pop_2022, na.rm = TRUE), 2),
    pop_2022          = sum(pop_2022, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(desc(ideb_9ano_pond))

if (nrow(df_redes_edu) == 0) cli_abort("Educação básica por rede resultou em 0 linhas.")

write_parquet(df_mun_edu, out_path("parquet/educacao_basica_mun_redes_pe.parquet"), compression = "snappy")
write_parquet(df_redes_edu, out_path("parquet/educacao_basica_redes_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 3 (Educação Básica por rede urbana) concluída!")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
