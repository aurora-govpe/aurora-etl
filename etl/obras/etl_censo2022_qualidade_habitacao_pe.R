# ETL Qualidade da Habitacao - Censo 2022 por Setor Censitario (PE)
# Fonte: censobr::read_tracts(2022, "Basico" e "Domicilio")
# Codigos verificados no dicionario oficial IBGE (2022_dictionary_tracts.xlsx).
# Saidas (aditivas em DIR_OUT_AURORA/parquet/):
#   - df_censo2022_qualidade_hab_setor_pe.parquet (nivel setor censitario)
#   - df_censo2022_qualidade_hab_mun_pe.parquet   (agregado 185 municipios)
# E enriquece de forma aditiva:
#   - df_painel_obras_h3_res8_pe.parquet (join por code_tract)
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
  library(stringr)
})

for (.h in c("etl/obras/_geo_helpers.R", "_geo_helpers.R")) {
  if (file.exists(.h)) { source(.h, encoding = "UTF-8"); break }
}

cli::cli_h1("ETL Qualidade da Habitacao - Censo 2022 (PE)")
pe_ref <- load_pe_municipios_ref()

# 1. Basico (situacao urbano/rural + favela) ----
cli::cli_alert_info("Lendo Censo 2022 Basico (PE)...")
basico <- censobr::read_tracts(year = 2022, dataset = "Basico", as_data_frame = FALSE, showProgress = FALSE) %>%
  filter(code_state == 26L | substr(as.character(code_tract), 1, 2) == "26") %>%
  select(code_tract, code_muni, code_situacao, situacao, code_favela, name_favela, area_km2) %>%
  collect() %>%
  mutate(
    code_tract = as.character(code_tract),
    ibge7 = normalize_ibge7(code_muni),
    ibge6 = normalize_ibge6(code_muni),
    flag_rural = case_when(
      !is.na(situacao) ~ grepl("Rural", situacao, ignore.case = TRUE),
      !is.na(code_situacao) ~ as.character(code_situacao) %in% c("5", "6", "7", "8"),
      TRUE ~ NA
    ),
    flag_favela_censo = !is.na(code_favela) & nzchar(as.character(code_favela))
  ) %>%
  distinct(code_tract, .keep_all = TRUE)

# 2. Domicilio (codigos oficiais verificados no dicionario IBGE 2022) ----
cli::cli_alert_info("Lendo Censo 2022 Domicilio (PE)...")
vars_dom <- c(
  "code_tract",
  # Contagens e tipos precarios (domicilio01)
  "domicilio01_V00001", # DPPO (permanentes ocupados)
  "domicilio01_V00002", # DPIO (improvisados ocupados)
  "domicilio01_V00050", # Casa de comodos ou cortico
  "domicilio01_V00052", # Estrutura residencial permanente degradada ou inacabada
  # Agua (domicilio02)
  "domicilio02_V00111", # Rede geral de distribuicao
  "domicilio02_V00115", # Carro-pipa
  "domicilio02_V00199", # Encanada ate dentro de casa
  "domicilio02_V00201", # Nao chega encanada ao domicilio
  # Banheiro (domicilio02)
  "domicilio02_V00236", # Apenas banheiro de uso comum
  "domicilio02_V00237", # Apenas sanitario ou buraco
  "domicilio02_V00238", # Sem banheiro nem sanitario
  # Esgoto (domicilio02)
  "domicilio02_V00309", # Rede geral ou pluvial
  "domicilio02_V00310", # Fossa septica/filtro ligada a rede
  "domicilio02_V00311", # Fossa septica/filtro nao ligada a rede
  "domicilio02_V00312", # Fossa rudimentar ou buraco
  "domicilio02_V00313", # Vala
  "domicilio02_V00314", # Rio, lago, corrego ou mar
  # Lixo (domicilio02)
  "domicilio02_V00397", # Coletado no domicilio por servico de limpeza
  "domicilio02_V00398", # Depositado em cacamba
  "domicilio02_V00399", # Queimado na propriedade
  "domicilio02_V00400", # Enterrado na propriedade
  "domicilio02_V00401"  # Jogado em terreno baldio, encosta ou area publica
)

dom <- censobr::read_tracts(year = 2022, dataset = "Domicilio", as_data_frame = FALSE, showProgress = FALSE) %>%
  filter(code_state == 26L | substr(as.character(code_tract), 1, 2) == "26") %>%
  select(all_of(vars_dom)) %>%
  collect() %>%
  mutate(code_tract = as.character(code_tract)) %>%
  distinct(code_tract, .keep_all = TRUE)

