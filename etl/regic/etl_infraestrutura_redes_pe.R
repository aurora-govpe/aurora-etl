# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: FASE 3 - INFRAESTRUTURA, CONECTIVIDADE (IBC) E SANEAMENTO POR REDE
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
  select(
    ibge7, ibge6, municipio, rede_imediata, rede_regional,
    pop_2022, noronha, dist_rede_regional_km, dist_centro_3_mais_km, bypass_centro_3_mais
  )

df_ind_raw <- read_parquet(path_ind, mmap = FALSE) %>%
  filter(sigla_indicador %in% c("ibc_anatel", "pct_agua_rede", "pct_esgoto_rede"))

san_meta <- df_ind_raw %>%
  filter(sigla_indicador %in% c("pct_agua_rede", "pct_esgoto_rede")) %>%
  summarise(
    fonte_val = paste(unique(na.omit(as.character(fonte))), collapse = " / "),
    mes_val   = paste(unique(na.omit(as.character(mes_referencia))), collapse = ", "),
    ano_val   = paste(unique(na.omit(as.character(ano))), collapse = ", ")
  )
fonte_saneamento_label <- sprintf(
  "CadÚnico/MDS (%s%s)",
  if (nzchar(san_meta$mes_val)) san_meta$mes_val else san_meta$ano_val,
  if (nzchar(san_meta$fonte_val)) paste0(" - ", san_meta$fonte_val) else ""
)

df_ind <- df_ind_raw %>%
  group_by(ibge6 = str_pad(as.character(ibge6), 6, pad = "0"), sigla_indicador) %>%
  filter(all(is.na(ano)) | ano == max(ano, na.rm = TRUE)) %>%
  summarise(valor = mean(as.numeric(indicador), na.rm = TRUE), .groups = "drop") %>%
  pivot_wider(id_cols = ibge6, names_from = sigla_indicador, values_from = valor)

df_mun_infra <- df_part %>%
  left_join(df_ind, by = "ibge6") %>%
  mutate(
    isolado_60km = !noronha & !is.na(dist_centro_3_mais_km) & dist_centro_3_mais_km > 60,
    fonte_saneamento = fonte_saneamento_label
  )

if (any(df_mun_infra$pct_agua_rede < 0 | df_mun_infra$pct_agua_rede > 100, na.rm = TRUE) ||
    any(df_mun_infra$pct_esgoto_rede < 0 | df_mun_infra$pct_esgoto_rede > 100, na.rm = TRUE)) {
  cli_abort("Valores inválidos (>100 ou <0) detectados em pct_agua_rede ou pct_esgoto_rede.")
}

df_redes_infra <- df_mun_infra %>%
  group_by(rede_imediata) %>%
  summarise(
    n_municipios         = n(),
    dist_med_c3_km       = round(weighted.mean(dist_centro_3_mais_km, pop_2022, na.rm = TRUE), 1),
    n_mun_isolados_60km  = sum(isolado_60km, na.rm = TRUE),
    pop_isolada_60km     = sum(if_else(isolado_60km, pop_2022, 0), na.rm = TRUE),
    ibc_anatel_pond      = round(weighted.mean(ibc_anatel, pop_2022, na.rm = TRUE), 2),
    pct_agua_rede_pond   = round(weighted.mean(pct_agua_rede, pop_2022, na.rm = TRUE), 2),
    pct_esgoto_rede_pond = round(weighted.mean(pct_esgoto_rede, pop_2022, na.rm = TRUE), 2),
    fonte_saneamento     = first(fonte_saneamento),
    pop_2022             = sum(pop_2022, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(desc(pop_2022))

if (nrow(df_redes_infra) == 0) cli_abort("Infraestrutura por rede resultou em 0 linhas.")

write_parquet(df_mun_infra, out_path("parquet/infraestrutura_mun_redes_pe.parquet"), compression = "snappy")
write_parquet(df_redes_infra, out_path("parquet/infraestrutura_redes_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 3 (Infraestrutura, Conectividade e Saneamento por rede) concluída!")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
