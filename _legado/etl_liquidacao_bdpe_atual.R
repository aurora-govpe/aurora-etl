# versão jdbc ----
library(arrow)
library(BigDataPE)
library(DBI)
library(glue)
library(janitor)
library(stringr) 
library(tidyverse)

options(java.parameters = "-Xmx4g")
library(rJava)
library(RJDBC)

# Configurações de ambiente ----
is_linux <- Sys.info()["sysname"] == "Linux"
if (is_linux) Sys.setlocale(locale = "pt_BR.utf8")

# 1. Resolução central de caminhos ----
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

# Fallbacks defensivos caso paths.R não tenha carregado
if (!exists("DIR_ETL"))        DIR_ETL        <- getwd()
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- file.path(DIR_ETL, "data")
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- file.path(DIR_ETL, "data")

with_garage_tunnel({

# 2. Configuração e Conexão Trino via JDBC ----
cli::cli_alert_info("Conectando ao Trino via JDBC...")
config_path <- if (file.exists(file.path(DIR_RAW_AURORA, "config.yml"))) {
  file.path(DIR_RAW_AURORA, "config.yml")
} else {
  file.path(getwd(), "config.yml")
}
config_bdpe <- config::get("bdpe", file = config_path)

jar_path <- file.path(DIR_RAW_AURORA, "trino-jdbc-468.jar")
if (!file.exists(jar_path)) jar_path <- file.path(DIR_RAW_AURORA, "trino-jdbc-453.jar")
if (!file.exists(jar_path)) jar_path <- "trino-jdbc-468.jar"
if (!file.exists(jar_path)) jar_path <- "trino-jdbc-453.jar"

drv <- JDBC(driverClass = "io.trino.jdbc.TrinoDriver", classPath = jar_path)
url <- glue("jdbc:trino://{config_bdpe$db_host}:{config_bdpe$db_port}?SSL=true&user={config_bdpe$db_user}&password={config_bdpe$db_pass}")

con <- tryCatch(dbConnect(drv, url), error = function(e) {
  cli::cli_alert_danger("Erro ao conectar ao Trino: {.val {e$message}}")
  NULL
})

out_parquet <- file.path(DIR_RAW_AURORA, "efisco/liquidacao_2026_bdpe.parquet")

## 2026 ----
tictoc::tic("tempo_liquidacao_2026_bdpe_jdbc")
liquidacao_2026_bdpe <- tryCatch(
  {
    if (is.null(con)) stop("Sem conexão JDBC ativa.")
    cli::cli_alert_info("Iniciando busca de contratos via consulta ao banco...")
    
    dados <- dbGetQuery(
      con,
      #"select * from servico_hive.ingestedata.liquidacaototalizadorpei"
      "select * from servico_hive.ingestedata.liquidacao__anoatual"
    ) %>%
      janitor::clean_names() %>%
      mutate(
        ano  = 2026
      )
    
    cli::cli_alert_success("Dados do banco baixados e tratados com sucesso!")
    
    dados
  },
  error = function(e) {
    cli::cli_alert_danger("Erro ao buscar dados no banco: {.val {e$message}}")
    
    cli::cli_alert_warning(
      "Carregando versão local/Garage de backup em {.path {out_parquet}}..."
    )
    
    s3_ensure_local(out_parquet)
    read_parquet(out_parquet)
  }
)

if (!is.null(con)) try(dbDisconnect(con), silent = TRUE)

liquidacao_2026_bdpe %>% glimpse()

liquidacao_2026_bdpe %>% 
  write_parquet(out_parquet)
s3_sync_up(out_parquet)

})

