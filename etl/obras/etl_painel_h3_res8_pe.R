# ETL Painel Integrado de Obras, Renda, FCU, Rural e Infraestrutura (H3 res 8 - PE)
# Unidade: hexagono H3 resolucao 8 (~0,74 km2), com colunas independentes por fonte
# (sem somar fontes sobrepostas para evitar dupla contagem).
# Saida: DIR_OUT_AURORA/parquet/df_painel_obras_h3_res8_pe.parquet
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
  library(censobr)
  library(cli)
  library(dplyr)
  library(geobr)
  library(h3jsr)
  library(sf)
  library(stringr)
})

for (.h in c("etl/obras/_geo_helpers.R", "_geo_helpers.R")) {
  if (file.exists(.h)) { source(.h, encoding = "UTF-8"); break }
}

sf::sf_use_s2(FALSE)
cli::cli_h1("ETL Painel Obras + Renda + FCU + Rural + Infra (H3 res 8 - PE)")

pq_read <- function(name) {
  p <- out_path(file.path("parquet", name))
  if (exists("s3_ensure_path")) tryCatch(s3_ensure_path(p), error = function(e) NULL)
  if (!file.exists(p)) cli::cli_abort("Arquivo nao encontrado: {.path {p}}")
  arrow::read_parquet(p, mmap = FALSE)
}

to_h3_res8 <- function(df, lat_col = "lat", lng_col = "lng") {
  d <- df %>%
    mutate(
      .lat = suppressWarnings(as.numeric(.data[[lat_col]])),
      .lng = suppressWarnings(as.numeric(.data[[lng_col]]))
    ) %>%
    filter(in_pe_bbox(.lat, .lng))
  if (nrow(d) == 0L) return(d %>% mutate(id_hex = character()))
  pts <- sf::st_as_sf(d, coords = c(".lng", ".lat"), crs = 4326, remove = FALSE)
  d$id_hex <- as.character(h3jsr::point_to_cell(pts, res = 8L))
  d %>% select(-.lat, -.lng)
}

calc_quintil <- function(inc, pop) {
  n <- length(inc)
  out <- rep(NA_character_, n)
  ok <- !is.na(inc) & !is.na(pop) & pop > 0
  if (sum(ok) < 5L) return(out)
  ord <- order(inc[ok])
  p_ord <- pop[ok][ord]
  cum_p <- cumsum(p_ord) / sum(p_ord)
  q_ord <- as.character(cut(
    cum_p,
    breaks = c(0, 0.2, 0.4, 0.6, 0.8, 1.0001),
    labels = c("Q1", "Q2", "Q3", "Q4", "Q5"),
    include.lowest = TRUE
  ))
  out[which(ok)[ord]] <- q_ord
  out
}

# 1. Espinha dorsal: renda_h3_res8_pe.parquet + regionalizacao PE ----
cli::cli_alert_info("Carregando renda_h3_res8_pe.parquet e df_demografia_pe.parquet...")
pe_ref <- load_pe_municipios_ref()
renda <- pq_read("renda_h3_res8_pe.parquet") %>%
  transmute(
    id_hex = as.character(id_hex),
    ibge7 = normalize_ibge7(code_muni),
    ibge6 = normalize_ibge6(code_muni),
    pop_ph = as.numeric(pop_ph),
    n_resp = as.numeric(n_resp),
    avg_inc_resp = as.numeric(avg_inc_resp)
  ) %>%
  distinct(id_hex, .keep_all = TRUE) %>%
  left_join(
    pe_ref %>% select(ibge7, nm_municipio_ref, regiao_de_desenvolvimento, macrorregiao, regiao_de_saude, hierarquia_regic),
    by = "ibge7"
  )

