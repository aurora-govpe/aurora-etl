# ==============================================================================
# SCRIPT: etl_indicadores_saude.R
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. CARREGAMENTO DE BIBLIOTECAS
# ------------------------------------------------------------------------------
library(dplyr)
library(tidyr)
library(stringr)
library(purrr)
library(googledrive)
library(readxl)
library(janitor)
library(yaml)
library(arrow)
library(cli)
library(readr)
library(jsonlite)

# ------------------------------------------------------------------------------
# 2. RESOLUÇÃO DE DIRETÓRIOS E AMBIENTE (FALLBACK HIERÁRQUICO)
# ------------------------------------------------------------------------------
is_linux <- Sys.info()[["sysname"]] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

# Busca hierárquica pelo centralizador paths.R
if (file.exists("R/paths.R")) {
  source("R/paths.R")
} else if (file.exists("paths.R")) {
  source("paths.R")
} else if (file.exists("../paths.R")) {
  source("../paths.R")
} else if (file.exists("etl/paths.R")) {
  source("etl/paths.R")
}

# Fallbacks defensivos para execuções avulsas
if (!exists("DIR_ETL"))        DIR_ETL        <- getwd()
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- file.path(DIR_ETL, "data")
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- file.path(DIR_ETL, "data")

# Estrutura de diretórios de saída
dir_parquet_out       <- file.path(DIR_OUT_AURORA, "parquet")
dir_json_out <- file.path(DIR_OUT_AURORA, "json")

dir.create(DIR_OUT_AURORA, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------------------------
# 3. AUTENTICAÇÃO GOOGLE
# ------------------------------------------------------------------------------
auth_path <- if (file.exists(file.path(DIR_RAW_AURORA, "r-sheets-hugo-5cbf046d3e22.json"))) {
  file.path(DIR_RAW_AURORA, "r-sheets-hugo-5cbf046d3e22.json")
} else {
  "data/r-sheets-hugo-5cbf046d3e22.json"
}

if (file.exists(auth_path)) {
  drive_auth(path = auth_path)
  cli_alert_success("Autenticação Google realizada via {.path {auth_path}}.")
} else {
  cli_alert_warning("Credencial do Google não encontrada em: {.path {auth_path}}")
}

## Indicadores de Saúde ----
url_saude <- "https://docs.google.com/spreadsheets/d/1z9BRno4H0SO8QwFD8ZQbiaNPZDF-OBY444MfqMrZKeo/edit?gid=1481574690#gid=1481574690"
caminho_temp_saude <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_saude), path = caminho_temp_saude, overwrite = TRUE)

# 1. Leitura e cálculo dos indicadores (formato wide)
df_saude_wide <- readxl::read_excel(caminho_temp_saude) %>%
  janitor::clean_names() %>%
  # Garante que colunas numéricas ausentes virem 0 antes das somas (evita NA + valor = NA)
  mutate(across(
    where(is.numeric) & !any_of(c("codmun", "ano", "mes")),
    ~ coalesce(.x, 0)
  )) %>%
  mutate(
    # 1. Produção Cirúrgica (sem transplantes)
    ind_prod_cirurgica_s_transp = procedimentos_sih_04_todas_aih + procedimentos_sia_04,
    
    # 2. Produção Cirúrgica (com transplantes)
    ind_prod_cirurgica_c_transp = procedimentos_sih_04_todas_aih + procedimentos_sia_04 +
      procedimentos_sih_05_todas_aih + procedimentos_sia_05,
    
    # 3. Leitos (mantidos separados conforme regra)
    ind_leitos_existentes = leitos_existentes,
    ind_leitos_sus        = leitos_sus,
    
    # 4. Procedimentos Diagnósticos
    ind_prod_diagnostica  = procedimentos_sih_02_todas_aih + procedimentos_sia_02,
    
    # 5. Consultas Especializadas
    ind_consultas_espec   = consultas_sih_todas_aih + consultas_sia,
    
    # 6. Partos (total já consolidado + aberturas sem dupla contagem)
    ind_partos_total      = partos_sih_todas_aih,
    ind_partos_cesareas   = cesareas_sih_todas_aih,
    ind_partos_normais    = partos_normais_sih_todas_aih,
    
    # 7. Proporção de ICSAP (%) - com proteção contra divisão por zero
    ind_prop_icsap = if_else(
      internacoes_sih_todas_aih > 0,
      (icsap_sih_todas_aih / internacoes_sih_todas_aih) * 100,
      NA_real_
    )
  )
