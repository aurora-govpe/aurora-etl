# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: SAÚDE - FLUXOS SIH/SUS 2025, PARTOS E ICSAP (FASE 2 - microdatasus)
# ==============================================================================

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(purrr)
  library(stringr)
  library(jsonlite)
  library(arrow)
  library(cli)
})

options(scipen = 999)

dir_sih_raw <- raw_path("datasus/sih_2025")
dir.create(dir_sih_raw, recursive = TRUE, showWarnings = FALSE)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------------------------
# 1. Coleta SIH-RD 2025 via microdatasus (PE + UFs limítrofes para evasão)
# ------------------------------------------------------------------------------
ufs_alvo <- c("PE", "PB", "BA", "CE", "AL", "PI")
colunas_manter <- c(
  "UF_ZI", "ANO_CMPT", "MES_CMPT", "IDENT", "MUNIC_RES", "MUNIC_MOV",
  "CNES", "COMPLEX", "PROC_REA", "DIAG_PRINC", "VAL_TOT", "DIAS_PERM"
)

baixar_uf_sih <- function(uf_sigla) {
  arq_cache <- file.path(dir_sih_raw, sprintf("sih_rd_%s_2025_pe_rel.parquet", uf_sigla))
  arq_cache_rds <- file.path(dir_sih_raw, sprintf("sih_rd_%s_2025_pe_rel.rds", uf_sigla))
  if (exists("s3_ensure_path")) {
    try(s3_ensure_path(arq_cache), silent = TRUE)
    if (!file.exists(arq_cache)) try(s3_ensure_path(arq_cache_rds), silent = TRUE)
  }
  if (file.exists(arq_cache)) {
    cli_alert_info("Usando cache local SIH-RD 2025 (.parquet) para {uf_sigla}...")
    return(arrow::read_parquet(arq_cache, mmap = FALSE))
  }
  if (file.exists(arq_cache_rds)) {
    cli_alert_info("Usando cache local SIH-RD 2025 (.rds) para {uf_sigla}...")
    return(
      readRDS(arq_cache_rds) %>%
        mutate(
          MUNIC_RES = as.character(MUNIC_RES),
          MUNIC_MOV = as.character(MUNIC_MOV)
        )
    )
  }

  if (!requireNamespace("microdatasus", quietly = TRUE)) {
    cli_abort("Pacote 'microdatasus' não instalado nesta versão do R e cache ausente: {.path {arq_cache}}")
  }
  cli_alert_info("Baixando SIH-RD 2025 via microdatasus para {uf_sigla} (12 meses)...")
  df_uf <- microdatasus::fetch_datasus(
    year_start = 2025, month_start = 1,
    year_end   = 2025, month_end   = 12,
    uf = uf_sigla,
    information_system = "SIH-RD",
    vars = colunas_manter
  )

  # Mantém apenas registros onde residência OU internação é em PE (26xxxx)
  df_uf <- df_uf %>%
    mutate(
      MUNIC_RES = as.character(MUNIC_RES),
      MUNIC_MOV = as.character(MUNIC_MOV)
    ) %>%
    filter(substr(MUNIC_RES, 1, 2) == "26" | substr(MUNIC_MOV, 1, 2) == "26")

  arrow::write_parquet(df_uf, arq_cache, compression = "snappy")
  df_uf
}

df_sih_raw <- map_dfr(ufs_alvo, baixar_uf_sih)
if (nrow(df_sih_raw) == 0) cli_abort("Nenhum registro SIH-RD retornado para PE.")

cli_alert_info("Total de AIHs brutas relacionadas a PE (2025): {nrow(df_sih_raw)}")

