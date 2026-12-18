# ==============================================================================
# ETL CONTRATOS TCE-PE
# ==============================================================================

# 1. Pacotes ----
library(arrow)
library(cli)
library(dplyr)
library(googledrive)
library(janitor)
library(lubridate)
library(purrr)
library(readr)
library(stringr)
library(tceper)

# 2. Paths e Setup ----
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

caminhos_garage <- c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")
for (p in caminhos_garage) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

diretorio_data  <- file.path(DIR_RAW_AURORA, "efisco/contratos")
dir_out_parquet <- file.path(DIR_OUT_AURORA, "parquet")

walk(
  list(diretorio_data, dir_out_parquet),
  ~ if (!dir.exists(.x)) dir.create(.x, recursive = TRUE, showWarnings = FALSE)
)

## Google Drive ----
folder_id <- "1YqT6F8X0HR46ChKtPi2JnplAkw4YxM-y"

gd_json_candidates <- c(
  file.path(DIR_RAW_AURORA, "r-sheets-hugo-5cbf046d3e22.json"),
  file.path(DIR_OUT_AURORA, "r-sheets-hugo-5cbf046d3e22.json"),
  file.path("data", "r-sheets-hugo-5cbf046d3e22.json"),
  "r-sheets-hugo-5cbf046d3e22.json"
)
gd_json_path <- gd_json_candidates[file.exists(gd_json_candidates)][1]

if (is.na(gd_json_path)) {
  stop("Credencial do Google Drive (r-sheets-hugo-5cbf046d3e22.json) não encontrada em: ",
       paste(unique(dirname(gd_json_candidates)), collapse = ", "))
}

drive_auth(
  path = gd_json_path,
  scopes = "https://www.googleapis.com/auth/drive"
)

# 3. Extrações (Contratos TCE-PE) ----
ano_atual_num <- year(Sys.Date())
ano_atual_str <- as.character(ano_atual_num)
caminho_parquet <- file.path(diretorio_data, "dados_tce_contracts.parquet")

with_garage_tunnel({

try(s3_ensure_local(caminho_parquet), silent = TRUE)
existe_historico <- file.exists(caminho_parquet)

dados_tce_contracts <- tryCatch(
  {
    if (!existe_historico) {
      cli_alert_warning("PARQUET não encontrado. Iniciando CARGA TOTAL (Histórico)...")

      anos_historico <- 2020:ano_atual_num

      map_df(anos_historico, function(a) {
        cli_alert_info("Baixando contratos de {a}...")
        tce_contracts(AnoContrato = a)
      }) %>%
        clean_names()
    } else {
      cli_alert_info("PARQUET encontrado. Atualizando ano atual ({ano_atual_str})...")

      historico <- read_parquet(caminho_parquet, mmap = FALSE)

      dados_novos <- tce_contracts(AnoContrato = ano_atual_num) %>%
        clean_names()

      historico %>%
        filter(as.character(ano_contrato) != ano_atual_str) %>%
        bind_rows(dados_novos)
    }
  },
  error = function(e) {
    cli_alert_danger("Erro ao processar contratos TCE: {.val {e$message}}")
    if (file.exists(caminho_parquet)) read_parquet(caminho_parquet, mmap = FALSE) else tibble()
  }
)

if (nrow(dados_tce_contracts) == 0) {
  stop("Nenhum dado de contratos TCE-PE disponível para processamento.")
}

# 4. CSV e Google Drive ----
if (!existe_historico) {
  anos_para_processar <- unique(as.character(dados_tce_contracts$ano_contrato))
} else {
  anos_para_processar <- ano_atual_str
}

walk(anos_para_processar, function(ano_ref) {
  nome_arquivo <- paste0("tce_contracts_", ano_ref, ".csv")
  caminho_local <- file.path(diretorio_data, nome_arquivo)

  dados_tce_contracts %>%
    filter(as.character(ano_contrato) == ano_ref) %>%
    write_csv(caminho_local)
  s3_sync_up(caminho_local)

  drive_upload(
    caminho_local,
    path = as_id(folder_id),
    name = nome_arquivo,
    overwrite = TRUE
  )

  cli_alert_success("Contratos TCE {ano_ref} processado e enviado para o Drive!")
})

dados_tce_contracts %>% glimpse()
dados_tce_contracts %>% distinct(ano_contrato) %>% print()

# 5. Gravação dos Parquets (Raw e Curated/Gold) ----
write_parquet(dados_tce_contracts, caminho_parquet)
s3_sync_up(caminho_parquet)
cli_alert_success("PARQUET raw de contratos TCE consolidado em {.path {caminho_parquet}}!")

caminho_parquet_out <- file.path(dir_out_parquet, "dados_tce_contracts.parquet")

dados_tce_contracts %>%
  mutate(
    sigla_ug = str_to_upper(str_trim(sigla_ug)),
    cpf_cnpj = str_replace_all(cpf_cnpj, "\\D", ""),
    ano_contrato = as.integer(ano_contrato)
  ) %>%
  write_parquet(caminho_parquet_out)
s3_sync_up(caminho_parquet_out)

cli_alert_success("PARQUET final salvo em {.path {caminho_parquet_out}}!")

})
