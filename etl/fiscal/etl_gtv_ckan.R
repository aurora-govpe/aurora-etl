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
#   - Bronze (Raw):     <DIR_RAW_AURORA>/fiscal/gtv/bronze/gtv_<entidade>.csv
#                       + historico_versoes_gtv.json (controle incremental)
#   - Silver (Tratada): <DIR_RAW_AURORA>/fiscal/gtv/silver/gtv_<entidade>.parquet
#   - Gold (Curated):   <DIR_OUT_AURORA>/parquet/gtv_<entidade>.parquet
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
for (caminho_candidato in caminhos_paths) {
  if (file.exists(caminho_candidato)) {
    source(caminho_candidato)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) {
  DIR_RAW_AURORA <- if (is_linux) "/srv/dados_brutos/aurora" else "C:/dados/dados brutos/aurora"
}
if (!exists("DIR_OUT_AURORA")) {
  DIR_OUT_AURORA <- if (is_linux) "/srv/dados/aurora" else "C:/dados/aurora"
}

dir_gtv_bronze <- file.path(DIR_RAW_AURORA, "fiscal", "gtv", "bronze")
dir_gtv_silver <- file.path(DIR_RAW_AURORA, "fiscal", "gtv", "silver")
dir_gtv_gold   <- file.path(DIR_OUT_AURORA, "parquet")

walk(
  list(dir_gtv_bronze, dir_gtv_silver, dir_gtv_gold),
  ~ if (!dir.exists(.x)) dir.create(.x, recursive = TRUE, showWarnings = FALSE)
)

caminho_manifesto_gtv <- file.path(dir_gtv_bronze, "historico_versoes_gtv.json")

# 3. Funções Auxiliares ----

#' Extrai nome canônico de entidade a partir do nome do recurso no CKAN
#' Ex.: "GTV_parceria_pagamento_20261211" -> "gtv_parceria_pagamento"
extrair_nome_entidade_gtv <- function(nome_recurso_ckan) {
  nome_recurso_ckan |>
    str_trim() |>
    str_remove("[_-]\\d{8}$") |>
    make_clean_names()
}

#' Converte coluna de texto para numérico (padrão BR) apenas se não houver perda
converter_numerico_br_seguro <- function(valores_texto) {
  valores_preenchidos <- valores_texto[!is.na(valores_texto)]
  if (length(valores_preenchidos) == 0L) return(valores_texto)

  valores_numericos <- suppressWarnings(
    parse_number(
      valores_texto,
      locale = locale(decimal_mark = ",", grouping_mark = ".")
    )
  )

  if (sum(is.na(valores_numericos[!is.na(valores_texto)])) == 0L) {
    return(valores_numericos)
  }
  valores_texto
}

#' Converte coluna de texto para Date (ISO ou dd/mm/yyyy) apenas se não houver perda
converter_data_segura <- function(valores_texto) {
  valores_preenchidos <- valores_texto[!is.na(valores_texto)]
  if (length(valores_preenchidos) == 0L) return(valores_texto)

  valores_data <- suppressWarnings(
    parse_date_time(
      valores_texto,
      orders = c("Ymd", "dmY", "Ymd HMS", "dmY HMS"),
      quiet = TRUE
    )
  )

  if (sum(is.na(valores_data[!is.na(valores_texto)])) == 0L) {
    return(as.Date(valores_data))
  }
  valores_texto
}

#' Aplica padronização e tipagem segura para a camada Silver
transformar_gtv_para_silver <- function(registros_gtv_brutos, id_recurso_ckan, versao_portal_ckan) {
  registros_gtv_silver <- registros_gtv_brutos |>
    clean_names() |>
    mutate(across(where(is.character), ~ na_if(str_squish(.x), "")))

  nomes_colunas <- names(registros_gtv_silver)
  padrao_identificador <- "(^|_)(id|cpf|cnpj|codigo|cod|numero|num|nr|ano|cep|telefone|processo|empenho|ob)(_|$)"
  padrao_monetario     <- "(^|_)(valor|vlr|montante|saldo|repasse|contrapartida|percentual|pct|total)(_|$)"
  padrao_temporal      <- "(^|_)(data|dt|inicio|fim|vigencia|publicacao)(_|$)"

  colunas_numericas <- nomes_colunas[
    str_detect(nomes_colunas, padrao_monetario) & !str_detect(nomes_colunas, padrao_identificador)
  ]
  colunas_datas <- nomes_colunas[
    str_detect(nomes_colunas, padrao_temporal) & !str_detect(nomes_colunas, padrao_identificador)
  ]

  if (length(colunas_numericas) > 0L) {
    registros_gtv_silver <- registros_gtv_silver |>
      mutate(across(all_of(colunas_numericas), converter_numerico_br_seguro))
  }

  if (length(colunas_datas) > 0L) {
    registros_gtv_silver <- registros_gtv_silver |>
      mutate(across(all_of(colunas_datas), converter_data_segura))
  }

  registros_gtv_silver |>
    mutate(
      fonte_recurso_id        = as.character(id_recurso_ckan),
      ultima_atualizacao_ckan = as.character(versao_portal_ckan),
      data_ingestao           = Sys.Date()
    )
}

#' Aplica regras de curadoria e deduplicação para a camada Gold
curar_gtv_para_gold <- function(registros_gtv_silver) {
  registros_gtv_gold <- registros_gtv_silver |>
    distinct()

  if ("municipio" %in% names(registros_gtv_gold)) {
    registros_gtv_gold <- registros_gtv_gold |>
      mutate(municipio = str_to_upper(str_squish(as.character(municipio))))
  }
  if ("uf" %in% names(registros_gtv_gold)) {
    registros_gtv_gold <- registros_gtv_gold |>
      mutate(uf = str_to_upper(str_squish(as.character(uf))))
  }

  registros_gtv_gold
}

# 4. Descoberta de Recursos no CKAN ----
endpoint_metadados_ckan <- "https://dados.pe.gov.br/api/3/action/package_show"
identificador_conjunto  <- "transferencias-voluntarias-sistema-gtv"

cli_alert_info("Consultando catálogo CKAN ({identificador_conjunto})...")

resposta_api_ckan <- request(endpoint_metadados_ckan) |>
  req_url_query(id = identificador_conjunto) |>
  req_user_agent("etl-transferencias-gtv-pe/2.0") |>
  req_retry(max_tries = 3) |>
  req_timeout(60) |>
  req_perform() |>
  resp_body_json()

catalogo_recursos_gtv <- map(resposta_api_ckan$result$resources, function(recurso_ckan) {
  tibble(
    id_recurso           = recurso_ckan$id %||% NA_character_,
    nome_recurso         = recurso_ckan$name %||% NA_character_,
    formato_arquivo      = tolower(str_remove(recurso_ckan$format %||% "", "^\\.")),
    ultima_atualizacao   = recurso_ckan$last_modified %||% recurso_ckan$metadata_modified %||% NA_character_,
    datastore_ativo      = isTRUE(recurso_ckan$datastore_active),
    url_download_arquivo = recurso_ckan$url %||% NA_character_
  )
}) |>
  list_rbind()

entidades_gtv_para_extracao <- catalogo_recursos_gtv |>
  filter(
    formato_arquivo == "csv",
    !str_starts(str_trim(nome_recurso), regex("metadados", ignore_case = TRUE))
  ) |>
  mutate(nome_entidade = map_chr(nome_recurso, extrair_nome_entidade_gtv)) |>
  arrange(nome_entidade, desc(ultima_atualizacao)) |>
  distinct(nome_entidade, .keep_all = TRUE)

if (nrow(entidades_gtv_para_extracao) == 0L) {
  cli_abort("Nenhum recurso CSV elegível encontrado no catálogo CKAN.")
}

cli_alert_success("{nrow(entidades_gtv_para_extracao)} entidades GTV identificadas para processamento.")

# 5. Execução Medalhão: Bronze -> Silver -> Gold ----
historico_versoes_gtv <- if (file.exists(caminho_manifesto_gtv)) {
  fromJSON(caminho_manifesto_gtv, simplifyVector = FALSE)
} else {
  list()
}

# Lista nomeada semântica com as tabelas Gold carregadas/processadas nesta execução
colecao_tabelas_gtv_gold <- list()

for (indice_entidade in seq_len(nrow(entidades_gtv_para_extracao))) {
  entidade_gtv_atual   <- entidades_gtv_para_extracao[indice_entidade, ]
  id_recurso_ckan      <- entidade_gtv_atual$id_recurso
  nome_recurso_ckan    <- entidade_gtv_atual$nome_recurso
  nome_entidade        <- entidade_gtv_atual$nome_entidade
  url_download_arquivo <- entidade_gtv_atual$url_download_arquivo
  versao_portal_ckan   <- entidade_gtv_atual$ultima_atualizacao

  caminho_arquivo_bronze <- file.path(dir_gtv_bronze, paste0(nome_entidade, ".csv"))
  caminho_arquivo_silver <- file.path(dir_gtv_silver, paste0(nome_entidade, ".parquet"))
  caminho_arquivo_gold   <- file.path(dir_gtv_gold,   paste0(nome_entidade, ".parquet"))

  registro_versao_local <- historico_versoes_gtv[[nome_entidade]]
  versao_local <- if (is.list(registro_versao_local)) registro_versao_local$ultima_atualizacao else registro_versao_local

  bronze_ja_atualizado <- !is.null(versao_local) &&
    !is.na(versao_portal_ckan) &&
    identical(versao_local, versao_portal_ckan) &&
    file.exists(caminho_arquivo_bronze)

  # 5.1 Camada Bronze (Raw) ----
  if (!bronze_ja_atualizado) {
    cli_alert_info("[BRONZE] Baixando {nome_entidade} ({nome_recurso_ckan})...")
    request(url_download_arquivo) |>
      req_user_agent("etl-transferencias-gtv-pe/2.0") |>
      req_retry(max_tries = 3) |>
      req_timeout(120) |>
      req_perform(path = caminho_arquivo_bronze)

    historico_versoes_gtv[[nome_entidade]] <- list(
      id_recurso         = id_recurso_ckan,
      nome_recurso       = nome_recurso_ckan,
      ultima_atualizacao = versao_portal_ckan
    )
    cli_alert_success("[BRONZE] Salvo em {.path {caminho_arquivo_bronze}}")
  } else {
    cli_alert_info("[BRONZE] {nome_entidade} já está atualizado.")
  }

  # 5.2 Camada Silver (Padronizada) ----
  if (!bronze_ja_atualizado || !file.exists(caminho_arquivo_silver)) {
    cli_alert_info("[SILVER] Padronizando {nome_entidade}...")
    registros_gtv_brutos <- read_delim(
      file = caminho_arquivo_bronze,
      delim = ";",
      locale = locale(encoding = "UTF-8", decimal_mark = ",", grouping_mark = "."),
      col_types = cols(.default = col_character()),
      show_col_types = FALSE
    )

    registros_gtv_silver <- transformar_gtv_para_silver(
      registros_gtv_brutos = registros_gtv_brutos,
      id_recurso_ckan      = id_recurso_ckan,
      versao_portal_ckan   = versao_portal_ckan
    )

    write_parquet(registros_gtv_silver, caminho_arquivo_silver)
    cli_alert_success("[SILVER] {nrow(registros_gtv_silver)} registros salvos em {.path {caminho_arquivo_silver}}")
    rm(registros_gtv_brutos, registros_gtv_silver)
  }

  # 5.3 Camada Gold (Curated / Out) ----
  if (!bronze_ja_atualizado || !file.exists(caminho_arquivo_gold)) {
    cli_alert_info("[GOLD] Gerando camada de consumo para {nome_entidade}...")
    registros_gtv_silver <- read_parquet(caminho_arquivo_silver, mmap = FALSE)
    registros_gtv_gold   <- curar_gtv_para_gold(registros_gtv_silver)

    write_parquet(registros_gtv_gold, caminho_arquivo_gold)
    colecao_tabelas_gtv_gold[[nome_entidade]] <- registros_gtv_gold
    cli_alert_success("[GOLD] {nrow(registros_gtv_gold)} registros salvos em {.path {caminho_arquivo_gold}}")
    rm(registros_gtv_silver, registros_gtv_gold)
  }
}

# 6. Persistência do Manifesto de Versões ----
write_json(
  historico_versoes_gtv,
  path       = caminho_manifesto_gtv,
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
