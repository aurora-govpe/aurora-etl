# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL RENDA MÉDIA E POPULAÇÃO POR HEXÁGONO H3 (CNEFE + CENSO 2022) - PERNAMBUCO
# ==============================================================================
# Utiliza interpolação dasimétrica (cnefetools::tracts_to_h3) para distribuir
# variáveis dos setores censitários do Censo 2022 (IBGE) pelos pontos de
# domicílios do CNEFE e agregar em grade hexagonal H3 para todos os 185
# municípios de Pernambuco.
#
# Saídas na camada de consumo (DIR_OUT_AURORA):
#   1. geojson/renda_h3_res8_pe.geojson   -> Grade H3 (EPSG:4326) com renda média
#   2. parquet/renda_h3_res8_pe.parquet   -> Tabela tabular (sem geometria)
#   3. geojson/bairros_pe_2022.geojson    -> Camada-guia de bairros oficiais (IBGE 2022)
# ==============================================================================

suppressPackageStartupMessages({
  library(arrow)
  library(cnefetools)
  library(dplyr)
  library(geobr)
  library(glue)
  library(purrr)
  library(sf)
})

# 1. Resolução centralizada de caminhos ----------------------------------------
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

# Parâmetros configuráveis (podem ser sobrescritos via variáveis de ambiente)
H3_RES          <- as.integer(Sys.getenv("AURORA_H3_RES", "8"))
ANO_CENSO       <- 2022L
UF_ALVO         <- "PE"
VARS_CENSO      <- c("pop_ph", "n_resp", "avg_inc_resp")
FORCAR_RECALC   <- tolower(Sys.getenv("AURORA_FORCE_H3", "false")) == "true"

dir_cache_h3    <- file.path(DIR_RAW_AURORA, "cnefe_h3_cache", paste0("res_", H3_RES))
dir_geojson_out <- file.path(DIR_OUT_AURORA, "geojson")
dir_parquet_out <- file.path(DIR_OUT_AURORA, "parquet")

dir.create(dir_cache_h3,    recursive = TRUE, showWarnings = FALSE)
dir.create(dir_geojson_out, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)

# 2. Lista de municípios de Pernambuco (185 municípios) ------------------------
message(glue("📍 Carregando malha municipal de {UF_ALVO} ({ANO_CENSO}) via geobr..."))
municipios_pe <- read_municipality(
  code_muni   = UF_ALVO,
  year        = ANO_CENSO,
  simplified  = TRUE,
  showProgress = FALSE
) |>
  st_drop_geometry() |>
  transmute(
    code_muni = as.character(code_muni),
    name_muni = as.character(name_muni)
  ) |>
  arrange(code_muni)

message(glue("✔ {nrow(municipios_pe)} municípios carregados."))

# 3. Extração e interpolação dasimétrica por município (com cache incremental) -
processar_municipio_h3 <- function(cod_muni, nome_muni, idx, total) {
  arq_cache <- file.path(dir_cache_h3, paste0("h3_", cod_muni, ".rds"))

  if (file.exists(arq_cache) && !FORCAR_RECALC) {
    return(readRDS(arq_cache))
  }

  message(glue("[{idx}/{total}] Processando {nome_muni} ({cod_muni}) em H3 res={H3_RES}..."))

  res_muni <- tryCatch({
    df_h3 <- tracts_to_h3(
      code_muni     = as.integer(cod_muni),
      year          = ANO_CENSO,
      h3_resolution = H3_RES,
      vars          = VARS_CENSO,
      cache         = TRUE,
      verbose       = FALSE
    )

    if (is.null(df_h3) || nrow(df_h3) == 0) {
      return(NULL)
    }

    df_h3 |>
      mutate(
        code_muni = cod_muni,
        name_muni = nome_muni
      ) |>
      st_transform(4326)
  }, error = function(e) {
    warning(glue("⚠️ Falha em {nome_muni} ({cod_muni}): {conditionMessage(e)}"))
    NULL
  })

  if (!is.null(res_muni)) {
    saveRDS(res_muni, arq_cache)
  }

  res_muni
}

lista_h3 <- pmap(
  list(
    cod_muni  = municipios_pe$code_muni,
    nome_muni = municipios_pe$name_muni,
    idx       = seq_len(nrow(municipios_pe)),
    total     = nrow(municipios_pe)
  ),
  processar_municipio_h3
)

lista_valida <- compact(lista_h3)
if (length(lista_valida) == 0) {
  stop("Nenhum município pôde ser processado com sucesso.")
}

