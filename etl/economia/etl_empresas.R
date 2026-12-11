# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# PIPELINE ETL DE EMPRESAS - PLATAFORMA AURORA (R ENTRYPOINT)
# ==============================================================================
# Processa as bases de empresas da SEPLAG (Ativas e Inativas), gerando os indicadores
# demográficos, setoriais, de longevidade, porte (MEI) e espacialização geográfica.
# ==============================================================================
# ==============================================================================
# PIPELINE ETL DE EMPRESAS - PLATAFORMA AURORA (R ENTRYPOINT)
# ==============================================================================
# Processa as bases de empresas da SEPLAG (Ativas e Inativas), gerando os indicadores
# demográficos, setoriais, de longevidade, porte (MEI) e espacialização geográfica.
# ==============================================================================

# 1. Carrega caminhos padronizados do projeto (Fonte Única da Verdade)
caminhos_paths <- c("R/paths.R", "paths.R", "../paths.R", "../../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

if (!exists("DIR_RAW_AURORA") || !exists("DIR_OUT_AURORA")) {
  stop(">>> [ERRO] Variáveis DIR_RAW_AURORA / DIR_OUT_AURORA não encontradas. Verifique o paths.R.")
}

message(">>> [ETL EMPRESAS] Iniciando processamento unificado...")
message(">>> [ETL EMPRESAS] Diretório de trabalho (getwd): ", getwd())
message(">>> [ETL EMPRESAS] DIR_RAW_AURORA: ", DIR_RAW_AURORA)

# Função auxiliar para localizar os arquivos brutos independentemente da subpasta
encontrar_arquivo_raw <- function(nome_arquivo, base_dir) {
  candidatos <- c(
    file.path(base_dir, "economia", nome_arquivo),
    file.path(base_dir, "empresas", nome_arquivo),
    file.path(base_dir, nome_arquivo)
  )
  existente <- candidatos[file.exists(candidatos)][1]
  if (!is.na(existente)) return(existente)
  
  # Busca recursiva caso esteja em outra subpasta dentro de DIR_RAW_AURORA
  if (dir.exists(base_dir)) {
    busca <- list.files(
      base_dir,
      pattern = paste0("^", gsub("\\.", "\\\\.", nome_arquivo), "$"),
      recursive = TRUE,
      full.names = TRUE
    )
    if (length(busca) > 0) return(busca[1])
  }
  
  return(NA_character_)
}

path_ativas   <- encontrar_arquivo_raw("df_SEPLAG_EMPRESAS_ATIVAS.parquet", DIR_RAW_AURORA)
path_inativas <- encontrar_arquivo_raw("df_SEPLAG_EMPRESAS_INATIVAS.parquet", DIR_RAW_AURORA)

if (is.na(path_ativas) || is.na(path_inativas)) {
  stop(
    ">>> [ERRO] Arquivos brutos não encontrados dentro de: ", DIR_RAW_AURORA, "\n",
    "    - df_SEPLAG_EMPRESAS_ATIVAS.parquet: ", ifelse(is.na(path_ativas), "NÃO ENCONTRADO", path_ativas), "\n",
    "    - df_SEPLAG_EMPRESAS_INATIVAS.parquet: ", ifelse(is.na(path_inativas), "NÃO ENCONTRADO", path_inativas)
  )
}

dir_raw_econ <- dirname(path_ativas)
message(">>> [ETL EMPRESAS] Base localizada em: ", dir_raw_econ)

# Repassa os caminhos resolvidos do paths.R para o ambiente do processo filho (Python)
Sys.setenv(
  AURORA_DIR_RAW_ECON = normalizePath(dir_raw_econ, winslash = "/", mustWork = FALSE),
  AURORA_DIR_RAW      = normalizePath(DIR_RAW_AURORA, winslash = "/", mustWork = FALSE),
  AURORA_DIR_OUT      = normalizePath(DIR_OUT_AURORA, winslash = "/", mustWork = FALSE)
)

# 2. Localiza o motor em Python (incluindo buscas relativas ao diretório atual e pai)
candidatos_py <- c(
  file.path("etl", "economia", "etl_empresas.py"),
  file.path("economia", "etl_empresas.py"),
  file.path("etl", "empresas", "etl_empresas.py"),
  file.path("empresas", "etl_empresas.py"),
  file.path("etl_empresas.py"),
  file.path("..", "economia", "etl_empresas.py"),
  file.path("..", "etl", "economia", "etl_empresas.py")
)
caminho_script_py <- candidatos_py[file.exists(candidatos_py)][1]

# 3. Localiza o executável Python (prioriza venv local do projeto antes do Python global)
candidatos_bin <- c(
  file.path("venv", "Scripts", "python.exe"),
  file.path(".venv", "Scripts", "python.exe"),
  file.path("..", "venv", "Scripts", "python.exe"),
  file.path("..", ".venv", "Scripts", "python.exe"),
  file.path("venv", "bin", "python"),
  file.path(".venv", "bin", "python"),
  Sys.which("python"),
  "C:/Python314/python.exe"
)
candidatos_bin <- candidatos_bin[candidatos_bin != "" & file.exists(candidatos_bin)]
python_bin <- if (length(candidatos_bin) > 0) candidatos_bin[1] else ""

executado_com_sucesso <- FALSE

if (!is.na(caminho_script_py) && file.exists(caminho_script_py) && python_bin != "") {
  message(">>> Executando motor de ETL via: ", python_bin, " ", caminho_script_py)
  status <- system2(python_bin, args = c(shQuote(caminho_script_py)))
  
  if (status == 0) {
    message(">>> [ETL EMPRESAS] Finalizado com sucesso via motor otimizado!")
    executado_com_sucesso <- TRUE
  } else {
    warning(">>> [ETL EMPRESAS] Erro na execucao do script Python (codigo ", status, "). Acionando fallback R...")
  }
} else {
  message(">>> [ETL EMPRESAS] Motor Python não localizado (script: ", caminho_script_py, " | bin: ", python_bin, ").")
}

# 4. Fallback para rotina R nativa caso o Python não exista ou falhe
if (!executado_com_sucesso) {
  message(">>> [ETL EMPRESAS] Executando rotina R nativa...")
  suppressPackageStartupMessages({
    library(arrow)
    library(dplyr)
    library(lubridate)
    library(jsonlite)
  })
  
  df_ativas   <- arrow::read_parquet(path_ativas)
  df_inativas <- arrow::read_parquet(path_inativas)
  
  message(">>> Ativas: ", nrow(df_ativas), " | Inativas: ", nrow(df_inativas))
}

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
