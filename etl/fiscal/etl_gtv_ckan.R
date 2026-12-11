# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# PIPELINE ETL - TRANSFERÊNCIAS VOLUNTÁRIAS (SISTEMA GTV / CKAN DADOS.PE)
# ==============================================================================
# Extrai os conjuntos de dados do Sistema de Gestão de Transferências Voluntárias
# (GTV) via API CKAN do Portal Dados Abertos de Pernambuco e organiza os dados
# na arquitetura Medalhão:
#
#   - Bronze (Raw):     <DIR_RAW_AURORA>/fiscal/gtv/bronze/<entidade>.csv
#                       + historico_versoes.json (controle incremental)
#   - Silver (Tratada): <DIR_RAW_AURORA>/fiscal/gtv/silver/<entidade>.parquet
#   - Gold (Curated):   <DIR_OUT_AURORA>/parquet/<entidade>.parquet
# ==============================================================================

# 1. Pacotes e Ambiente ----
suppressPackageStartupMessages({
  library(arrow)
  library(cli)
  library(dplyr)
  library(httr2)
  library(janitor)
  library(jsonlite)
  library(lubridate)
  library(purrr)
  library(readr)
  library(stringr)
  library(tibble)
})

is_linux <- Sys.info()[["sysname"]] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

# 2. Resolução Centralizada de Caminhos (Padrão aurora-etl) ----
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) {
  DIR_RAW_AURORA <- if (is_linux) "/srv/dados_brutos/aurora" else "C:/dados/dados brutos/aurora"
}
if (!exists("DIR_OUT_AURORA")) {
  DIR_OUT_AURORA <- if (is_linux) "/srv/dados/aurora" else "C:/dados/aurora"
}

dir_bronze <- file.path(DIR_RAW_AURORA, "fiscal", "gtv", "bronze")
dir_silver <- file.path(DIR_RAW_AURORA, "fiscal", "gtv", "silver")
dir_gold   <- file.path(DIR_OUT_AURORA, "parquet")

walk(
  list(dir_bronze, dir_silver, dir_gold),
  ~ if (!dir.exists(.x)) dir.create(.x, recursive = TRUE, showWarnings = FALSE)
)

caminho_historico_versoes <- file.path(dir_bronze, "historico_versoes.json")

# 3. Funções Auxiliares ----

#' Extrai nome canônico de entidade a partir do nome do recurso no CKAN
#' Ex.: "GTV_parceria_pagamento_20261211" -> "gtv_parceria_pagamento"
extrair_nome_entidade <- function(nome_recurso) {
  nome_limpo <- nome_recurso |>
    str_trim() |>
    str_remove("[_-]\\d{8}$") |>
    make_clean_names()
  nome_limpo
}

#' Converte coluna de texto para numérico (padrão BR) apenas se não houver perda
converter_numerico_seguro <- function(vetor_chr) {
  nao_vazios <- vetor_chr[!is.na(vetor_chr)]
  if (length(nao_vazios) == 0L) return(vetor_chr)

  convertido <- suppressWarnings(
    parse_number(
      vetor_chr,
      locale = locale(decimal_mark = ",", grouping_mark = ".")
    )
  )

  # Só aplica se todos os valores originalmente preenchidos foram convertidos
  if (sum(is.na(convertido[!is.na(vetor_chr)])) == 0L) {
    return(convertido)
  }
  vetor_chr
}

#' Converte coluna de texto para Date (ISO ou dd/mm/yyyy) apenas se não houver perda
converter_data_segura <- function(vetor_chr) {
  nao_vazios <- vetor_chr[!is.na(vetor_chr)]
  if (length(nao_vazios) == 0L) return(vetor_chr)

  convertido <- suppressWarnings(
    parse_date_time(
      vetor_chr,
      orders = c("Ymd", "dmY", "Ymd HMS", "dmY HMS"),
      quiet = TRUE
    )
  )

  if (sum(is.na(convertido[!is.na(vetor_chr)])) == 0L) {
    return(as.Date(convertido))
  }
  vetor_chr
}

