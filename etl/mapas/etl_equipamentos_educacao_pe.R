# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: EQUIPAMENTOS EDUCACIONAIS GEORREFERENCIADOS DE PERNAMBUCO (EPSG:4326)
# Gera:
#   1. out_path("geojson/escolas_pe.geojson")  - Escolas estaduais e federais ativas (INEP/geobr 2025)
#   2. out_path("geojson/ies_campus_pe.geojson") - Sedes de IES e campi presenciais em PE (INEP 2024 + geocodebr)
#   3. out_path("parquet/educacao_ies_campus_pe.parquet") - Tabela tabular sem geometria
# ==============================================================================

suppressPackageStartupMessages({
  library(geobr)
  library(geocodebr)
  library(sf)
  library(data.table)
  library(arrow)
  library(dplyr)
  library(stringr)
  library(cli)
})

options(scipen = 999)

dir.create(out_path("geojson"), recursive = TRUE, showWarnings = FALSE)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------------------------
# 0. Referência Territorial Canônica (df_demografia_pe.parquet)
# ------------------------------------------------------------------------------
path_demo <- out_path("parquet/df_demografia_pe.parquet")
if (exists("s3_ensure_path")) try(s3_ensure_path(path_demo), silent = TRUE)
if (!file.exists(path_demo)) {
  cli_abort("Tabela mestra territorial ausente: {.path {path_demo}}")
}

df_demo <- arrow::read_parquet(path_demo, mmap = FALSE) %>%
  transmute(
    ibge7                         = str_pad(as.character(ibge7), 7, pad = "0"),
    ibge6                         = str_pad(as.character(ibge6), 6, pad = "0"),
    municipio                     = as.character(municipio),
    regiao_de_desenvolvimento     = as.character(regiao_de_desenvolvimento),
    gerencia_regional_de_educacao = as.character(gerencia_regional_de_educacao)
  ) %>%
  distinct(ibge7, .keep_all = TRUE)

# ------------------------------------------------------------------------------
# 1. Camada de Escolas Estaduais e Federais Ativas (geobr / INEP 2025)
# ------------------------------------------------------------------------------
cli_alert_info("Carregando escolas de Pernambuco via geobr::read_schools(year = 2025)...")
sf_esc_raw <- geobr::read_schools(year = 2025, showProgress = FALSE) %>%
  filter(
    abbrev_state == "PE",
    tp_situacao_funcionamento == 1,
    tp_dependencia %in% c(1, 2)
  ) %>%
  sf::st_transform(4326)

sf_esc_raw <- sf_esc_raw[!sf::st_is_empty(sf_esc_raw), ]
coords_esc <- sf::st_coordinates(sf_esc_raw)

sf_escolas <- sf_esc_raw %>%
  mutate(
    ibge7      = str_pad(as.character(code_muni), 7, pad = "0"),
    ibge6      = substr(ibge7, 1, 6),
    co_entidade = as.character(code_school),
    no_entidade = str_squish(as.character(name_school)),
    rede       = if_else(tp_dependencia == 1, "Federal", "Estadual"),
    localizacao = case_when(
      tp_localizacao == 1 ~ "Urbana",
      tp_localizacao == 2 ~ "Rural",
      TRUE ~ NA_character_
    ),
    nome_norm = coalesce(
      iconv(str_to_upper(no_entidade), from = "UTF-8", to = "ASCII//TRANSLIT"),
      str_to_upper(no_entidade)
    ),
    is_ete       = grepl("\\bETE\\b|ESCOLA TECNICA", nome_norm),
    is_erem      = grepl("\\bEREM\\b|REFERENCIA EM ENSINO", nome_norm),
    longitude    = as.numeric(coords_esc[, 1]),
    latitude     = as.numeric(coords_esc[, 2]),
    precisao_geo = as.character(coords_source),
    ano_censo    = 2025L
  ) %>%
  filter(!is.na(longitude), !is.na(latitude)) %>%
  left_join(
    df_demo %>% select(ibge7, municipio_canonico = municipio, regiao_de_desenvolvimento, gerencia_regional_de_educacao),
    by = "ibge7"
  ) %>%
  transmute(
    co_entidade,
    no_entidade,
    rede,
    localizacao,
    is_ete,
    is_erem,
    ibge7,
    ibge6,
    municipio = coalesce(municipio_canonico, as.character(name_muni)),
    regiao_de_desenvolvimento,
    gerencia_regional_de_educacao,
    endereco = str_squish(paste(coalesce(ds_endereco, ""), coalesce(nu_endereco, ""))),
    bairro   = as.character(no_bairro),
    cep      = as.character(co_cep),
    precisao_geo,
    ano_censo,
    longitude,
    latitude
  )

