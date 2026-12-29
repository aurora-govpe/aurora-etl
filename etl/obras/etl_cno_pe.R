# ETL CNO - Cadastro Nacional de Obras (PE) via realestatebr + OLC + geocodebr
# Saidas (aditivas em DIR_OUT_AURORA/parquet/):
#   - df_cno_pe.parquet       (constructions PE c/ lat/lng em cascata)
#   - df_cno_areas_pe.parquet (areas vinculadas aos CNOs de PE)
#   - df_cno_cnaes_pe.parquet (CNAEs vinculados aos CNOs de PE)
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
  library(realestatebr)
  library(stringr)
  library(geocodebr)
})

for (.h in c("etl/obras/_geo_helpers.R", "_geo_helpers.R")) {
  if (file.exists(.h)) { source(.h, encoding = "UTF-8"); break }
}

cli::cli_h1("ETL CNO - Cadastro Nacional de Obras (PE)")
pe_ref <- load_pe_municipios_ref()

# 1. Abre datasets lazy via Arrow + cache local em DIR_RAW_AURORA ----
cli::cli_alert_info("Resolvendo Parquets CNO (local-first via realestatebr releases)...")
ds_const <- fetch_realestatebr_parquet("cno", "constructions")
ds_areas <- fetch_realestatebr_parquet("cno", "areas")
ds_cnaes <- fetch_realestatebr_parquet("cno", "cnaes")

cli::cli_alert_info("Extraindo cno$constructions para PE (state == 'PE')...")
cno_pe <- ds_const %>%
  filter(state == "PE") %>%
  collect() %>%
  mutate(
    cno = as.character(cno),
    ibge7 = normalize_ibge7(code_muni),
    ibge6 = normalize_ibge6(code_muni),
    postal_code_clean = normalize_cep(postal_code),
    plus_code_clean = na_if(str_squish(as.character(plus_code)), "")
  ) %>%
  left_join(pe_ref, by = c("ibge7", "ibge6"))

if (nrow(cno_pe) == 0L) cli::cli_abort("cno$constructions retornou 0 linhas para PE.")
cli::cli_alert_success("constructions PE: {nrow(cno_pe)} obras | {n_distinct(cno_pe$ibge7[!is.na(cno_pe$ibge7)])} municipios")

# 2. Passo 1 de lat/lng: decodificacao de Plus Code (Open Location Code) ----
cli::cli_alert_info("Decodificando Plus Codes (OLC) das obras de PE...")
olc_res <- decode_olc_vec(
  codes = cno_pe$plus_code_clean,
  ref_lat = cno_pe$centroide_lat,
  ref_lng = cno_pe$centroide_lng
)
cno_pe <- bind_cols(cno_pe, olc_res) %>%
  mutate(olc_valido_pe = in_pe_bbox(olc_lat, olc_lng))

cli::cli_alert_success(
  "Plus Codes validos em PE: {sum(cno_pe$olc_valido_pe, na.rm = TRUE)} / {nrow(cno_pe)}"
)

# 3. Passo 2 de lat/lng: geocodebr::geocode() para obras SEM Plus Code valido ----
sem_olc <- cno_pe %>%
  filter(!olc_valido_pe) %>%
  mutate(
    logr_comp = na_if(str_squish(paste(
      coalesce(as.character(street_type), ""),
      coalesce(as.character(street_name), "")
    )), ""),
    num_clean = na_if(str_squish(as.character(street_number)), ""),
    mun_geo = coalesce(nm_municipio_ref, as.character(municipality_name))
  )

addr_u <- sem_olc %>%
  filter(!is.na(logr_comp), !is.na(mun_geo)) %>%
  distinct(mun_geo, logr_comp, num_clean, neighborhood, postal_code_clean) %>%
  mutate(addr_key = row_number())

addr_res <- tibble(
  mun_geo = character(), logr_comp = character(), num_clean = character(),
  neighborhood = character(), postal_code_clean = character(),
  addr_lat = double(), addr_lng = double(), addr_precisao = character()
)