safe_pct <- function(num, den) {
  ifelse(!is.na(den) & den > 0, round(100 * coalesce(num, 0) / den, 2), NA_real_)
}

setor <- basico %>%
  left_join(dom, by = "code_tract") %>%
  left_join(
    pe_ref %>% select(ibge7, nm_municipio_ref, regiao_de_desenvolvimento, macrorregiao, regiao_de_saude),
    by = "ibge7"
  ) %>%
  mutate(
    dom_perm = as.numeric(domicilio01_V00001),
    dom_improv = as.numeric(domicilio01_V00002),
    dom_cortico = as.numeric(domicilio01_V00050),
    dom_degradado = as.numeric(domicilio01_V00052),
    dom_total_ocup = coalesce(dom_perm, 0) + coalesce(dom_improv, 0),
    dom_precarios_tipo = coalesce(dom_improv, 0) + coalesce(dom_cortico, 0) + coalesce(dom_degradado, 0),

    agua_rede = as.numeric(domicilio02_V00111),
    agua_pipa = as.numeric(domicilio02_V00115),
    agua_encanada_casa = as.numeric(domicilio02_V00199),
    agua_nao_encanada = as.numeric(domicilio02_V00201),

    banheiro_comum = as.numeric(domicilio02_V00236),
    banheiro_buraco = as.numeric(domicilio02_V00237),
    sem_banheiro = as.numeric(domicilio02_V00238),
    banheiro_inadequado = coalesce(banheiro_comum, 0) + coalesce(banheiro_buraco, 0) + coalesce(sem_banheiro, 0),

    esgoto_rede = as.numeric(domicilio02_V00309),
    esgoto_fossa_lig = as.numeric(domicilio02_V00310),
    esgoto_fossa_nlig = as.numeric(domicilio02_V00311),
    esgoto_adequado = coalesce(esgoto_rede, 0) + coalesce(esgoto_fossa_lig, 0) + coalesce(esgoto_fossa_nlig, 0),
    esgoto_rudimentar = as.numeric(domicilio02_V00312),
    esgoto_vala = as.numeric(domicilio02_V00313),
    esgoto_rio_mar = as.numeric(domicilio02_V00314),
    esgoto_inadequado = coalesce(esgoto_rudimentar, 0) + coalesce(esgoto_vala, 0) + coalesce(esgoto_rio_mar, 0),

    lixo_coletado = coalesce(as.numeric(domicilio02_V00397), 0) + coalesce(as.numeric(domicilio02_V00398), 0),
    lixo_terreno_baldio = as.numeric(domicilio02_V00401),
    lixo_nao_coletado = coalesce(as.numeric(domicilio02_V00399), 0) +
      coalesce(as.numeric(domicilio02_V00400), 0) +
      coalesce(as.numeric(domicilio02_V00401), 0),

    # Percentuais
    pct_dom_improv = safe_pct(dom_improv, dom_total_ocup),
    pct_dom_precarios_tipo = safe_pct(dom_precarios_tipo, dom_total_ocup),
    pct_sem_agua_rede = ifelse(!is.na(dom_perm) & dom_perm > 0, round(100 * pmax(0, dom_perm - coalesce(agua_rede, 0)) / dom_perm, 2), NA_real_),
    pct_agua_nao_encanada = safe_pct(agua_nao_encanada, dom_perm),
    pct_banheiro_inadequado = safe_pct(banheiro_inadequado, dom_perm),
    pct_sem_banheiro = safe_pct(sem_banheiro, dom_perm),
    pct_esgoto_inadequado = safe_pct(esgoto_inadequado, dom_perm),
    pct_lixo_nao_coletado = safe_pct(lixo_nao_coletado, dom_perm),

    # Indice sintetico de precariedade habitacional (0 = melhor, 1 = mais precario)
    # Media simples dos 4 componentes de inadequacao domiciliar (escala 0-1)
    indice_precariedade_hab = round(rowMeans(
      cbind(
        pmin(100, pmax(0, pct_agua_nao_encanada)) / 100,
        pmin(100, pmax(0, pct_esgoto_inadequado)) / 100,
        pmin(100, pmax(0, pct_banheiro_inadequado)) / 100,
        pmin(100, pmax(0, pct_lixo_nao_coletado)) / 100
      ),
      na.rm = TRUE
    ), 4)
  ) %>%
  mutate(indice_precariedade_hab = if_else(is.nan(indice_precariedade_hab), NA_real_, indice_precariedade_hab)) %>%
  select(-starts_with("domicilio01_"), -starts_with("domicilio02_"), -code_muni)

