# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: FASE 3B - CENSO DA EDUCAÇÃO SUPERIOR 2024 (INEP) POR REDE URBANA
# Fonte: Microdados locais INEP 2024 (Cursos + IES) x Rede Temática Ensino Superior
# ==============================================================================

suppressPackageStartupMessages({
  library(data.table)
  library(arrow)
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(cli)
})

options(scipen = 999)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

path_cursos <- raw_path("educacao/MICRODADOS_CADASTRO_CURSOS_2024.CSV")
path_ies    <- raw_path("educacao/MICRODADOS_ED_SUP_IES_2024.CSV")
path_part   <- out_path("parquet/regic_redes_particao_pe.parquet")
path_temas  <- out_path("parquet/regic_redes_tematicas_pe.parquet")

for (p in c(path_cursos, path_ies, path_part, path_temas)) {
  if (exists("s3_ensure_path")) try(s3_ensure_path(p), silent = TRUE)
  if (!file.exists(p)) cli_abort("Arquivo obrigatório não encontrado: {.path {p}}")
}

# 1. Base territorial REGIC + Rede Temática de Ensino Superior
df_part <- read_parquet(path_part, mmap = FALSE) %>%
  select(ibge7, ibge6, municipio, rede_imediata, rede_regional, gre = gerencia_regional_de_educacao, pop_2022)

df_tema_ens <- read_parquet(path_temas, mmap = FALSE) %>%
  filter(tema == "ensino") %>%
  select(ibge7, destino_regic_ensino = destino_tema, rede_reg_ensino = rede_reg_tema)

# 2. Microdados de Cursos 2024 (filtrados para PE)
cli_alert_info("Lendo MICRODADOS_CADASTRO_CURSOS_2024.CSV (filtro SG_UF == 'PE')...")
cols_cursos <- c(
  "NU_ANO_CENSO", "SG_UF", "CO_MUNICIPIO", "CO_IES", "TP_REDE",
  "TP_CATEGORIA_ADMINISTRATIVA", "TP_MODALIDADE_ENSINO", "NO_CINE_AREA_GERAL",
  "QT_CURSO", "QT_VG_TOTAL", "QT_INSCRITO_TOTAL", "QT_ING", "QT_MAT", "QT_CONC"
)

dt_cur <- data.table::fread(
  path_cursos,
  select = cols_cursos,
  encoding = "Latin-1",
  showProgress = FALSE
) %>%
  as_tibble() %>%
  filter(SG_UF == "PE", !is.na(CO_MUNICIPIO)) %>%
  mutate(
    ibge7      = str_pad(as.character(CO_MUNICIPIO), 7, pad = "0"),
    presencial = (TP_MODALIDADE_ENSINO == 1),
    ead        = (TP_MODALIDADE_ENSINO == 2),
    publica    = (TP_REDE == 1),
    privada    = (TP_REDE == 2)
  )

if (nrow(dt_cur) == 0) cli_abort("Nenhum curso encontrado para PE em 2024.")

df_cur_mun <- dt_cur %>%
  group_by(ibge7) %>%
  summarise(
    n_ies_ofertantes    = n_distinct(CO_IES),
    cursos_total        = sum(QT_CURSO, na.rm = TRUE),
    cursos_presencial   = sum(if_else(presencial, QT_CURSO, 0), na.rm = TRUE),
    cursos_ead          = sum(if_else(ead, QT_CURSO, 0), na.rm = TRUE),
    vagas_total         = sum(QT_VG_TOTAL, na.rm = TRUE),
    ingressantes_total  = sum(QT_ING, na.rm = TRUE),
    matriculas_total    = sum(QT_MAT, na.rm = TRUE),
    matriculas_pres     = sum(if_else(presencial, QT_MAT, 0), na.rm = TRUE),
    matriculas_ead      = sum(if_else(ead, QT_MAT, 0), na.rm = TRUE),
    matriculas_publica  = sum(if_else(publica, QT_MAT, 0), na.rm = TRUE),
    matriculas_privada  = sum(if_else(privada, QT_MAT, 0), na.rm = TRUE),
    matriculas_pres_pub = sum(if_else(presencial & publica, QT_MAT, 0), na.rm = TRUE),
    concluintes_total   = sum(QT_CONC, na.rm = TRUE),
    concluintes_pres    = sum(if_else(presencial, QT_CONC, 0), na.rm = TRUE),
    .groups = "drop"
  )

# 3. Microdados de IES 2024 (sedes em PE)
cli_alert_info("Lendo MICRODADOS_ED_SUP_IES_2024.CSV (filtro SG_UF_IES == 'PE')...")
cols_ies <- c(
  "SG_UF_IES", "CO_MUNICIPIO_IES", "CO_IES", "TP_REDE",
  "QT_DOC_EXE", "QT_DOC_EX_MEST", "QT_DOC_EX_DOUT", "QT_TEC_TOTAL"
)

