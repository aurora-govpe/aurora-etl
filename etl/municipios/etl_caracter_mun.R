# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# SCRIPT: etl_caracter_mun.R
# Objetivo: Extração, tratamento e consolidação multi-fonte de indicadores
#           municipais de Pernambuco (IDHM, PIB, CAPAG, VAB, Segurança, Educação,
#           Saúde, Vulnerabilidade, Demografia, Emprego/Tecnologia, Comex e Anatel).
#           Empilhamento final com cálculo de ranking estadual e exportação (RDS/Parquet).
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
dir_raw_ibge          <- file.path(DIR_RAW_AURORA, "ibge")
dir_raw_indicadores   <- file.path(DIR_RAW_AURORA, "indicadores")

dir.create(DIR_OUT_AURORA, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_raw_ibge, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_raw_indicadores, recursive = TRUE, showWarnings = FALSE)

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

# ------------------------------------------------------------------------------
# 4. DICIONÁRIO DE INDICADORES
# ------------------------------------------------------------------------------

## Lista de indicadores ----
url_lista <- "https://docs.google.com/spreadsheets/d/1WNuK75MyAHYofzvd6wkiVIG-FHpwqruIDyUMtkfBlOI/edit?gid=1805893996#gid=1805893996"
caminho_indicador <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_lista), path = caminho_indicador, overwrite = TRUE)

# caminho_lista_ind <- file.path(DIR_RAW_AURORA, "indicadores/lista de indicadores.xlsx")

if (!file.exists(caminho_indicador)) {
  cli_abort("Arquivo de lista de indicadores não encontrado: {.path {caminho_lista_ind}}")
}

lista_de_indicadores <- readxl::read_excel(caminho_indicador, sheet = "Municípios")
cli_alert_success("Dicionário de indicadores carregado ({nrow(lista_de_indicadores)} registros).")

# ------------------------------------------------------------------------------
# 4.1 DICIONÁRIO TERRITORIAL: REGIÕES DE DESENVOLVIMENTO (RD - PERNAMBUCO)
# ------------------------------------------------------------------------------
# 1. Carrega os 185 municípios oficiais e suas RDs a partir da base demográfica canônica
df_rd_pe <- arrow::read_parquet(file.path(DIR_OUT_AURORA, "parquet/df_demografia_pe.parquet")) %>%
  transmute(
    cod_municipio        = substr(str_trim(as.character(ibge6)), 1, 6),
    nm_municipio_oficial = as.character(municipio),
    rd                   = as.character(regiao_de_desenvolvimento)
  ) %>%
  distinct(cod_municipio, .keep_all = TRUE)

# ------------------------------------------------------------------------------
# 5. EXTRAÇÃO E TRATAMENTO TEMÁTICO
# ------------------------------------------------------------------------------

## 5.1 IDHM 2010 ----
url_idhm <- "https://docs.google.com/spreadsheets/d/1avZ8RQ4DzNYm_dV3Z961qlT3rNWGSw0a/edit?gid=1884946112#gid=1884946112"
caminho_temp_idhm <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_idhm), path = caminho_temp_idhm, overwrite = TRUE)

df_idhm_long <- readxl::read_excel(caminho_temp_idhm) %>%
  janitor::clean_names() %>%
  mutate(
    ano = 2010,
    nm_indicador = "IDHM"
  ) %>%
  select(
    cod_municipio = cod_municipio_ibge,
    nm_municipio = nome_municipio,
    ano,
    nm_indicador,
    indicador = idh_municipal_2010
  ) %>%
  mutate(
    cod_municipio = as.character(cod_municipio),
    indicador = as.character(indicador), 
    mes_referencia = NA_character_
  )
cli_alert_success("IDHM processado.")

## 5.2 PIB per capita ----
url_pib_pcap <- "https://docs.google.com/spreadsheets/d/1fr6W50Y7L17bRr6Q2LVPNFz6XW8yeauC/edit?gid=19523155#gid=19523155"
caminho_temp_pcap <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_pib_pcap), path = caminho_temp_pcap, overwrite = TRUE)

df_pib_pcap_long <- readxl::read_excel(caminho_temp_pcap) %>%
  janitor::clean_names() %>%
  pivot_longer(
    cols = starts_with("pcap"),
    names_to = "coluna_ano",
    values_to = "indicador"
  ) %>%
  mutate(
    ano = as.numeric(str_extract(coluna_ano, "\\d{4}")),
    nm_indicador = "PIB per capita"
  ) %>%
  select(
    cod_municipio = cod_municipio_ibge,
    nm_municipio = munic,
    ano,
    nm_indicador,
    indicador
  ) %>%
  mutate(
    cod_municipio = as.character(cod_municipio),
    indicador = as.character(indicador), 
    mes_referencia = NA_character_
  )
cli_alert_success("PIB per capita processado.")

## 5.3 PIB Total e Participação (%) ----
url_pib_total <- "https://docs.google.com/spreadsheets/d/1zvd0k7mBkDLg3hVH1mWyUDmf8D3y99Yo/edit?gid=1848370469#gid=1848370469"
caminho_temp_total <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_pib_total), path = caminho_temp_total, overwrite = TRUE)

df_pib_total_raw <- readxl::read_excel(caminho_temp_total)
colnames(df_pib_total_raw) <- c("cod_municipio", "nm_municipio", "pib_total")

df_pib_total_long <- df_pib_total_raw %>%
  mutate(
    ano = 2023,
    pib_total = as.numeric(pib_total),
    pib_perc = (pib_total / sum(pib_total, na.rm = TRUE))
  ) %>%
  pivot_longer(
    cols = c(pib_total, pib_perc),
    names_to = "nm_indicador",
    values_to = "indicador"
  ) %>%
  mutate(
    nm_indicador = case_when(
      nm_indicador == "pib_total" ~ "PIB Total (R$ 1.000)",
      nm_indicador == "pib_perc"  ~ "Participação no PIB Estadual (%)"
    )
  ) %>%
  select(
    cod_municipio,
    nm_municipio,
    ano,
    nm_indicador,
    indicador
  ) %>%
  mutate(
    cod_municipio = as.character(cod_municipio),
    indicador = as.character(indicador), 
    mes_referencia = NA_character_
  )
cli_alert_success("PIB Total e Participação processados.")

## 5.4 CAPAG 2026 ----
url_capag <- "https://docs.google.com/spreadsheets/d/1OD2C_8mNchuI_3gwH3yhoXf0sY2QD-QqXGHmICmYX0Q/edit?gid=0#gid=0"
caminho_temp_capag <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_capag), path = caminho_temp_capag, overwrite = TRUE)

