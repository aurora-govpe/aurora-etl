# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# versão jdbc
# pacotes ----
library(arrow)
library(BigDataPE)
library(DBI)
library(dplyr)
library(glue)
library(janitor)
library(lubridate)
library(readr)
library(stringr)

# utils ----
parse_br <- function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  parse_number(as.character(x), locale = locale(decimal_mark = ",", grouping_mark = "."))
}

# setup ----
options(java.parameters = "-Xmx4g")
library(rJava)
library(RJDBC)

# paths ----
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_obras <- file.path(DIR_RAW_AURORA, "obras")
if (!dir.exists(dir_obras)) dir.create(dir_obras, recursive = TRUE, showWarnings = FALSE)

config_candidates <- c(
  file.path(DIR_RAW_AURORA, "config.yml"),
  file.path(DIR_OUT_AURORA, "config.yml"),
  file.path("data", "config.yml"),
  "config.yml"
)
config_path <- config_candidates[file.exists(config_candidates)][1]

jar_candidates <- c(
  file.path(DIR_RAW_AURORA, "trino-jdbc-468.jar"),
  file.path(DIR_OUT_AURORA, "trino-jdbc-468.jar"),
  file.path("data", "trino-jdbc-468.jar"),
  "trino-jdbc-468.jar"
)

jar_path <- jar_candidates[file.exists(jar_candidates)][1]

config_bdpe <- config::get('bdpe', file = config_path)

drv <- JDBC(driverClass = "io.trino.jdbc.TrinoDriver", classPath = jar_path)

url <- glue("jdbc:trino://{config_bdpe$db_host}:{config_bdpe$db_port}?SSL=true&user={config_bdpe$db_user}&password={config_bdpe$db_pass}")

con <- dbConnect(drv, url)

# dados ----
## obras_obraspe ----
tictoc::tic("tempo_obras_obraspe_jdbc")

obras_obraspe <- tryCatch(
  {
    cli::cli_alert_info("Iniciando busca via consulta ao banco...")
    
    dados <- dbGetQuery(
      con,
      "select * from servico_hive.ingestedata.obras_obraspe_v01"
    ) %>%
      janitor::clean_names()
    
    cli::cli_alert_success("Dados do banco baixados e tratados com sucesso!")
    
    dados
  },
  error = function(e) {
    cli::cli_alert_danger("Erro ao buscar dados no banco: {.val {e$message}}")
    
    cli::cli_alert_warning(
      "Carregando versão local de backup..."
    )
    
    obras_obraspe <- read_parquet(file.path(dir_obras, "obras_obraspe.parquet"), mmap = FALSE)
  }
)

obras_obraspe %>% glimpse()

## contratos_obraspe ----
tictoc::tic("tempo_contratos_obraspe_jdbc")

contratos_obraspe <- tryCatch(
  {
    cli::cli_alert_info("Iniciando busca via consulta ao banco...")
    
    dados <- dbGetQuery(
      con,
      "select * from servico_hive.ingestedata.contratos_obraspe_v01"
    ) %>%
      janitor::clean_names()
    
    cli::cli_alert_success("Dados do banco baixados e tratados com sucesso!")
    
    dados
  },
  error = function(e) {
    cli::cli_alert_danger("Erro ao buscar dados no banco: {.val {e$message}}")
    
    cli::cli_alert_warning(
      "Carregando versão local de backup..."
    )
    
    contratos_obraspe <- read_parquet(file.path(dir_obras, "contratos_obraspe.parquet"), mmap = FALSE)
  }
)

contratos_obraspe %>% glimpse()

contratos_obraspe %>% 
  write_parquet(file.path(dir_obras, 'contratos_obraspe.parquet'))

## servicos_obraspe ----
tictoc::tic("tempo_servicos_obraspe_jdbc")

servicos_obraspe <- tryCatch(
  {
    cli::cli_alert_info("Iniciando busca via consulta ao banco...")
    
    dados <- dbGetQuery(
      con,
      "select * from servico_hive.ingestedata.servicos_obraspe_v01"
    ) %>%
      janitor::clean_names()
    
    cli::cli_alert_success("Dados do banco baixados e tratados com sucesso!")
    
    dados
  },
  error = function(e) {
    cli::cli_alert_danger("Erro ao buscar dados no banco: {.val {e$message}}")
    
    cli::cli_alert_warning(
      "Carregando versão local de backup..."
    )
    
    servicos_obraspe <- read_parquet(file.path(dir_obras, "servicos_obraspe.parquet"), mmap = FALSE)
  }
)

servicos_obraspe %>% glimpse()

servicos_obraspe %>% 
  write_parquet(file.path(dir_obras, 'servicos_obraspe.parquet'))

# enriquecimento ----
cols_contratos <- c(
  "numero_contrato", "sigla_orgao", "nome_orgao", "nome_fornecedor", 
  "cnpj_fornecedor", "situacao_contrato", "obra_paralisada", "motivo_paralizacao"
)

obras_obraspe_2 <- obras_obraspe %>%
  select(-any_of(cols_contratos)) %>%
  left_join(
    contratos_obraspe %>%
      select(id_contrato, any_of(cols_contratos)),
    by = 'id_contrato'
  ) %>%
  # 1. Tratar textos vazios para NA
  mutate(across(where(is.character), ~ na_if(trimws(.), ""))) %>%
  
  # 2. Converter datas (formato DD/MM/AAAA se for texto)
  mutate(across(starts_with("data_"), ~ if (inherits(., "Date") || inherits(., "POSIXt")) as.Date(.) else dmy(.))) %>%
  
  # 3. Converter valores monetários e percentuais para numérico
  mutate(across(c(starts_with("valor_"), percentual_medido_obra), parse_br)) %>%
  
  # 4. Converter colunas lógicas ("SIM"/"NÃO" para TRUE/FALSE)
  mutate(
    obra_paralisada = case_when(
      obra_paralisada == "SIM" ~ TRUE,
      obra_paralisada == "NÃO" ~ FALSE,
      TRUE ~ NA
    )
  ) %>%
  
  # 5. Garantir que CNPJ mantenha os 14 dígitos (preservando zeros à esquerda)
  mutate(cnpj_fornecedor = str_pad(cnpj_fornecedor, width = 14, side = "left", pad = "0")) %>%
  
  # 6. Padronizar textos em caixa alta (opcional)
  mutate(across(c(descricao_obra, municipio_obra, gestor_obra, fiscal_obra, nome_orgao, nome_fornecedor), str_to_upper))

obras_obraspe_2 %>% glimpse()

obras_obraspe_2 %>% count(sigla_orgao)

obras_obraspe_2 %>% filter(
  sigla_orgao %in% c(
    'SDS', 'SEAP', 'SEMOBI', 'SEPE', 'SES', 'SRHS'
  )
    ) %>%
  View()

obras_obraspe_2 %>%
  select(
    id_obra, id_contrato, sigla_orgao, descricao_obra, municipio_obra
  ) %>%
  writexl::write_xlsx(
  file.path(dir_obras, 'obras_obraspe.xlsx')
)

obras_obraspe_2 %>% 
  write_parquet(file.path(dir_obras, 'obras_obraspe.parquet'))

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