# Calcula os 3 quintis populacionais: PE, RD e Municipio
cli::cli_alert_info("Calculando quintis populacionais de renda (PE, RD e Municipio)...")
renda <- renda %>%
  mutate(quintil_pe = calc_quintil(avg_inc_resp, pop_ph)) %>%
  group_by(regiao_de_desenvolvimento) %>%
  mutate(quintil_rd = calc_quintil(avg_inc_resp, pop_ph)) %>%
  ungroup() %>%
  group_by(ibge7) %>%
  mutate(quintil_mun = calc_quintil(avg_inc_resp, pop_ph)) %>%
  ungroup()

# 2. Obras (somente coords sub-municipais reais, colunas independentes) ----
cli::cli_alert_info("Agregando CNO em H3 res 8...")
cno <- pq_read("df_cno_pe.parquet") %>%
  filter(geo_source != "centroide_municipio")
cno_areas <- pq_read("df_cno_areas_pe.parquet") %>%
  mutate(area_num = pmin(pmax(suppressWarnings(as.numeric(area)), 0), 100000)) # winsoriza em 100k m2
cno_dest <- cno_areas %>%
  group_by(cno) %>%
  arrange(desc(area_num)) %>%
  summarise(dest_main = first(destination), area_wins = sum(area_num, na.rm = TRUE), .groups = "drop")

agg_cno <- cno %>%
  left_join(cno_dest, by = "cno") %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    cno_total = n(),
    cno_em_execucao = sum(status_code == "02", na.rm = TRUE),
    cno_resid_unifam = sum(grepl("Unifamiliar", dest_main, ignore.case = TRUE), na.rm = TRUE),
    cno_resid_multifam = sum(grepl("Multifamiliar", dest_main, ignore.case = TRUE), na.rm = TRUE),
    cno_resid_pop = sum(grepl("popular", dest_main, ignore.case = TRUE), na.rm = TRUE),
    cno_comercial = sum(grepl("Comercial|Servi", dest_main, ignore.case = TRUE), na.rm = TRUE),
    cno_industrial = sum(grepl("Industrial|Galp", dest_main, ignore.case = TRUE), na.rm = TRUE),
    cno_area_m2_wins = round(sum(area_wins, na.rm = TRUE), 1),
    .groups = "drop"
  )

cli::cli_alert_info("Agregando MCMV (subsidized_projects deduplicado por operation_code) em H3 res 8...")
mcmv_p <- pq_read("df_mcmv_projects_pe.parquet") %>%
  filter(geo_source %in% c("geocodebr_endereco", "geocodebr_cep")) %>%
  mutate(op_key = if_else(!is.na(operation_code), paste0("OP_", operation_code), paste0("ROW_", row_number()))) %>%
  distinct(op_key, .keep_all = TRUE)

agg_mcmv <- mcmv_p %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    mcmv_proj_n = n(),
    mcmv_uh_contratadas = sum(coalesce(as.numeric(units_contracted), 0), na.rm = TRUE),
    mcmv_uh_entregues = sum(coalesce(as.numeric(units_delivered), 0), na.rm = TRUE),
    .groups = "drop"
  )

cli::cli_alert_info("Agregando ObrasGov (filtrando empilhamento de centro de Recife) em H3 res 8...")
og <- pq_read("df_obrasgov_pe.parquet") %>%
  filter(geo_source %in% c("obrasgov_pin", "geocodebr_endereco", "geocodebr_cep")) %>%
  mutate(
    pin_key = paste(round(lat, 5), round(lng, 5), sep = "|")
  )
pin_counts <- og %>% count(pin_key, name = "n_same_pin")
og_clean <- og %>%
  left_join(pin_counts, by = "pin_key") %>%
  # Remove ponto generico de capital/orgao com > 25 obras empilhadas (ex.: -8.05389, -34.88111)
  filter(!(ibge6 == "261160" & n_same_pin > 25L))

cli::cli_alert_info("ObrasGov: {nrow(og) - nrow(og_clean)} linhas removidas por empilhamento generico em Recife.")
agg_og <- og_clean %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    obrasgov_n = n(),
    obrasgov_em_exec = sum(situacao == "Em execução", na.rm = TRUE),
    obrasgov_concluidas = sum(situacao == "Concluída", na.rm = TRUE),
    obrasgov_paralisadas = sum(situacao %in% c("Paralisada", "Inacabada"), na.rm = TRUE),
    .groups = "drop"
  )