df_capag_long <- readxl::read_excel(caminho_temp_capag, sheet = 1) %>%
  janitor::clean_names() %>%
  filter(uf == "PE") %>%
  rename_with(
    ~ paste0("capag_", .), 
    .cols = indicador_1:publicou_rreo & !contains("capag_rebaixada")
  ) %>%
  mutate(across(c(capag, starts_with("capag_")), as.character)) %>%
  pivot_longer(
    cols = c(capag, starts_with("capag_")),
    names_to = "nm_indicador_raw",
    values_to = "indicador"
  ) %>%
  mutate(
    ano = 2026,
    cod_municipio = as.character(codigo_municipio_completo),
    nm_municipio = nome_municipio,
    nm_indicador = case_when(
      nm_indicador_raw == "capag"                        ~ "CAPAG",
      nm_indicador_raw == "capag_indicador_1"            ~ "CAPAG - Indicador 1",
      nm_indicador_raw == "capag_nota_1"                 ~ "CAPAG - Nota 1",
      nm_indicador_raw == "capag_indicador_2"            ~ "CAPAG - Indicador 2",
      nm_indicador_raw == "capag_nota_2"                 ~ "CAPAG - Nota 2",
      nm_indicador_raw == "capag_indicador_3"            ~ "CAPAG - Indicador 3",
      nm_indicador_raw == "capag_nota_3"                 ~ "CAPAG - Nota 3",
      nm_indicador_raw == "capag_icf"                    ~ "CAPAG - ICF",
      nm_indicador_raw == "capag_origem_da_nota_final"   ~ "CAPAG - Origem da Nota Final",
      nm_indicador_raw == "capag_possui_dca_2025"        ~ "CAPAG - Possui DCA 2025",
      nm_indicador_raw == "capag_indicador_3_antigo"     ~ "CAPAG - Indicador 3 Antigo",
      nm_indicador_raw == "capag_possui_dca_2024"        ~ "CAPAG - Possui DCA 2024",
      nm_indicador_raw == "capag_deducao_negativa"       ~ "CAPAG - Dedução Negativa",
      nm_indicador_raw == "capag_dcb_zerada_ou_negativa" ~ "CAPAG - DCB Zerada ou Negativa",
      nm_indicador_raw == "capag_of_negativa"            ~ "CAPAG - OF Negativa",
      nm_indicador_raw == "capag_publicou_rgf"           ~ "CAPAG - Publicou RGF",
      nm_indicador_raw == "capag_publicou_rreo"          ~ "CAPAG - Publicou RREO",
      TRUE ~ nm_indicador_raw
    ),
    mes_referencia = NA_character_
  ) %>%
  filter(!is.na(indicador)) %>%
  select(
    cod_municipio,
    nm_municipio,
    ano,
    nm_indicador,
    indicador, 
    mes_referencia
  )
cli_alert_success("CAPAG processado.")

## 5.5 Valor Adicionado Bruto (VAB) ----
url_vab <- "https://docs.google.com/spreadsheets/d/19vqJZ-KeABzIf18gNW0-EU-_MJS311un/edit?usp=drive_web&ouid=100127074425655821794&rtpof=true"
caminho_temp_vab <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_vab), path = caminho_temp_vab, overwrite = TRUE)

df_vab_long <- readxl::read_excel(caminho_temp_vab) %>%
  janitor::clean_names() %>%
  filter(sigla_da_unidade_da_federacao == "PE") %>%
  select(
    cod_municipio = codigo_do_municipio,
    nm_municipio = nome_do_municipio,
    ano,
    vab_agro = contains("agropecuaria"),
    vab_ind  = contains("industria"),
    vab_serv = contains("dos_servicos"),
    vab_adm  = valor_adicionado_bruto_da_administracao_defesa_educacao_e_saude_publicas_e_seguridade_social_a_precos_correntes_r_1_000
  ) %>%
  pivot_longer(
    cols = starts_with("vab_"),
    names_to = "nm_indicador",
    values_to = "indicador"
  ) %>%
  mutate(
    nm_indicador = case_when(
      nm_indicador == "vab_agro" ~ "VAB Agropecuária (R$ 1.000)",
      nm_indicador == "vab_ind"  ~ "VAB Indústria (R$ 1.000)",
      nm_indicador == "vab_serv" ~ "VAB Serviços (R$ 1.000)",
      nm_indicador == "vab_adm"  ~ "VAB Administração Pública (R$ 1.000)"
    ),
    cod_municipio = as.character(cod_municipio),
    indicador = as.character(indicador), 
    mes_referencia = NA_character_
  )
cli_alert_success("VAB setorial processado.")

## 5.6 Segurança Pública ----
url_seguranca <- "https://docs.google.com/spreadsheets/d/1yPbzgctnAvE9p_Vuj_-EbepV_FsTkMQ3H0BNAQfdMtE/edit?gid=1743084514#gid=1743084514"
caminho_temp_seg <- tempfile(fileext = ".xlsx")

googledrive::drive_download(
  file      = googledrive::as_id(url_seguranca),
  path      = caminho_temp_seg,
  overwrite = TRUE
)

# Busca defensiva caso a aba esteja com ou sem acento ("Municípios" / "Municipios")
abas_disponiveis <- readxl::excel_sheets(caminho_temp_seg)
aba_alvo <- intersect(c("Municípios", "Municipios"), abas_disponiveis)[1]

if (is.na(aba_alvo)) {
  stop(paste("Aba não encontrada. Abas disponíveis:", paste(abas_disponiveis, collapse = ", ")))
}

df_seguranca_long <- readxl::read_excel(
  path  = caminho_temp_seg,
  sheet = aba_alvo
) %>%
  janitor::clean_names() %>%
  pivot_longer(
    cols = c(mvi, cvp, feminicidio, rfv, tent_mvi, vcm_ameaca, vcm_lesao, vcm_vs, tx_mvi,tx_cvp),
    names_to = "nm_indicador",
    values_to = "indicador"
  ) %>%
  mutate(
    nm_indicador = case_when(
      nm_indicador == "mvi"         ~ "Mortes Violentas Intencionais (MVI)",
      nm_indicador == "cvp"         ~ "Crimes Violentos contra o Patrimônio (CVP)",
      nm_indicador == "feminicidio" ~ "Feminicídio",
      nm_indicador == "rfv"         ~ "Roubos e Furtos de Veículos (RFV)",
      nm_indicador == "tent_mvi"    ~ "Tentativa de MVI",
      nm_indicador == "vcm_ameaca"  ~ "Violência contra a Mulher - Ameaças",
      nm_indicador == "vcm_lesao"   ~ "Violência contra a Mulher - Lesões",
      nm_indicador == "vcm_vs"      ~ "Violência contra a Mulher - Sexual",
      nm_indicador == "tx_mvi"      ~ "Taxa de Mortes Violentas Intencionais",
      nm_indicador == "tx_cvp"      ~ "Taxa de Crimes Violentos Contra o Patrimônio"
    ),
    ano = as.numeric(ano),
    cod_municipio = as.character(codibge),
    indicador = as.character(indicador),
    mes_referencia = as.character(mes_referencia)
  ) %>%
  select(
    cod_municipio,
    nm_municipio = ppv_municipio,
    ano,
    nm_indicador,
    indicador, 
    mes_referencia
  )
cli_alert_success("Segurança Pública processada.")

## 5.7 Educação e Creche ----
url_educacao <- "https://docs.google.com/spreadsheets/d/12UyPDZ5-IPz7-kqcZEuQ6VOXeHFf3fw6/edit?gid=1967164265#gid=1967164265"
caminho_temp_educacao <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_educacao), path = caminho_temp_educacao, overwrite = TRUE)

df_educacao_long <- readxl::read_excel(caminho_temp_educacao) %>%
  janitor::clean_names() %>%
  mutate(
    nm_indicador = indicador,
    mes_referencia = NA_character_,
    ano = as.numeric(ano),
    cod_municipio = as.character(cod_municipio),
    indicador = as.character(valor)
  ) %>%
  select(
    cod_municipio,
    nm_municipio = municipio,
    ano,
    nm_indicador,
    indicador,
    mes_referencia
  ) %>%
  filter(
    !is.na(nm_indicador),
    !nm_indicador %in% c("Atendimento Creche")
  )

url_atliqcreche <- "https://docs.google.com/spreadsheets/d/1j4YgyWGfFM9moubTf6OvyyH6f0HbaLS_/edit?gid=265454410#gid=265454410"
caminho_temp_atliqcreche <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_atliqcreche), path = caminho_temp_atliqcreche, overwrite = TRUE)

df_atliqcreche_long <- readxl::read_excel(
  caminho_temp_atliqcreche, 
  sheet = 2,
  skip = 2
) %>%
  janitor::clean_names() %>%
  mutate(codigo_ibge = as.character(codigo_ibge)) %>%
  filter(str_starts(codigo_ibge, "^26"), nchar(codigo_ibge) == 7) %>%
  mutate(across(matches("^x\\d{4}$"), as.character)) %>%
  select(
    cod_municipio = codigo_ibge,
    nm_municipio = localidade,
    matches("^x\\d{4}$")
  ) %>%
  pivot_longer(
    cols = starts_with("x"),
    names_to = "ano",
    values_to = "indicador"
  ) %>%
  mutate(
    ano = as.numeric(str_remove(ano, "^x")),
    nm_indicador = "Atendimento em Creche (Líquido)",
    mes_referencia = NA_character_
  ) %>%
  select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia) %>%
  filter(!is.na(indicador))