if (nrow(sf_escolas) <= 1000L || any(sf::st_is_empty(sf_escolas))) {
  cli_abort("Falha na validação de escolas_pe.geojson: {nrow(sf_escolas)} feições.")
}

path_esc_geojson <- out_path("geojson/escolas_pe.geojson")
sf::st_write(sf_escolas, path_esc_geojson, driver = "GeoJSON", delete_dsn = TRUE, quiet = TRUE)
cli_alert_success("GeoJSON de escolas gravado: {.path {path_esc_geojson}} ({nrow(sf_escolas)} feições: {sum(sf_escolas$rede == 'Estadual')} estaduais, {sum(sf_escolas$rede == 'Federal')} federais).")

# ------------------------------------------------------------------------------
# 2. Camada de Sedes de IES e Campi Presenciais (INEP 2024 + geocodebr)
# ------------------------------------------------------------------------------
path_ies    <- raw_path("educacao/MICRODADOS_ED_SUP_IES_2024.CSV")
path_cursos <- raw_path("educacao/MICRODADOS_CADASTRO_CURSOS_2024.CSV")

for (p in c(path_ies, path_cursos)) {
  if (exists("s3_ensure_path")) try(s3_ensure_path(p), silent = TRUE)
  if (!file.exists(p)) cli_abort("Arquivo obrigatório INEP não encontrado: {.path {p}}")
}

cli_alert_info("Lendo microdados INEP 2024 (Cursos presenciais e IES em PE)...")
dt_cur_pres <- data.table::fread(
  path_cursos,
  select = c("SG_UF", "CO_MUNICIPIO", "CO_IES", "TP_MODALIDADE_ENSINO", "QT_CURSO", "QT_MAT"),
  encoding = "Latin-1",
  showProgress = FALSE
) %>%
  as_tibble() %>%
  filter(SG_UF == "PE", TP_MODALIDADE_ENSINO == 1, !is.na(CO_MUNICIPIO)) %>%
  mutate(
    co_ies = as.integer(CO_IES),
    ibge7  = str_pad(as.character(CO_MUNICIPIO), 7, pad = "0")
  ) %>%
  group_by(co_ies, ibge7) %>%
  summarise(
    cursos_presenciais     = as.integer(sum(QT_CURSO, na.rm = TRUE)),
    matriculas_presenciais = as.integer(sum(QT_MAT, na.rm = TRUE)),
    .groups = "drop"
  )