cli::cli_alert_info("Agregando CEHAB (df_obras.parquet) em H3 res 8...")
agg_cehab <- pq_read("df_obras.parquet") %>%
  mutate(
    lat = suppressWarnings(as.numeric(str_replace_all(as.character(latitude), ",", "."))),
    lng = suppressWarnings(as.numeric(str_replace_all(as.character(longitude), ",", ".")))
  ) %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    cehab_obras = n(),
    cehab_em_exec = sum(toupper(status) == "EM EXECUÇÃO", na.rm = TRUE),
    cehab_concluidas = sum(toupper(status) == "CONCLUÍDA", na.rm = TRUE),
    cehab_habitacao = sum(grepl("habita|residencial|moradia|casa|apartamento|uh", paste(produto, iniciativa_estrategica), ignore.case = TRUE), na.rm = TRUE),
    .groups = "drop"
  )

cli::cli_alert_info("Agregando SEHAB (df_habitacao.parquet) em H3 res 8...")
agg_sehab <- pq_read("df_habitacao.parquet") %>%
  mutate(
    lat = suppressWarnings(as.numeric(str_replace_all(as.character(latitude), ",", "."))),
    lng = suppressWarnings(as.numeric(str_replace_all(as.character(longitude), ",", ".")))
  ) %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    sehab_n = n(),
    sehab_uh = sum(coalesce(suppressWarnings(as.numeric(uh)), 0), na.rm = TRUE),
    .groups = "drop"
  )

cli::cli_alert_info("Agregando PERPART (df_perpart_pe.parquet - somente coords sub-municipais) em H3 res 8...")
agg_perpart <- pq_read("df_perpart_pe.parquet") %>%
  filter(geo_source %in% c("perpart_informada", "geocodebr_nc")) %>%
  to_h3_res8("lat", "lng") %>%
  group_by(id_hex) %>%
  summarise(
    perpart_n = n(),
    perpart_titulos = sum(coalesce(as.numeric(titulos), 0), na.rm = TRUE),
    perpart_concluidas = sum(situacao == "Realizados", na.rm = TRUE),
    .groups = "drop"
  )

# 3. Infraestrutura proxima no hexagono ----
cli::cli_alert_info("Agregando escolas, hospitais SUS e sistemas Compesa em H3 res 8...")
esc_sf <- sf::st_read(out_path("geojson/escolas_pe.geojson"), quiet = TRUE)
esc_cc <- sf::st_coordinates(esc_sf)
agg_esc <- tibble(lng = esc_cc[, 1], lat = esc_cc[, 2]) %>%
  to_h3_res8("lat", "lng") %>%
  count(id_hex, name = "n_escolas")

hosp_sf <- sf::st_read(out_path("geojson/hospitais_sus_pe.geojson"), quiet = TRUE)
hosp_cc <- sf::st_coordinates(hosp_sf)
agg_hosp <- tibble(lng = hosp_cc[, 1], lat = hosp_cc[, 2]) %>%
  to_h3_res8("lat", "lng") %>%
  count(id_hex, name = "n_hospitais_sus")

agg_comp <- pq_read("compesa_mapa_sistemas_pontos.parquet") %>%
  to_h3_res8("latitude", "longitude") %>%
  count(id_hex, name = "n_sistemas_compesa")

# 4. Junta tudo em uma grade unica H3 res 8 ----
all_hex <- unique(c(
  renda$id_hex, agg_cno$id_hex, agg_mcmv$id_hex, agg_og$id_hex,
  agg_cehab$id_hex, agg_sehab$id_hex, agg_perpart$id_hex,
  agg_esc$id_hex, agg_hosp$id_hex, agg_comp$id_hex
))

