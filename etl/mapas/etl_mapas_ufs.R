# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: Geração da malha GeoJSON simplificada das 27 UFs do Brasil
# Saída: <DIR_OUT_AURORA>/geojson/ufs_brasil.geojson (EPSG:4326, padrão v_indicadores_ufs)
# ==============================================================================

suppressPackageStartupMessages({
  library(geobr)
  library(sf)
  library(dplyr)
  library(cli)
})

is_linux <- Sys.info()[["sysname"]] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

# 1. Parâmetros e diretórios (resolução centralizada via R/paths.R)
if (!exists("DIR_OUT_AURORA")) {
  DIR_OUT_AURORA <- if (is_linux) "/srv/dados/aurora" else "C:/dados/aurora"
}

dir_geojson_out <- file.path(DIR_OUT_AURORA, "geojson")
dir.create(dir_geojson_out, recursive = TRUE, showWarnings = FALSE)

ano_malha     <- 2020L # Alternativa: 2022L
caminho_saida <- file.path(dir_geojson_out, "ufs_brasil.geojson")

# 2. Extração via geobr (já traz malha simplificada oficial do IBGE)
cli_alert_info("Baixando malha estadual simplificada do Brasil ({ano_malha}) via geobr...")

ufs_raw <- tryCatch(
  geobr::read_state(
    year         = ano_malha,
    simplified   = TRUE,
    showProgress = FALSE
  ),
  error = function(e) {
    cli_abort("Falha ao baixar malha das UFs via geobr: {.val {conditionMessage(e)}}")
  }
)

# 3. Transformação, padronização de schema (v_indicadores_ufs) e reprojeção WGS84
ufs_geo <- ufs_raw %>%
  sf::st_zm(drop = TRUE) %>%
  # MapLibre GL exige EPSG:4326 (WGS 84)
  sf::st_transform(crs = 4326) %>%
  # Garante geometrias válidas e reduz precisão de coordenadas para enxugar o arquivo
  sf::st_make_valid() %>%
  sf::st_set_precision(1e5) %>% # 5 casas decimais (~1,1m no equador)
  sf::st_make_valid() %>%
  dplyr::transmute(
    cod_uf    = as.character(code_state),
    sg_uf     = as.character(abbrev_state),
    nm_uf     = as.character(name_state),
    nm_regiao = as.character(name_region)
  ) %>%
  dplyr::arrange(cod_uf)

# Validação de integridade antes de persistir
if (nrow(ufs_geo) != 27L) {
  cli_abort("Esperadas exatamente 27 UFs, obtidas: {nrow(ufs_geo)}.")
}
if (dplyr::n_distinct(ufs_geo$sg_uf, na.rm = TRUE) != 27L) {
  cli_abort("Chaves sg_uf duplicadas ou nulas na malha de UFs.")
}
if (dplyr::n_distinct(ufs_geo$cod_uf, na.rm = TRUE) != 27L) {
  cli_abort("Chaves cod_uf duplicadas ou nulas na malha de UFs.")
}

# 4. Carga (Exportação para GeoJSON)
# delete_dsn = TRUE garante substituição limpa sem erro do driver GDAL
sf::st_write(
  obj        = ufs_geo,
  dsn        = caminho_saida,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)

# 5. Auditoria de tamanho para performance no MapLibre
tamanho_kb <- round(file.info(caminho_saida)$size / 1024, 1)
cli_alert_success(
  "Arquivo gerado em {.path {caminho_saida}} | UFs: {nrow(ufs_geo)} | Tamanho: {tamanho_kb} KB"
)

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

# ==============================================================================
# Opcional: Se quiser reduzir ainda mais (ex.: ~150-250 KB) mantendo topologia
# perfeita entre fronteiras estaduais, instale `rmapshaper` e rode antes do st_write:
#
# ufs_geo <- rmapshaper::ms_simplify(
#   ufs_geo,
#   keep = 0.25,        # mantém 25% dos vértices
#   keep_shapes = TRUE  # evita perda de ilhas/arquipélagos (ex.: Fernando de Noronha/PE)
# )
# ==============================================================================