cols_ies <- c(
  "CO_IES", "NO_IES", "SG_IES", "SG_UF_IES", "CO_MUNICIPIO_IES", "NO_MUNICIPIO_IES",
  "TP_REDE", "TP_CATEGORIA_ADMINISTRATIVA",
  "DS_ENDERECO_IES", "DS_NUMERO_ENDERECO_IES", "NO_BAIRRO_IES", "NU_CEP_IES"
)
dt_ies_all <- data.table::fread(
  path_ies,
  select = cols_ies,
  encoding = "Latin-1",
  showProgress = FALSE
) %>%
  as_tibble() %>%
  mutate(
    co_ies    = as.integer(CO_IES),
    ibge7_sede = str_pad(as.character(CO_MUNICIPIO_IES), 7, pad = "0"),
    rede = case_when(
      TP_REDE == 1 ~ "Pública",
      TP_REDE == 2 ~ "Privada",
      TRUE ~ NA_character_
    ),
    categoria_adm = case_when(
      TP_CATEGORIA_ADMINISTRATIVA == 1 ~ "Pública Federal",
      TP_CATEGORIA_ADMINISTRATIVA == 2 ~ "Pública Estadual",
      TP_CATEGORIA_ADMINISTRATIVA == 3 ~ "Pública Municipal",
      TP_CATEGORIA_ADMINISTRATIVA == 4 ~ "Privada com fins lucrativos",
      TP_CATEGORIA_ADMINISTRATIVA == 5 ~ "Privada sem fins lucrativos",
      TP_CATEGORIA_ADMINISTRATIVA == 7 ~ "Especial",
      TRUE ~ NA_character_
    )
  )

# Sedes localizadas em PE (118 IES)
df_ies_sedes_pe <- dt_ies_all %>%
  filter(SG_UF_IES == "PE") %>%
  mutate(
    cep_limpo = str_pad(str_remove_all(as.character(NU_CEP_IES), "\\D"), 8, pad = "0"),
    cep_limpo = if_else(nchar(cep_limpo) == 8L & cep_limpo != "00000000", cep_limpo, NA_character_),
    num_limpo = na_if(str_squish(enc2utf8(as.character(DS_NUMERO_ENDERECO_IES))), ""),
    num_limpo = if_else(toupper(coalesce(num_limpo, "")) %in% c("S/N", "SN", "S/Nº", "0"), NA_character_, num_limpo),
    log_limpo = na_if(str_squish(enc2utf8(as.character(DS_ENDERECO_IES))), ""),
    bai_limpo = na_if(str_squish(enc2utf8(as.character(NO_BAIRRO_IES))), ""),
    mun_limpo = enc2utf8(as.character(NO_MUNICIPIO_IES)),
    uf_limpo  = "PE"
  )

df_para_geocode <- df_ies_sedes_pe %>%
  filter(!is.na(cep_limpo)) %>%
  select(co_ies, ibge7_sede, uf_limpo, mun_limpo, log_limpo, num_limpo, cep_limpo, bai_limpo)

cli_alert_info("Geocodificando {nrow(df_para_geocode)}/{nrow(df_ies_sedes_pe)} sedes de IES com CEP em PE via geocodebr...")
df_sedes_geo <- geocodebr::geocode(
  enderecos = df_para_geocode,
  campos_endereco = geocodebr::definir_campos(
    estado     = "uf_limpo",
    municipio  = "mun_limpo",
    logradouro = "log_limpo",
    numero     = "num_limpo",
    cep        = "cep_limpo",
    localidade = "bai_limpo"
  ),
  resultado_completo = FALSE,
  n_cores = 1L,
  verboso = FALSE
) %>%
  transmute(
    co_ies,
    ibge7          = ibge7_sede,
    lat_geocodebr  = as.numeric(lat),
    lon_geocodebr  = as.numeric(lon),
    precisao_raw   = as.character(precisao)
  )

# Sedes municipais PE (fallback para sedes sem match e para campi presenciais fora da sede)
sf_sedes_mun <- geobr::read_municipal_seat(year = 2010, showProgress = FALSE) %>%
  filter(abbrev_state == "PE") %>%
  sf::st_transform(4326)
coords_mun <- sf::st_coordinates(sf_sedes_mun)
df_sedes_mun <- tibble(
  ibge7   = str_pad(as.character(sf_sedes_mun$code_muni), 7, pad = "0"),
  lon_mun = as.numeric(coords_mun[, 1]),
  lat_mun = as.numeric(coords_mun[, 2])
)

# União completa: sedes em PE + campi presenciais em PE (de IES sediadas em PE ou fora)
df_chaves_campus <- bind_rows(
  df_ies_sedes_pe %>% transmute(co_ies, ibge7 = ibge7_sede),
  dt_cur_pres %>% select(co_ies, ibge7)
) %>%
  distinct(co_ies, ibge7)