painel <- tibble(id_hex = all_hex) %>%
  left_join(renda, by = "id_hex") %>%
  left_join(agg_cno, by = "id_hex") %>%
  left_join(agg_mcmv, by = "id_hex") %>%
  left_join(agg_og, by = "id_hex") %>%
  left_join(agg_cehab, by = "id_hex") %>%
  left_join(agg_sehab, by = "id_hex") %>%
  left_join(agg_perpart, by = "id_hex") %>%
  left_join(agg_esc, by = "id_hex") %>%
  left_join(agg_hosp, by = "id_hex") %>%
  left_join(agg_comp, by = "id_hex")

num_zero_cols <- c(
  "cno_total", "cno_em_execucao", "cno_resid_unifam", "cno_resid_multifam",
  "cno_resid_pop", "cno_comercial", "cno_industrial", "cno_area_m2_wins",
  "mcmv_proj_n", "mcmv_uh_contratadas", "mcmv_uh_entregues",
  "obrasgov_n", "obrasgov_em_exec", "obrasgov_concluidas", "obrasgov_paralisadas",
  "cehab_obras", "cehab_em_exec", "cehab_concluidas", "cehab_habitacao",
  "sehab_n", "sehab_uh",
  "perpart_n", "perpart_titulos", "perpart_concluidas",
  "n_escolas", "n_hospitais_sus", "n_sistemas_compesa"
)
painel <- painel %>%
  mutate(across(all_of(num_zero_cols), ~ coalesce(.x, 0)))

# 5. Contexto territorial por centroide do hexagono: FCU + Rural/Censo 2022 + Precariedade ----
cli::cli_alert_info("Calculando centroides H3 para cruzamento com FCU 2022 e Censo 2022...")
hex_pts <- h3jsr::cell_to_point(painel$id_hex)
hex_sf <- sf::st_sf(id_hex = painel$id_hex, geometry = sf::st_geometry(hex_pts), crs = 4326)

# 5a. Favelas e Comunidades Urbanas (IBGE 2022 + nao setorizadas)
fcu1 <- sf::st_read(raw_path("periferias/fcu_poligonos/qg_2022_670_fcu_agreg.shp"), quiet = TRUE) %>%
  filter(sigla_uf == "PE" | cd_uf == "26") %>%
  sf::st_transform(4326) %>%
  sf::st_make_valid() %>%
  select(cd_fcu)

fcu2 <- sf::st_read(raw_path("periferias/fcu_nao_setorizadas/geopackages_n_setorizadas.shp"), quiet = TRUE) %>%
  filter(uf == "PE" | substr(as.character(codmun), 1, 2) == "26") %>%
  sf::st_transform(4326) %>%
  sf::st_make_valid() %>%
  transmute(cd_fcu = paste0("NS_", codagsn))

fcu_all <- bind_rows(fcu1, fcu2)
cli::cli_alert_info("Poligonos FCU PE carregados: {nrow(fcu1)} oficiais + {nrow(fcu2)} nao setorizados.")

idx_fcu <- sf::st_intersects(hex_sf, fcu_all)
painel <- painel %>%
  mutate(
    n_fcus = lengths(idx_fcu),
    flag_fcu = n_fcus > 0L
  )

# 5b. Setor censitario 2022 (rural/urbano + domicilios + flag favela Censo)
cli::cli_alert_info("Cruzando com setores censitarios Censo 2022 (geobr + censobr)...")
tracts_sf <- geobr::read_census_tract(code_tract = "PE", year = 2022, showProgress = FALSE) %>%
  sf::st_transform(4326) %>%
  sf::st_make_valid() %>%
  transmute(code_tract = as.character(code_tract))

j_tract <- sf::st_join(hex_sf, tracts_sf, join = sf::st_within, left = TRUE) %>%
  sf::st_drop_geometry() %>%
  distinct(id_hex, .keep_all = TRUE)

censo_basico <- censobr::read_tracts(year = 2022, dataset = "Basico", as_data_frame = FALSE, showProgress = FALSE) %>%
  filter(code_state == 26L | substr(as.character(code_tract), 1, 2) == "26") %>%
  select(code_tract, code_situacao, situacao, code_favela) %>%
  collect() %>%
  mutate(code_tract = as.character(code_tract))

