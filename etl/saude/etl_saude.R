# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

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
dir_parquet_out <- file.path(DIR_OUT_AURORA, "parquet")
dir_json_out    <- file.path(DIR_OUT_AURORA, "json")

dir.create(DIR_OUT_AURORA, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_json_out, recursive = TRUE, showWarnings = FALSE)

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

## Indicadores de Saúde (Base 1: Produção e Leitos SIH/SIA/CNES) ----
url_saude <- "https://docs.google.com/spreadsheets/d/1kzg9YadWNyE0XlT3RVav47z86Ol22rtg86RSNZ2aAwk/edit?gid=721036516#gid=721036516"
caminho_temp_saude <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_saude), path = caminho_temp_saude, overwrite = TRUE)

# 1. Leitura e limpeza inicial (formato wide)
df_saude_wide <- readxl::read_excel(caminho_temp_saude) %>%
  janitor::clean_names() %>%
  # Garante que colunas numéricas ausentes virem 0 antes das somas (evita NA + valor = NA)
  mutate(across(
    where(is.numeric) & !any_of(c("codmun", "ano", "mes", "populacao", "ano_populacao")),
    ~ coalesce(.x, 0)
  ))

# 2. Transformação para formato longo (atualizado conforme novo schema ind_01 a ind_14)
df_saude_long <- df_saude_wide %>%
  select(
    any_of(c("codmun", "municipio", "ano", "mes", "mesano", "gestao", "fontes_dados")),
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
    # Garante YYYY-MM coerente com a coluna ano (evita ano fictício vindo de mesano)
    mes_referencia = if (all(c("ano", "mes") %in% names(.)) && !all(is.na(mes))) {
      sprintf("%04d-%02d", as.integer(ano), as.integer(mes))
    } else if ("mesano" %in% names(.)) {
      format(as.Date(mesano), "%Y-%m")
    } else {
      NA_character_
    },
    gestao         = if ("gestao" %in% names(.)) as.character(gestao) else NA_character_,
    indicador      = as.numeric(indicador),
    nm_indicador   = case_match(
      nm_indicador_raw,
      "ind_01_producao_cirurgica_sem_transplantes" ~ "Produção Cirúrgica (sem transplantes)",
      "ind_02_producao_cirurgica_com_transplantes" ~ "Produção Cirúrgica (com transplantes)",
      "ind_03_leitos_sus"                          ~ "Leitos SUS",
      "ind_04_leitos_existentes"                   ~ "Leitos Existentes",
      "ind_05_leitos_sus_100mil"                   ~ "Leitos SUS (por 100 mil hab.)",
      "ind_06_leitos_existentes_100mil"            ~ "Leitos Existentes (por 100 mil hab.)",
      "ind_07_procedimentos_diagnosticos"          ~ "Procedimentos Diagnósticos",
      "ind_08_consultas_especializadas"            ~ "Consultas Especializadas",
      "ind_09_total_partos"                        ~ "Partos (Total)",
      "ind_10_partos_cesareos"                     ~ "Partos Cesáreos",
      "ind_11_partos_vaginais"                     ~ "Partos Vaginais",
      "ind_12_proporcao_icsap_pct"                 ~ "Proporção de ICSAP (%)",
      "ind_13_total_internacoes"                   ~ "Total de Internações",
      "ind_14_total_icsap"                         ~ "Total de Internações por ICSAP",
      .default = nm_indicador_raw
    ),
    tipo_agregacao = case_when(
      nm_indicador_raw %in% c("ind_03_leitos_sus", "ind_04_leitos_existentes") ~ "Estoque (Último mês/Média)",
      nm_indicador_raw %in% c("ind_05_leitos_sus_100mil", "ind_06_leitos_existentes_100mil", "ind_12_proporcao_icsap_pct") ~ "Taxa/Proporção (Recalcular no agregado)",
      TRUE ~ "Produção (Soma)"
    ),
    fonte_dados    = if ("fontes_dados" %in% names(.)) {
      coalesce(as.character(fontes_dados), "SIH/SIA/CNES (Mensal)")
    } else {
      "SIH/SIA/CNES (Mensal)"
    }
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

## 5.9 Saúde (Base 3: Boletim Estadual PE — Todas as Abas da Planilha) ----
url_saude_boletim_pe <- "https://docs.google.com/spreadsheets/d/1jRGNG90ILpVKOPDB2wHFxbW1cDFolSZE/edit?usp=sharing&ouid=113233735476576800401&rtpof=true&sd=true"
caminho_temp_saude_pe <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_saude_boletim_pe), path = caminho_temp_saude_pe, overwrite = TRUE)

abas_saude_pe <- readxl::excel_sheets(caminho_temp_saude_pe)
meses_map_pe <- c(
  JAN = 1L, FEV = 2L, MAR = 3L, ABR = 4L, MAI = 5L, JUN = 6L,
  JUL = 7L, AGO = 8L, SET = 9L, OUT = 10L, NOV = 11L, DEZ = 12L
)

df_boletim_pe_list <- list()

if ("indicador_ano" %in% abas_saude_pe) {
  df_boletim_pe_list$ano <- readxl::read_excel(caminho_temp_saude_pe, sheet = "indicador_ano") %>%
    transmute(
      cod_municipio     = "26",
      nm_municipio      = "Pernambuco",
      rd                = "Pernambuco",
      ano               = as.numeric(ano),
      mes_referencia    = NA_character_,
      gestao            = NA_character_,
      nm_indicador_raw  = as.character(indicador),
      nm_indicador      = as.character(indicador_nome),
      indicador         = as.numeric(valor),
      tipo_agregacao    = "Taxa/Proporção (Anual Estadual - Não somar)",
      fonte_dados       = "Boletim Saúde PE - Anual",
      categoria_detalhe = NA_character_,
      data_referencia   = NA_character_
    )
}

