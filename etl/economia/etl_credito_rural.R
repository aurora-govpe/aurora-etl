# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# PIPELINE ETL - CRÉDITO RURAL E PROAGRO (SICOR / BANCO CENTRAL DO BRASIL v2)
# ==============================================================================
# Extrai operações e financiamentos do Crédito Rural por município em Pernambuco
# Fonte: API Dados Abertos do Banco Central (Olinda / SICOR v2)
# Camada Prata: C:\dados\dados brutos\aurora\economia\sicor_por_ano\
# Camada Ouro:  C:\dados\aurora\parquet\credito_rural_sicor.parquet
# ==============================================================================

suppressPackageStartupMessages({
  library(httr2)
  library(readr)
  library(dplyr)
  library(tidyr)
  library(janitor)
  library(arrow)
})

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

# 2. Definição dos diretórios Prata e Ouro ---------------------------------------
dir_prata      <- file.path(DIR_RAW_AURORA, "economia")
dir_prata_anos <- file.path(dir_prata, "sicor_por_ano")
dir_ouro       <- file.path(DIR_OUT_AURORA, "parquet")

dir.create(dir_prata_anos, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_ouro,       recursive = TRUE, showWarnings = FALSE)

# Conversão segura: trata tanto formato BR ("1.234,56") quanto US ("1234.56")
parse_br_num <- function(x) {
  x_limpo <- trimws(as.character(x))
  tem_virgula <- grepl(",", x_limpo, fixed = TRUE)
  x_limpo[tem_virgula] <- gsub("\\.", "", x_limpo[tem_virgula])
  x_limpo[tem_virgula] <- gsub(",", ".", x_limpo[tem_virgula], fixed = TRUE)
  suppressWarnings(as.numeric(x_limpo))
}

# Valida completude do dataframe anual (meses e municípios)
validar_df_anual <- function(df, is_corrente = FALSE) {
  if (is.null(df) || nrow(df) == 0) return(FALSE)
  if (!all(c("codMunicIbge", "MesEmissao") %in% names(df))) return(FALSE)
  
  mun_distintos <- df %>%
    mutate(ibge7 = trimws(as.character(codMunicIbge))) %>%
    filter(!is.na(ibge7), nchar(ibge7) == 7) %>%
    summarise(n = n_distinct(ibge7)) %>%
    pull(n)
  
  meses_distintos <- df %>%
    mutate(mes = as.integer(MesEmissao)) %>%
    filter(!is.na(mes), mes %in% 1:12) %>%
    summarise(n = n_distinct(mes)) %>%
    pull(n)
  
  if (is_corrente) {
    return(mun_distintos >= 1L && meses_distintos >= 1L)
  } else {
    # Anos fechados precisam ter os 12 meses e ampla cobertura municipal
    return(mun_distintos >= 100L && meses_distintos == 12L)
  }
}

cat("💰 [SICOR v2] Iniciando extração incremental do Crédito Rural (Banco Central do Brasil)...\n")

# 3. Requisição à API Olinda / SICOR v2 (1 chamada por ano via CSV streaming) ---
ano_corrente <- as.integer(format(Sys.Date(), "%Y"))
anos_analise <- 2023:ano_corrente
base_url     <- "https://olinda.bcb.gov.br/olinda/servico/SICOR/versao/v2/odata/CusteioInvestimentoComercialIndustrialSemFiltros"

dados_acumulados <- list()
relatorio_carga  <- list()

