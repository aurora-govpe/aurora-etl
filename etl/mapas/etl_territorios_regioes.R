# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL TERRITÓRIOS E REGIÕES DE PERNAMBUCO (POLÍGONOS)
# ==============================================================================
# Consolida a extração e exportação em GeoJSON (EPSG:4326) das camadas vetoriais
# poligonais de Pernambuco na camada de saída do Aurora:
#   1. Biomas de Pernambuco (IBGE / geobr)                   -> biomas_pernambuco.geojson
#   2. Terras Indígenas de Pernambuco (CONDEPE/FIDEM)        -> terras_indigenas.geojson
#   3. Territórios Quilombolas de Pernambuco (INCRA / geobr) -> territorios_quilombolas.geojson
#   4. Semiárido de Pernambuco (IBGE / geobr)                -> semiarido_pernambuco.geojson
# ==============================================================================

suppressPackageStartupMessages({
  library(geobr)
  library(condepe)
  library(sf)
  library(dplyr)
  library(glue)
})

# 1. Resolução centralizada de caminhos ----
caminhos_paths <- c(
  "R/paths.R",
  "paths.R",
  "../paths.R",
  "../../R/paths.R",
  "etl/paths.R"
)

for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_geojson_out <- file.path(DIR_OUT_AURORA, "geojson")
dir.create(dir_geojson_out, recursive = TRUE, showWarnings = FALSE)

# Helper para extrair apenas geometrias poligonais após recortes espaciais
extrair_poligonos <- function(sf_obj, group_cols) {
  tipos <- as.character(st_geometry_type(sf_obj))
  if (any(tipos == "GEOMETRYCOLLECTION")) {
    sf_obj <- st_collection_extract(sf_obj, "POLYGON")
  }
  sf_obj %>%
    filter(st_geometry_type(.) %in% c("POLYGON", "MULTIPOLYGON")) %>%
    group_by(across(all_of(group_cols))) %>%
    summarise(.groups = "drop") %>%
    st_cast("MULTIPOLYGON")
}

# ==============================================================================
# 2. BIOMAS DE PERNAMBUCO (IBGE / geobr)
# ==============================================================================
ANO_BIOMAS <- 2019
ANO_UF     <- 2019
UF_ALVO    <- "PE"

message(glue("🌍 Baixando biomas do Brasil ({ANO_BIOMAS}) via geobr..."))
biomas_br <- read_biomes(
  year         = ANO_BIOMAS,
  simplified   = FALSE,
  showProgress = FALSE
)

message(glue("🗺️ Baixando malha estadual de {UF_ALVO} ({ANO_UF}) via geobr..."))
estado_pe <- read_state(
  code_state   = UF_ALVO,
  year         = ANO_UF,
  simplified   = FALSE,
  showProgress = FALSE
)

message("✂️ Recortando biomas para o território de Pernambuco...")
s2_anterior <- sf_use_s2()
on.exit(sf_use_s2(s2_anterior), add = TRUE)
sf_use_s2(FALSE)

biomas_br_valid <- biomas_br %>%
  st_zm(drop = TRUE) %>%
  st_make_valid()

estado_pe_valid <- estado_pe %>%
  st_zm(drop = TRUE) %>%
  st_transform(st_crs(biomas_br_valid)) %>%
  st_make_valid()

biomas_pe_raw <- suppressWarnings(
  st_intersection(
    biomas_br_valid,
    estado_pe_valid %>% select(code_state, abbrev_state, name_state)
  )
)

biomas_pe <- biomas_pe_raw %>%
  extrair_poligonos(
    group_cols = c("code_biome", "name_biome", "year", "code_state", "abbrev_state", "name_state")
  ) %>%
  st_make_valid() %>%
  st_transform(4326)

# Reativa s2 para cálculo preciso de área esférica em km²
sf_use_s2(TRUE)

biomas_pe <- biomas_pe %>%
  mutate(
    area_km2 = round(as.numeric(st_area(st_geometry(.))) / 1e6, 2),
    pct_area = round(100 * area_km2 / sum(area_km2), 2)
  ) %>%
  arrange(desc(area_km2))

