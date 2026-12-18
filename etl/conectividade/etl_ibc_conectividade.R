# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

library(data.table)
library(googledrive)
library(janitor)
library(tidyverse)

# 1. Caminho Local-First + Garage S3 (espelho de gdrive/conectividade)
if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
dir_gdrive_con <- file.path(dirname(DIR_RAW_AURORA), "gdrive", "conectividade")
caminho_temp <- file.path(dir_gdrive_con, "IBC_municipios_indicadores_originais.csv")
s3_ensure_path(caminho_temp)

# 6. Leitura do arquivo para um Data Frame no R
df_ibc <- fread(
  caminho_temp) %>%
  clean_names()

# Checagem da estrutura lida
df_ibc %>% glimpse()

df_ibc_pe <- df_ibc %>%
  # Filtrar apenas municípios de Pernambuco (UF == "PE" ou código IBGE iniciando com 26)
  filter(uf == "PE" | str_starts(as.character(codigo_municipio), "^26")) %>%
  
  # Mapear chaves territoriais/temporais
  mutate(
    cod_municipio  = as.character(codigo_municipio),
    nm_municipio   = municipio,
    ano            = as.numeric(ano),
    mes_referencia = NA_character_
  ) %>%
  
  # Renomear as colunas originais para as siglas oficiais do dicionário
  rename(
    ibc_anatel      = ibc,
    cob_pop_4g5g    = cobertura_pop_4g5g,
    dens_smp        = densidade_smp,
    hhi_smp         = hhi_smp,
    dens_scm        = densidade_scm,
    hhi_scm         = hhi_scm,
    adens_estacoes  = adensamento_estacoes,
    cob_fibra       = fibra,
    cob_area_agric  = cobertura_area_agricultavel
  ) %>%
  
  # Converter todas as métricas para <chr> e tratar vazios ("") como NA
  # Evita o erro em pivot_longer ao misturar <dbl>, <int> e <chr> (ex: cobertura_area_agricultavel)
  mutate(across(
    c(ibc_anatel, cob_pop_4g5g, dens_smp, hhi_smp, dens_scm, 
      hhi_scm, adens_estacoes, cob_fibra, cob_area_agric),
    ~ na_if(as.character(.x), "")
  ))

# 2. Pivotagem para o Formato Vertical (Tidy Data)
df_ibc_long <- df_ibc_pe %>%
  pivot_longer(
    cols = c(ibc_anatel, cob_pop_4g5g, dens_smp, hhi_smp, dens_scm, 
             hhi_scm, adens_estacoes, cob_fibra, cob_area_agric),
    names_to  = "sigla_indicador",
    values_to = "indicador"
  ) %>%
  filter(!is.na(indicador)) %>%
  select(cod_municipio, nm_municipio, ano, sigla_indicador, indicador, mes_referencia)

# 3. Enriquecimento com o Dicionário do Projeto
lista_de_indicadores <- readxl::read_excel("data/indicadores/lista de indicadores.xlsx")

df_anatel_final <- df_ibc_long %>%
  left_join(
    lista_de_indicadores %>% select(sigla_indicador, nm_indicador, grupo, tipo),
    by = "sigla_indicador"
  )

# 4. Salvamento em Parquet (Staging)
write_parquet(df_anatel_final, "data/anatel/df_anatel_ibc_long.parquet")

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
