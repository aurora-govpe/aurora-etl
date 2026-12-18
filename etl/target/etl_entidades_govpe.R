# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# SCRIPT: etl_entidades_govpe.R
# Objetivo: Leitura da base bruta de entidades do Target (base_entidades_govpe.xlsx),
#           padronização de nomes de colunas e exportação em formato Parquet
#           para a camada de saída do Aurora.
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. CARREGAMENTO DE BIBLIOTECAS
# ------------------------------------------------------------------------------
library(arrow)
library(cli)
library(dplyr)
library(janitor)
library(readxl)

is_linux <- Sys.info()[["sysname"]] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

# ------------------------------------------------------------------------------
# 2. RESOLUÇÃO DE DIRETÓRIOS E AMBIENTE (FALLBACK HIERÁRQUICO)
# ------------------------------------------------------------------------------
caminhos_paths <- c(
  "R/paths.R",
  "paths.R",
  "../R/paths.R",
  "../paths.R",
  "../../R/paths.R",
  "etl/paths.R"
)

for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- if (is_linux) "/srv/dados_brutos/aurora" else "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- if (is_linux) "/srv/dados/aurora" else "C:/dados/aurora"

path_in_xlsx    <- file.path(DIR_RAW_AURORA, "target", "base_entidades_govpe.xlsx")
dir_parquet_out <- file.path(DIR_OUT_AURORA, "parquet")
path_out_parquet <- file.path(dir_parquet_out, "base_entidades_govpe.parquet")

dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------------------------
# 3. EXTRAÇÃO E TRATAMENTO DOS DADOS
# ------------------------------------------------------------------------------
if (!file.exists(path_in_xlsx)) {
  cli_abort("Arquivo de entrada não encontrado: {.path {path_in_xlsx}}")
}

cli_alert_info("Lendo planilha {.path {path_in_xlsx}} (aba 'Entidades')...")

df_entidades <- tryCatch({
  readxl::read_excel(path_in_xlsx, sheet = "Entidades") %>%
    janitor::clean_names() %>%
    mutate(
      # 1. Garante que factors virem character UTF-8
      across(where(is.factor), ~ enc2utf8(as.character(.x))),
      # 2. Converte códigos numéricos para integer explícito
      codigo = suppressWarnings(as.integer(codigo)),
      # 3. Garante percentuais como numeric/double (escala 0-100)
      across(
        any_of(c("percentual_conclusao", "percent_execucao_financeira", "percent_execucao_fisica")),
        as.double
      ),
      # 4. Padroniza todas as datas (POSIXt) como texto ISO YYYY-MM-DD (evita fusos mistos no parquet-go)
      across(
        where(~ inherits(.x, "POSIXt")),
        ~ ifelse(is.na(.x), NA_character_, format(as.Date(.x), "%Y-%m-%d"))
      ),
      # 5. Garante UTF-8 em todas as colunas character
      across(where(is.character), enc2utf8)
    )
}, error = function(e) {
  cli_abort("Falha ao ler a planilha {.path {path_in_xlsx}}: {.val {e$message}}")
})

if (nrow(df_entidades) == 0) {
  cli_abort("A aba 'Entidades' de {.path {path_in_xlsx}} retornou 0 registros.")
}

cli_alert_success("Dados carregados com sucesso ({nrow(df_entidades)} registros x {ncol(df_entidades)} colunas).")

# ------------------------------------------------------------------------------
# 4. EXPORTAÇÃO PARQUET
# ------------------------------------------------------------------------------
arrow::write_parquet(df_entidades, path_out_parquet, compression = "snappy")

cli_alert_success("Arquivo Parquet gerado com sucesso em: {.path {path_out_parquet}}")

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
