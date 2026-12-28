# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: SAÚDE - CNES ESTABELECIMENTOS, LEITOS SUS, UTI E HABILITAÇÕES (FASE 2)
# Fonte: DataSUS CNES (ST, LT, HB, EQ) via microdatasus + geolocalização CONDEPE
# ==============================================================================

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(jsonlite)
  library(sf)
  library(arrow)
  library(cli)
})

options(scipen = 999)

dir_cnes_raw <- raw_path("datasus/cnes_202609")
dir.create(dir_cnes_raw, recursive = TRUE, showWarnings = FALSE)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)
dir.create(out_path("geojson"), recursive = TRUE, showWarnings = FALSE)

fetch_cnes_cached <- function(sys_name, ano = 2026, mes = 9) {
  arq <- file.path(dir_cnes_raw, sprintf("%s_PE_%d%02d.parquet", sys_name, ano, mes))
  if (exists("s3_ensure_path")) try(s3_ensure_path(arq), silent = TRUE)
  if (file.exists(arq)) {
    cli_alert_info("Usando cache local {sys_name}...")
    return(arrow::read_parquet(arq, mmap = FALSE))
  }
  if (!requireNamespace("microdatasus", quietly = TRUE)) {
    cli_abort("Pacote 'microdatasus' não instalado nesta versão do R e cache ausente: {.path {arq}}")
  }
  cli_alert_info("Baixando {sys_name} ({ano}-{sprintf('%02d', mes)}) via microdatasus...")
  df <- microdatasus::fetch_datasus(
    year_start = ano, month_start = mes,
    year_end   = ano, month_end   = mes,
    uf = "PE",
    information_system = sys_name
  )
  arrow::write_parquet(df, arq, compression = "snappy")
  df
}

df_st <- fetch_cnes_cached("CNES-ST")
df_lt <- fetch_cnes_cached("CNES-LT")
df_hb <- fetch_cnes_cached("CNES-HB")
df_eq <- fetch_cnes_cached("CNES-EQ")

# ------------------------------------------------------------------------------
# 1. Leitos SUS e UTI/UCI por CNES (CNES-LT)
# ------------------------------------------------------------------------------
# CODLEITO UTI/UCI padrão DataSUS (74..83 UTI; 64,65,92,93 UCI)
cods_uti <- c("74", "75", "76", "77", "78", "79", "80", "81", "82", "83", "64", "65", "92", "93")

df_leitos_cnes <- df_lt %>%
  mutate(
    cnes = str_pad(as.character(CNES), 7, pad = "0"),
    ibge6 = substr(as.character(CODUFMUN), 1, 6),
    qt_exist = suppressWarnings(as.numeric(QT_EXIST)),
    qt_sus   = suppressWarnings(as.numeric(QT_SUS)),
    is_uti   = as.character(CODLEITO) %in% cods_uti
  ) %>%
  group_by(cnes, ibge6) %>%
  summarise(
    leitos_total = sum(qt_exist, na.rm = TRUE),
    leitos_sus   = sum(qt_sus, na.rm = TRUE),
    leitos_uti_sus = sum(if_else(is_uti, qt_sus, 0), na.rm = TRUE),
    .groups = "drop"
  )

# ------------------------------------------------------------------------------
# 2. Habilitações de Alta Complexidade (CNES-HB) - 10 Linhas de Cuidado
# ------------------------------------------------------------------------------
df_hab_cnes <- df_hb %>%
  mutate(
    cnes = str_pad(as.character(CNES), 7, pad = "0"),
    sgrup = str_pad(str_trim(as.character(SGRUPHAB)), 4, pad = "0"),
    grupo_hc = case_when(
      substr(sgrup, 1, 2) == "17" ~ "onco",
      substr(sgrup, 1, 2) == "08" ~ "cardio",
      substr(sgrup, 1, 2) == "16" ~ "neuro",
      substr(sgrup, 1, 2) == "25" ~ "trauma",
      substr(sgrup, 1, 2) == "15" ~ "nefro",
      substr(sgrup, 1, 2) == "26" & sgrup %in% c("2601", "2602", "2603") ~ "utia",
      substr(sgrup, 1, 2) == "26" & sgrup %in% c("2604", "2605", "2606") ~ "utip",
      substr(sgrup, 1, 2) == "26" & sgrup %in% c("2607", "2608", "2609", "2610", "2611") ~ "utin",
      substr(sgrup, 1, 2) == "24" ~ "transp",
      substr(sgrup, 1, 2) == "22" ~ "queim",
      TRUE ~ NA_character_
    )
  ) %>%
  filter(!is.na(grupo_hc)) %>%
  distinct(cnes, grupo_hc)

write_parquet(df_hab_cnes, out_path("parquet/saude_cnes_habilitacoes_pe.parquet"), compression = "snappy")

df_hab_wide <- df_hab_cnes %>%
  group_by(cnes) %>%
  summarise(
    n_grupos_alta_complexidade = n_distinct(grupo_hc),
    grupos_alta_complexidade = paste(sort(unique(grupo_hc)), collapse = ";"),
    .groups = "drop"
  )

# ------------------------------------------------------------------------------
# 3. Equipamentos de Diagnóstico/Terapia (CNES-EQ)
# ------------------------------------------------------------------------------
df_eq_cnes <- df_eq %>%
  mutate(
    cnes = str_pad(as.character(CNES), 7, pad = "0"),
    cod_eq = str_pad(str_trim(as.character(CODEQUIP)), 2, pad = "0"),
    ind_sus = as.character(IND_SUS) == "1",
    qt_uso = suppressWarnings(as.numeric(QT_USO))
  ) %>%
  filter(ind_sus, qt_uso > 0) %>%
  mutate(
    equip_grupo = case_when(
      cod_eq %in% c("07") ~ "tomo",
      cod_eq %in% c("08") ~ "rm",
      cod_eq %in% c("02", "03") ~ "mamo",
      cod_eq %in% c("13", "35", "36") ~ "hd",
      cod_eq %in% c("21") ~ "pet",
      TRUE ~ NA_character_
    )
  ) %>%
  filter(!is.na(equip_grupo)) %>%
  group_by(cnes) %>%
  summarise(
    equipamentos_sus = paste(sort(unique(equip_grupo)), collapse = ";"),
    .groups = "drop"
  )