# 2. Transformação para formato longo (Base 1: Produção e Leitos SIH/SIA)
df_saude_long <- df_saude_wide %>%
  select(
    any_of(c("codmun", "municipio", "ano", "mes", "mesano", "gestao")),
    starts_with("ind_")
  ) %>%
  pivot_longer(
    cols = starts_with("ind_"),
    names_to = "nm_indicador_raw",
    values_to = "indicador"
  ) %>%
  mutate(
    cod_municipio  = as.character(codmun),
    nm_municipio   = as.character(municipio),
    ano            = as.numeric(ano),
    # Usa mesano se existir, senão usa mes formatado
    mes_referencia = if ("mesano" %in% names(.)) as.character(mesano) else as.character(mes),
    gestao         = if ("gestao" %in% names(.)) as.character(gestao) else NA_character_,
    indicador      = as.numeric(indicador),
    nm_indicador   = case_match(
      nm_indicador_raw,
      "ind_prod_cirurgica_s_transp" ~ "Produção Cirúrgica (sem transplantes)",
      "ind_prod_cirurgica_c_transp" ~ "Produção Cirúrgica (com transplantes)",
      "ind_leitos_existentes"       ~ "Leitos Existentes",
      "ind_leitos_sus"              ~ "Leitos SUS",
      "ind_prod_diagnostica"        ~ "Procedimentos Diagnósticos",
      "ind_consultas_espec"         ~ "Consultas Especializadas",
      "ind_partos_total"            ~ "Partos (Total)",
      "ind_partos_cesareas"         ~ "Partos Cesáreos",
      "ind_partos_normais"          ~ "Partos Normais",
      "ind_prop_icsap"              ~ "Proporção de ICSAP (%)",
      .default = nm_indicador_raw
    ),
    tipo_agregacao = case_when(
      nm_indicador_raw %in% c("ind_leitos_existentes", "ind_leitos_sus") ~ "Estoque (Último mês/Média)",
      nm_indicador_raw == "ind_prop_icsap" ~ "Taxa/Proporção (Recalcular no agregado)",
      TRUE ~ "Produção (Soma)"
    ),
    fonte_dados = "SIH/SIA/CNES (Mensal)"
  ) %>%
  select(
    cod_municipio,
    nm_municipio,
    ano,
    mes_referencia,
    gestao,
    nm_indicador_raw,
    nm_indicador,
    indicador,
    tipo_agregacao,
    fonte_dados
  )

## 5.8 Saúde (Base 2: Boletim Anual) ----
url_saude_boletim <- "https://docs.google.com/spreadsheets/d/18QWoCNTpWAryfvizO6L76KewDAME5TXajNYPdspEf5k/edit?gid=1945143474#gid=1945143474"
caminho_temp_saude_boletim <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_saude_boletim), path = caminho_temp_saude_boletim, overwrite = TRUE)

df_saude_boletim <- readxl::read_excel(caminho_temp_saude_boletim) %>%
  janitor::clean_names() %>%
  pivot_longer(
    cols = -c(cod_municipio_ibge, municipio, ano),
    names_to = "nm_indicador_raw",
    values_to = "indicador"
  ) %>%
  mutate(
    cod_municipio  = as.character(cod_municipio_ibge),
    nm_municipio   = as.character(municipio),
    ano            = as.numeric(ano),
    mes_referencia = NA_character_,
    gestao         = NA_character_,
    indicador      = as.numeric(indicador),
    nm_indicador   = case_match(
      nm_indicador_raw,
      "tx_evitaveis" ~ "Tx. Evitáveis",
      "tx_dcnt"      ~ "Tx. DCNT",
      "tx_att"       ~ "Tx. ATT",
      "razao_de_mm"  ~ "Razão de MM",
      "tx_infantil"  ~ "Tx. Infantil",
      "tx_infancia"  ~ "Tx. Infância",
      "pre_natal"    ~ "Pré-Natal",
      "icsap"        ~ "ICSAP",
      .default = nm_indicador_raw
    ),
    tipo_agregacao = "Taxa/Proporção (Anual - Não somar)",
    fonte_dados    = "Boletim Saúde (Anual)"
  ) %>%
  select(
    cod_municipio,
    nm_municipio,
    ano,
    mes_referencia,
    gestao,
    nm_indicador_raw,
    nm_indicador,
    indicador,
    tipo_agregacao,
    fonte_dados
  )
# ------------------------------------------------------------------------------
# 4. ENRIQUECIMENTO TERRITORIAL (REGIÃO DE DESENVOLVIMENTO - RD) E EXPORTAÇÃO
# ------------------------------------------------------------------------------

# 4.1 Resolução dinâmica do caminho de traducao.xlsx
candidatos_traducao <- c(
  file.path(DIR_RAW_AURORA, "traducao.xlsx"),
  file.path(DIR_RAW_AURORA, "tradução.xlsx"),
  "C:/dados/dados brutos/aurora/traducao.xlsx",
  "C:/dados/dados brutos/aurora/tradução.xlsx"
)

caminho_traducao <- candidatos_traducao[file.exists(candidatos_traducao)][1]

if (is.na(caminho_traducao)) {
  cli_abort("Arquivo traducao.xlsx não encontrado nos caminhos esperados.")
}

cli_alert_info("Lendo tabela de tradução territorial em: {.path {caminho_traducao}}")

df_traducao <- readxl::read_excel(caminho_traducao) %>%
  janitor::clean_names()

# Identifica dinamicamente as colunas de código IBGE e RD na planilha
col_cod_trad <- intersect(
  names(df_traducao),
  c("cod_municipio", "cod_municipio_ibge", "codmun", "cod_ibge", "codigo_ibge", "id_municipio")
)[1]