df_abrinq_long <- df_atliqcreche_long
cli_alert_success("Educação e Creches processadas.")

## 5.8 Saúde ----
url_saude <- "https://docs.google.com/spreadsheets/d/18QWoCNTpWAryfvizO6L76KewDAME5TXajNYPdspEf5k/edit?gid=1945143474#gid=1945143474"
caminho_temp_saude <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_saude), path = caminho_temp_saude, overwrite = TRUE)

df_saude_long <- readxl::read_excel(caminho_temp_saude) %>%
  janitor::clean_names() %>%
  pivot_longer(
    cols = -c(cod_municipio_ibge, municipio, ano),
    names_to = "nm_indicador_raw",
    values_to = "indicador"
  ) %>%
  mutate(
    nm_indicador = case_when(
      nm_indicador_raw == "tx_evitaveis" ~ "Tx. Evitáveis",
      nm_indicador_raw == "tx_dcnt"      ~ "Tx. DCNT",
      nm_indicador_raw == "tx_att"       ~ "Tx. ATT",
      nm_indicador_raw == "razao_de_mm"  ~ "Razão de MM",
      nm_indicador_raw == "tx_infantil"  ~ "Tx. Infantil",
      nm_indicador_raw == "tx_infancia"  ~ "Tx. Infância",
      nm_indicador_raw == "pre_natal"    ~ "Pré-Natal",
      nm_indicador_raw == "icsap"        ~ "ICSAP",
      TRUE ~ nm_indicador_raw
    ),
    ano = as.numeric(ano),
    cod_municipio = as.character(cod_municipio_ibge),
    indicador = as.character(indicador), 
    mes_referencia = NA_character_
  ) %>%
  select(
    cod_municipio,
    nm_municipio = municipio,
    ano,
    nm_indicador,
    indicador,
    mes_referencia
  )
cli_alert_success("Saúde processada.")

## 5.9 Vulnerabilidade Social (Drive e Arquivos Locais) ----
id_pasta_vulnerabilidade <- "11SbyKS9ZFN5mCDpIKorUmWEePIaMlQA-"
arquivos_vulnerabilidade <- drive_ls(googledrive::as_id(id_pasta_vulnerabilidade))

df_agua_rede   <- NULL
df_agua_esgoto <- NULL
df_cad_pessoas <- NULL 

for (i in seq_len(nrow(arquivos_vulnerabilidade))) {
  id_arq    <- arquivos_vulnerabilidade$id[i]
  nome_arq  <- arquivos_vulnerabilidade$name[i]
  mime_tipo <- arquivos_vulnerabilidade$drive_resource[[i]]$mimeType
  
  is_gsheet  <- grepl("spreadsheet", mime_tipo)
  is_csv     <- grepl("csv", mime_tipo) | grepl("\\.csv$", nome_arq, ignore.case = TRUE)
  is_parquet <- grepl("parquet", mime_tipo) | grepl("\\.parquet$", nome_arq, ignore.case = TRUE)
  
  caminho_temp <- tempfile()
  
  if (is_gsheet) {
    caminho_temp <- paste0(caminho_temp, ".xlsx")
    drive_download(as_id(id_arq), path = caminho_temp, type = "xlsx", overwrite = TRUE)
    temp_df <- readxl::read_excel(caminho_temp)
  } else if (is_csv) {
    caminho_temp <- paste0(caminho_temp, ".csv")
    drive_download(as_id(id_arq), path = caminho_temp, overwrite = TRUE)
    temp_df <- readr::read_csv(caminho_temp)
  } else if (is_parquet) {
    caminho_temp <- paste0(caminho_temp, ".parquet")
    drive_download(as_id(id_arq), path = caminho_temp, overwrite = TRUE)
    temp_df <- arrow::read_parquet(caminho_temp)
  } else if (grepl("\\.xlsx?$", nome_arq, ignore.case = TRUE)) {
    caminho_temp <- paste0(caminho_temp, ".xlsx")
    drive_download(as_id(id_arq), path = caminho_temp, overwrite = TRUE)
    temp_df <- readxl::read_excel(caminho_temp)
  } else {
    cli_alert_warning("Formato não suportado ignorado: {nome_arq}")
    next
  }
  
  temp_df <- janitor::clean_names(temp_df)
  
  if ("agua_distribuicao" %in% colnames(temp_df)) {
    df_agua_rede <- temp_df
  } else if ("esgoto_distribuicao" %in% colnames(temp_df)) {
    df_agua_esgoto <- temp_df
  } else if ("pessoas_cad_unico" %in% colnames(temp_df) | grepl("cad_pessoas", nome_arq, ignore.case = TRUE)) { 
    df_cad_pessoas <- temp_df
  }
}

df_agua_long <- df_agua_rede %>%
  pivot_longer(
    cols = -c(codigo, unidade_territorial, uf, referencia),
    names_to = "nm_indicador_raw",
    values_to = "indicador",
    values_transform = as.character  # <-- Resolve o conflito de tipos na hora do empilhamento
  ) %>%
  mutate(
    ano = as.numeric(str_extract(referencia, "\\d{4}$")),
    nm_indicador = case_when(
      nm_indicador_raw == "agua_distribuicao"     ~ "Domicílios com Água de Rede",
      nm_indicador_raw == "agua_poco"             ~ "Domicílios com Água de Poço",
      nm_indicador_raw == "agua_cisterna"         ~ "Domicílios com Água de Cisterna",
      nm_indicador_raw == "agua_outros"           ~ "Domicílios com Água (Outros)",
      nm_indicador_raw == "agua_na"               ~ "Domicílios com Água (Não Informado)",
      nm_indicador_raw == "total_domicilios_agua" ~ "Total de Domicílios (Água)",
      nm_indicador_raw == "pct_agua_distribuicao" ~ "% Água de Rede",
      TRUE ~ nm_indicador_raw
    ),
    cod_municipio = as.character(codigo),
    mes_referencia = referencia
  ) %>%
  select(cod_municipio, nm_municipio = unidade_territorial, ano, nm_indicador, indicador, mes_referencia)

df_esgoto_long <- df_agua_esgoto %>%
  pivot_longer(
    cols = -c(codigo, unidade_territorial, uf, referencia),
    names_to = "nm_indicador_raw",
    values_to = "indicador",
    values_transform = as.character
  ) %>%
  mutate(
    ano = as.numeric(str_extract(referencia, "\\d{4}$")),
    nm_indicador = case_when(
      nm_indicador_raw == "esgoto_distribuicao"     ~ "Domicílios com Esgoto de Rede",
      nm_indicador_raw == "esgoto_fossa_septica"    ~ "Domicílios com Fossa Séptica",
      nm_indicador_raw == "esgoto_fossa_rudimentar" ~ "Domicílios com Fossa Rudimentar",
      nm_indicador_raw == "esgoto_vala"             ~ "Domicílios com Esgoto em Vala",
      nm_indicador_raw == "esgoto_rio_lago_mar"     ~ "Domicílios com Esgoto em Rio/Lago/Mar",
      nm_indicador_raw == "esgoto_outros"           ~ "Domicílios com Esgoto (Outros)",
      nm_indicador_raw == "esgoto_na"               ~ "Domicílios com Esgoto (Não Informado)",
      nm_indicador_raw == "total_domicilios_esgoto" ~ "Total de Domicílios (Esgoto)",
      nm_indicador_raw == "pct_esgoto_rede"         ~ "% Esgoto de Rede",
      TRUE ~ nm_indicador_raw
    ),
    cod_municipio = as.character(codigo),
    indicador = as.character(indicador), 
    mes_referencia = referencia
  ) %>%
  select(cod_municipio, nm_municipio = unidade_territorial, ano, nm_indicador, indicador, mes_referencia)

