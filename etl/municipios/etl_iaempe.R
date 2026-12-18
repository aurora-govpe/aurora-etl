# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

library(aws.s3)
OPTS <- list(base_url = "s3.pe.gov.br", region = "", url_style = "path",
             key = Sys.getenv("IAEMPE_S3_KEY"), secret = Sys.getenv("IAEMPE_S3_SECRET"))

manifest <- s3read_using(jsonlite::fromJSON,   object = "etl/manifest.json",            bucket = "iaempe", opts
                         = OPTS)
painel   <- s3read_using(arrow::read_parquet,  object = "etl/painel_iaempe.parquet",    bucket = "iaempe", opts
                         = OPTS)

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