destino_biomas <- file.path(dir_geojson_out, "biomas_pernambuco.geojson")
st_write(
  obj        = biomas_pe,
  dsn        = destino_biomas,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)
tamanho_biomas_kb <- round(file.info(destino_biomas)$size / 1024, 1)
message(glue("✅ Biomas exportados: {destino_biomas} ({nrow(biomas_pe)} biomas, {tamanho_biomas_kb} KB)"))

# ==============================================================================
# 3. TERRAS INDÍGENAS DE PERNAMBUCO (CONDEPE / FIDEM)
# ==============================================================================
message("🪶 Baixando terras indígenas de Pernambuco via condepe...")
terras_indigenas <- condepe_layer("terras_indigenas")

destino_ti <- file.path(dir_geojson_out, "terras_indigenas.geojson")
st_write(
  obj        = terras_indigenas,
  dsn        = destino_ti,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)
tamanho_ti_kb <- round(file.info(destino_ti)$size / 1024, 1)
message(glue("✅ Terras indígenas exportadas: {destino_ti} ({nrow(terras_indigenas)} registros, {tamanho_ti_kb} KB)"))

# ==============================================================================
# 4. TERRITÓRIOS QUILOMBOLAS DE PERNAMBUCO (INCRA / geobr)
# ==============================================================================
meta_quilombola <- list_geobr() %>%
  filter(Function == "read_quilombola_land")

data_quilombola <- if (nrow(meta_quilombola) > 0) {
  anos_disp <- as.numeric(trimws(unlist(strsplit(as.character(meta_quilombola$year[1]), ","))))
  max(anos_disp, na.rm = TRUE)
} else {
  202605
}

message(glue("🏘️ Baixando territórios quilombolas de {UF_ALVO} ({data_quilombola}) via geobr..."))
quilombolas_pe <- read_quilombola_land(
  date         = data_quilombola,
  code_state   = UF_ALVO,
  simplified   = FALSE,
  showProgress = FALSE
) %>%
  st_zm(drop = TRUE) %>%
  st_make_valid() %>%
  st_transform(4326)

destino_quilombolas <- file.path(dir_geojson_out, "territorios_quilombolas.geojson")
st_write(
  obj        = quilombolas_pe,
  dsn        = destino_quilombolas,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)
tamanho_quilom_kb <- round(file.info(destino_quilombolas)$size / 1024, 1)
message(glue("✅ Territórios quilombolas exportados: {destino_quilombolas} ({nrow(quilombolas_pe)} registros, {tamanho_quilom_kb} KB)"))

# ==============================================================================
# 5. SEMIÁRIDO DE PERNAMBUCO (IBGE / geobr)
# ==============================================================================
meta_semiarido <- list_geobr() %>%
  filter(Function == "read_semiarid")

ano_semiarido <- if (nrow(meta_semiarido) > 0) {
  anos_disp <- as.numeric(trimws(unlist(strsplit(as.character(meta_semiarido$year[1]), ","))))
  max(anos_disp, na.rm = TRUE)
} else {
  2022
}

message(glue("🌵 Baixando municípios do Semiárido ({ano_semiarido}) via geobr..."))
semiarido_pe <- read_semiarid(
  year         = ano_semiarido,
  simplified   = FALSE,
  showProgress = FALSE
) %>%
  filter(abbrev_state == UF_ALVO) %>%
  st_zm(drop = TRUE) %>%
  st_make_valid() %>%
  st_transform(4326)

destino_semiarido <- file.path(dir_geojson_out, "semiarido_pernambuco.geojson")
st_write(
  obj        = semiarido_pe,
  dsn        = destino_semiarido,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)
tamanho_semi_kb <- round(file.info(destino_semiarido)$size / 1024, 1)
message(glue("✅ Semiárido exportado: {destino_semiarido} ({nrow(semiarido_pe)} municípios, {tamanho_semi_kb} KB)"))

message("🎉 ETL de Territórios e Regiões concluído com sucesso!")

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
