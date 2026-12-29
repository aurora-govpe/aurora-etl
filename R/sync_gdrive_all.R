# ==============================================================================
# Sincronização completa: Google Drive -> Disco Local -> Garage (S3)
# Cobre: fiscal, iniciativas, municipios, saude, conectividade, regic e seguranca
# Uso: Rscript R/sync_gdrive_all.R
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

dir_gdrive_root <- file.path(dirname(DIR_RAW_AURORA), "gdrive")

# 1. Pastas espelhadas via --drive-root-folder-id
pastas <- list(
  list(id = "1tEyjYwBCqBqhfpkSQwDNVr5mx86d9Oe4", dest = file.path(dir_gdrive_root, "conectividade")),
  list(id = "1frsM_iKvj-d01VWJHsQq3Hde7gaKyvJu", dest = file.path(DIR_RAW_AURORA, "ibge", "regic")),
  list(id = "11SbyKS9ZFN5mCDpIKorUmWEePIaMlQA-", dest = file.path(dir_gdrive_root, "municipios", "vulnerabilidade")),
  list(id = "1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L", dest = file.path(dir_gdrive_root, "fiscal", "op_cred_acompanhamento"))
)

cat("=== [1/3] Espelhando pastas do Google Drive via rclone ===\n")
synced_files <- character()
for (p in pastas) {
  dir.create(p$dest, recursive = TRUE, showWarnings = FALSE)
  cat(sprintf("-> Pasta %s -> %s... ", p$id, p$dest))
  res <- system2(
    command = rclone_bin,
    args = c("copy", remote_name, shQuote(p$dest), "--drive-root-folder-id", p$id, "--drive-export-formats", "xlsx"),
    stdout = TRUE, stderr = TRUE
  )
  st <- attr(res, "status")
  if (!is.null(st) && st != 0) stop("Erro no rclone pasta ", p$id, ":\n", paste(res, collapse = "\n"))
  cat("OK\n")
  synced_files <- c(synced_files, list.files(p$dest, recursive = TRUE, full.names = TRUE))
}

