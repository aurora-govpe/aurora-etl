# ==============================================================================
# Sincronização automática: Google Drive -> Disco Local -> Garage (S3) [fiscal]
# Uso: Rscript R/sync_gdrive_fiscal.R
# ==============================================================================

if (file.exists("R/paths.R")) {
  source("R/paths.R")
} else if (file.exists("etl/paths.R")) {
  source("etl/paths.R")
}

if (file.exists("R/garage_s3.R")) {
  source("R/garage_s3.R")
} else {
  stop("Execute este script a partir da raiz do repositório aurora-etl.")
}

find_rclone <- function() {
  in_path <- Sys.which("rclone")
  if (nzchar(in_path)) return(unname(in_path))

  local_app <- Sys.getenv("LOCALAPPDATA")
  if (nzchar(local_app)) {
    winget_dir <- file.path(local_app, "Microsoft", "WinGet", "Packages")
    if (dir.exists(winget_dir)) {
      hits <- list.files(winget_dir, pattern = "^rclone\\.exe$", recursive = TRUE, full.names = TRUE)
      if (length(hits) > 0) return(hits[1])
    }
  }
  stop("Executável 'rclone' não encontrado no PATH nem no diretório do WinGet.")
}

rclone_bin <- find_rclone()
remote_name <- Sys.getenv("RCLONE_GDRIVE_REMOTE", "gdrive")
if (!grepl(":$", remote_name)) remote_name <- paste0(remote_name, ":")

dir_gdrive_fiscal <- file.path(dirname(DIR_RAW_AURORA), "gdrive", "fiscal")
dir.create(dir_gdrive_fiscal, recursive = TRUE, showWarnings = FALSE)

# Pastas do Google Drive espelhadas via --drive-root-folder-id
pastas_fiscal <- list(
  list(
    id = "1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L",
    dest = file.path(dir_gdrive_fiscal, "op_cred_acompanhamento"),
    script = "etl_op_cred_acompanhamento.R"
  )
)

# Tabela de fontes do Google Drive usadas pelos ETLs de fiscal
fontes_fiscal <- data.frame(
  drive_id = c(
    "1Kd6oY6spOymnr7F7F72D4EQLe8kBFGtQODN5zAwJQAs",
    "1b3Z1m80-o-L1hpUqX7kP5fEprIeCHyHy7jwBE_ZVPGc",
    "1xBrg9uMlAOpyDmV-c60W2StZkn-rjSj0",
    "1FtU9G292fuZ6QojGoF40O0mqmrxbTMof",
    "1lanBtudgOXobGDRLjtCM6s4kXbe-eXvX",
    "1tQrprso7WxV-g7ITUv2QQFWNil4ORKcWh5ZTNAq-M9w"
  ),
  arquivo = c(
    "op_cred.xlsx",
    "convenios_receita.xlsx",
    "cota_icms_distribuicao.xlsx",
    "cota_icms_simulacao.xlsx",
    "emendas_bd_geral.xlsx",
    "liquidacao_gastos.xlsx"
  ),
  script = c(
    "etl_op_cred.R",
    "etl_convenios_receita.R",
    "etl_cota_icms.R",
    "etl_cota_icms.R",
    "etl_emendas.R",
    "etl_liquidacao_bdpe_geral.R"
  ),
  stringsAsFactors = FALSE
)

cat("=== [1/2] Baixando/atualizando fontes do Google Drive via rclone ===\n")
downloaded <- character()

for (p in pastas_fiscal) {
  dir.create(p$dest, recursive = TRUE, showWarnings = FALSE)
  cat(sprintf("-> Pasta %s (%s) -> %s... ", p$id, p$script, p$dest))
  res <- system2(
    command = rclone_bin,
    args = c("copy", remote_name, shQuote(p$dest), "--drive-root-folder-id", p$id),
    stdout = TRUE,
    stderr = TRUE
  )
  status <- attr(res, "status")
  if (!is.null(status) && status != 0) {
    cat("FALHOU\n")
    stop("Erro no rclone para pasta ", p$id, ":\n", paste(res, collapse = "\n"))
  }
  cat("OK\n")
  downloaded <- c(downloaded, list.files(p$dest, recursive = TRUE, full.names = TRUE))
}

for (i in seq_len(nrow(fontes_fiscal))) {
  id <- fontes_fiscal$drive_id[i]
  dest <- file.path(dir_gdrive_fiscal, fontes_fiscal$arquivo[i])
  cat(sprintf("-> (%d/%d) %s [%s]... ", i, nrow(fontes_fiscal), fontes_fiscal$arquivo[i], fontes_fiscal$script[i]))

  res <- system2(
    command = rclone_bin,
    args = c("backend", "copyid", remote_name, id, shQuote(dest)),
    stdout = TRUE,
    stderr = TRUE
  )
  status <- attr(res, "status")
  if (!is.null(status) && status != 0) {
    cat("FALHOU\n")
    stop("Erro no rclone para ", fontes_fiscal$arquivo[i], ":\n", paste(res, collapse = "\n"))
  }
  cat("OK\n")
  downloaded <- c(downloaded, dest)
}

cat("\n=== [2/2] Sincronizando para o Garage (S3: raw/gdrive/fiscal/) ===\n")
with_garage_tunnel({
  s3 <- garage_s3()
  for (f in downloaded) {
    key <- s3_sync_up(f, s3 = s3, shadow_prefix = "")
    cat(sprintf("-> Sincronizado: %s\n", key))
  }
})

cat("\nSincronização Google Drive -> Disco Local -> Garage concluída com sucesso!\n")