col_rd_trad <- intersect(
  names(df_traducao),
  c("rd", "regiao_de_desenvolvimento", "regiao_desenvolvimento", "nm_rd")
)[1]

if (is.na(col_cod_trad) || is.na(col_rd_trad)) {
  cli_abort(
    "Colunas de código municipal ou RD não identificadas em traducao.xlsx. Colunas encontradas: {paste(names(df_traducao), collapse = ', ')}"
  )
}

df_rd_lookup <- df_traducao %>%
  transmute(
    cod_mun_6 = str_sub(str_trim(as.character(.data[[col_cod_trad]])), 1, 6),
    rd        = str_trim(as.character(.data[[col_rd_trad]]))
  ) %>%
  filter(!is.na(cod_mun_6), cod_mun_6 != "") %>%
  distinct(cod_mun_6, .keep_all = TRUE)

# 4.2 Consolidação (Bind) + Cruzamento com RD
df_indicadores_saude_final <- bind_rows(
  df_saude_long,
  df_saude_boletim
) %>%
  mutate(
    cod_mun_6 = str_sub(str_trim(as.character(cod_municipio)), 1, 6)
  ) %>%
  left_join(df_rd_lookup, by = "cod_mun_6") %>%
  select(
    cod_municipio,
    nm_municipio,
    rd,
    ano,
    mes_referencia,
    gestao,
    nm_indicador_raw,
    nm_indicador,
    indicador,
    tipo_agregacao,
    fonte_dados
  )
# ------------------------------------------------------------------------------
# 4. ENRIQUECIMENTO TERRITORIAL (RD + PADRONIZAÇÃO IBGE) E EXPORTAÇÃO
# ------------------------------------------------------------------------------

# 4.1 Resolução do caminho de traducao.xlsx
candidatos_traducao <- c(
  file.path(DIR_RAW_AURORA, "traducao.xlsx"),
  file.path(DIR_RAW_AURORA, "tradução.xlsx"),
  "C:/dados/dados brutos/aurora/traducao.xlsx",
  "C:/dados/dados brutos/aurora/tradução.xlsx"
)

caminho_traducao <- candidatos_traducao[file.exists(candidatos_traducao)][1]

if (is.na(caminho_traducao)) {
  cli_abort("Arquivo traducao.xlsx não encontrado nos caminhos esperados.")
}

df_rd_lookup <- readxl::read_excel(caminho_traducao) %>%
  janitor::clean_names() %>%
  transmute(
    cod_mun_6      = str_trim(as.character(codibge)),
    cod_municipio  = str_trim(as.character(codibge7)),
    nm_municipio   = str_trim(as.character(ppv_municipio)),
    rd             = str_trim(as.character(regiao_de_desenvolvimento))
  ) %>%
  filter(!is.na(cod_mun_6), cod_mun_6 != "") %>%
  distinct(cod_mun_6, .keep_all = TRUE)

# 4.2 Consolidação (Bind) + Cruzamento com RD
df_indicadores_saude_final <- bind_rows(
  df_saude_long,
  df_saude_boletim
) %>%
  mutate(
    cod_mun_6        = str_sub(str_trim(as.character(cod_municipio)), 1, 6),
    cod_mun_original = cod_municipio,
    nm_mun_original  = nm_municipio
  ) %>%
  select(-cod_municipio, -nm_municipio) %>%
  left_join(df_rd_lookup, by = "cod_mun_6") %>%
  mutate(
    # Mantém o código/nome oficial de 7 dígitos da tradução; usa o original se for código ignorado (ex: 260000)
    cod_municipio = coalesce(cod_municipio, cod_mun_original),
    nm_municipio  = coalesce(nm_municipio, nm_mun_original)
  ) %>%
  select(
    cod_municipio,
    nm_municipio,
    rd,
    ano,
    mes_referencia,
    gestao,
    nm_indicador_raw,
    nm_indicador,
    indicador,
    tipo_agregacao,
    fonte_dados
  )

# Diagnóstico rápido no console
qtd_sem_rd <- sum(is.na(df_indicadores_saude_final$rd))
if (qtd_sem_rd > 0) {
  cli_alert_warning("{qtd_sem_rd} registros ficaram sem RD (ex.: município ignorado 260000).")
} else {
  cli_alert_success("100% dos registros associados a uma Região de Desenvolvimento (rd).")
}

cli_alert_info("Total de registros consolidados: {nrow(df_indicadores_saude_final)}")

# 4.3 Exportação Parquet e JSON
dir.create(dir_json_out, recursive = TRUE, showWarnings = FALSE)

caminho_parquet_out <- file.path(dir_parquet_out, "df_indicadores_saude.parquet")
arrow::write_parquet(
  df_indicadores_saude_final,
  caminho_parquet_out,
  compression = "snappy"
)

caminho_json_out <- file.path(dir_json_out, "df_indicadores_saude.json")
jsonlite::write_json(
  x          = df_indicadores_saude_final,
  path       = caminho_json_out,
  auto_unbox = TRUE,
  pretty     = TRUE
)

cli_alert_success("Bases consolidadas com coluna 'rd' e exportadas com sucesso.")