# ------------------------------------------------------------------------------
# 4. Consolidação de Estabelecimentos (CNES-ST) + Coordenadas CONDEPE
# ------------------------------------------------------------------------------
df_st_clean <- df_st %>%
  transmute(
    cnes = str_pad(as.character(CNES), 7, pad = "0"),
    ibge6 = substr(as.character(CODUFMUN), 1, 6),
    tp_unid = as.character(TP_UNID),
    vinc_sus = as.character(VINC_SUS),
    tpgestao = as.character(TPGESTAO),
    esfera_a = as.character(ESFERA_A)
  ) %>%
  distinct(cnes, .keep_all = TRUE)

df_estab <- df_st_clean %>%
  inner_join(df_leitos_cnes %>% select(-ibge6), by = "cnes") %>%
  filter(leitos_sus > 0) %>%
  left_join(df_hab_wide, by = "cnes") %>%
  left_join(df_eq_cnes, by = "cnes") %>%
  mutate(
    n_grupos_alta_complexidade = coalesce(n_grupos_alta_complexidade, 0L)
  )

# Enriquece com nome, tipo e lon/lat do cadastro CONDEPE/FIDEM (data.json$saude$hosp)
path_json <- raw_path("condepe_fidem/data.json")
if (file.exists(path_json)) {
  d <- jsonlite::fromJSON(path_json, simplifyVector = FALSE)
  chr_or_na <- function(x) if (is.null(x) || length(x) == 0) NA_character_ else as.character(x[[1]])
  num_or_na <- function(x) if (is.null(x) || length(x) == 0) NA_real_ else as.numeric(x[[1]])

  df_hosp_geo <- purrr::map_dfr(d$saude$hosp, function(h) {
    tibble(
      cnes      = str_pad(chr_or_na(h$cnes), 7, pad = "0"),
      nome_hosp = chr_or_na(h$nome),
      ibge7     = chr_or_na(h$cod),
      tipo_hosp = chr_or_na(h$tipo),
      longitude = num_or_na(h$lon),
      latitude  = num_or_na(h$lat)
    )
  }) %>% distinct(cnes, .keep_all = TRUE)

  df_estab <- df_estab %>%
    left_join(df_hosp_geo, by = "cnes")

  # Exporta GeoJSON de hospitais com leito SUS
  df_geo <- df_estab %>% filter(!is.na(longitude), !is.na(latitude))
  if (nrow(df_geo) > 0) {
    sf_hosp <- sf::st_as_sf(df_geo, coords = c("longitude", "latitude"), crs = 4326, remove = FALSE)
    sf::st_write(sf_hosp, out_path("geojson/hospitais_sus_pe.geojson"), delete_dsn = TRUE, quiet = TRUE)
  }
}

if (nrow(df_estab) == 0) cli_abort("Tabela de estabelecimentos CNES com leitos SUS resultou em 0 linhas.")
write_parquet(df_estab, out_path("parquet/saude_cnes_estabelecimentos_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 5. Agregado Municipal de Oferta SUS (185 municípios)
# ------------------------------------------------------------------------------
path_particao <- out_path("parquet/regic_redes_particao_pe.parquet")
if (file.exists(path_particao)) {
  df_muns <- arrow::read_parquet(path_particao, mmap = FALSE) %>%
    select(ibge7, ibge6, municipio, pop_2022, rede_imediata, rede_regional, regiao_saude, macrorregiao_saude)
} else {
  df_muns <- arrow::read_parquet(out_path("parquet/df_demografia_pe.parquet"), mmap = FALSE) %>%
    transmute(
      ibge7 = as.character(ibge7),
      ibge6 = as.character(ibge6),
      municipio = as.character(municipio),
      pop_2022 = as.numeric(pop_2026),
      rede_imediata = NA_character_,
      rede_regional = NA_character_,
      regiao_saude = as.character(regiao_de_saude),
      macrorregiao_saude = as.character(`Macrorregião`)
    )
}

df_leitos_mun <- df_estab %>%
  group_by(ibge6) %>%
  summarise(
    n_hospitais_sus = n(),
    leitos_total    = sum(leitos_total, na.rm = TRUE),
    leitos_sus      = sum(leitos_sus, na.rm = TRUE),
    leitos_uti_sus  = sum(leitos_uti_sus, na.rm = TRUE),
    max_grupos_hc   = max(n_grupos_alta_complexidade, na.rm = TRUE),
    .groups = "drop"
  )

df_mun_out <- df_muns %>%
  left_join(df_leitos_mun, by = "ibge6") %>%
  mutate(
    across(c(n_hospitais_sus, leitos_total, leitos_sus, leitos_uti_sus, max_grupos_hc), ~ coalesce(.x, 0)),
    leitos_sus_por_mil = if_else(pop_2022 > 0, round((leitos_sus / pop_2022) * 1000, 2), 0)
  )

if (nrow(df_mun_out) != 185L) cli_abort("Esperados 185 municípios em saude_cnes_leitos_mun_pe.")
write_parquet(df_mun_out, out_path("parquet/saude_cnes_leitos_mun_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 2 (CNES Estabelecimentos, Leitos SUS, UTI e Habilitações) concluída com sucesso!")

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
