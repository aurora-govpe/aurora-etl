# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# SCRIPT: etl_demografia_rd.R
# Objetivo: Processamento das coortes demográficas de PE agregadas por
#           Região de Desenvolvimento (12 RDs) e cálculo exato dos índices.
# ==============================================================================

library(arrow)
library(dplyr)
library(stringr)
library(tidyr)

# ------------------------------------------------------------------------------
# 1. RESOLUÇÃO DE DIRETÓRIOS E AMBIENTE
# ------------------------------------------------------------------------------
is_linux <- Sys.info()[["sysname"]] == "Linux"
if (is_linux) {
  Sys.setlocale(locale = "pt_BR.utf8")
}

if (file.exists("R/paths.R")) {
  source("R/paths.R")
} else if (file.exists("paths.R")) {
  source("paths.R")
} else if (file.exists("../paths.R")) {
  source("../paths.R")
} else if (file.exists("etl/paths.R")) {
  source("etl/paths.R")
}

if (!exists("DIR_ETL"))        DIR_ETL        <- getwd()
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- file.path(DIR_ETL, "data")
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- file.path(DIR_ETL, "data")

# ------------------------------------------------------------------------------
# 2. DICIONÁRIO TERRITORIAL: MUNICÍPIOS (185) -> RDs (12)
# ------------------------------------------------------------------------------
# 2. Faz o join pelo nome oficial para garantir 100% de precisão nos códigos
de_para_ibge <- readxl::read_xlsx(file.path(DIR_RAW_AURORA, "traducao.xlsx")) %>%
  mutate(cod_municipio = substr(str_trim(as.character(codibge)), 1, 6), 
         nm_municipio_oficial = ppv_municipio, 
         rd = regiao_desenvolvimento) %>%
  select(cod_municipio, nm_municipio_oficial, rd)
# ------------------------------------------------------------------------------
# 3. CARGA E PROCESSAMENTO REGIONAL DAS COORTES
# ------------------------------------------------------------------------------
painel_demografico <- read_parquet(
  file.path(DIR_RAW_AURORA, "indicadores/demografia/painel_demografico_pe.parquet")
)

painel_demografico %>% View()

ano_atual <- as.numeric(format(Sys.Date(), "%Y"))

indicadores_rd_wide <- painel_demografico %>%
  filter(as.numeric(ano) <= ano_atual) %>%
  mutate(ibge6 = substr(str_remove(str_trim(as.character(locality_id)), "\\.0$"), 1, 6)) %>%
  inner_join(df_depara_rd %>% select(ibge6, cod_rd, nm_rd), by = "ibge6") %>%
  group_by(cod_rd, nm_rd, ano) %>%
  summarise(
    pop_total   = sum(pop_projetada_calib, na.rm = TRUE),
    pop_0_14    = sum(pop_projetada_calib[coorte %in% c("0 a 4 anos", "5 a 9 anos", "10 a 14 anos")], na.rm = TRUE),
    pop_15_64   = sum(pop_projetada_calib[coorte %in% c("15 a 19 anos", "20 a 24 anos", "25 a 29 anos", 
                                                        "30 a 34 anos", "35 a 39 anos", "40 a 44 anos", 
                                                        "45 a 49 anos", "50 a 54 anos", "55 a 59 anos", "60 a 64 anos")], na.rm = TRUE),
    pop_65_mais = sum(pop_projetada_calib[str_detect(coorte, "65|70|75|80|85|90|95|100")], na.rm = TRUE),
    pop_60_mais = sum(pop_projetada_calib[str_detect(coorte, "60|65|70|75|80|85|90|95|100")], na.rm = TRUE),
    pop_80_mais = sum(pop_projetada_calib[str_detect(coorte, "80|85|90|95|100")], na.rm = TRUE),
    pop_15_24   = sum(pop_projetada_calib[coorte %in% c("15 a 19 anos", "20 a 24 anos")], na.rm = TRUE),
    pop_20_29   = sum(pop_projetada_calib[coorte %in% c("20 a 24 anos", "25 a 29 anos")], na.rm = TRUE),
    pop_50_59   = sum(pop_projetada_calib[coorte %in% c("50 a 54 anos", "55 a 59 anos")], na.rm = TRUE),
    pop_55_64   = sum(pop_projetada_calib[coorte %in% c("55 a 59 anos", "60 a 64 anos")], na.rm = TRUE),
    pop_15_29   = sum(pop_projetada_calib[coorte %in% c("15 a 19 anos", "20 a 24 anos", "25 a 29 anos")], na.rm = TRUE),
    .groups = "drop"
  ) %>%
  mutate(
    # Subdimensão 1.1: Estrutura Etária & Dependência
    rd_pop             = ((pop_0_14 + pop_65_mais) / pop_15_64) * 100,
    rd_jovem           = (pop_0_14 / pop_15_64) * 100,
    rd_idosa           = (pop_65_mais / pop_15_64) * 100,
    pct_pia            = (pop_15_64 / pop_total) * 100,
    # Subdimensão 1.2: Envelhecimento Populacional
    ind_envelhecimento = (pop_60_mais / pop_0_14) * 100,
    pct_longevidade    = (pop_80_mais / pop_60_mais) * 100,
    ind_ir_pia         = (pop_20_29 / pop_50_59) * 100,
    # Subdimensão 1.5: Dinâmica da Juventude
    ind_renov_trabalho = (pop_15_24 / pop_55_64) * 100,
    pct_jovem          = (pop_15_29 / pop_total) * 100
  )