# ------------------------------------------------------------------------------
# 2. Classificações: Longa Permanência, Complexidade, Partos e ICSAP
# ------------------------------------------------------------------------------
# Portaria SAS/MS nº 221/2008 (Lista Brasileira de ICSAP - CID-10)
icsap_3dig <- c(
  # 1. Prev. por imunização e condições evitáveis
  "A37", "A36", "A33", "A34", "A35", "B26", "B06", "B05", "A95", "B16",
  "A17", "A18", "A19", "A15", "A16", "I00", "I01", "I02", "A51", "A52", "A53", "B50", "B51", "B52", "B53", "B54", "B77",
  # 2. Gastroenterites infecciosas
  "E86", "A00", "A01", "A02", "A03", "A04", "A05", "A06", "A07", "A08", "A09",
  # 3. Anemia
  "D50",
  # 4. Deficiências nutricionais
  "E40", "E41", "E42", "E43", "E44", "E45", "E46", "E50", "E51", "E52", "E53", "E54", "E55", "E56", "E57", "E58", "E59", "E60", "E61", "E62", "E63", "E64",
  # 5. Infecções de ouvido, nariz e garganta
  "H66", "J00", "J01", "J02", "J03", "J06", "J31",
  # 6. Pneumonias bacterianas
  "J13", "J14", "J18",
  # 7. Asma
  "J45", "J46",
  # 8. Doenças pulmonares
  "J20", "J21", "J40", "J41", "J42", "J43", "J44", "J47",
  # 9. Hipertensão
  "I10", "I11",
  # 10. Angina
  "I20",
  # 11. Insuficiência cardíaca
  "I50", "J81",
  # 12. Doenças cerebrovasculares
  "I63", "I64", "I65", "I66", "I67", "I69", "G45", "G46",
  # 13. Diabetes mellitus
  "E10", "E11", "E12", "E13", "E14",
  # 14. Epilepsias
  "G40", "G41",
  # 15. Infecção no rim e trato urinário
  "N10", "N11", "N12", "N30", "N34",
  # 16. Infecção da pele e tecido subcutâneo
  "A46", "L01", "L02", "L03", "L04", "L08",
  # 17. Doença inflamatória órgãos pélvicos femininos
  "N70", "N71", "N72", "N73", "N75", "N76",
  # 18. Úlcera gastrointestinal
  "K25", "K26", "K27", "K28",
  # 19. Doenças relacionadas ao pré-natal e parto
  "O23", "A50"
)
icsap_4dig <- c("G000", "J153", "J154", "J158", "J159", "N390", "K920", "K921", "K922", "P350")

procs_parto <- c("0310010039", "0310010047", "0310010055", "0411010026", "0411010034", "0411010042")
procs_parto_alto_risco <- c("0310010047", "0411010026")

df_sih <- df_sih_raw %>%
  mutate(
    ident_chr = str_trim(as.character(IDENT)),
    proc_chr  = str_pad(str_trim(as.character(PROC_REA)), 10, pad = "0"),
    cid_chr   = str_to_upper(str_trim(as.character(DIAG_PRINC))),
    cid3      = substr(cid_chr, 1, 3),
    cid4      = substr(cid_chr, 1, 4),
    complexidade = case_when(
      as.character(COMPLEX) %in% c("2", "02") ~ "media",
      as.character(COMPLEX) %in% c("3", "03") ~ "alta",
      TRUE ~ "outra"
    ),
    is_parto = proc_chr %in% procs_parto,
    parto_alto_risco = proc_chr %in% procs_parto_alto_risco,
    is_icsap = (cid3 %in% icsap_3dig) | (cid4 %in% icsap_4dig),
    val_tot_num = suppressWarnings(as.numeric(VAL_TOT)),
    res_pe = substr(MUNIC_RES, 1, 2) == "26",
    mov_pe = substr(MUNIC_MOV, 1, 2) == "26"
  ) %>%
  # Exclui AIHs de longa permanência (IDENT = 5)
  filter(!ident_chr %in% c("5", "05"))

# ------------------------------------------------------------------------------
# 3. Fluxos Origem x Destino (SIH/SUS 2025)
# ------------------------------------------------------------------------------
df_fluxos_od <- df_sih %>%
  group_by(
    ibge6_res = MUNIC_RES,
    ibge6_mov = MUNIC_MOV,
    res_pe,
    mov_pe,
    complexidade,
    is_parto,
    parto_alto_risco
  ) %>%
  summarise(
    n_internacoes = n(),
    valor_total_reais = sum(val_tot_num, na.rm = TRUE),
    .groups = "drop"
  )