for (ano_ref in anos_analise) {
  eh_corrente   <- (ano_ref == ano_corrente)
  arq_cache_ano <- file.path(dir_prata_anos, sprintf("sicor_pe_%d.parquet", ano_ref))
  
  df_cache     <- if (file.exists(arq_cache_ano)) arrow::read_parquet(arq_cache_ano, mmap = FALSE) else NULL
  cache_valido <- validar_df_anual(df_cache, is_corrente = eh_corrente)
  
  # Anos consolidados (< ano corrente) já validados em cache NÃO batem na API
  if (!eh_corrente && cache_valido) {
    cat(glue::glue("📦 [{ano_ref}] Cache local íntegro encontrado ({nrow(df_cache)} linhas). Pulando API.\n"))
    df_ano <- df_cache
    origem <- "CACHE_LOCAL_CONSOLIDADO"
    
  } else {
    motivo <- if (eh_corrente) "Ano corrente (atualização)" else "Ausente ou incompleto no cache"
    cat(glue::glue("📥 Baixando SICOR v2 para PE - Ano {ano_ref} ({motivo})...\n"))
    
    filtro_odata <- sprintf("nomeUF eq 'PE' and AnoEmissao eq '%d'", ano_ref)
    
    resp <- tryCatch({
      request(base_url) |>
        req_url_query(
          `$filter` = filtro_odata,
          `$format` = "text/csv"
        ) |>
        req_headers("User-Agent" = "Aurora-ETL/1.0 (Governo de Pernambuco)") |>
        req_retry(
          max_tries = 4,
          is_transient = \(r) resp_status(r) %in% c(429, 500, 502, 503, 504),
          backoff = ~ 4
        ) |>
        req_timeout(180) |>
        req_perform()
    }, error = function(e) {
      cat(glue::glue("   ⚠️ Erro de conexão/timeout em {ano_ref}: {e$message}\n"))
      NULL
    })
    
    df_api <- NULL
    if (!is.null(resp) && resp_status(resp) == 200) {
      df_api <- tryCatch({
        read_csv(
          I(resp_body_string(resp)),
          col_types = cols(.default = col_character()),
          show_col_types = FALSE
        )
      }, error = function(e) {
        cat(glue::glue("   ⚠️ Erro ao ler CSV de {ano_ref}: {e$message}\n"))
        NULL
      })
    } else if (!is.null(resp)) {
      cat(glue::glue("   ⚠️ API retornou HTTP {resp_status(resp)} para {ano_ref}.\n"))
    }
    
    if (validar_df_anual(df_api, is_corrente = eh_corrente)) {
      arrow::write_parquet(df_api, arq_cache_ano)
      cat(glue::glue("   ✔️ {nrow(df_api)} linhas extraídas e salvas em cache ({basename(arq_cache_ano)}).\n"))
      df_ano <- df_api
      origem <- "API_ATUALIZADO"
      
    } else if (cache_valido) {
      cat(glue::glue("   ⚠️ Mantendo último cache local válido para {ano_ref}.\n"))
      df_ano <- df_cache
      origem <- "FALLBACK_CACHE_LOCAL"
      
    } else {
      cat(glue::glue("   ❌ Falha ao obter dados válidos para {ano_ref}.\n"))
      df_ano <- tibble()
      origem <- "FALHA"
    }
  }
  
  if (nrow(df_ano) > 0) {
    dados_acumulados[[as.character(ano_ref)]] <- df_ano
  }
  
  relatorio_carga[[as.character(ano_ref)]] <- tibble(
    ano                  = ano_ref,
    origem               = origem,
    linhas_brutas        = nrow(df_ano),
    municipios_distintos = if (nrow(df_ano) > 0) n_distinct(trimws(df_ano$codMunicIbge)) else 0L,
    meses_cobertos       = if (nrow(df_ano) > 0 && "MesEmissao" %in% names(df_ano)) {
      paste(sort(unique(sprintf("%02d", as.integer(df_ano$MesEmissao)))), collapse = ",")
    } else {
      "-"
    }
  )
}

# 4. Relatório de Auditoria de Completude (Todos os Anos) ---------------------
df_auditoria <- bind_rows(relatorio_carga)
cat("\n📊 AUDITORIA DE INTEGRIDADE POR ANO (CAMADA PRATA):\n")
print(df_auditoria, n = Inf)

anos_faltantes <- df_auditoria %>%
  filter(ano < ano_corrente & (linhas_brutas == 0 | municipios_distintos < 100)) %>%
  pull(ano)

if (length(anos_faltantes) > 0) {
  stop(glue::glue(
    "\n❌ VALIDAÇÃO FALHOU! Os anos fechados {paste(anos_faltantes, collapse = ', ')} estão ausentes ou incompletos. ",
    "Como os demais anos já foram salvos em cache, basta rodar novamente para tentar apenas os pendentes."
  ))
}

ano_corrente_vazio <- df_auditoria %>%
  filter(ano == ano_corrente & linhas_brutas == 0) %>%
  nrow() > 0

if (ano_corrente_vazio) {
  warning(glue::glue(
    "[SICOR v2] Ano corrente ({ano_corrente}) ainda sem registros publicados/disponíveis na API e sem cache local. ",
    "Prosseguindo apenas com os anos fechados validados."
  ))
}

