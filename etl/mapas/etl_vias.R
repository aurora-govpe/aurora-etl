# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL VIAS DE PERNAMBUCO (LINHAS E MULTILINHAS)
# ==============================================================================
# Consolida a extração e exportação em GeoJSON das camadas vetoriais lineares
# de Pernambuco na camada de saída do Aurora:
#   1. Rodovias de Pernambuco (CONDEPE / FIDEM) -> rodovias_pernambuco.geojson
# ==============================================================================

suppressPackageStartupMessages({
  library(condepe)
  library(sf)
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

# ==============================================================================
# 2. RODOVIAS DE PERNAMBUCO (CONDEPE / FIDEM)
# ==============================================================================
message("🛣️ Baixando malha rodoviária de Pernambuco via condepe...")
rodovias <- condepe_roads()

destino_rodovias <- file.path(dir_geojson_out, "rodovias_pernambuco.geojson")
st_write(
  obj        = rodovias,
  dsn        = destino_rodovias,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)

tamanho_rod_kb <- round(file.info(destino_rodovias)$size / 1024, 1)
message(glue("✅ Rodovias exportadas: {destino_rodovias} ({nrow(rodovias)} trechos, {tamanho_rod_kb} KB)"))

message("🎉 ETL de Vias concluído com sucesso!")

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
