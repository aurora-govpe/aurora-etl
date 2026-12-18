# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# PIPELINE ETL - CRÉDITO E DEPÓSITOS MUNICIPAIS (ESTBAN / BANCO CENTRAL DO BRASIL)
# ==============================================================================
# Extrai as estatísticas bancárias mensais por município (ESTBAN) para Pernambuco,
# consolidando as principais rubricas do balanço (Plano Contábil COSIF):
# - Crédito Total (Operações de Crédito - Verbete 160)
# - Financiamentos (Verbetes 162 / 163)
# - Financiamento Imobiliário / Habitacional (Verbete 169)
# - Depósitos à Vista (Verbete 411)
# - Depósitos de Poupança (Verbete 420)
# - Depósitos a Prazo (Verbete 432)
#
# Utiliza o pacote {estbanr} (StrategicProjects):
# https://strategicprojects.github.io/estbanr/
#
# Camada Bruta (Raw/Bronze):  C:/dados/dados brutos/aurora/economia/
# Camada Curada (Gold/Out):   C:/dados/aurora/parquet/df_estban_credito_municipios_pe.parquet
# ==============================================================================

# 1. Carregamento de Pacotes ---------------------------------------------------
garantir_pacote <- function(pkg, github_repo = NULL) {
  if (!requireNamespace(pkg, quietly = TRUE)) {
    message(sprintf("Instalando pacote {%s}...", pkg))
    if (!is.null(github_repo)) {
      if (!requireNamespace("remotes", quietly = TRUE)) {
        install.packages("remotes", repos = "https://cloud.r-project.org", quiet = TRUE)
      }
      remotes::install_github(github_repo, quiet = TRUE)
    } else {
      install.packages(pkg, repos = "https://cloud.r-project.org", quiet = TRUE)
    }
  }
}

garantir_pacote("estbanr", "StrategicProjects/estbanr")
garantir_pacote("glue")

suppressPackageStartupMessages({
  library(estbanr)
  library(arrow)
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(lubridate)
  library(janitor)
  library(glue)
})

# 2. Resolução de Caminhos -----------------------------------------------------
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_raw_econ <- file.path(DIR_RAW_AURORA, "economia")
dir_out_pqt  <- file.path(DIR_OUT_AURORA, "parquet")
dir_cache    <- file.path(dir_raw_econ, "estban_cache")

if (!dir.exists(dir_raw_econ)) dir.create(dir_raw_econ, recursive = TRUE, showWarnings = FALSE)
if (!dir.exists(dir_out_pqt))  dir.create(dir_out_pqt, recursive = TRUE, showWarnings = FALSE)
if (!dir.exists(dir_cache))    dir.create(dir_cache, recursive = TRUE, showWarnings = FALSE)

cat("🏦 [ESTBAN] Iniciando extração e consolidação de Crédito e Depósitos (BCB - Pernambuco)...\n")

# 3. Definição da Janela Temporal (36 meses consolidados) ----------------------
# Recua 2 meses da data atual para evitar tentativa de download de mês ainda não publicado pelo BCB
data_fim    <- floor_date(Sys.Date(), "month") %m-% months(2)
data_inicio <- data_fim %m-% months(35)

start_ym <- as.integer(format(data_inicio, "%Y%m"))
end_ym   <- as.integer(format(data_fim, "%Y%m"))

cat(glue("📥 Período ESTBAN: {start_ym} a {end_ym} (UF = PE | level = municipio)\n"))

# 4. Extração via estbanr ------------------------------------------------------
df_estban_raw <- tryCatch({
  estbanr::estban_fetch(
    start       = start_ym,
    end         = end_ym,
    uf          = "PE",
    level       = "municipio",
    cache_dir   = dir_cache,
    clean_names = TRUE,
    force       = FALSE,
    verbose     = TRUE
  )
}, error = function(e) {
  message("⚠️ Erro no estban_fetch direto: ", e$message)
  NULL
})