df_ies_mun <- data.table::fread(
  path_ies,
  select = cols_ies,
  encoding = "Latin-1",
  showProgress = FALSE
) %>%
  as_tibble() %>%
  filter(SG_UF_IES == "PE", !is.na(CO_MUNICIPIO_IES)) %>%
  group_by(ibge7 = str_pad(as.character(CO_MUNICIPIO_IES), 7, pad = "0")) %>%
  summarise(
    n_ies_sediadas = n_distinct(CO_IES),
    docentes_exe   = sum(QT_DOC_EXE, na.rm = TRUE),
    docentes_mest  = sum(QT_DOC_EX_MEST, na.rm = TRUE),
    docentes_dout  = sum(QT_DOC_EX_DOUT, na.rm = TRUE),
    tecnicos_ies   = sum(QT_TEC_TOTAL, na.rm = TRUE),
    .groups = "drop"
  )

# 4. Consolidado Municipal (185 municípios)
df_mun_sup <- df_part %>%
  left_join(df_tema_ens, by = "ibge7") %>%
  left_join(df_cur_mun, by = "ibge7") %>%
  left_join(df_ies_mun, by = "ibge7") %>%
  mutate(
    across(c(n_ies_ofertantes:concluintes_pres, n_ies_sediadas:tecnicos_ies), ~ coalesce(.x, 0)),
    mat_pres_por_10k_hab = if_else(pop_2022 > 0, round((matriculas_pres / pop_2022) * 10000, 1), 0),
    pct_presencial       = if_else(matriculas_total > 0, round((matriculas_pres / matriculas_total) * 100, 2), NA_real_),
    pct_publica          = if_else(matriculas_total > 0, round((matriculas_publica / matriculas_total) * 100, 2), NA_real_)
  )

if (nrow(df_mun_sup) != 185L) cli_abort("Esperados 185 municípios em educacao_superior_mun_redes_pe.")
write_parquet(df_mun_sup, out_path("parquet/educacao_superior_mun_redes_pe.parquet"), compression = "snappy")

# 5. Consolidado por Rede Urbana Imediata
df_redes_sup <- df_mun_sup %>%
  group_by(rede_imediata) %>%
  summarise(
    n_municipios        = n(),
    n_mun_com_pres      = sum(matriculas_pres > 0, na.rm = TRUE),
    n_ies_sediadas      = sum(n_ies_sediadas, na.rm = TRUE),
    cursos_presencial   = sum(cursos_presencial, na.rm = TRUE),
    cursos_ead          = sum(cursos_ead, na.rm = TRUE),
    matriculas_total    = sum(matriculas_total, na.rm = TRUE),
    matriculas_pres     = sum(matriculas_pres, na.rm = TRUE),
    matriculas_ead      = sum(matriculas_ead, na.rm = TRUE),
    matriculas_publica  = sum(matriculas_publica, na.rm = TRUE),
    concluintes_pres    = sum(concluintes_pres, na.rm = TRUE),
    docentes_dout       = sum(docentes_dout, na.rm = TRUE),
    pop_2022            = sum(pop_2022, na.rm = TRUE),
    mat_pres_por_10k    = round((matriculas_pres / pop_2022) * 10000, 1),
    pct_presencial      = round(if_else(matriculas_total > 0, (matriculas_pres / matriculas_total) * 100, 0), 2),
    pct_publica         = round(if_else(matriculas_total > 0, (matriculas_publica / matriculas_total) * 100, 0), 2),
    .groups = "drop"
  ) %>%
  arrange(desc(matriculas_pres))

write_parquet(df_redes_sup, out_path("parquet/educacao_superior_redes_pe.parquet"), compression = "snappy")

# 6. Áreas Cine por Rede Urbana (Presencial vs. EAD)
df_areas_redes <- dt_cur %>%
  left_join(df_part %>% select(ibge7, rede_imediata), by = "ibge7") %>%
  group_by(rede_imediata, area_cine = NO_CINE_AREA_GERAL, modalidade = if_else(presencial, "Presencial", "EAD")) %>%
  summarise(
    cursos       = sum(QT_CURSO, na.rm = TRUE),
    matriculas   = sum(QT_MAT, na.rm = TRUE),
    concluintes  = sum(QT_CONC, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(desc(matriculas))

write_parquet(df_areas_redes, out_path("parquet/educacao_superior_areas_redes_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 3B (Censo Educação Superior 2024 por rede) concluída com sucesso!")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