censo_dom <- censobr::read_tracts(year = 2022, dataset = "Domicilio", as_data_frame = FALSE, showProgress = FALSE) %>%
  filter(code_state == 26L | substr(as.character(code_tract), 1, 2) == "26") %>%
  select(code_tract, any_of(c("domicilio01_V00001", "domicilio01_V00002"))) %>%
  collect() %>%
  mutate(code_tract = as.character(code_tract))

# 5c. Malha de precariedade viaria (OSM + Censo) agregada por setor censitario
cli::cli_alert_info("Agregando malha_precariedade_PE.parquet por setor censitario...")
mp_path <- raw_path("periferias/malha_precariedade_PE.parquet")
mp_setor <- arrow::read_parquet(mp_path, mmap = FALSE) %>%
  mutate(code_tract = as.character(code_tract)) %>%
  group_by(code_tract) %>%
  summarise(
    via_n_trechos = n(),
    via_prop_problema = mean(as.numeric(prop_problema), na.rm = TRUE),
    via_prop_bueiro = mean(as.numeric(prop_bueiro), na.rm = TRUE),
    via_prop_calcada = mean(as.numeric(prop_calcada), na.rm = TRUE),
    via_prop_ilum = mean(as.numeric(prop_ilum), na.rm = TRUE),
    via_prop_pav = mean(as.numeric(prop_pav), na.rm = TRUE),
    .groups = "drop"
  )

painel <- painel %>%
  left_join(j_tract, by = "id_hex") %>%
  left_join(censo_basico, by = "code_tract") %>%
  left_join(censo_dom, by = "code_tract") %>%
  left_join(mp_setor, by = "code_tract") %>%
  rename(
    censo_dom_v00001 = any_of("domicilio01_V00001"),
    censo_dom_v00002 = any_of("domicilio01_V00002")
  ) %>%
  mutate(
    flag_rural = case_when(
      !is.na(situacao) ~ grepl("Rural", situacao, ignore.case = TRUE),
      !is.na(code_situacao) ~ as.character(code_situacao) %in% c("5", "6", "7", "8"),
      TRUE ~ NA
    ),
    flag_favela_censo = !is.na(code_favela) & nzchar(as.character(code_favela)),
    flag_fcu = coalesce(flag_fcu, FALSE) | coalesce(flag_favela_censo, FALSE),
    n_fontes_obras_ativas = (cno_total > 0) + (mcmv_proj_n > 0) + (obrasgov_n > 0) +
      (cehab_obras > 0) + (sehab_n > 0) + (perpart_n > 0),
    flag_descompasso_rd_q12 = !is.na(quintil_rd) & quintil_rd %in% c("Q1", "Q2") &
      coalesce(pop_ph, 0) >= 100 &
      (cno_resid_multifam + cno_resid_pop + mcmv_proj_n + sehab_n) == 0
  )

# 6. Fail-fast e gravacao ----
if (nrow(painel) == 0L) cli::cli_abort("Painel H3 res 8 com 0 linhas!")
if (n_distinct(painel$id_hex) != nrow(painel)) cli::cli_abort("Chave id_hex duplicada no painel H3!")

out_file <- out_path("parquet/df_painel_obras_h3_res8_pe.parquet")
arrow::write_parquet(painel, out_file)

cli::cli_alert_success("Painel salvo: {.path {out_file}} ({nrow(painel)} hexagonos x {ncol(painel)} cols)")
cat("flag_fcu:\n"); print(table(painel$flag_fcu, useNA = "ifany"))
cat("flag_rural:\n"); print(table(painel$flag_rural, useNA = "ifany"))
cat("n_fontes_obras_ativas:\n"); print(table(painel$n_fontes_obras_ativas, useNA = "ifany"))
cat("flag_descompasso_rd_q12:\n"); print(table(painel$flag_descompasso_rd_q12, useNA = "ifany"))

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