message(glue("🔗 Consolidando {length(lista_valida)}/{nrow(municipios_pe)} municípios..."))
h3_bruto <- bind_rows(lista_valida)

# 4. Deduplicação de hexágonos na divisa entre municípios ----------------------
# Um mesmo id_hex na fronteira pode receber pontos de dois municípios.
# Consolidamos mantendo uma geometria única por id_hex, somando pop_ph e n_resp,
# calculando a média ponderada de avg_inc_resp e atribuindo o município dominante.
geom_unica <- h3_bruto |>
  group_by(id_hex) |>
  slice(1) |>
  ungroup() |>
  select(id_hex, geometry)

atributos_consolidados <- h3_bruto |>
  st_drop_geometry() |>
  arrange(id_hex, desc(coalesce(n_resp, 0)), desc(coalesce(pop_ph, 0))) |>
  group_by(id_hex) |>
  summarise(
    code_muni_principal = first(code_muni),
    name_muni_principal = first(name_muni),
    pop_ph              = round(sum(pop_ph, na.rm = TRUE), 2),
    n_resp              = round(sum(n_resp, na.rm = TRUE), 2),
    avg_inc_resp        = {
      pesos <- ifelse(is.na(avg_inc_resp), 0, coalesce(n_resp, 0))
      if (sum(pesos) > 0) {
        round(sum(avg_inc_resp * pesos, na.rm = TRUE) / sum(pesos), 2)
      } else if (any(!is.na(avg_inc_resp))) {
        round(mean(avg_inc_resp, na.rm = TRUE), 2)
      } else {
        NA_real_
      }
    },
    .groups = "drop"
  ) |>
  mutate(h3_res = H3_RES)

h3_pe_sf <- geom_unica |>
  inner_join(atributos_consolidados, by = "id_hex") |>
  select(
    id_hex,
    h3_res,
    code_muni = code_muni_principal,
    name_muni = name_muni_principal,
    pop_ph,
    n_resp,
    avg_inc_resp,
    geometry
  )

# 5. Exportação das saídas H3 (GeoJSON + Parquet) ------------------------------
nome_base <- paste0("renda_h3_res", H3_RES, "_pe")
destino_geojson <- file.path(dir_geojson_out, paste0(nome_base, ".geojson"))
destino_parquet <- file.path(dir_parquet_out, paste0(nome_base, ".parquet"))

message(glue("💾 Exportando GeoJSON: {destino_geojson}..."))
st_write(
  obj        = h3_pe_sf,
  dsn        = destino_geojson,
  driver     = "GeoJSON",
  delete_dsn = TRUE,
  quiet      = TRUE
)

message(glue("💾 Exportando Parquet tabular: {destino_parquet}..."))
h3_pe_sf |>
  st_drop_geometry() |>
  write_parquet(destino_parquet, compression = "zstd")

tamanho_geo_mb <- round(file.info(destino_geojson)$size / (1024^2), 2)
message(glue("✅ Grade H3 exportada: {nrow(h3_pe_sf)} hexágonos ({tamanho_geo_mb} MB)"))

# 6. Exportação da camada-guia de bairros oficiais de PE (IBGE 2022) -----------
message("🏘️ Baixando camada-guia de bairros oficiais do IBGE (2022) para PE...")
bairros_pe <- tryCatch({
  read_neighborhood(year = ANO_CENSO, simplified = TRUE, showProgress = FALSE) |>
    filter(abbrev_state == UF_ALVO) |>
    st_zm(drop = TRUE) |>
    st_make_valid() |>
    st_transform(4326) |>
    transmute(
      code_neighborhood = as.character(code_neighborhood),
      name_neighborhood = as.character(name_neighborhood),
      code_muni         = as.character(code_muni),
      name_muni         = as.character(name_muni)
    )
}, error = function(e) {
  warning(glue("⚠️ Não foi possível baixar bairros do IBGE: {conditionMessage(e)}"))
  NULL
})

if (!is.null(bairros_pe) && nrow(bairros_pe) > 0) {
  destino_bairros <- file.path(dir_geojson_out, "bairros_pe_2022.geojson")
  st_write(
    obj        = bairros_pe,
    dsn        = destino_bairros,
    driver     = "GeoJSON",
    delete_dsn = TRUE,
    quiet      = TRUE
  )
  message(glue(
    "✅ Bairros oficiais exportados: {destino_bairros} ({nrow(bairros_pe)} bairros em {n_distinct(bairros_pe$code_muni)} municípios)"
  ))
}

message("🎉 ETL de Renda H3 (CNEFE + Censo 2022) concluído!")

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