indicadores_demograficos_rd_pe <- indicadores_rd_wide %>%
  select(
    cod_rd, nm_rd, ano,
    pop_total, rd_pop, rd_jovem, rd_idosa, pct_pia,
    ind_envelhecimento, pct_longevidade, ind_ir_pia,
    ind_renov_trabalho, pct_jovem
  ) %>%
  pivot_longer(
    cols = -c(cod_rd, nm_rd, ano),
    names_to = "sigla_indicador",
    values_to = "valor"
  ) %>%
  mutate(
    grupo = "demografia",
    nm_indicador = case_when(
      sigla_indicador == "pop_total"          ~ "População Total",
      sigla_indicador == "rd_pop"             ~ "Razão de Dependência Total",
      sigla_indicador == "rd_jovem"           ~ "Razão de Dependência Jovem",
      sigla_indicador == "rd_idosa"           ~ "Razão de Dependência Idosa",
      sigla_indicador == "pct_pia"            ~ "Peso da População em Idade Ativa",
      sigla_indicador == "ind_envelhecimento" ~ "Índice de Envelhecimento",
      sigla_indicador == "pct_longevidade"    ~ "Taxa de Superlongevidade",
      sigla_indicador == "ind_ir_pia"         ~ "Índice de Renovação da PIA",
      sigla_indicador == "ind_renov_trabalho" ~ "Razão de Renovação do Trabalho",
      sigla_indicador == "pct_jovem"          ~ "Peso Relativo da Juventude"
    )
  ) %>%
  select(cod_rd, nm_rd, ano, grupo, sigla_indicador, nm_indicador, valor)

indicadores_demograficos_rd_pe %>% View()
# ------------------------------------------------------------------------------
# 4. EXPORTAÇÃO DO PARQUET DEMOGRÁFICO REGIONAL
# ------------------------------------------------------------------------------
dir.create(file.path(DIR_RAW_AURORA, "indicadores/demografia"), recursive = TRUE, showWarnings = FALSE)
path_saida <- file.path(DIR_RAW_AURORA, "indicadores/demografia/indicadores_demograficos_rd_pe.parquet")

write_parquet(indicadores_demograficos_rd_pe, path_saida)
message(sprintf("--> Indicadores demográficos por RD salvos em '%s'", path_saida))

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