if ("indicador_mes" %in% abas_saude_pe) {
  df_boletim_pe_list$mes <- readxl::read_excel(caminho_temp_saude_pe, sheet = "indicador_mes") %>%
    mutate(
      mes_sigla = toupper(str_trim(as.character(mes))),
      mes_num   = unname(meses_map_pe[mes_sigla])
    ) %>%
    transmute(
      cod_municipio     = "26",
      nm_municipio      = "Pernambuco",
      rd                = "Pernambuco",
      ano               = as.numeric(ano),
      mes_referencia    = ifelse(!is.na(mes_num), sprintf("%04d-%02d", as.integer(ano), mes_num), NA_character_),
      gestao            = NA_character_,
      nm_indicador_raw  = as.character(indicador),
      nm_indicador      = as.character(indicador),
      indicador         = as.numeric(valor),
      tipo_agregacao    = "Taxa Mensal Estadual (Não somar)",
      fonte_dados       = "Boletim Saúde PE - Mensal",
      categoria_detalhe = mes_sigla,
      data_referencia   = NA_character_
    )
}

if ("indicador_idade" %in% abas_saude_pe) {
  df_boletim_pe_list$idade <- readxl::read_excel(caminho_temp_saude_pe, sheet = "indicador_idade") %>%
    transmute(
      cod_municipio     = "26",
      nm_municipio      = "Pernambuco",
      rd                = "Pernambuco",
      ano               = as.numeric(ano),
      mes_referencia    = NA_character_,
      gestao            = NA_character_,
      nm_indicador_raw  = as.character(indicador),
      nm_indicador      = as.character(indicador),
      indicador         = as.numeric(valor),
      tipo_agregacao    = "Proporção por Faixa Etária",
      fonte_dados       = "Boletim Saúde PE - Faixa Etária",
      categoria_detalhe = as.character(idade),
      data_referencia   = NA_character_
    )
}

if ("indicador_causas" %in% abas_saude_pe) {
  raw_causas <- readxl::read_excel(caminho_temp_saude_pe, sheet = "indicador_causas") %>%
    rename_with(~ gsub("\\.0$", "", .x))
  cols_anos_causas <- names(raw_causas)[grepl("^[0-9]{4}$", names(raw_causas))]
  if (length(cols_anos_causas) > 0) {
    df_boletim_pe_list$causas <- raw_causas %>%
      pivot_longer(
        cols = all_of(cols_anos_causas),
        names_to = "ano_col",
        values_to = "valor_causa"
      ) %>%
      transmute(
        cod_municipio     = "26",
        nm_municipio      = "Pernambuco",
        rd                = "Pernambuco",
        ano               = as.numeric(ano_col),
        mes_referencia    = NA_character_,
        gestao            = NA_character_,
        nm_indicador_raw  = as.character(indicador),
        nm_indicador      = as.character(indicador),
        indicador         = as.numeric(valor_causa),
        tipo_agregacao    = "Proporção por Causa",
        fonte_dados       = "Boletim Saúde PE - Causas",
        categoria_detalhe = as.character(causas),
        data_referencia   = NA_character_
      )
  }
}

if ("indicador_extracao" %in% abas_saude_pe) {
  df_boletim_pe_list$extracao <- readxl::read_excel(caminho_temp_saude_pe, sheet = "indicador_extracao") %>%
    transmute(
      cod_municipio     = "26",
      nm_municipio      = "Pernambuco",
      rd                = "Pernambuco",
      ano               = suppressWarnings(as.numeric(format(as.Date(ultima_extracao), "%Y"))),
      mes_referencia    = NA_character_,
      gestao            = NA_character_,
      nm_indicador_raw  = as.character(indicador),
      nm_indicador      = coalesce(as.character(bases), as.character(indicador)),
      indicador         = NA_real_,
      tipo_agregacao    = "Metadado de Extração",
      fonte_dados       = "Boletim Saúde PE - Extração",
      categoria_detalhe = suppressWarnings(format(as.Date(ultima_atualizacao), "%Y-%m-%d")),
      data_referencia   = suppressWarnings(format(as.Date(ultima_extracao), "%Y-%m-%d"))
    )
}

df_saude_boletim_pe <- bind_rows(df_boletim_pe_list)
cli_alert_success("Boletim Estadual PE consolidado ({nrow(df_saude_boletim_pe)} registros em {length(df_boletim_pe_list)} abas).")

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

cli_alert_info("Lendo tabela de tradução territorial em: {.path {caminho_traducao}}")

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

# 4.2 Consolidação (Bind) + Cruzamento com RD (bases municipais) + União com Boletim Estadual PE
df_indicadores_saude_muni <- bind_rows(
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
    cod_municipio     = coalesce(cod_municipio, cod_mun_original),
    nm_municipio      = coalesce(nm_municipio, nm_mun_original),
    categoria_detalhe = NA_character_,
    data_referencia   = NA_character_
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
    fonte_dados,
    categoria_detalhe,
    data_referencia
  )

df_indicadores_saude_final <- bind_rows(
  df_indicadores_saude_muni,
  df_saude_boletim_pe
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