df_cad_pessoas_long <- df_cad_pessoas %>%
  pivot_longer(
    cols = -c(codigo, unidade_territorial, uf, referencia_cad_unico),
    names_to = "nm_indicador_raw",
    values_to = "indicador",
    values_transform = as.character
  ) %>%
  mutate(
    ano = as.numeric(str_extract(referencia_cad_unico, "\\d{4}$")),
    nm_indicador = case_when(
      nm_indicador_raw == "tx_pessoas_cad_unico" ~ "Tx. Pessoas no Cad Único",
      nm_indicador_raw == "pessoas"    ~ "Pessoas no Cad Único",
      TRUE ~ nm_indicador_raw
    ),
    # sigla_indicador = case_when(
    #   nm_indicador_raw == "tx_pessoas_cad_unico" ~ "tx_cad_pessoas",
    #   nm_indicador_raw == "pessoas_cad_unico"    ~ "cad_pessoas",
    #   TRUE ~ nm_indicador_raw
    # ),
    cod_municipio = as.character(codigo),
    indicador = as.character(indicador), 
    mes_referencia = referencia_cad_unico
  ) %>%
  select(cod_municipio, nm_municipio = unidade_territorial, ano, nm_indicador, indicador, mes_referencia)

df_vulnerabilidade_long <- bind_rows(
  df_agua_long        %>% mutate(mes_referencia = format(mes_referencia, "%m/%Y")), # ou as.character(mes_referencia)
  df_esgoto_long      %>% mutate(mes_referencia = format(mes_referencia, "%m/%Y")), # ajuste conforme o tipo dele
  df_cad_pessoas_long %>% mutate(mes_referencia = as.character(mes_referencia))
)

url_urb <- "https://docs.google.com/spreadsheets/d/1eoH5dTmx5xipoV_plL7jIPB5yvQNHx1rOqIk3_UZM9o/edit?gid=0#gid=0"
caminho_temp_urb <- tempfile(fileext = ".xlsx")

drive_download(file = googledrive::as_id(url_urb), path = caminho_temp_urb, overwrite = TRUE)

df_urbanizacao_long <- readxl::read_excel(caminho_temp_urb) %>% 
  mutate(
    mes_referencia = NA_character_, 
    ano = as.numeric(ano), 
    indicador = as.character(indicador)
  ) %>%
  select(-any_of("sigla_indicador"))

cli_alert_success("Vulnerabilidade e Urbanização processadas.")

## 5.10 IVCAD (Config YAML & Excel) ----
caminho_config_ivcad <- file.path(DIR_RAW_AURORA, "indicadores/ivcad/config.yml")
caminho_dados_ivcad  <- file.path(DIR_RAW_AURORA, "indicadores/ivcad/ivcad_municipios.xlsx")

