# pacotes ----
library(BigDataPE)
library(data.table)
library(DBI)
library(dplyr)
library(glue)
library(janitor)
library(lubridate)
library(qs)
library(readr)
library(RPostgres)

# setup ----
if (file.exists("R/paths.R")) source("R/paths.R") else if (file.exists("../R/paths.R")) source("../R/paths.R") else if (file.exists("etl/paths.R")) source("etl/paths.R")
if (file.exists("R/garage_s3.R")) source("R/garage_s3.R") else if (file.exists("../R/garage_s3.R")) source("../R/garage_s3.R") else if (file.exists("../../R/garage_s3.R")) source("../../R/garage_s3.R")
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"

config_path <- if (file.exists(file.path(DIR_RAW_AURORA, "config.yml"))) file.path(DIR_RAW_AURORA, "config.yml") else file.path("data", "config.yml")

config_tokens <- config::get('tokens', file = config_path)

bdpe_store_token(
  'liquidacao_2025',
  config_tokens$liquidacao_2025)

with_garage_tunnel({
  try(s3_ensure_local(file.path(DIR_RAW_AURORA, "efisco/liquidacao_23_24.qs")), silent = TRUE)
})

# etl ----
## liquidação 2023-24 ----
liquidacao_23_24_qs <- qs::qread(
  file.path(DIR_RAW_AURORA, "efisco/liquidacao_23_24.qs")
)

## liquidação 2025 ----
# liquidacao_2025_bdpe <-BigDataPE::bdpe_fetch_data(
#   base_name = "liquidacao_2025",
#   verbosity = 1)  %>%
#   clean_names()

liquidacao_2025_bdpe <- tryCatch(
  {
    BigDataPE::bdpe_fetch_data(
      base_name = "liquidacao_2025",
      verbosity = 1
    ) %>%
      janitor::clean_names()
  },
  error = function(e) {
    message("⚠️ Erro ao buscar dados do BigDataPE: carregando versão local.")
    path_liq25 <- file.path(DIR_RAW_AURORA, "efisco/liquidacao_2025_bdpe.rds")
    with_garage_tunnel({ s3_ensure_local(path_liq25) })
    readRDS(path_liq25)
  }
)

path_liq25_out <- file.path(DIR_RAW_AURORA, "efisco/liquidacao_2025_bdpe.rds")
liquidacao_2025_bdpe %>% 
  write_rds(path_liq25_out)
with_garage_tunnel({ s3_sync_up(path_liq25_out) })

df_liquidacao <- liquidacao_2025_bdpe %>%
  mutate(
    
    # inteiros
    ano_da_liquidacao = as.integer(ano_da_liquidacao),
    mes_da_liquidacao = as.integer(mes_da_liquidacao),
    uge_emp = as.integer(uge_emp),
    codigo_grupo_da_despesa = as.integer(codigo_grupo_da_despesa),
    natureza_da_despesa_codigo = as.integer(natureza_da_despesa_codigo),
    unidade_fornecimento = as.integer(unidade_fornecimento),
    codigo_da_classe_do_material_de_servico = as.integer(codigo_da_classe_do_material_de_servico),
    codigo_do_grupo_de_material_de_servico = as.integer(codigo_do_grupo_de_material_de_servico),
    codigo_da_licitacao = as.integer(codigo_da_licitacao),
    
    # datas
    data_de_lancamento_do_empenho = as.Date(data_de_lancamento_do_empenho),
    data_do_doc_liq = as.IDate(data_do_doc_liq),
  ) %>%
  bind_rows(liquidacao_23_24_qs) %>%
  mutate(
    ano = ano_da_liquidacao,
    qtd_de_itens_liquidados   = as.numeric(
      gsub(",", ".", qtd_de_itens_liquidados)),
    valor_unitario_do_item_liquidado   = as.numeric(
      gsub(",", ".", valor_unitario_do_item_liquidado)),
    valor_total_liquidado   = as.numeric(
      gsub(",", ".", valor_total_liquidado)),
    valor_liquidado_final   = as.numeric(
      gsub(",", ".", valor_liquidado_final)),
    valor_descontado        = as.numeric(
      gsub(",", ".", valor_descontado)),
    valor_estornado         = as.numeric(
      gsub(",", ".", valor_estornado))
  )

# salvar ----
## liquidação ----
path_df_liq <- file.path(DIR_RAW_AURORA, "efisco/df_liquidacao.qs")
df_liquidacao %>% 
  qs::qsave(path_df_liq)
with_garage_tunnel({ s3_sync_up(path_df_liq) })