# 2. Arquivos individuais espelhados via copyid
arquivos <- data.frame(
  drive_id = c(
    # fiscal
    "1Kd6oY6spOymnr7F7F72D4EQLe8kBFGtQODN5zAwJQAs",
    "1b3Z1m80-o-L1hpUqX7kP5fEprIeCHyHy7jwBE_ZVPGc",
    "1xBrg9uMlAOpyDmV-c60W2StZkn-rjSj0",
    "1FtU9G292fuZ6QojGoF40O0mqmrxbTMof",
    "1lanBtudgOXobGDRLjtCM6s4kXbe-eXvX",
    "1tQrprso7WxV-g7ITUv2QQFWNil4ORKcWh5ZTNAq-M9w",
    # iniciativas
    "17eD-4yesZGL6Kcy9eOWjQTMgnh_ywkHQD99tW_xqEFQ",
    "18E5lQtemh7-iepWQlWP7AJUAWaPAaogFGaPzH7Ml-mo",
    "1ddJpe3vTVUoIGNThNNE5lSS3tJ6K5upTmMLiTrsSqtc",
    "13vwP-s5nAje9ZAI4TSYKliBWry1-HE8_taKYjtx3la8",
    "1iE3Sl2CTIDH2cbEp4fI4Tqk-dS92pze83RgTmNC5NRI",
    "1ASShW1mUDfefciQEGth57ZfAdb-UXGqU",
    "1N-y4OfG9OQLspGGKwlFQD2DD1OhLU6zJ1n9oThQxeC0",
    "1MI6maAX1nLvcJZFq3QmxYoz3QK2A2Nz5QsDdUTtDm4g",
    "17JWmV_f5fE3y-mZArg6LRos__FCzTdQEqHTAflJx-a8",
    "1i29rCn2jHlCE6PxWFD79dp8HkZmAtTuF2qLbsSihUnM",
    # municipios
    "1WNuK75MyAHYofzvd6wkiVIG-FHpwqruIDyUMtkfBlOI",
    "1avZ8RQ4DzNYm_dV3Z961qlT3rNWGSw0a",
    "1fr6W50Y7L17bRr6Q2LVPNFz6XW8yeauC",
    "1zvd0k7mBkDLg3hVH1mWyUDmf8D3y99Yo",
    "1OD2C_8mNchuI_3gwH3yhoXf0sY2QD-QqXGHmICmYX0Q",
    "19vqJZ-KeABzIf18gNW0-EU-_MJS311un",
    "1yPbzgctnAvE9p_Vuj_-EbepV_FsTkMQ3H0BNAQfdMtE",
    "12UyPDZ5-IPz7-kqcZEuQ6VOXeHFf3fw6",
    "1j4YgyWGfFM9moubTf6OvyyH6f0HbaLS_",
    "1eoH5dTmx5xipoV_plL7jIPB5yvQNHx1rOqIk3_UZM9o",
    "1AwlL17JBmASv8Jurnkb6zhfXc0fzGQwp",
    "1TMp2yjI18LRP0bAeOmNHWZbVTW7YmOiE",
    "1ryN0_2wGp2mUqBQeSuKkHiT7SuCSclFE",
    # saude
    "18QWoCNTpWAryfvizO6L76KewDAME5TXajNYPdspEf5k",
    "1Q00lIGtgK0dE3SGyiqLAi4SVVwR4BMcc",
    "1kzg9YadWNyE0XlT3RVav47z86Ol22rtg86RSNZ2aAwk",
    "1jRGNG90ILpVKOPDB2wHFxbW1cDFolSZE",
    # seguranca (raw/aurora)
    "1n6mENgDHVkldzdX3VRCi3Yn3eRahnyk6-mqnL1dp6vU",
    "1atG2QZM4Qp0ODRRSZFMCEgRIr-QfGg2s",
    "12I-TAYLkFZ7SGyHudZ037JrVnlPEBwJy",
    "1Exp3nlOlryey4_Djb1vHeRsFx0fym5a1",
    "1_ZdrvAcmE92kdxxMWTTXBWtc5Igo5tD2",
    "1jkuTgbfKUbVDhnXuTr5sNGo8rTCMxNk9",
    "1tX4_Y-n_AGSgJXQTpSI7BPMcGeBe1FMD",
    "1sTfMc9w1o-5BtpxuEAnvkf3Z5GAH4jTv"
  ),
  dest = c(
    file.path(dir_gdrive_root, "fiscal", c("op_cred.xlsx","convenios_receita.xlsx","cota_icms_distribuicao.xlsx","cota_icms_simulacao.xlsx","emendas_bd_geral.xlsx","liquidacao_gastos.xlsx")),
    file.path(dir_gdrive_root, "iniciativas", c("secult.xlsx","convenios_educacao.xlsx","onibus_escolar.xlsx","sepe.xlsx","cehab.xlsx","seduh.xlsx","perpart.xlsx","seduh_sehab.xlsx","pac.xlsx","dic_sidra.xlsx")),
    file.path(dir_gdrive_root, "municipios", c("lista_indicadores.xlsx","idhm.xlsx","pib_pcap.xlsx","pib_total.xlsx","capag.xlsx","vab.xlsx","seguranca.xlsx","educacao.xlsx","atliqcreche.xlsx","urbanizacao.xlsx","deficit_hab.xlsx","consorcios.xlsx","arranjos.xlsx")),
    file.path(dir_gdrive_root, "saude", c("saude_boletim.xlsx","saude_rd.xlsx","saude_geral.xlsx","saude_boletim_pe.xlsx")),
    file.path(DIR_RAW_AURORA, c("traducao.xlsx","ppv_cvli.parquet","cvp_df.parquet","tx_mvi.parquet","tx_cvp.parquet","rfv_tbl.parquet","ppv_tent_cvli.parquet","vcm_tbl.parquet"))
  ),
  stringsAsFactors = FALSE
)

cat("\n=== [2/3] Espelhando arquivos individuais do Google Drive via rclone ===\n")
for (i in seq_len(nrow(arquivos))) {
  dest <- arquivos$dest[i]
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  cat(sprintf("-> (%d/%d) %s... ", i, nrow(arquivos), basename(dest)))
  res <- system2(
    command = rclone_bin,
    args = c("backend", "copyid", remote_name, arquivos$drive_id[i], shQuote(dest)),
    stdout = TRUE, stderr = TRUE
  )
  st <- attr(res, "status")
  if (!is.null(st) && st != 0) stop("Erro no rclone para ", dest, ":\n", paste(res, collapse = "\n"))
  cat("OK\n")
  synced_files <- c(synced_files, dest)
}

cat("\n=== [3/3] Sincronizando para o Garage (S3) ===\n")
synced_files <- unique(synced_files[file.exists(synced_files)])
with_garage_tunnel({
  s3 <- garage_s3()
  for (f in synced_files) {
    key <- s3_sync_up(f, s3 = s3, shadow_prefix = "")
    cat(sprintf("-> %s\n", key))
  }
})

cat("\nSincronização completa Google Drive -> Disco Local -> Garage concluída!\n")