#' Aplica padronização e tipagem segura para a camada Silver
transformar_para_silver <- function(df_raw, id_recurso, versao_portal) {
  df_silver <- df_raw |>
    clean_names() |>
    mutate(across(where(is.character), ~ na_if(str_squish(.x), "")))

  nomes_colunas <- names(df_silver)
  padrao_id <- "(^|_)(id|cpf|cnpj|codigo|cod|numero|num|nr|ano|cep|telefone|processo|empenho|ob)(_|$)"
  padrao_valor <- "(^|_)(valor|vlr|montante|saldo|repasse|contrapartida|percentual|pct|total)(_|$)"
  padrao_data <- "(^|_)(data|dt|inicio|fim|vigencia|publicacao)(_|$)"

  cols_valor <- nomes_colunas[str_detect(nomes_colunas, padrao_valor) & !str_detect(nomes_colunas, padrao_id)]
  cols_data  <- nomes_colunas[str_detect(nomes_colunas, padrao_data)  & !str_detect(nomes_colunas, padrao_id)]

  if (length(cols_valor) > 0L) {
    df_silver <- df_silver |>
      mutate(across(all_of(cols_valor), converter_numerico_seguro))
  }

  if (length(cols_data) > 0L) {
    df_silver <- df_silver |>
      mutate(across(all_of(cols_data), converter_data_segura))
  }

  df_silver |>
    mutate(
      fonte_recurso_id        = as.character(id_recurso),
      ultima_atualizacao_ckan = as.character(versao_portal),
      data_ingestao           = Sys.Date()
    )
}

#' Aplica regras de curadoria e deduplicação para a camada Gold
curar_para_gold <- function(df_silver) {
  df_gold <- df_silver |>
    distinct()

  if ("municipio" %in% names(df_gold)) {
    df_gold <- df_gold |>
      mutate(municipio = str_to_upper(str_squish(as.character(municipio))))
  }
  if ("uf" %in% names(df_gold)) {
    df_gold <- df_gold |>
      mutate(uf = str_to_upper(str_squish(as.character(uf))))
  }

  df_gold
}

# 4. Descoberta de Recursos no CKAN ----
endpoint_metadados_ckan  <- "https://dados.pe.gov.br/api/3/action/package_show"
identificador_conjunto   <- "transferencias-voluntarias-sistema-gtv"

cli_alert_info("Consultando catálogo CKAN ({identificador_conjunto})...")

resposta_api_ckan <- request(endpoint_metadados_ckan) |>
  req_url_query(id = identificador_conjunto) |>
  req_user_agent("etl-transferencias-gtv-pe/2.0") |>
  req_retry(max_tries = 3) |>
  req_timeout(60) |>
  req_perform() |>
  resp_body_json()

lista_recursos_gtv <- resposta_api_ckan$result$resources

catalogo_recursos_gtv <- map(lista_recursos_gtv, function(recurso) {
  tibble(
    id_recurso           = recurso$id %||% NA_character_,
    nome_recurso         = recurso$name %||% NA_character_,
    formato_arquivo      = tolower(str_remove(recurso$format %||% "", "^\\.")),
    ultima_atualizacao   = recurso$last_modified %||% recurso$metadata_modified %||% NA_character_,
    datastore_ativo      = isTRUE(recurso$datastore_active),
    url_download_arquivo = recurso$url %||% NA_character_
  )
}) |>
  list_rbind()

recursos_csv_para_extracao <- catalogo_recursos_gtv |>
  filter(
    formato_arquivo == "csv",
    !str_starts(str_trim(nome_recurso), regex("metadados", ignore_case = TRUE))
  ) |>
  mutate(nome_entidade = map_chr(nome_recurso, extrair_nome_entidade)) |>
  arrange(nome_entidade, desc(ultima_atualizacao)) |>
  distinct(nome_entidade, .keep_all = TRUE)

if (nrow(recursos_csv_para_extracao) == 0L) {
  cli_abort("Nenhum recurso CSV elegível encontrado no catálogo CKAN.")
}