write_parquet(df_fluxos_od, out_path("parquet/saude_sih_fluxos_od_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 4. Indicadores Municipais de Internação, ICSAP e Partos (Residentes em PE)
# ------------------------------------------------------------------------------
# Carrega população 2022 da Fase 1 ou df_demografia_pe
path_particao <- out_path("parquet/regic_redes_particao_pe.parquet")
if (file.exists(path_particao)) {
  df_pop <- arrow::read_parquet(path_particao, mmap = FALSE) %>%
    select(ibge7, ibge6, municipio, rede_imediata, rede_regional, regiao_saude, macrorregiao_saude, pop_2022)
} else {
  df_pop <- arrow::read_parquet(out_path("parquet/df_demografia_pe.parquet"), mmap = FALSE) %>%
    transmute(
      ibge7 = as.character(ibge7),
      ibge6 = as.character(ibge6),
      municipio = as.character(municipio),
      rede_imediata = NA_character_,
      rede_regional = NA_character_,
      regiao_saude = as.character(regiao_de_saude),
      macrorregiao_saude = as.character(`Macrorregião`),
      pop_2022 = as.numeric(pop_2026)
    )
}

df_mun_sih <- df_sih %>%
  filter(res_pe) %>%
  group_by(ibge6 = MUNIC_RES) %>%
  summarise(
    internacoes_total = n(),
    internacoes_media = sum(complexidade == "media", na.rm = TRUE),
    internacoes_alta  = sum(complexidade == "alta", na.rm = TRUE),
    internacoes_no_mun = sum(MUNIC_RES == MUNIC_MOV, na.rm = TRUE),
    internacoes_fora_pe = sum(!mov_pe, na.rm = TRUE),
    icsap_total       = sum(is_icsap, na.rm = TRUE),
    partos_total      = sum(is_parto, na.rm = TRUE),
    partos_alto_risco = sum(parto_alto_risco, na.rm = TRUE),
    partos_no_mun     = sum(is_parto & (MUNIC_RES == MUNIC_MOV), na.rm = TRUE),
    partos_ar_no_mun  = sum(parto_alto_risco & (MUNIC_RES == MUNIC_MOV), na.rm = TRUE),
    .groups = "drop"
  )

df_icsap_mun <- df_pop %>%
  left_join(df_mun_sih, by = "ibge6") %>%
  mutate(
    across(c(internacoes_total:partos_ar_no_mun), ~ coalesce(.x, 0L)),
    pct_icsap = if_else(internacoes_total > 0, round((icsap_total / internacoes_total) * 100, 2), 0),
    taxa_icsap_10k = if_else(pop_2022 > 0, round((icsap_total / pop_2022) * 10000, 2), NA_real_),
    pct_parto_local = if_else(partos_total > 0, round((partos_no_mun / partos_total) * 100, 2), NA_real_),
    pct_parto_ar_local = if_else(partos_alto_risco > 0, round((partos_ar_no_mun / partos_alto_risco) * 100, 2), NA_real_)
  )

if (nrow(df_icsap_mun) != 185L) {
  cli_abort("Esperados 185 municípios em saude_icsap_mun_pe; obtidos: {nrow(df_icsap_mun)}")
}
write_parquet(df_icsap_mun, out_path("parquet/saude_icsap_mun_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 5. Extração da Referência CONDEPE/FIDEM (Tempos de Deslocamento & Retenção)
# ------------------------------------------------------------------------------
path_json <- raw_path("condepe_fidem/data.json")
if (exists("s3_ensure_path")) try(s3_ensure_path(path_json), silent = TRUE)
if (file.exists(path_json)) {
  d <- jsonlite::fromJSON(path_json, simplifyVector = FALSE)
  num_or_na <- function(x) if (is.null(x) || length(x) == 0) NA_real_ else as.numeric(x[[1]])
  chr_or_na <- function(x) if (is.null(x) || length(x) == 0) NA_character_ else as.character(x[[1]])

  df_condepe_saude <- map_dfr(names(d$saude$mun), function(cod) {
    s <- d$saude$mun[[cod]]
    bind_rows(
      tibble(
        ibge7 = cod,
        complexidade = "media",
        tempo_medio_min     = num_or_na(s$tMed$m),
        tempo_fora_min      = num_or_na(s$tFora$m),
        pct_local           = num_or_na(s$local$m),
        pct_na_regiao       = num_or_na(s$regPct$m),
        centro_ref_nome     = chr_or_na(s$refNome$imed$m),
        pct_no_centro_ref   = num_or_na(s$noRef$imed$m),
        internacoes_condepe = num_or_na(s$int$m),
        leitos_sus_mun      = num_or_na(s$of$leitos)
      ),
      tibble(
        ibge7 = cod,
        complexidade = "alta",
        tempo_medio_min     = num_or_na(s$tMed$a),
        tempo_fora_min      = num_or_na(s$tFora$a),
        pct_local           = num_or_na(s$local$a),
        pct_na_regiao       = num_or_na(s$regPct$a),
        centro_ref_nome     = chr_or_na(s$refNome$imed$a),
        pct_no_centro_ref   = num_or_na(s$noRef$imed$a),
        internacoes_condepe = num_or_na(s$int$a),
        leitos_sus_mun      = num_or_na(s$of$leitos)
      )
    )
  })
  if (nrow(df_condepe_saude) == 0 || sum(!is.na(df_condepe_saude$tempo_medio_min)) < 360L) {
    cli_abort("Extração CONDEPE saúde inválida: tempo_medio_min preenchido em apenas {sum(!is.na(df_condepe_saude$tempo_medio_min))}/{nrow(df_condepe_saude)} linhas.")
  }
  write_parquet(df_condepe_saude, out_path("parquet/saude_sih_condepe_ref_pe.parquet"), compression = "snappy")
}

cli_alert_success("Fase 2 (SIH/SUS, Fluxos OD, Partos e ICSAP) concluída com sucesso!")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(
      if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_,
      if (exists("DIR_RAW_AURORA")) DIR_RAW_AURORA else NA_character_
    ),
    since = .garage_t0
  )
}