if (is.null(df_estban_raw) || nrow(df_estban_raw) == 0) {
  warning("⚠️ Não foi possível obter novos dados da ESTBAN. Mantendo base anterior se existir.")
} else {
  cat(glue("📊 Registros brutos ESTBAN obtidos: {nrow(df_estban_raw)}\n"))
  
  # Salva camada bruta
  arrow::write_parquet(df_estban_raw, file.path(dir_raw_econ, "estban_pe_bruto.parquet"))
  
  # 5. Normalização e Mapeamento de Rubricas COSIF / Verbetes ------------------
  df_norm <- df_estban_raw %>% clean_names()
  cols_atuais <- names(df_norm)
  
  # Verifica se o retorno veio em formato longo (colunas verbete/conta + valor)
  col_verbete_long <- cols_atuais[str_detect(cols_atuais, "^verbete$|^conta$|^codigo_verbete$|^rubrica$")][1]
  col_valor_long   <- cols_atuais[str_detect(cols_atuais, "^valor$|^saldo$|^value$")][1]
  
  if (!is.na(col_verbete_long) && !is.na(col_valor_long)) {
    cat("🔄 Detectado formato longo (tidy). Pivotando verbetes para colunas...\n")
    cols_id <- setdiff(cols_atuais, c(col_verbete_long, col_valor_long, cols_atuais[str_detect(cols_atuais, "descricao|nome_verbete|nome_conta")]))
    
    df_norm <- df_norm %>%
      mutate(
        verbete_cod = paste0("verbete_", str_extract(as.character(.data[[col_verbete_long]]), "\\d+")),
        valor_num   = as.numeric(.data[[col_valor_long]])
      ) %>%
      filter(!is.na(verbete_cod) & verbete_cod != "verbete_NA") %>%
      group_by(across(all_of(c(cols_id, "verbete_cod")))) %>%
      summarise(valor_num = sum(valor_num, na.rm = TRUE), .groups = "drop") %>%
      pivot_wider(names_from = verbete_cod, values_from = valor_num, values_fill = 0)
    
    cols_atuais <- names(df_norm)
  }
  
  # Identifica colunas de identificação temporal e geográfica
  col_ano_mes <- cols_atuais[str_detect(cols_atuais, "ano_mes|data_base|dt_base|anomes|period|data")][1]
  col_mun_cod <- cols_atuais[str_detect(cols_atuais, "cod_ibge|codigo_ibge|cod_mun|municipio_ibge|ibge")][1]
  col_mun_nom <- cols_atuais[str_detect(cols_atuais, "nome_municipio|municipio|mun") & !str_detect(cols_atuais, "cod|ibge")][1]
  
  if (is.na(col_ano_mes) || is.na(col_mun_cod)) {
    stop("❌ Colunas de data ou código IBGE não identificadas. Colunas disponíveis: ", paste(cols_atuais, collapse = ", "))
  }
  
  # Função auxiliar para localizar colunas de verbetes COSIF
  achar_col_verbete <- function(padrao) {
    c_match <- cols_atuais[str_detect(cols_atuais, padrao)]
    if (length(c_match) > 0) c_match[1] else NULL
  }
  
  col_cred_total <- achar_col_verbete("160|operacoes_de_credito")
  col_financ     <- achar_col_verbete("162|163|financiamento(?!.*imobili|.*habitac)")
  col_imob       <- achar_col_verbete("169|habitac|imobili")
  col_vista      <- achar_col_verbete("411|410|a_vista")
  col_poupanca   <- achar_col_verbete("420|poupanca")
  col_prazo      <- achar_col_verbete("432|430|a_prazo")
  
  # Constrói agregação consolidada por município e mês
  df_estban_mun <- df_norm %>%
    mutate(
      # Padroniza ano_mes para YYYYMM independentemente de vir como Date ("2025-01-01") ou inteiro (202501)
      ano_mes_raw = str_remove_all(as.character(.data[[col_ano_mes]]), "-"),
      ano_mes     = substr(ano_mes_raw, 1, 6),
      ano         = as.integer(substr(ano_mes, 1, 4)),
      mes         = as.integer(substr(ano_mes, 5, 6)),
      cod_mun_ibge   = str_pad(str_extract(as.character(.data[[col_mun_cod]]), "\\d+"), width = 7, side = "left", pad = "0"),
      nome_municipio = if (!is.na(col_mun_nom)) str_to_upper(str_squish(as.character(.data[[col_mun_nom]]))) else NA_character_,
      
      credito_total             = if (!is.null(col_cred_total)) as.numeric(.data[[col_cred_total]]) else 0,
      financiamentos            = if (!is.null(col_financ))     as.numeric(.data[[col_financ]])     else 0,
      financiamento_imobiliario = if (!is.null(col_imob))       as.numeric(.data[[col_imob]])       else 0,
      depositos_a_vista         = if (!is.null(col_vista))      as.numeric(.data[[col_vista]])      else 0,
      depositos_poupanca        = if (!is.null(col_poupanca))   as.numeric(.data[[col_poupanca]])   else 0,
      depositos_a_prazo         = if (!is.null(col_prazo))      as.numeric(.data[[col_prazo]])      else 0
    ) %>%
    filter(!is.na(ano), !is.na(mes), !is.na(cod_mun_ibge)) %>%
    group_by(ano_mes, ano, mes, cod_mun_ibge, nome_municipio) %>%
    summarise(
      credito_total             = sum(credito_total, na.rm = TRUE),
      financiamentos            = sum(financiamentos, na.rm = TRUE),
      financiamento_imobiliario = sum(financiamento_imobiliario, na.rm = TRUE),
      depositos_a_vista         = sum(depositos_a_vista, na.rm = TRUE),
      depositos_poupanca        = sum(depositos_poupanca, na.rm = TRUE),
      depositos_a_prazo         = sum(depositos_a_prazo, na.rm = TRUE),
      total_depositos           = depositos_a_vista + depositos_poupanca + depositos_a_prazo,
      .groups = "drop"
    ) %>%
    arrange(cod_mun_ibge, ano_mes)
  
  # 6. Gravação da Camada Curada (Ouro / Parquet) -------------------------------
  out_pqt_estban <- file.path(dir_out_pqt, "df_estban_credito_municipios_pe.parquet")
  arrow::write_parquet(df_estban_mun, out_pqt_estban)
  cat(glue("💾 [ESTBAN] Base consolidada salva em: {out_pqt_estban} ({nrow(df_estban_mun)} linhas)\n"))
}

cat("✅ [ESTBAN] Pipeline finalizado com sucesso!\n")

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