if (nrow(setor) == 0L) cli::cli_abort("Setor Censo 2022 PE vazio!")
if (n_distinct(setor$code_tract) != nrow(setor)) cli::cli_abort("PK code_tract duplicada!")

# 3. Agregado municipal (185 municipios) ----
mun <- setor %>%
  filter(!is.na(ibge7)) %>%
  group_by(ibge7, ibge6, nm_municipio_ref, regiao_de_desenvolvimento, macrorregiao, regiao_de_saude) %>%
  summarise(
    n_setores = n(),
    n_setores_favela = sum(flag_favela_censo, na.rm = TRUE),
    dom_perm = sum(dom_perm, na.rm = TRUE),
    dom_improv = sum(dom_improv, na.rm = TRUE),
    dom_cortico = sum(dom_cortico, na.rm = TRUE),
    dom_degradado = sum(dom_degradado, na.rm = TRUE),
    dom_total_ocup = sum(dom_total_ocup, na.rm = TRUE),
    agua_rede = sum(agua_rede, na.rm = TRUE),
    agua_nao_encanada = sum(agua_nao_encanada, na.rm = TRUE),
    banheiro_inadequado = sum(banheiro_inadequado, na.rm = TRUE),
    sem_banheiro = sum(sem_banheiro, na.rm = TRUE),
    esgoto_adequado = sum(esgoto_adequado, na.rm = TRUE),
    esgoto_inadequado = sum(esgoto_inadequado, na.rm = TRUE),
    lixo_coletado = sum(lixo_coletado, na.rm = TRUE),
    lixo_nao_coletado = sum(lixo_nao_coletado, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  mutate(
    pct_dom_improv = safe_pct(dom_improv, dom_total_ocup),
    pct_sem_agua_rede = ifelse(dom_perm > 0, round(100 * pmax(0, dom_perm - agua_rede) / dom_perm, 2), NA_real_),
    pct_agua_nao_encanada = safe_pct(agua_nao_encanada, dom_perm),
    pct_banheiro_inadequado = safe_pct(banheiro_inadequado, dom_perm),
    pct_sem_banheiro = safe_pct(sem_banheiro, dom_perm),
    pct_esgoto_inadequado = safe_pct(esgoto_inadequado, dom_perm),
    pct_lixo_nao_coletado = safe_pct(lixo_nao_coletado, dom_perm),
    indice_precariedade_hab = round(rowMeans(
      cbind(
        pmin(100, pmax(0, pct_agua_nao_encanada)) / 100,
        pmin(100, pmax(0, pct_esgoto_inadequado)) / 100,
        pmin(100, pmax(0, pct_banheiro_inadequado)) / 100,
        pmin(100, pmax(0, pct_lixo_nao_coletado)) / 100
      ),
      na.rm = TRUE
    ), 4)
  )

out_dir <- out_path("parquet")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
arrow::write_parquet(setor, file.path(out_dir, "df_censo2022_qualidade_hab_setor_pe.parquet"))
arrow::write_parquet(mun, file.path(out_dir, "df_censo2022_qualidade_hab_mun_pe.parquet"))
cli::cli_alert_success(
  "Salvos: df_censo2022_qualidade_hab_setor_pe.parquet ({nrow(setor)} setores) e df_censo2022_qualidade_hab_mun_pe.parquet ({nrow(mun)} munis)"
)

# 4. Enriquece de forma aditiva o painel H3 res 8 (se existir) ----
painel_path <- file.path(out_dir, "df_painel_obras_h3_res8_pe.parquet")
if (file.exists(painel_path)) {
  cli::cli_alert_info("Enriquecendo df_painel_obras_h3_res8_pe.parquet com indicadores Censo 2022...")
  cols_add <- c(
    "code_tract", "dom_perm", "dom_improv", "dom_cortico", "dom_degradado",
    "pct_dom_improv", "pct_dom_precarios_tipo", "pct_sem_agua_rede",
    "pct_agua_nao_encanada", "pct_banheiro_inadequado", "pct_sem_banheiro",
    "pct_esgoto_inadequado", "pct_lixo_nao_coletado", "indice_precariedade_hab"
  )
  painel <- arrow::read_parquet(painel_path, mmap = FALSE) %>%
    select(-any_of(setdiff(cols_add, "code_tract"))) %>%
    left_join(setor %>% select(all_of(cols_add)), by = "code_tract")
  if (n_distinct(painel$id_hex) != nrow(painel)) cli::cli_abort("Join duplicou id_hex no painel H3!")
  arrow::write_parquet(painel, painel_path)
  cli::cli_alert_success("Painel H3 atualizado: {nrow(painel)} hexagonos x {ncol(painel)} cols.")
}

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_), since = .garage_t0)
}