if (nrow(addr_u) > 0L) {
  cli::cli_alert_info("Geocodificando {nrow(addr_u)} enderecos unicos CNO sem Plus Code via enderecobr + geocodebr...")
  g_in <- addr_u %>%
    transmute(
      addr_key = as.character(addr_key),
      estado = "PE",
      municipio = mun_geo,
      logradouro = logr_comp,
      numero = num_clean,
      localidade = as.character(neighborhood),
      cep = postal_code_clean
    )
  g_out <- geocode_enderecos_brverse(g_in, id_col = "addr_key", verbose = FALSE)
  if (nrow(g_out) > 0L) {
    addr_res <- addr_u %>%
      mutate(addr_key = as.character(addr_key)) %>%
      left_join(g_out, by = "addr_key") %>%
      select(-addr_key)
  }
}

# 4. Passo 3 de lat/lng: fallback por CEP (geocodebr::busca_por_cep) ----
cep_lookup <- geocode_ceps_brverse(sem_olc$postal_code_clean, verbose = FALSE)

cno_pe <- cno_pe %>%
  mutate(
    logr_comp = na_if(str_squish(paste(
      coalesce(as.character(street_type), ""),
      coalesce(as.character(street_name), "")
    )), ""),
    num_clean = na_if(str_squish(as.character(street_number)), ""),
    mun_geo = coalesce(nm_municipio_ref, as.character(municipality_name))
  ) %>%
  left_join(
    addr_res,
    by = c("mun_geo", "logr_comp", "num_clean", "neighborhood", "postal_code_clean")
  ) %>%
  left_join(cep_lookup, by = c("postal_code_clean" = "cep")) %>%
  mutate(
    lat = case_when(
      olc_valido_pe ~ olc_lat,
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lat,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lat,
      !is.na(centroide_lat) ~ centroide_lat,
      TRUE ~ NA_real_
    ),
    lng = case_when(
      olc_valido_pe ~ olc_lng,
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lng,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lng,
      !is.na(centroide_lng) ~ centroide_lng,
      TRUE ~ NA_real_
    ),
    geo_source = case_when(
      olc_valido_pe & olc_is_short ~ "plus_code_curto",
      olc_valido_pe ~ "plus_code_completo",
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ "geocodebr_endereco",
      in_pe_bbox(cep_lat, cep_lng) ~ "geocodebr_cep",
      !is.na(centroide_lat) ~ "centroide_municipio",
      TRUE ~ "sem_coord"
    ),
    geo_precisao = case_when(
      olc_valido_pe ~ "plus_code",
      geo_source == "geocodebr_endereco" ~ addr_precisao,
      geo_source == "geocodebr_cep" ~ cep_precisao,
      geo_source == "centroide_municipio" ~ "municipio",
      TRUE ~ NA_character_
    )
  ) %>%
  select(-logr_comp, -num_clean, -mun_geo, -addr_lat, -addr_lng, -addr_precisao, -cep_lat, -cep_lng, -cep_precisao)

# 5. Tabelas satelite (areas e cnaes) filtradas para os CNOs de PE ----
cli::cli_alert_info("Extraindo cno$areas e cno$cnaes para os CNOs de PE...")
cno_ids_pe <- unique(cno_pe$cno)

areas_pe <- ds_areas %>%
  filter(cno %in% cno_ids_pe) %>%
  collect() %>%
  mutate(cno = as.character(cno))

cnaes_pe <- ds_cnaes %>%
  filter(cno %in% cno_ids_pe) %>%
  collect() %>%
  mutate(cno = as.character(cno))

# 6. Gravacao ----
out_dir <- out_path("parquet")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

arrow::write_parquet(cno_pe, file.path(out_dir, "df_cno_pe.parquet"))
arrow::write_parquet(areas_pe, file.path(out_dir, "df_cno_areas_pe.parquet"))
arrow::write_parquet(cnaes_pe, file.path(out_dir, "df_cno_cnaes_pe.parquet"))

cli::cli_alert_success(
  "CNO PE salvo: {nrow(cno_pe)} obras | {nrow(areas_pe)} areas | {nrow(cnaes_pe)} cnaes"
)
print(table(cno_pe$geo_source, useNA = "ifany"))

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
