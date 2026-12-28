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
        ano = 2026,
        gbplicit_cd = str_trim(as.character(codigo_da_licitacao)),
        gbpcontr_sq = if_else(
          !is.na(codigo_contrato) & str_trim(codigo_contrato) != "",
          str_extract(str_trim(codigo_contrato), "^[^/]+"),
          ""
        ),
        gbpcontr_nu_ano = if_else(
          !is.na(codigo_contrato) & str_trim(codigo_contrato) != "",
          coalesce(str_extract(str_trim(codigo_contrato), "(?<=/)\\d{4}"), ""),
          ""
        ),
        gbpcontr_in_tac = "",
        sg_ugc = str_trim(as.character(ugc_emp_sigla)),
        ug_cd = str_trim(as.character(uge_emp)),
        gpoacao_cd = str_extract(as.character(acao), "^[^-]+"),
        gpoacaocad_nm = str_remove(as.character(acao), "^[^-]+-"),
        gposubacao_cd = str_extract(as.character(subacao), "^[^-]+"),
        gposubcad_nm = str_remove(as.character(subacao), "^[^-]+-"),
        fichafinan_in_dea = if_else(toupper(str_trim(as.character(dea))) == "SIM", "SIM", "NAO"),
        fonterecur_cd = str_extract(as.character(fonte_detalhada), "^[^-]+"),
        fonterecur_nm = str_remove(as.character(fonte_detalhada), "^[^-]+-"),
        nu_documento_credor = str_trim(as.character(credor_documento)),
        pessoa_nm_razao_social = str_trim(as.character(credor_razao_social)),
        gfuliqd_dt = as.character(data_de_inclusao_da_liquidacao),
        mes_liquidacao = str_pad(str_trim(as.character(mes_da_liquidacao)), width = 2, side = "left", pad = "0"),
        grdesp_cd = str_trim(as.character(codigo_grupo_da_despesa)),
        modalidade_aplicacao = paste0(
          substr(str_trim(as.character(natureza_da_despesa_codigo)), 3, 4),
          "  -  ",
          str_trim(as.character(codigo_modalidade_de_aplicacao))
        ),
        elemdesp_id = str_extract(as.character(elemento), "^[^-]+"),
        valor_liquido_le = as.character(valor_liquidado_final),
        ano_mes_documento_origem = str_remove_all(substr(as.character(data_do_doc_liq), 1, 7), "-"),
        despgern_tx_det = as.character(despesa_gerencial_det)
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
    read_parquet(out_parquet, mmap = FALSE)
  }
)

if (!is.null(con)) try(dbDisconnect(con), silent = TRUE)

liquidacao_2026_bdpe %>% glimpse()

liquidacao_2026_bdpe %>% 
  write_parquet(out_parquet)
s3_sync_up(out_parquet)

})

