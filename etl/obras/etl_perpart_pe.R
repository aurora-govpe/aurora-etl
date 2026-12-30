# ETL PERPART - Regularizacao Fundiaria (Programa Morar Bem, PE)
# Le diretamente de gdrive/iniciativas/perpart.xlsx (aba BASE ANA_NT),
# preserva as coordenadas informadas e enriquece nucleos sem coordenada via
# enderecobr + geocodebr (fallback: centroide municipal).
# Saida: DIR_OUT_AURORA/parquet/df_perpart_pe.parquet
# Encoding: UTF-8 sem BOM.

# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

suppressPackageStartupMessages({
  library(arrow)
  library(cli)
  library(dplyr)
  library(janitor)
  library(readxl)
  library(stringr)
  library(geocodebr)
})

for (.h in c("etl/obras/_geo_helpers.R", "_geo_helpers.R")) {
  if (file.exists(.h)) { source(.h, encoding = "UTF-8"); break }
}

cli::cli_h1("ETL PERPART - Regularizacao Fundiaria (PE)")
pe_ref <- load_pe_municipios_ref()

norm_mun <- function(x) {
  s <- toupper(iconv(as.character(x), to = "ASCII//TRANSLIT"))
  s <- str_replace_all(s, "[^A-Z0-9]+", " ")
  s <- str_squish(s)
  s <- case_when(
    s == "ITAMARACA" ~ "ILHA DE ITAMARACA",
    s == "BELEM DE SAO FRANCISCO" ~ "BELEM DO SAO FRANCISCO",
    s == "SAO CAETANO" ~ "SAO CAITANO",
    s == "IGARASSU" ~ "IGARASSU",
    s == "NA" | s == "" ~ NA_character_,
    TRUE ~ s
  )
  s
}

pe_ref_join <- pe_ref %>%
  mutate(mun_norm = norm_mun(nm_municipio_ref)) %>%
  distinct(mun_norm, .keep_all = TRUE)

path_perpart <- file.path(dirname(DIR_RAW_AURORA), "gdrive", "iniciativas", "perpart.xlsx")
if (exists("s3_ensure_path")) {
  tryCatch(s3_ensure_path(path_perpart), error = function(e) NULL)
}
if (!file.exists(path_perpart)) {
  cli::cli_abort("Arquivo nao encontrado: {.path {path_perpart}}")
}

raw <- readxl::read_excel(path = path_perpart, sheet = "BASE ANA_NT") %>%
  janitor::clean_names()

if (nrow(raw) == 0L) cli::cli_abort("Aba BASE ANA_NT de perpart.xlsx vazia.")

parse_coord <- function(x) {
  s <- str_squish(as.character(x))
  s[s %in% c("", "NA", "N/A", "Não Localizado", "Nao Localizado", "-")] <- NA_character_
  suppressWarnings(as.numeric(str_replace_all(s, ",", ".")))
}

clean_txt <- function(x) {
  s <- str_squish(as.character(x))
  s[s %in% c("", "NA", "N/A", "null", "NULL", "-")] <- NA_character_
  s
}

df <- raw %>%
  transmute(
    row_id = row_number(),
    regiao_orig = clean_txt(regiao),
    municipio_orig = clean_txt(municipio),
    nc = clean_txt(nc),
    titulos = suppressWarnings(as.numeric(regularizacoes)),
    mulheres = suppressWarnings(as.numeric(mulheres)),
    status_detalhado = clean_txt(status),
    atualizado_em = suppressWarnings(as.Date(atualizado_em)),
    situacao = clean_txt(situacao),
    classificacao = clean_txt(classificacao),
    orgao = clean_txt(orgao),
    lat_inf = parse_coord(lat),
    lng_inf = parse_coord(long),
    mun_norm = norm_mun(municipio_orig)
  ) %>%
  left_join(pe_ref_join, by = "mun_norm") %>%
  mutate(
    lat_inf_ok = in_pe_bbox(lat_inf, lng_inf)
  )

cli::cli_alert_info(
  "PERPART total: {nrow(df)} linhas | com municipio: {sum(!is.na(df$ibge7))} | coords informadas validas PE: {sum(df$lat_inf_ok, na.rm = TRUE)}"
)

# Tenta geocodificar nucleos (ibge7, nc) com municipio conhecido e sem coord informada valida
# Descarta termos muito genericos (ex.: "COHAB", "CENTRO") que sozinhos nao identificam logradouro
precisa_geo <- df %>%
  filter(!lat_inf_ok, !is.na(ibge7), !is.na(nc)) %>%
  filter(!toupper(nc) %in% c("COHAB", "CENTRO", "S/I", "SI", "N/A", "NA", "DIVERSOS", "SEDE")) %>%
  distinct(ibge7, nm_municipio_ref, nc) %>%
  mutate(addr_key = as.character(row_number()))

geo_nc <- tibble(
  ibge7 = character(), nc = character(),
  addr_lat = double(), addr_lng = double(), addr_precisao = character()
)

if (nrow(precisa_geo) > 0L) {
  cli::cli_alert_info("Tentando geocodificar {nrow(precisa_geo)} nucleos PERPART via enderecobr + geocodebr...")
  g_in <- precisa_geo %>%
    transmute(
      addr_key,
      estado = "PE",
      municipio = nm_municipio_ref,
      logradouro = nc
    )
  g_out <- geocode_enderecos_brverse(g_in, id_col = "addr_key", verbose = FALSE)
  if (nrow(g_out) > 0L) {
    geo_nc <- precisa_geo %>%
      select(addr_key, ibge7, nc) %>%
      left_join(g_out, by = "addr_key") %>%
      select(-addr_key) %>%
      filter(!is.na(addr_lat), !is.na(addr_lng), addr_precisao != "municipio")
  }
}

df_out <- df %>%
  left_join(geo_nc, by = c("ibge7", "nc")) %>%
  mutate(
    lat = case_when(
      lat_inf_ok ~ lat_inf,
      in_pe_bbox(addr_lat, addr_lng) ~ addr_lat,
      !is.na(centroide_lat) ~ centroide_lat,
      TRUE ~ NA_real_
    ),
    lng = case_when(
      lat_inf_ok ~ lng_inf,
      in_pe_bbox(addr_lat, addr_lng) ~ addr_lng,
      !is.na(centroide_lng) ~ centroide_lng,
      TRUE ~ NA_real_
    ),
    geo_source = case_when(
      lat_inf_ok ~ "perpart_informada",
      in_pe_bbox(addr_lat, addr_lng) ~ "geocodebr_nc",
      !is.na(centroide_lat) ~ "centroide_municipio",
      TRUE ~ "sem_coord"
    ),
    geo_precisao = case_when(
      lat_inf_ok ~ "informada",
      geo_source == "geocodebr_nc" ~ addr_precisao,
      geo_source == "centroide_municipio" ~ "municipio",
      TRUE ~ NA_character_
    )
  ) %>%
  select(-mun_norm, -lat_inf_ok, -addr_lat, -addr_lng, -addr_precisao)

out_dir <- out_path("parquet")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
arrow::write_parquet(df_out, file.path(out_dir, "df_perpart_pe.parquet"))

cli::cli_alert_success("df_perpart_pe.parquet salvo: {nrow(df_out)} linhas.")
print(table(df_out$geo_source, useNA = "ifany"))

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(
      if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_,
      if (exists("DIR_RAW_AURORA")) DIR_RAW_AURORA else NA_character_
    ),
    since = .garage_t0
  )
}