cli_alert_success("{nrow(recursos_csv_para_extracao)} entidades CSV identificadas para processamento.")

# 5. Execução Medalhão: Bronze -> Silver -> Gold ----
historico_versoes_baixadas <- if (file.exists(caminho_historico_versoes)) {
  fromJSON(caminho_historico_versoes, simplifyVector = FALSE)
} else {
  list()
}

for (i in seq_len(nrow(recursos_csv_para_extracao))) {
  recurso_atual        <- recursos_csv_para_extracao[i, ]
  id_recurso           <- recurso_atual$id_recurso
  nome_recurso         <- recurso_atual$nome_recurso
  nome_entidade        <- recurso_atual$nome_entidade
  url_download_arquivo <- recurso_atual$url_download_arquivo
  versao_no_portal     <- recurso_atual$ultima_atualizacao

  caminho_bronze <- file.path(dir_bronze, paste0(nome_entidade, ".csv"))
  caminho_silver <- file.path(dir_silver, paste0(nome_entidade, ".parquet"))
  caminho_gold   <- file.path(dir_gold,   paste0(nome_entidade, ".parquet"))

  registro_local <- historico_versoes_baixadas[[nome_entidade]]
  versao_local <- if (is.list(registro_local)) registro_local$ultima_atualizacao else registro_local

  bronze_atualizado <- !is.null(versao_local) &&
    !is.na(versao_no_portal) &&
    identical(versao_local, versao_no_portal) &&
    file.exists(caminho_bronze)

  # 5.1 Camada Bronze (Raw) ----
  if (!bronze_atualizado) {
    cli_alert_info("[BRONZE] Baixando {nome_entidade} ({nome_recurso})...")
    request(url_download_arquivo) |>
      req_user_agent("etl-transferencias-gtv-pe/2.0") |>
      req_retry(max_tries = 3) |>
      req_timeout(120) |>
      req_perform(path = caminho_bronze)

    historico_versoes_baixadas[[nome_entidade]] <- list(
      id_recurso         = id_recurso,
      nome_recurso       = nome_recurso,
      ultima_atualizacao = versao_no_portal
    )
    cli_alert_success("[BRONZE] Salvo em {.path {caminho_bronze}}")
  } else {
    cli_alert_info("[BRONZE] {nome_entidade} já está atualizado.")
  }

  # 5.2 Camada Silver (Padronizada) ----
  if (!bronze_atualizado || !file.exists(caminho_silver)) {
    cli_alert_info("[SILVER] Padronizando {nome_entidade}...")
    tabela_bruta <- read_delim(
      file = caminho_bronze,
      delim = ";",
      locale = locale(encoding = "UTF-8", decimal_mark = ",", grouping_mark = "."),
      col_types = cols(.default = col_character()),
      show_col_types = FALSE
    )

    tabela_silver <- transformar_para_silver(
      df_raw        = tabela_bruta,
      id_recurso    = id_recurso,
      versao_portal = versao_no_portal
    )

    write_parquet(tabela_silver, caminho_silver)
    cli_alert_success("[SILVER] {nrow(tabela_silver)} registros salvos em {.path {caminho_silver}}")
  }

  # 5.3 Camada Gold (Curated / Out) ----
  if (!bronze_atualizado || !file.exists(caminho_gold)) {
    cli_alert_info("[GOLD] Gerando camada de consumo para {nome_entidade}...")
    tabela_silver <- read_parquet(caminho_silver, mmap = FALSE)
    tabela_gold   <- curar_para_gold(tabela_silver)

    write_parquet(tabela_gold, caminho_gold)
    cli_alert_success("[GOLD] {nrow(tabela_gold)} registros salvos em {.path {caminho_gold}}")
  }
}

# 6. Persistência do Manifesto de Versões ----
write_json(
  historico_versoes_baixadas,
  path       = caminho_historico_versoes,
  auto_unbox = TRUE,
  pretty     = TRUE
)

cli_alert_success("Pipeline ETL GTV (Bronze -> Silver -> Gold) finalizado com sucesso!")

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