if (file.exists(caminho_config_ivcad) && file.exists(caminho_dados_ivcad)) {
  config_ivcad <- read_yaml(caminho_config_ivcad)
  mes_ano_referencia_ivcad <- config_ivcad$indicador$mes_referencia
  ano_config_ivcad <- as.numeric(substr(mes_ano_referencia_ivcad, 4, 7))
  
  df_ivcad_long <- readxl::read_excel(caminho_dados_ivcad) %>%
    janitor::clean_names() %>%
    filter(str_starts(cod_ibge, "^26")) %>%
    select(
      cod_municipio = cod_ibge,
      nm_municipio  = municipio,
      ivcad, 
      nc, 
      dpi, 
      dca, 
      tqa, 
      dr, 
      ch
    ) %>%
    pivot_longer(
      cols = c(ivcad, nc, dpi, dca, tqa, dr, ch),
      names_to = "nm_indicador_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      ano            = ano_config_ivcad,
      mes_referencia = mes_ano_referencia_ivcad,
      cod_municipio  = as.character(cod_municipio),
      indicador      = as.character(indicador),
      nm_indicador   = case_when(
        nm_indicador_raw == "ivcad" ~ "Índice de Vulnerabilidade (IVCAD)",
        nm_indicador_raw == "nc"    ~ "Necessidade de Cuidados (NC)",
        nm_indicador_raw == "dpi"   ~ "Desenvolvimento na Primeira Infância (DPI)",
        nm_indicador_raw == "dca"   ~ "Desenvolvimento de Crianças e Adolescentes (DCA)",
        nm_indicador_raw == "tqa"   ~ "Trabalho e Qualificação de Adultos (TQA)",
        nm_indicador_raw == "dr"    ~ "Disponibilidade de Recursos (DR)",
        nm_indicador_raw == "ch"    ~ "Condições Habitacionais (CH)"
      )
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  cli_alert_success("IVCAD processado.")
} else {
  cli_alert_warning("Arquivos do IVCAD não encontrados em {.path {DIR_RAW_AURORA}}.")
  df_ivcad_long <- tibble()
}

## 5.11 Demografia Parquet ----
caminho_demografia <- file.path(DIR_RAW_AURORA, "indicadores/demografia/indicadores_demograficos_pe.parquet")

if (file.exists(caminho_demografia)) {
  df_demografia_long <- arrow::read_parquet(caminho_demografia) %>%
    mutate(
      cod_municipio  = as.character(locality_id),
      nm_municipio   = as.character(locality_name),
      ano            = as.numeric(ano),
      indicador      = as.character(valor),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  cli_alert_success("Demografia processada.")
} else {
  cli_alert_warning("Arquivo de demografia não encontrado: {.path {caminho_demografia}}")
  df_demografia_long <- tibble()
}

## 5.12 RAIS Emprego & Tecnologia ----
caminho_rais <- file.path(DIR_RAW_AURORA, "rais/df_rais_tecnologia.parquet")

if (file.exists(caminho_rais)) {
  df_rais_raw <- arrow::read_parquet(caminho_rais)
  
  df_rais_long <- df_rais_raw %>%
    filter(
      sigla_indicador %in% c(
        'sal_avg_sup', 'sal_avg_me_do', 'sal_avg_criativas', 'sal_avg_infocom',
        'sal_avg_alta_tec', 'sal_avg_agro', 'sal_avg_ind', 'sal_avg_serv',
        'estab_agro', 'pct_estab_agro', 'estab_ind', 'pct_estab_ind',
        'estab_serv', 'pct_estab_serv', 'pct_estab_infocom',
        'pct_estab_ind_criativas', 'pct_estab_alta_tec', 'pct_estab_me_do',
        'emp_agro', 'pct_emp_agro', 'emp_ind', 'pct_emp_ind',
        'emp_serv', 'pct_emp_serv', 'pct_emp_criativas', 'pct_emp_infocom',
        'pct_emp_alta_tec', 'pct_emp_me_do', 'pct_emp_me_do_ind',
        'pct_emp_me_do_infocom', 'pct_emp_me_do_criativas', 'pct_emp_me_do_alta_tec',
        'estab_alta_tec', 'emp_me_do'
      )
    ) %>%
    mutate(
      cod_municipio  = as.character(id_municipio),
      nm_municipio   = NA_character_,
      ano            = as.numeric(ano),
      indicador      = as.character(valor),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  df_cresc_hightec_long <- df_rais_raw %>%
    filter(sigla_indicador == "estab_alta_tec") %>%
    mutate(
      cod_municipio = as.character(id_municipio),
      ano           = as.numeric(ano),
      valor_num     = suppressWarnings(as.numeric(valor))
    ) %>%
    filter(!is.na(valor_num), !is.na(ano)) %>%
    group_by(cod_municipio) %>%
    filter(ano %in% c(max(ano), max(ano) - 3)) %>%
    arrange(cod_municipio, ano) %>%
    filter(n() == 2) %>%
    summarise(
      ano            = max(ano),
      val_t3         = first(valor_num),
      val_t          = last(valor_num),
      val_arc        = ifelse(
        (val_t + val_t3) == 0, 0,
        ((val_t - val_t3) / ((val_t + val_t3) / 2)) * 100
      ),
      .groups        = "drop"
    ) %>%
    mutate(
      nm_municipio   = NA_character_,
      nm_indicador   = "Crescimento Trienal de Empresas High-Tech (%)",
      indicador      = as.character(round(val_arc, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("RAIS Emprego e Tecnologia processados.")
} else {
  cli_alert_warning("Arquivo RAIS não encontrado: {.path {caminho_rais}}")
  df_rais_long <- tibble()
  df_cresc_hightec_long <- tibble()
}

## 5.13 Comércio Exterior ----
caminho_comex <- file.path(DIR_RAW_AURORA, "comex/df_comex_long.parquet")

if (file.exists(caminho_comex)) {
  df_comex_long <- arrow::read_parquet(caminho_comex) %>%
    mutate(
      cod_municipio  = as.character(cod_municipio),
      nm_municipio   = as.character(nm_municipio),
      ano            = as.numeric(ano),
      indicador      = as.character(indicador),
      mes_referencia = as.character(mes_referencia)
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  cli_alert_success("Comércio Exterior processado.")
} else {
  cli_alert_warning("Arquivo Comex não encontrado: {.path {caminho_comex}}")
  df_comex_long <- tibble()
}

## 5.14 Conectividade (Anatel) ----
caminho_anatel <- file.path(DIR_RAW_AURORA, "anatel/df_anatel_ibc_long.parquet")

if (file.exists(caminho_anatel)) {
  df_anatel_long <- arrow::read_parquet(caminho_anatel) %>%
    mutate(
      cod_municipio  = as.character(cod_municipio),
      nm_municipio   = as.character(nm_municipio),
      ano            = as.numeric(ano),
      indicador      = as.character(indicador),
      mes_referencia = as.character(mes_referencia)
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  cli_alert_success("Conectividade Anatel processada.")
} else {
  cli_alert_warning("Arquivo Anatel não encontrado: {.path {caminho_anatel}}")
  df_anatel_long <- tibble()
}

## 5.15 Agropecuária: PAM, PPM e Crédito Rural (SICOR) ----
caminho_pam     <- file.path(dir_parquet_out, "pam_agricultura.parquet")
caminho_ppm_pec <- file.path(dir_parquet_out, "ppm_pecuaria.parquet")
caminho_ppm_aqu <- file.path(dir_parquet_out, "ppm_aquicultura.parquet")
caminho_sicor   <- file.path(dir_parquet_out, "credito_rural_sicor.parquet")

lista_agro_dfs <- list()

# A. Produção Agrícola Municipal (PAM)
if (file.exists(caminho_pam)) {
  df_pam_proc <- arrow::read_parquet(caminho_pam) %>%
    filter(!is.na(ibge7), str_starts(as.character(ibge7), "26")) %>%
    mutate(
      cod_municipio  = as.character(ibge7),
      nm_municipio   = as.character(unidade_geografica),
      ano            = as.numeric(ano),
      agri_valor_producao = as.numeric(valor_producao_reais),
      area_colh      = as.numeric(area_colhida_ha),
      area_plan      = as.numeric(area_plantada_ha),
      rend_ha        = ifelse(
        !is.na(rendimento_economico_ha) & rendimento_economico_ha > 0,
        as.numeric(rendimento_economico_ha),
        ifelse(!is.na(area_colh) & area_colh > 0, agri_valor_producao / area_colh, NA_real_)
      )
    ) %>%
    select(cod_municipio, nm_municipio, ano, agri_valor_producao, area_colh, area_plan, rend_ha) %>%
    pivot_longer(
      cols = c(agri_valor_producao, area_colh, area_plan, rend_ha),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "agri_valor_producao" ~ "Valor da Produção Agrícola (R$)",
        ind_raw == "area_colh"      ~ "Área Agrícola Colhida (ha)",
        ind_raw == "area_plan"      ~ "Área Agrícola Plantada (ha)",
        ind_raw == "rend_ha"        ~ "Rendimento Econômico Agrícola (R$/ha)"
      ),
      indicador      = as.character(round(indicador, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  lista_agro_dfs[["pam"]] <- df_pam_proc
  cli_alert_success("PAM (Lavouras) processada.")
} else {
  cli_alert_warning("Arquivo PAM não encontrado: {.path {caminho_pam}}")
}

# B. Pecuária Municipal (PPM - Efetivo de Rebanhos e Origem Animal)
if (file.exists(caminho_ppm_pec)) {
  df_ppm_pec_proc <- arrow::read_parquet(caminho_ppm_pec) %>%
    filter(!is.na(ibge7), str_starts(as.character(ibge7), "26")) %>%
    mutate(
      cod_municipio = as.character(ibge7),
      nm_municipio  = as.character(unidade_geografica),
      ano           = as.numeric(ano)
    ) %>%
    group_by(cod_municipio, nm_municipio, ano) %>%
    summarise(
      ppm_rebanho_total = sum(as.numeric(quantidade[str_detect(categoria_agro, "Rebanho")]), na.rm = TRUE),
      ppm_valor_origem  = sum(as.numeric(valor_reais[str_detect(categoria_agro, "Origem")]), na.rm = TRUE),
      .groups = "drop"
    ) %>%
    pivot_longer(
      cols = c(ppm_rebanho_total, ppm_valor_origem),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "ppm_rebanho_total" ~ "Efetivo Total dos Rebanhos (Cabeças)",
        ind_raw == "ppm_valor_origem"  ~ "Valor da Produção de Origem Animal (R$)"
      ),
      indicador      = as.character(round(indicador, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  lista_agro_dfs[["ppm_pec"]] <- df_ppm_pec_proc
  cli_alert_success("PPM (Pecuária) processada.")
} else {
  cli_alert_warning("Arquivo PPM Pecuária não encontrado: {.path {caminho_ppm_pec}}")
}

# C. Aquicultura Municipal (PPM)
if (file.exists(caminho_ppm_aqu)) {
  df_ppm_aqu_proc <- arrow::read_parquet(caminho_ppm_aqu) %>%
    filter(!is.na(ibge7), str_starts(as.character(ibge7), "26")) %>%
    mutate(
      cod_municipio = as.character(ibge7),
      nm_municipio  = as.character(unidade_geografica),
      ano           = as.numeric(ano)
    ) %>%
    group_by(cod_municipio, nm_municipio, ano) %>%
    summarise(
      aqui_qtd_kg = sum(as.numeric(quantidade_produzida), na.rm = TRUE),
      aqui_valor  = sum(as.numeric(valor_producao_reais), na.rm = TRUE),
      .groups = "drop"
    ) %>%
    pivot_longer(
      cols = c(aqui_qtd_kg, aqui_valor),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "aqui_qtd_kg" ~ "Produção da Aquicultura (kg)",
        ind_raw == "ppm_aquicultura_valor"  ~ "Valor da Produção da Aquicultura (R$)"
      ),
      indicador      = as.character(round(indicador, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  lista_agro_dfs[["ppm_aqu"]] <- df_ppm_aqu_proc
  cli_alert_success("PPM (Aquicultura) processada.")
} else {
  cli_alert_warning("Arquivo PPM Aquicultura não encontrado: {.path {caminho_ppm_aqu}}")
}

# D. Crédito Rural (SICOR / Bacen)
if (file.exists(caminho_sicor)) {
  df_sicor_proc <- arrow::read_parquet(caminho_sicor) %>%
    filter(!is.na(ibge7), str_starts(as.character(ibge7), "26")) %>%
    mutate(
      cod_municipio  = as.character(ibge7),
      nm_municipio   = str_to_title(as.character(municipio)),
      ano            = as.numeric(ano),
      credito_valor  = as.numeric(valor_total_financiado),
      cred_contratos = as.numeric(qtd_operacoes),
      cred_custeio   = if ("valor_custeio" %in% names(.)) as.numeric(valor_custeio) else NA_real_,
      cred_invest    = if ("valor_investimento" %in% names(.)) as.numeric(valor_investimento) else NA_real_,
      cred_comerc    = if ("valor_comercializacao" %in% names(.)) as.numeric(valor_comercializacao) else NA_real_,
      cred_indust    = if ("valor_industrializacao" %in% names(.)) as.numeric(valor_industrializacao) else NA_real_
    ) %>%
    select(cod_municipio, nm_municipio, ano, credito_valor, cred_contratos, cred_custeio, cred_invest) %>%
    pivot_longer(
      cols = c(credito_valor, cred_contratos, cred_custeio, cred_invest),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    filter(!is.na(indicador)) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "credito_valor"     ~ "Crédito Rural Total - SICOR (R$)",
        ind_raw == "cred_contratos" ~ "Contratos de Crédito Rural - SICOR (Qtd.)",
        ind_raw == "cred_custeio"   ~ "Crédito Rural - Custeio (R$)",
        ind_raw == "cred_invest"    ~ "Crédito Rural - Investimento (R$)",
        ind_raw == "cred_comerc"    ~ "Crédito Rural - Comercialização (R$)",
        ind_raw == "cred_indust"    ~ "Crédito Rural - Industrialização (R$)"
        ),
      indicador      = as.character(round(indicador, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  lista_agro_dfs[["sicor"]] <- df_sicor_proc
  cli_alert_success("Crédito Rural (SICOR) processado.")
} else {
  cli_alert_warning("Arquivo SICOR não encontrado: {.path {caminho_sicor}}")
}

df_agro_long <- bind_rows(lista_agro_dfs)

## 5.16 Caracterização Municipal (TSE 2024, Censo 2022, Gini e Aniversários) ----
caminho_carac_tse <- file.path(dir_parquet_out, "df_caracterizacao_ibge_tse.parquet")

if (file.exists(caminho_carac_tse)) {
  df_carac_ibge_tse_long <- arrow::read_parquet(caminho_carac_tse) %>%
    mutate(
      cod_municipio  = as.character(cod_municipio),
      nm_municipio   = as.character(nm_municipio),
      ano            = as.numeric(ano),
      nm_indicador   = as.character(nm_indicador),
      indicador      = as.character(indicador),
      mes_referencia = as.character(mes_referencia)
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("Caracterização Municipal (TSE/IBGE/Gini) processada ({nrow(df_carac_ibge_tse_long)} registros).")
} else {
  cli_alert_warning("Arquivo de Caracterização IBGE/TSE não encontrado: {.path {caminho_carac_tse}}")
  df_carac_ibge_tse_long <- tibble()
}

## 5.17 Programas Sociais Estaduais (Mães de Pernambuco e Chapéu de Palha) ----
# Função auxiliar para garantir o exato nm_indicador cadastrado no dicionário
obter_nm_indicador_dic <- function(sigla, fallback) {
  if ("sigla_indicador" %in% names(lista_de_indicadores) && "nm_indicador" %in% names(lista_de_indicadores)) {
    res <- lista_de_indicadores %>%
      filter(sigla_indicador == sigla) %>%
      pull(nm_indicador) %>%
      first()
    if (!is.na(res) && nzchar(res)) return(as.character(res))
  }
  return(fallback)
}

# Resolução dinâmica dos caminhos JSON (padrão Aurora + fallback local)
dir_json_raw <- if (dir.exists(file.path(DIR_RAW_AURORA, "json"))) {
  file.path(DIR_RAW_AURORA, "json")
} else if (dir.exists(file.path(DIR_OUT_AURORA, "json"))) {
  file.path(DIR_OUT_AURORA, "json")
} else {
  "C:/dados/aurora/json"
}

caminho_maes <- file.path(dir_json_raw, "df_maes.json")
caminho_pcp  <- file.path(dir_json_raw, "df_pcp.json")

# A. Mães de Pernambuco
if (file.exists(caminho_maes)) {
  nm_inv_maes <- obter_nm_indicador_dic("investimento_maes_pe", "Investimento Mães de Pernambuco (R$)")
  nm_tot_maes <- obter_nm_indicador_dic("total_maes_pe", "Total de Beneficiárias - Mães de Pernambuco")
  
  df_maes_long <- jsonlite::fromJSON(caminho_maes) %>%
    as_tibble() %>%
    janitor::clean_names() %>%
    filter(!is.na(ibge7), str_starts(as.character(ibge7), "26")) %>%
    mutate(
      cod_municipio  = as.character(ibge7),
      nm_municipio   = as.character(municipio),
      ano            = as.numeric(substr(as.character(data_registro), 1, 4)),
      mes_referencia = format(as.Date(data_registro), "%m/%Y"),
      inv_maes       = as.numeric(valor_pago),
      tot_maes       = as.numeric(qtd_beneficiarias_pagas)
    ) %>%
    select(cod_municipio, nm_municipio, ano, mes_referencia, inv_maes, tot_maes) %>%
    pivot_longer(
      cols = c(inv_maes, tot_maes),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "inv_maes" ~ nm_inv_maes,
        ind_raw == "tot_maes" ~ nm_tot_maes
      ),
      indicador = as.character(round(indicador, 2))
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("Mães de Pernambuco processado ({nrow(df_maes_long)} registros).")
} else {
  cli_alert_warning("Arquivo Mães de Pernambuco não encontrado: {.path {caminho_maes}}")
  df_maes_long <- tibble()
}

# B. Chapéu de Palha
if (file.exists(caminho_pcp)) {
  nm_inv_pcp <- obter_nm_indicador_dic("investimento_chapeu", "Investimento Chapéu de Palha (R$)")
  nm_tot_pcp <- obter_nm_indicador_dic("total_chapeu_palha", "Total de Beneficiários - Chapéu de Palha")
  
  df_pcp_raw <- jsonlite::fromJSON(caminho_pcp) %>%
    as_tibble() %>%
    janitor::clean_names()
  
  # Extrai ano caso exista coluna de data/ano no JSON; caso contrário usa o ano corrente
  ano_pcp <- if ("ano" %in% names(df_pcp_raw)) {
    as.numeric(df_pcp_raw$ano)
  } else if ("data_registro" %in% names(df_pcp_raw)) {
    as.numeric(substr(as.character(df_pcp_raw$data_registro), 1, 4))
  } else {
    as.numeric(format(Sys.Date(), "%Y"))
  }
  
  df_pcp_long <- df_pcp_raw %>%
    mutate(
      cod_municipio = as.character(coalesce(as.character(cod_ibge), as.character(ibge7))),
      nm_municipio  = as.character(municipio),
      ano           = ano_pcp
    ) %>%
    filter(!is.na(cod_municipio), str_starts(cod_municipio, "26")) %>%
    # Consolida os diferentes segmentos (Fruticultura, Pesca, etc.) no nível municipal
    group_by(cod_municipio, nm_municipio, ano) %>%
    summarise(
      inv_pcp = sum(as.numeric(valor_pago_no_municipio), na.rm = TRUE),
      tot_pcp = sum(as.numeric(numero_de_beneficiarios), na.rm = TRUE),
      .groups = "drop"
    ) %>%
    pivot_longer(
      cols = c(inv_pcp, tot_pcp),
      names_to = "ind_raw",
      values_to = "indicador"
    ) %>%
    mutate(
      nm_indicador = case_when(
        ind_raw == "inv_pcp" ~ nm_inv_pcp,
        ind_raw == "tot_pcp" ~ nm_tot_pcp
      ),
      indicador      = as.character(round(indicador, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("Chapéu de Palha processado ({nrow(df_pcp_long)} registros).")
} else {
  cli_alert_warning("Arquivo Chapéu de Palha não encontrado: {.path {caminho_pcp}}")
  df_pcp_long <- tibble()
}

## 5.18 Cozinhas Comunitárias ----
caminho_cozinhas <- file.path(dir_json_raw, "df_cozinhas.json")

if (file.exists(caminho_cozinhas)) {
  nm_qtd_cozinhas <- obter_nm_indicador_dic(
    "total_cozinhas",
    "Cozinhas Comunitárias"
  )
  
  df_cozinhas_raw <- jsonlite::fromJSON(caminho_cozinhas) %>%
    as_tibble() %>%
    janitor::clean_names() %>%
    mutate(
      cod_municipio        = substr(str_remove_all(str_trim(as.character(cod_ibge)), "\\D"), 1, 6),
      status_funcionamento = str_trim(as.character(status_funcionamento))
    ) %>%
    filter(
      !is.na(cod_municipio),
      str_starts(cod_municipio, "26")
      #str_to_lower(status_funcionamento) == "implantado em funcionamento"
    )
  
  # Consolida por município garantindo 0 para municípios sem equipamento
  df_cozinhas_long <- df_rd_pe %>%
    distinct(cod_municipio, nm_municipio = nm_municipio_oficial) %>%
    left_join(
      df_cozinhas_raw %>%
        count(cod_municipio, name = "qtd_cozinhas"),
      by = "cod_municipio"
    ) %>%
    mutate(
      qtd_cozinhas   = coalesce(qtd_cozinhas, 0L),
      ano            = as.numeric(format(Sys.Date(), "%Y")),
      nm_indicador   = nm_qtd_cozinhas,
      indicador      = as.character(qtd_cozinhas),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("Cozinhas Comunitárias processadas ({nrow(df_cozinhas_long)} municípios).")
} else {
  cli_alert_warning("Arquivo Cozinhas Comunitárias não encontrado: {.path {caminho_cozinhas}}")
  df_cozinhas_long <- tibble()
}

## 5.19 Cofinanciamento Estadual - PPCOF (Executado / Pago) ----
caminho_cofin <- file.path(dir_json_raw, "ppcof_co_financiamento.json")

if (file.exists(caminho_cofin)) {
  nm_inv_cofin <- obter_nm_indicador_dic(
    "total_cofinanciamento",
    "Cofinanciamento Social"
  )
  
  # Função auxiliar para normalizar nomes de municípios no cruzamento
  norm_mun <- function(x) {
    x %>%
      as.character() %>%
      str_trim() %>%
      str_to_upper() %>%
      iconv(from = "UTF-8", to = "ASCII//TRANSLIT") %>%
      str_replace_all("[^A-Z0-9 ]", "") %>%
      str_squish()
  }
  
  # Tabela de referência IBGE a partir de df_rd_pe
  ref_mun_pe <- df_rd_pe %>%
    distinct(cod_municipio, nm_municipio = nm_municipio_oficial) %>%
    mutate(mun_chave = norm_mun(nm_municipio))
  
  df_cofin_raw <- jsonlite::fromJSON(caminho_cofin) %>%
    as_tibble() %>%
    janitor::clean_names() %>%
    mutate(
      mun_chave     = norm_mun(municipio),
      ano           = as.numeric(ano_competencia),
      val_pago_num  = suppressWarnings(as.numeric(valor_pago)),
      val_valid_num = suppressWarnings(as.numeric(valor_validado)),
      perc_pago_num = suppressWarnings(as.numeric(percentual_pago))
    ) %>%
    # Considera apenas registros com execução financeira efetiva (valor_pago > 0)
    filter(!is.na(ano), !is.na(val_pago_num), val_pago_num > 0) %>%
    left_join(ref_mun_pe %>% select(cod_municipio, mun_chave), by = "mun_chave") %>%
    filter(!is.na(cod_municipio), str_starts(cod_municipio, "26")) %>%
    group_by(cod_municipio, ano) %>%
    summarise(
      val_cofin = sum(val_valid_num, na.rm = TRUE),
      .groups = "drop"
    )
  
  # Garante os 185 municípios para cada ano de competência presente na base
  anos_cofin <- sort(unique(df_cofin_raw$ano))
  
  df_cofin_long <- tidyr::crossing(
    ref_mun_pe %>% select(cod_municipio, nm_municipio),
    ano = anos_cofin
  ) %>%
    left_join(df_cofin_raw, by = c("cod_municipio", "ano")) %>%
    mutate(
      val_cofin      = coalesce(val_cofin, 0),
      nm_indicador   = nm_inv_cofin,
      indicador      = as.character(round(val_cofin, 2)),
      mes_referencia = NA_character_
    ) %>%
    select(cod_municipio, nm_municipio, ano, nm_indicador, indicador, mes_referencia)
  
  cli_alert_success("Cofinanciamento (PPCOF) processado ({nrow(df_cofin_long)} registros em {length(anos_cofin)} ano(s)).")
} else {
  cli_alert_warning("Arquivo Cofinanciamento não encontrado: {.path {caminho_cofin}}")
  df_cofin_long <- tibble()
}
# ------------------------------------------------------------------------------
## 6. EMPILHAMENTO E ENRIQUECIMENTO METADADOS
# ------------------------------------------------------------------------------

df_indicadores_empilhados <- bind_rows(
  df_idhm_long, 
  df_pib_pcap_long, 
  df_pib_total_long,
  df_capag_long,
  df_vab_long,
  df_seguranca_long,
  df_educacao_long,
  df_abrinq_long,
  df_saude_long,
  df_vulnerabilidade_long,
  df_urbanizacao_long,
  df_ivcad_long,
  df_demografia_long,
  df_rais_long,
  df_cresc_hightec_long,
  df_comex_long,
  df_anatel_long,
  df_agro_long,
  df_carac_ibge_tse_long,
  df_maes_long,
  df_pcp_long,
  df_cozinhas_long
) %>%
  mutate(
    # Limpa espaços/pontos e garante sempre os 6 primeiros dígitos
    cod_municipio = substr(str_remove_all(str_trim(as.character(cod_municipio)), "\\D"), 1, 6)
  ) %>%
  left_join(
    lista_de_indicadores %>% distinct(nm_indicador, .keep_all = TRUE),
    by = "nm_indicador"
  ) %>%
  filter(!is.na(indicador)) %>%
  mutate(
    # Converte para numérico silenciosamente apenas para cálculos condicionais
    val_num = suppressWarnings(as.numeric(indicador)),
    indicador = case_when(
      tipo == "percentual" & !is.na(val_num) & val_num > 0 & val_num <= 1 ~ as.character(val_num * 100),
      sigla_indicador %in% c("pib_pct", "pct_agua_rede", "pct_esgoto_rede") & !is.na(val_num) ~ as.character(round(val_num, 2)),
      TRUE ~ indicador
    )
  ) %>%
  select(-val_num) %>%
  left_join(
    df_rd_pe %>%
      mutate(cod_municipio = substr(str_remove_all(str_trim(as.character(cod_municipio)), "\\D"), 1, 6)) %>%
      distinct(cod_municipio, .keep_all = TRUE),
    by = "cod_municipio"
  ) %>%
  select(
    rd,
    cod_municipio,
    nm_municipio,
    ano,
    nm_indicador,
    nm_fantasia,
    indicador,
    mes_referencia,
    sigla_indicador,
    grupo,
    tipo,
    polaridade,
    fonte,
    hiperlink,
    everything()
  ) 

cli_alert_success("Indicadores consolidados: {nrow(df_indicadores_empilhados)} registros totais.")

# ------------------------------------------------------------------------------
# 7. CÁLCULO DE RANKINGS E ESTRUTURAÇÃO FINAL
# ------------------------------------------------------------------------------
df_indicadores_final <- df_indicadores_empilhados %>%
  mutate(
    cod_ibge = cod_municipio,
    ibge6    = substr(as.character(cod_municipio), 1, 6)
  ) %>%
  group_by(sigla_indicador, ano) %>%
  mutate(
    val_num_temp = suppressWarnings(as.numeric(indicador)),
    rank_pe      = ifelse(is.na(val_num_temp), NA_integer_, min_rank(desc(val_num_temp)))
  ) %>%
  select(-val_num_temp) %>%
  ungroup()

cli_alert_success("Rankings estaduais calculados com sucesso.")

# ------------------------------------------------------------------------------
# 8. EXPORTAÇÃO LOCAL (RDS & PARQUET)
# ------------------------------------------------------------------------------

# --- 8.1 RDS ---
caminho_rds_out <- file.path(DIR_OUT_AURORA, "df_indicadores_empilhados.rds")
readr::write_rds(df_indicadores_empilhados, caminho_rds_out)
readr::write_rds(df_indicadores_final, file.path(DIR_OUT_AURORA, "df_indicadores_final.rds"))

# Cópia defensiva em raw/ibge
readr::write_rds(df_indicadores_empilhados, file.path(dir_raw_ibge, "df_indicadores_empilhados.rds"))
cli_alert_success("Bases RDS salvas em {.path {DIR_OUT_AURORA}}.")

# --- 8.2 Parquet Oficial dos Apps (Tabela Fato Enxuta - sem textos longos repetidos) ---
cols_descritivas_redundantes <- c(
  "formula_katex", "interpretacao", "impacto_planejamento",
  "direcao_desejavel", "limiar_corte", "hiperlink", "hiperlink2",
  "coleta", "nm_municipio_oficial", "nm_fantasia", "grupo",
  "subdimensao", "eixo", "natureza"
)

df_indicadores_parquet <- df_indicadores_final %>%
  select(-any_of(cols_descritivas_redundantes))

caminho_parquet_out <- file.path(dir_parquet_out, "df_indicadores.parquet")
arrow::write_parquet(
  df_indicadores_parquet,
  caminho_parquet_out, 
  compression = "snappy"
)

# Cópia defensiva em raw/indicadores
arrow::write_parquet(
  df_indicadores_parquet,
  file.path(dir_raw_indicadores, "df_indicadores.parquet"), 
  compression = "snappy"
)
cli_alert_success("Arquivo Parquet oficial enxuto salvo em {.path {caminho_parquet_out}} ({ncol(df_indicadores_parquet)} colunas).")

cli_alert_success("Processamento de etl_caracter_mun.R concluído com sucesso!")


# --- 8.3 Metadados JSON (Para Frontend / Go) ---
cli_alert_info("Gerando dicionário JSON de metadados dos municípios...")

# Normaliza possíveis variações nos nomes das colunas da aba "Municípios"
meta_mun_normalizado <- lista_de_indicadores %>%
  rename_with(~ case_when(
    . == "direcao_desejave"     ~ "direcao_desejavel",
    . == "limpacto_planeamento" ~ "impacto_planejamento",
    TRUE ~ .
  ))

cols_esperadas_mun <- c(
  "sigla_indicador", "nm_indicador", "nm_fantasia",
  "fonte", "hiperlink", "hiperlink2", "coleta", "grupo", "eixo", "tipo", "polaridade", "clp",
  "subdimensao", "natureza", "formula_katex",
  "interpretacao", "limiar_corte", "direcao_desejavel", "impacto_planejamento"
)

for (col in cols_esperadas_mun) {
  if (!col %in% names(meta_mun_normalizado)) {
    meta_mun_normalizado[[col]] <- NA_character_
  }
}

df_meta_mun_limpo <- meta_mun_normalizado %>%
  filter(!is.na(sigla_indicador) | !is.na(nm_indicador)) %>%
  mutate(across(all_of(cols_esperadas_mun), ~ na_if(str_trim(as.character(.)), ""))) %>%
  mutate(cd_indicador = coalesce(sigla_indicador, nm_indicador), .before = 1) %>%
  distinct(cd_indicador, .keep_all = TRUE)

# Exporta também tabela tabular única por indicador em Parquet (metadados)
caminho_meta_parquet <- file.path(dir_parquet_out, "metadados_indicadores_mun.parquet")
arrow::write_parquet(df_meta_mun_limpo, caminho_meta_parquet, compression = "snappy")
cli_alert_success("Metadados Parquet dos municípios salvos em {.path {caminho_meta_parquet}} ({nrow(df_meta_mun_limpo)} indicadores).")

lista_metadados_mun <- list()

for (i in seq_len(nrow(df_meta_mun_limpo))) {
  row <- df_meta_mun_limpo[i, ]
  
  # Sub-objeto referencia_analise (mantém compatibilidade com o modal unificado #modalMetadado)
  ref_analise <- list(
    interpretacao        = row$interpretacao,
    limiar_corte         = row$limiar_corte,
    direcao_desejavel    = row$direcao_desejavel,
    impacto_planejamento = row$impacto_planejamento
  ) %>%
    purrr::discard(is.na)
  
  # Objeto principal com todos os metadados
  item_meta <- list(
    cd_indicador       = row$cd_indicador,
    sigla_indicador    = row$sigla_indicador,
    nm_indicador       = row$nm_indicador,
    nm_fantasia        = row$nm_fantasia,
    eixo               = row$eixo,
    grupo              = row$grupo,
    subdimensao        = row$subdimensao,
    tipo               = row$tipo,
    natureza           = row$natureza,
    polaridade         = row$polaridade,
    clp                = row$clp,
    fonte              = row$fonte,
    hiperlink          = row$hiperlink,
    hiperlink2         = row$hiperlink2,
    coleta             = row$coleta,
    formula_katex      = row$formula_katex,
    referencia_analise = ref_analise
  ) %>%
    purrr::discard(~ is.null(.) || (length(.) == 1 && is.na(.)))
  
  # 1. Indexa pela sigla (ex: "idhm", "pib_pcap")
  if (!is.na(row$sigla_indicador)) {
    lista_metadados_mun[[row$sigla_indicador]] <- item_meta
  }
  
  # 2. Indexa pelo nome oficial (ex: "IDHM", "PIB per capita")
  if (!is.na(row$nm_indicador) && (is.na(row$sigla_indicador) || row$nm_indicador != row$sigla_indicador)) {
    lista_metadados_mun[[row$nm_indicador]] <- item_meta
  }
  
  # 3. Indexa pelo nome fantasia, caso exista e seja distinto
  if (!is.na(row$nm_fantasia) &&
      (is.na(row$sigla_indicador) || row$nm_fantasia != row$sigla_indicador) &&
      (is.na(row$nm_indicador)    || row$nm_fantasia != row$nm_indicador)) {
    lista_metadados_mun[[row$nm_fantasia]] <- item_meta
  }
}

caminho_json_mun <- file.path(DIR_OUT_AURORA, "json", "metadados_indicadores_mun.json")
dir.create(dirname(caminho_json_mun), recursive = TRUE, showWarnings = FALSE)

jsonlite::write_json(
  x          = lista_metadados_mun,
  path       = caminho_json_mun,
  auto_unbox = TRUE,
  pretty     = TRUE
)

cli_alert_success("Metadados JSON dos municípios salvos em {.path {caminho_json_mun}}.")

# # Exportação para Google Sheets ----
# cli::cli_alert_info("Iniciando exportação para o Google Sheets...")
# 
# # 1. Autenticação via Service Account (padrão DIR_RAW_AURORA)
# google_token_path <- file.path(DIR_RAW_AURORA, "r-sheets-hugo-5cbf046d3e22.json")
# 
# if (file.exists(google_token_path)) {
#   googlesheets4::gs4_auth(path = google_token_path)
# } else {
#   cli::cli_warn("Token JSON não encontrado em {.path {google_token_path}}. Tentando autenticação padrão...")
#   googlesheets4::gs4_auth()
# }
# 
# # 2. ID da Planilha de destino
# sheet_id_destino <- "1swgMg9_KGHltyCoufQS5eaQXwePtfq-20fIX3eyhugc"
# 
# # 3. Escrita da base consolidada na primeira aba (gid = 0)
# googlesheets4::sheet_write(
#   data  = df_indicadores_final,
#   ss    = sheet_id_destino,
#   sheet = 1
# )
# 
# cli::cli_alert_success("Base {.val df_indicadores_ufs} exportada com sucesso para o Google Sheets!")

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
