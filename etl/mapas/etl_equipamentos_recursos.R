# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL EQUIPAMENTOS E RECURSOS DE PERNAMBUCO (PONTOS / LAT-LONG)
# ==============================================================================
# Consolida a extração e exportação em GeoJSON (EPSG:4326) das camadas vetoriais
# pontuais (latitude/longitude) de Pernambuco na camada de saída do Aurora:
#   1. Mananciais / Reservatórios (APAC / SIRH) -> mananciais_pernambuco.geojson
#                                               -> apac_reservatorios.geojson
# ==============================================================================

suppressPackageStartupMessages({
  library(sf)
  library(dplyr)
  library(readr)
  library(jsonlite)
  library(glue)
  library(stringr)
  library(lubridate)
})

# 1. Resolução centralizada de caminhos ----
caminhos_paths <- c(
  "R/paths.R",
  "paths.R",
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

if (!exists("DIR_RAW_AURORA")) DIR_RAW_AURORA <- "C:/dados/dados brutos/aurora"
if (!exists("DIR_OUT_AURORA")) DIR_OUT_AURORA <- "C:/dados/aurora"

dir_geojson_out <- file.path(DIR_OUT_AURORA, "geojson")
dir.create(dir_geojson_out, recursive = TRUE, showWarnings = FALSE)

# ==============================================================================
# 2. MANANCIAIS / RESERVATÓRIOS DE PERNAMBUCO (APAC / SIRH)
# ==============================================================================
dir_apac_raw <- file.path(DIR_RAW_AURORA, "apac")

arquivo_csv_reservatorios <- file.path(
  dir_apac_raw,
  "Reservatório_monitorado_sirh_views_sde_view_reservatorio_monitorado_gov_dash6_Events.csv"
)

# Caminho do RPA
candidatos_rpa <- c(
  "rpa/agua/rpa_apac_reservatorios.py",
  "../../rpa/agua/rpa_apac_reservatorios.py",
  "../rpa/agua/rpa_apac_reservatorios.py",
  "etl/rpa/rpa_apac_reservatorios.py",
  "rpa_apac_reservatorios.py",
  file.path(getwd(), "rpa/agua/rpa_apac_reservatorios.py"),
  "C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/rpa/agua/rpa_apac_reservatorios.py"
)

caminho_rpa <- candidatos_rpa[file.exists(candidatos_rpa)][1]

precisa_atualizar <- FALSE

if (!file.exists(arquivo_csv_reservatorios)) {
  message("⚠️ Arquivo bruto da APAC não encontrado. RPA será executado.")
  precisa_atualizar <- TRUE
} else {
  info_arq <- file.info(arquivo_csv_reservatorios)
  idade_horas <- as.numeric(difftime(Sys.time(), info_arq$mtime, units = "hours"))
  # Considera desatualizado se tiver mais de 12 horas ou for de data anterior à atual
  if (idade_horas > 12 || as.Date(info_arq$mtime) < Sys.Date()) {
    message(glue("⚠️ Dados brutos da APAC têm {round(idade_horas, 1)}h ({as.character(info_arq$mtime)}). Atualizando via RPA..."))
    precisa_atualizar <- TRUE
  } else {
    message(glue("✅ Dados brutos da APAC estão atualizados ({round(idade_horas, 1)}h atrás, {as.character(info_arq$mtime)})."))
  }
}

if (precisa_atualizar && !is.na(caminho_rpa) && file.exists(caminho_rpa)) {
  python_bin <- Sys.which("python")
  if (python_bin == "") python_bin <- "python"

  message(glue("🚀 Disparando RPA: {caminho_rpa}"))
  status_rpa <- system2(python_bin, args = c(shQuote(caminho_rpa)))

  if (status_rpa == 0) {
    message("✅ RPA executado com sucesso!")
  } else {
    warning(glue("⚠️ RPA retornou status de erro {status_rpa}. Tentando continuar com arquivos locais existentes..."))
  }
}

# Leitura e processamento dos reservatórios / mananciais
if (!file.exists(arquivo_csv_reservatorios)) {
  stop(glue("Arquivo bruto não encontrado após tentativa de atualização: {arquivo_csv_reservatorios}"))
}

message(glue("📖 Lendo reservatórios de: {arquivo_csv_reservatorios}"))
df_raw <- read_csv(arquivo_csv_reservatorios, show_col_types = FALSE)

# Dicionários de formatação e categorias
faixa_cores <- c(
  "VERTENDO"         = "#0ea5e9", # Azul celeste vivo
  "ENTRE 80% e 100%" = "#10b981", # Verde Esmeralda (Cheio / Seguro)
  "ENTRE 30% e 80%"  = "#f59e0b", # Âmbar (Alerta Moderado)
  "ENTRE 10% e 30%"  = "#f97316", # Laranja (Alerta Severo)
  "COLAPSO"          = "#ef4444"  # Vermelho (Colapso / Crítico)
)

faixa_rotulos <- c(
  "VERTENDO"         = "Vertendo (> 100%)",
  "ENTRE 80% e 100%" = "Cheio (80% a 100%)",
  "ENTRE 30% e 80%"  = "Moderado (30% a 80%)",
  "ENTRE 10% e 30%"  = "Alerta Severo (10% a 30%)",
  "COLAPSO"          = "Colapso (< 10%)"
)

# Tratamento e higienização
df_mananciais <- df_raw %>%
  filter(!is.na(longitude), !is.na(latitude)) %>%
  mutate(
    nome_reservatorio = str_squish(coalesce(nome_reservatorio, "Reservatório")),
    nome_municipio    = str_squish(coalesce(nome_municipio, "")),
    baciahidrografica = str_squish(coalesce(baciahidrografica, "Outra")),
    faixa             = str_squish(coalesce(faixa, "COLAPSO")),
    situacao          = str_squish(coalesce(situacao, "")),
    usoprincipal      = str_squish(coalesce(usoprincipal, "Abastecimento")),
    tipobarragem      = str_squish(coalesce(tipobarragem, "")),

    capacidade        = as.numeric(coalesce(capacidade, 0)),
    volumeatual       = as.numeric(coalesce(volumeatual, 0)),
    per_volume        = round(as.numeric(coalesce(per_volume, 0)), 2),
    cota_atual        = as.numeric(coalesce(cota_atual, 0)),

    capacidade_hm3    = round(capacidade / 1e6, 2),
    volumeatual_hm3   = round(volumeatual / 1e6, 2),

    data_cota_formatada = if_else(
      !is.na(data_cota) & data_cota > 0,
      format(as_datetime(data_cota / 1000, tz = "America/Recife"), "%d/%m/%Y"),
      ""
    ),

    faixa_cor    = coalesce(faixa_cores[faixa], "#94a3b8"),
    faixa_rotulo = coalesce(faixa_rotulos[faixa], faixa),

    detalhe_tooltip = glue(
      "<b>{nome_reservatorio}</b><br/>",
      "📍 {nome_municipio} (Bacia: {baciahidrografica})<br/>",
      "💧 Volume: <b>{per_volume}%</b> ({format(volumeatual_hm3, big.mark='.', decimal.mark=',')} hm³ de {format(capacidade_hm3, big.mark='.', decimal.mark=',')} hm³)<br/>",
      "🏷️ Faixa: <span style='color:{faixa_cor};font-weight:bold;'>{faixa_rotulo}</span><br/>",
      "🎯 Finalidade: {usoprincipal}",
      "{if_else(data_cota_formatada != '', paste0('<br/>📅 Cota de ', data_cota_formatada), '')}"
    )
  )

# Converter para objeto espacial sf (EPSG:4326)
sf_mananciais <- st_as_sf(
  df_mananciais,
  coords = c("longitude", "latitude"),
  crs    = 4326,
  remove = FALSE # mantém colunas latitude e longitude nos atributos
)

# Exportar GeoJSON
destinos_mananciais <- c(
  file.path(dir_geojson_out, "mananciais_pernambuco.geojson"),
  file.path(dir_geojson_out, "apac_reservatorios.geojson")
)

for (destino in destinos_mananciais) {
  st_write(
    obj        = sf_mananciais,
    dsn        = destino,
    driver     = "GeoJSON",
    delete_dsn = TRUE,
    quiet      = TRUE
  )
  tamanho_kb <- round(file.info(destino)$size / 1024, 1)
  message(glue("✅ Mananciais exportados: {destino} ({nrow(sf_mananciais)} registros, {tamanho_kb} KB)"))
}

message("🎉 ETL de Equipamentos e Recursos concluído com sucesso!")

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
