# ETL MCMV / FGTS (PE) via realestatebr + geocodebr (ipea/brverse)
# Saidas (aditivas em DIR_OUT_AURORA/parquet/):
#   - df_mcmv_projects_pe.parquet          (empreendimentos subsidiados c/ lat/lng)
#   - df_mcmv_financing_summary_pe.parquet (municipio x ano x mes x faixa c/ centroide)
#   - df_mcmv_financing_pe.parquet         (microbase de financiamentos PE c/ centroide)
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

cli::cli_h1("ETL MCMV / FGTS (PE)")
pe_ref <- load_pe_municipios_ref()

# 1. Abre datasets lazy via Arrow + cache local em DIR_RAW_AURORA ----
cli::cli_alert_info("Resolvendo Parquets MCMV (local-first via realestatebr releases)...")
ds_fin_sum <- fetch_realestatebr_parquet("mcmv", "financing_summary")
ds_proj    <- fetch_realestatebr_parquet("mcmv", "subsidized_projects")
ds_fin     <- fetch_realestatebr_parquet("mcmv", "financing")

# 2. financing_summary (PE) ----
cli::cli_alert_info("Extraindo mcmv$financing_summary para PE...")
fin_sum_pe <- ds_fin_sum %>%
  filter(state == "PE") %>%
  collect() %>%
  mutate(
    ibge6 = normalize_ibge6(code_muni_6),
    across(where(is.numeric), ~ .x)
  ) %>%
  left_join(pe_ref, by = "ibge6") %>%
  mutate(
    lat = centroide_lat,
    lng = centroide_lng,
    geo_source = if_else(!is.na(centroide_lat), "centroide_municipio", "sem_coord"),
    geo_precisao = if_else(!is.na(centroide_lat), "municipio", NA_character_)
  )

if (nrow(fin_sum_pe) == 0L) cli::cli_abort("mcmv$financing_summary retornou 0 linhas para PE.")
cli::cli_alert_success("financing_summary PE: {nrow(fin_sum_pe)} linhas | {n_distinct(fin_sum_pe$ibge6)} municipios")

# 3. subsidized_projects (PE) + geocodificacao sub-municipal ----
cli::cli_alert_info("Extraindo mcmv$subsidized_projects para PE...")
proj_pe <- ds_proj %>%
  filter(state == "PE") %>%
  collect() %>%
  mutate(
    .row_id = row_number(),
    ibge6 = normalize_ibge6(code_muni_6),
    postal_code_clean = normalize_cep(postal_code),
    address_clean = na_if(str_squish(as.character(address)), "")
  ) %>%
  left_join(pe_ref, by = "ibge6")

if (nrow(proj_pe) == 0L) cli::cli_abort("mcmv$subsidized_projects retornou 0 linhas para PE.")
cli::cli_alert_success("subsidized_projects PE: {nrow(proj_pe)} linhas")

# Geocodifica combinacoes unicas (estado, municipio, logradouro, cep) com geocodebr
addr_u <- proj_pe %>%
  filter(!is.na(address_clean) | !is.na(postal_code_clean)) %>%
  mutate(mun_geo = coalesce(nm_municipio_ref, as.character(name_muni))) %>%
  filter(!is.na(mun_geo)) %>%
  distinct(mun_geo, address_clean, postal_code_clean) %>%
  mutate(addr_key = row_number())

addr_res <- tibble(
  mun_geo = character(), address_clean = character(), postal_code_clean = character(),
  addr_lat = double(), addr_lng = double(), addr_precisao = character()
)

addr_with_street <- addr_u %>% filter(!is.na(address_clean))
if (nrow(addr_with_street) > 0L) {
  cli::cli_alert_info("Geocodificando {nrow(addr_with_street)} enderecos unicos de empreendimentos MCMV via enderecobr + geocodebr...")
  g_in <- addr_with_street %>%
    transmute(
      addr_key = as.character(addr_key),
      estado = "PE",
      municipio = mun_geo,
      logradouro = address_clean,
      cep = postal_code_clean
    )
  g_out <- geocode_enderecos_brverse(g_in, id_col = "addr_key", verbose = FALSE)
  if (nrow(g_out) > 0L) {
    addr_res <- addr_with_street %>%
      mutate(addr_key = as.character(addr_key)) %>%
      select(addr_key, mun_geo, address_clean, postal_code_clean) %>%
      left_join(g_out, by = "addr_key") %>%
      select(-addr_key)
  }
}

# Fallback por CEP para quem nao resolveu em nivel sub-municipal
cep_lookup <- geocode_ceps_brverse(proj_pe$postal_code_clean, verbose = FALSE)

proj_pe <- proj_pe %>%
  mutate(mun_geo = coalesce(nm_municipio_ref, as.character(name_muni))) %>%
  left_join(addr_res, by = c("mun_geo", "address_clean", "postal_code_clean")) %>%
  left_join(cep_lookup, by = c("postal_code_clean" = "cep")) %>%
  mutate(
    lat = case_when(
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lat,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lat,
      !is.na(centroide_lat) ~ centroide_lat,
      TRUE ~ NA_real_
    ),
    lng = case_when(
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lng,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lng,
      !is.na(centroide_lng) ~ centroide_lng,
      TRUE ~ NA_real_
    ),
    geo_source = case_when(
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ "geocodebr_endereco",
      in_pe_bbox(cep_lat, cep_lng) ~ "geocodebr_cep",
      !is.na(centroide_lat) ~ "centroide_municipio",
      TRUE ~ "sem_coord"
    ),
    geo_precisao = case_when(
      geo_source == "geocodebr_endereco" ~ addr_precisao,
      geo_source == "geocodebr_cep" ~ cep_precisao,
      geo_source == "centroide_municipio" ~ "municipio",
      TRUE ~ NA_character_
    )
  ) %>%
  select(-.row_id, -mun_geo, -addr_lat, -addr_lng, -addr_precisao, -cep_lat, -cep_lng, -cep_precisao)

# 4. financing (microbase PE) ----
cli::cli_alert_info("Extraindo mcmv$financing (microbase) para PE...")
fin_pe <- ds_fin %>%
  filter(state == "PE") %>%
  collect() %>%
  mutate(ibge6 = normalize_ibge6(code_muni_6)) %>%
  left_join(pe_ref, by = "ibge6") %>%
  mutate(
    lat = centroide_lat,
    lng = centroide_lng,
    geo_source = if_else(!is.na(centroide_lat), "centroide_municipio", "sem_coord"),
    geo_precisao = if_else(!is.na(centroide_lat), "municipio", NA_character_)
  )

if (nrow(fin_pe) == 0L) cli::cli_abort("mcmv$financing retornou 0 linhas para PE.")
cli::cli_alert_success("financing microbase PE: {nrow(fin_pe)} linhas | {n_distinct(fin_pe$ibge6)} municipios")

# 5. Gravacao ----
out_dir <- out_path("parquet")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

arrow::write_parquet(proj_pe, file.path(out_dir, "df_mcmv_projects_pe.parquet"))
arrow::write_parquet(fin_sum_pe, file.path(out_dir, "df_mcmv_financing_summary_pe.parquet"))
arrow::write_parquet(fin_pe, file.path(out_dir, "df_mcmv_financing_pe.parquet"))

cli::cli_alert_success("MCMV PE salvo com sucesso em {.path {out_dir}}")
cat("geo_source (subsidized_projects):\n")
print(table(proj_pe$geo_source, useNA = "ifany"))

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