if (length(dados_acumulados) == 0) {
  stop("[SICOR v2] Nenhum ano válido disponível. Abortando para evitar gravação de 0 linhas.")
}

df_sicor_bruto <- bind_rows(dados_acumulados)

# 5. Gravação do snapshot consolidado Prata e Camada Ouro (Parquet) -------------
arquivo_prata_pqt <- file.path(dir_prata, "credito_rural_sicor_bruto.parquet")
arrow::write_parquet(df_sicor_bruto, arquivo_prata_pqt)
cat(glue::glue("\n💾 [Prata] Snapshot consolidado salvo em: {arquivo_prata_pqt}\n"))

cat("⚙️ Consolidando totais municipais de Crédito Rural (2023–2026)...\n")

df_sicor_ouro <- df_sicor_bruto %>%
  clean_names() %>%
  mutate(
    ibge7     = trimws(as.character(cod_munic_ibge)),
    ibge6     = substr(ibge7, 1, 6),
    municipio = trimws(as.character(municipio)),
    ano       = as.integer(ano_emissao),
    
    vl_custeio_num          = coalesce(parse_br_num(vl_custeio), 0),
    vl_investimento_num     = coalesce(parse_br_num(vl_investimento), 0),
    vl_comercializacao_num  = coalesce(parse_br_num(vl_comercializacao), 0),
    vl_industrializacao_num = coalesce(parse_br_num(vl_industrializacao), 0),
    
    qtd_custeio_num          = coalesce(as.integer(qtd_custeio), 0L),
    qtd_investimento_num     = coalesce(as.integer(qtd_investimento), 0L),
    qtd_comercializacao_num  = coalesce(as.integer(qtd_comercializacao), 0L),
    qtd_industrializacao_num = coalesce(as.integer(qtd_industrializacao), 0L),
    
    valor_linha = vl_custeio_num + vl_investimento_num + vl_comercializacao_num + vl_industrializacao_num,
    qtd_linha   = qtd_custeio_num + qtd_investimento_num + qtd_comercializacao_num + qtd_industrializacao_num
  ) %>%
  filter(!is.na(ibge7), ibge7 != "", ano %in% anos_analise) %>%
  group_by(ibge7, ibge6, ano) %>%
  summarise(
    municipio              = first(na.omit(municipio)),
    uf                     = "PE",
    vl_total               = sum(valor_linha, na.rm = TRUE),
    total_contratos        = sum(qtd_linha, na.rm = TRUE),
    valor_total_financiado = vl_total,
    qtd_operacoes          = total_contratos,
    valor_custeio          = sum(vl_custeio_num, na.rm = TRUE),
    valor_investimento     = sum(vl_investimento_num, na.rm = TRUE),
    valor_comercializacao  = sum(vl_comercializacao_num, na.rm = TRUE),
    valor_industrializacao = sum(vl_industrializacao_num, na.rm = TRUE),
    qtd_custeio            = sum(qtd_custeio_num, na.rm = TRUE),
    qtd_investimento       = sum(qtd_investimento_num, na.rm = TRUE),
    qtd_comercializacao    = sum(qtd_comercializacao_num, na.rm = TRUE),
    qtd_industrializacao   = sum(qtd_industrializacao_num, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  arrange(ano, municipio)

# 6. Gravação da Camada Ouro (Parquet) ------------------------------------------
arquivo_ouro_parquet <- file.path(dir_ouro, "credito_rural_sicor.parquet")
write_parquet(df_sicor_ouro, arquivo_ouro_parquet)
cat(glue::glue("✅ [Ouro] Base Parquet de crédito rural salva: {arquivo_ouro_parquet} ({nrow(df_sicor_ouro)} linhas)\n\n"))

# 7. Resumo de Validação Consolidado na Camada Ouro -----------------------------
cat("📈 RESUMO ANUAL CONSOLIDADO (CAMADA OURO):\n")
df_sicor_ouro %>%
  group_by(ano) %>%
  summarise(
    municipios      = n_distinct(ibge7),
    total_contratos = sum(total_contratos),
    vl_total_mi     = round(sum(vl_total) / 1e6, 2),
    .groups = "drop"
  ) %>%
  print()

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