df_campus_pe <- df_chaves_campus %>%
  left_join(
    dt_ies_all %>% select(co_ies, no_ies = NO_IES, sg_ies = SG_IES, sg_uf_sede = SG_UF_IES, ibge7_sede, rede, categoria_adm, DS_ENDERECO_IES, DS_NUMERO_ENDERECO_IES, NO_BAIRRO_IES, NU_CEP_IES),
    by = "co_ies"
  ) %>%
  left_join(dt_cur_pres, by = c("co_ies", "ibge7")) %>%
  left_join(df_sedes_geo, by = c("co_ies", "ibge7")) %>%
  left_join(df_sedes_mun, by = "ibge7") %>%
  left_join(df_demo, by = "ibge7") %>%
  mutate(
    cursos_presenciais     = coalesce(cursos_presenciais, 0L),
    matriculas_presenciais = coalesce(matriculas_presenciais, 0L),
    is_sede_local          = (coalesce(sg_uf_sede, "") == "PE") & (ibge7 == ibge7_sede),
    tipo_unidade           = if_else(is_sede_local, "sede_ies", "campus_presencial_fora_sede"),
    tem_geo_precisa        = is_sede_local & !is.na(lon_geocodebr) & !is.na(lat_geocodebr),
    longitude              = if_else(tem_geo_precisa, lon_geocodebr, lon_mun),
    latitude               = if_else(tem_geo_precisa, lat_geocodebr, lat_mun),
    precisao_geo           = if_else(tem_geo_precisa, coalesce(precisao_raw, "geocodebr"), "sede_municipal"),
    endereco_sede          = str_squish(paste(coalesce(DS_ENDERECO_IES, ""), coalesce(DS_NUMERO_ENDERECO_IES, ""))),
    ano_censo              = 2024L
  ) %>%
  filter(!is.na(longitude), !is.na(latitude)) %>%
  transmute(
    co_ies,
    no_ies = str_squish(as.character(no_ies)),
    sg_ies = na_if(str_squish(as.character(sg_ies)), ""),
    rede,
    categoria_adm,
    tipo_unidade,
    ibge7,
    ibge6,
    municipio,
    regiao_de_desenvolvimento,
    gerencia_regional_de_educacao,
    cursos_presenciais,
    matriculas_presenciais,
    endereco_sede = if_else(is_sede_local, endereco_sede, NA_character_),
    bairro_sede   = if_else(is_sede_local, as.character(NO_BAIRRO_IES), NA_character_),
    cep_sede      = if_else(is_sede_local, as.character(NU_CEP_IES), NA_character_),
    precisao_geo,
    ano_censo,
    longitude,
    latitude
  )

if (nrow(df_campus_pe) == 0L) {
  cli_abort("Tabela ies_campus_pe resultou em 0 linhas.")
}

sf_ies_campus <- sf::st_as_sf(df_campus_pe, coords = c("longitude", "latitude"), crs = 4326, remove = FALSE)
if (any(sf::st_is_empty(sf_ies_campus))) {
  cli_abort("Geometrias vazias detectadas em ies_campus_pe.geojson.")
}

path_ies_geojson <- out_path("geojson/ies_campus_pe.geojson")
path_ies_parquet <- out_path("parquet/educacao_ies_campus_pe.parquet")

sf::st_write(sf_ies_campus, path_ies_geojson, driver = "GeoJSON", delete_dsn = TRUE, quiet = TRUE)
arrow::write_parquet(df_campus_pe, path_ies_parquet, compression = "snappy")

n_geo_precisa <- sum(df_campus_pe$precisao_geo != "sede_municipal")
cli_alert_success(
  "GeoJSON de IES gravado: {.path {path_ies_geojson}} ({nrow(df_campus_pe)} unidades em {n_distinct(df_campus_pe$ibge7)} municípios; {n_geo_precisa} geocodificadas via geocodebr)."
)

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
