# ==============================================================================
# SCRIPT: etl_op_cred.R
# Objetivo: Extração de dados de operações de crédito (espelho Garage/Drive),
#           limpeza inicial e exportação particionada por formato (RDS e Parquet)
#           para o Aurora e backup efisco.
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. CARREGAMENTO DE BIBLIOTECAS
# ------------------------------------------------------------------------------
library(arrow)
library(dplyr)
library(readxl)
library(janitor)
library(lubridate)
library(stringr)
library(stringi)
library(cli)
library(readr)

is_linux <- Sys.info()["sysname"] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

# ------------------------------------------------------------------------------
# 2. RESOLUÇÃO DE DIRETÓRIOS E AMBIENTE (FALLBACK HIERÁRQUICO)
# ------------------------------------------------------------------------------
# Busca hierárquica pelo centralizador paths.R
if (file.exists("R/paths.R")) {
  source("R/paths.R")
} else if (file.exists("paths.R")) {
  source("paths.R")
} else if (file.exists("../R/paths.R")) {
  source("../R/paths.R")
} else if (file.exists("../paths.R")) {
  source("../paths.R")
} else if (file.exists("etl/paths.R")) {
  source("etl/paths.R")
}

if (file.exists("R/garage_s3.R")) {
  source("R/garage_s3.R")
} else if (file.exists("../R/garage_s3.R")) {
  source("../R/garage_s3.R")
} else if (file.exists("../../R/garage_s3.R")) {
  source("../../R/garage_s3.R")
}

# Fallbacks defensivos para execuções avulsas
if (!exists("DIR_ETL"))        DIR_ETL        <- getwd()
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- file.path(DIR_ETL, "data")
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- file.path(DIR_ETL, "data")

# Estrutura modular de diretórios por formato
dir_parquet_out <- file.path(DIR_OUT_AURORA, "parquet")
dir_rds_out     <- file.path(DIR_OUT_AURORA, "rds")

# Estrutura de backup efisco por formato
dir_efisco_raw         <- file.path(DIR_RAW_AURORA, "efisco")
dir_efisco_parquet_raw <- file.path(dir_efisco_raw, "parquet")
dir_efisco_rds_raw     <- file.path(dir_efisco_raw, "rds")

# Criação segura dos diretórios
purrr::walk(
  list(dir_parquet_out, dir_rds_out, dir_efisco_parquet_raw, dir_efisco_rds_raw),
  ~ dir.create(.x, recursive = TRUE, showWarnings = FALSE)
)

# ------------------------------------------------------------------------------
# 3. EXTRAÇÃO E TRATAMENTO DOS DADOS (LOCAL-FIRST + GARAGE S3)
# ------------------------------------------------------------------------------
path_in_xlsx <- file.path(dirname(DIR_RAW_AURORA), "gdrive", "fiscal", "op_cred.xlsx")

with_garage_tunnel({

s3_ensure_local(path_in_xlsx)

dados_op_cred <- tryCatch({
  readxl::read_excel(
    path  = path_in_xlsx,
    sheet = "Execução por Operação"
  ) %>%
    clean_names() %>%
    filter(!is.na(contratado_x), !is.na(operacao)) %>%
    mutate(
      across(where(is.POSIXct), ~ ifelse(is.na(.x), NA_character_, format(.x, "%d/%m/%Y"))),
      across(where(is.numeric), ~ ifelse(is.na(.x), NA_character_, format(.x, scientific = FALSE, trim = TRUE, digits = 15)))
    )
}, error = function(e) {
  cli_abort("Falha ao ler dados da planilha local {.path {path_in_xlsx}}: {.val {e$message}}")
})

cli_alert_success("Dados de operações de crédito carregados com sucesso ({nrow(dados_op_cred)} registros).")

# ------------------------------------------------------------------------------
# 4. EXPORTAÇÃO LOCAL POR FORMATO (RDS & PARQUET) + SYNC GARAGE
# ------------------------------------------------------------------------------
# Caminhos de saída principal (DIR_OUT_AURORA/{formato})
path_out_parquet <- file.path(dir_parquet_out, "dados_op_cred.parquet")
path_out_rds     <- file.path(dir_rds_out, "dados_op_cred.rds")

# Caminhos de backup (DIR_RAW_AURORA/efisco/{formato})
path_backup_parquet <- file.path(dir_efisco_parquet_raw, "dados_op_cred.parquet")
path_backup_rds     <- file.path(dir_efisco_rds_raw, "dados_op_cred.rds")

# Escrita dos arquivos Parquet
arrow::write_parquet(dados_op_cred, path_out_parquet, compression = "snappy")
arrow::write_parquet(dados_op_cred, path_backup_parquet, compression = "snappy")

# Escrita dos arquivos RDS
readr::write_rds(dados_op_cred, path_out_rds)
readr::write_rds(dados_op_cred, path_backup_rds)

purrr::walk(
  list(path_out_parquet, path_backup_parquet, path_out_rds, path_backup_rds),
  ~ s3_sync_up(.x)
)

cli_alert_success("Exportação concluída e sincronizada com o Garage:")
cli_alert_info("Parquet: {.path {path_out_parquet}} e {.path {path_backup_parquet}}")
cli_alert_info("RDS:     {.path {path_out_rds}} e {.path {path_backup_rds}}")

})