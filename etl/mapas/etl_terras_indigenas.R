# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# bibliotecas ----
# devtools::install_github("StrategicProjects/condepe-r")
library(condepe)
library(sf)

terras_indigenas <- condepe_layer("terras_indigenas")   

terras_indigenas %>%
  st_write("C:/dados/aurora/geojson/terras_indigenas.geojson", delete_dsn = TRUE)

rodovias <- condepe_roads()

plot(rodovias["tipo"])

rodovias %>%
  st_write("C:/dados/aurora/geojson/rodovias_pernambuco.geojson", delete_dsn = TRUE)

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
