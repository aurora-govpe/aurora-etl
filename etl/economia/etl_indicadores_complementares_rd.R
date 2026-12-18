# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# SCRIPT: etl/economia/etl_indicadores_complementares_rd.R
# Objetivo: Agrega indicadores municipais complementares para as 12 RDs de
#           Pernambuco (2015-2025) a partir da camada Gold (parquet/ e
#           rodovias_extensoes_sf.rds).
# Saída:    out_path("parquet/df_indicadores_complementares_rd.parquet")
# ==============================================================================

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
  library(tidyr)
  library(sf)
})

if (!exists("out_path")) {
  stop("Helper out_path() não encontrado. Verifique R/paths.R.")
}

out_parquet <- out_path("parquet/df_indicadores_complementares_rd.parquet")
dir.create(dirname(out_parquet), showWarnings = FALSE, recursive = TRUE)

read_pq <- function(fname) {
  p <- out_path("parquet", fname)
  if (exists("s3_ensure_path")) s3_ensure_path(p)
  if (!file.exists(p)) {
    stop("Arquivo obrigatório não encontrado: ", p)
  }
  arrow::read_parquet(p, mmap = FALSE)
}

# 1. Tabela mestra territorial (185 municípios -> 12 RDs) + cod_rd oficial
dem <- read_pq("df_demografia_pe.parquet") %>%
  mutate(
    ibge7 = as.character(ibge7),
    ibge6 = as.character(ibge6),
    rd = as.character(regiao_de_desenvolvimento)
  )

hhi_ref <- read_pq("df_hhi_rd.parquet") %>%
  distinct(rd, cod_rd)

rd_master <- dem %>%
  group_by(rd) %>%
  summarise(
    n_mun = n(),
    area_km2 = sum(area_km2, na.rm = TRUE),
    pop_2026_demog = sum(pop_2026, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  left_join(hhi_ref, by = "rd")

# 2. População municipal (2019-2021, 2024-2026) -> agregada por RD
pop_mun <- read_pq("dados_populacao_mun_pe.parquet") %>%
  mutate(
    ibge7 = as.character(locality_id),
    ano = as.integer(period),
    pop = suppressWarnings(as.numeric(value))
  ) %>%
  inner_join(dem %>% select(ibge7, ibge6, rd), by = "ibge7")

pop_rd_ano <- pop_mun %>%
  group_by(rd, ano) %>%
  summarise(pop_rd = sum(pop, na.rm = TRUE), .groups = "drop")

pop_rd_wide <- pop_rd_ano %>%
  pivot_wider(names_from = ano, values_from = pop_rd, names_prefix = "pop_")

# Peso populacional por município para médias ponderadas (usa pop_2026 de df_demografia_pe como peso fixo consistente 185/185)
dem_peso <- dem %>%
  select(ibge7, ibge6, rd, peso_pop = pop_2026)

# 3. df_indicadores.parquet (chave ibge6, coluna indicador em character)
ind_raw <- read_pq("df_indicadores.parquet") %>%
  select(-any_of("rd")) %>%
  mutate(
    ibge6 = as.character(ibge6),
    ano = as.integer(ano),
    val_num = suppressWarnings(as.numeric(indicador))
  ) %>%
  inner_join(dem_peso, by = "ibge6")

agg_ind_sum <- function(siglas) {
  ind_raw %>%
    filter(sigla_indicador %in% siglas, !is.na(val_num)) %>%
    group_by(rd, ano, sigla_indicador) %>%
    summarise(val = sum(val_num, na.rm = TRUE), .groups = "drop") %>%
    pivot_wider(names_from = sigla_indicador, values_from = val)
}

agg_ind_wpop <- function(siglas) {
  ind_raw %>%
    filter(sigla_indicador %in% siglas, !is.na(val_num)) %>%
    group_by(rd, ano, sigla_indicador) %>%
    summarise(val = weighted.mean(val_num, w = peso_pop, na.rm = TRUE), .groups = "drop") %>%
    pivot_wider(names_from = sigla_indicador, values_from = val)
}

# 3a. Séries anuais (2015-2025)
ind_sum_ano <- agg_ind_sum(c(
  "estab_agro", "estab_ind", "estab_serv", "estab_alta_tec",
  "exp_total", "imp_total", "exp_alta_tec", "mvi"
))

ind_wpop_ano <- agg_ind_wpop(c(
  "sal_avg_sup", "dens_scm", "cob_pop_4g5g", "cob_fibra", "ibc_anatel",
  "ideb_5ano", "ideb_9ano",
  "ind_envelhecimento", "rd_jovem", "rd_idosa", "pct_pia"
))

# 3b. Snapshots fixos / séries defasadas de df_indicadores
pib_2023_rd <- ind_raw %>%
  filter(sigla_indicador == "pib_1000", ano == 2023, !is.na(val_num)) %>%
  group_by(rd) %>%
  summarise(pib_1000_2023 = sum(val_num, na.rm = TRUE), .groups = "drop") %>%
  left_join(pop_rd_wide %>% select(rd, pop_2024), by = "rd") %>%
  mutate(
    pibpc_2023 = (pib_1000_2023 * 1000) / pop_2024,
    pibpc_2023_pop_ref = 2024L
  ) %>%
  select(rd, pib_1000_2023, pibpc_2023, pibpc_2023_pop_ref)

vab_2021_rd <- ind_raw %>%
  filter(sigla_indicador %in% c("vab_agro", "vab_ind", "vab_serv", "vab_adm"), ano == 2021, !is.na(val_num)) %>%
  group_by(rd, sigla_indicador) %>%
  summarise(val = sum(val_num, na.rm = TRUE), .groups = "drop") %>%
  pivot_wider(names_from = sigla_indicador, values_from = val) %>%
  mutate(
    vab_total_2021 = vab_agro + vab_ind + vab_serv + vab_adm,
    vab_agro_pct_2021 = 100 * vab_agro / vab_total_2021,
    vab_ind_pct_2021 = 100 * vab_ind / vab_total_2021,
    vab_serv_pct_2021 = 100 * vab_serv / vab_total_2021,
    vab_adm_pct_2021 = 100 * vab_adm / vab_total_2021
  ) %>%
  select(rd, vab_total_2021, vab_agro_pct_2021, vab_ind_pct_2021, vab_serv_pct_2021, vab_adm_pct_2021)

urb_2022_rd <- ind_raw %>%
  filter(sigla_indicador == "perc_pop_urb", ano == 2022, !is.na(val_num)) %>%
  group_by(rd) %>%
  summarise(perc_pop_urb_2022 = weighted.mean(val_num, w = peso_pop, na.rm = TRUE), .groups = "drop")

ivcad_2026_rd <- ind_raw %>%
  filter(sigla_indicador == "ivcad", ano == 2026, !is.na(val_num)) %>%
  group_by(rd) %>%
  summarise(ivcad_2026 = weighted.mean(val_num, w = peso_pop, na.rm = TRUE), .groups = "drop")

capag_2026_rd <- ind_raw %>%
  filter(sigla_indicador == "capag", ano == 2026) %>%
  group_by(rd) %>%
  summarise(
    capag_a_b_n = sum(indicador %in% c("A+", "A", "B+", "B"), na.rm = TRUE),
    capag_c_n = sum(indicador == "C", na.rm = TRUE),
    capag_nd_n = sum(!(indicador %in% c("A+", "A", "B+", "B", "C")), na.rm = TRUE),
    .groups = "drop"
  )

# 4. df_indicadores_caracterizacao_wide.parquet (ETEs, vagas técnicas, IDEB EM 2023)
wide_rd <- read_pq("df_indicadores_caracterizacao_wide.parquet") %>%
  mutate(ibge7 = as.character(cod_ibge)) %>%
  inner_join(dem %>% select(ibge7, rd), by = "ibge7") %>%
  group_by(rd) %>%
  summarise(
    qtd_etes_total = sum(qtd_etes_total, na.rm = TRUE),
    vagas_tec_integrado_ano = sum(vagas_estaduais_ensino_tecnico_integrado_ano, na.rm = TRUE),
    ideb_em_2023 = weighted.mean(ideb_ensino_medio_2023, w = populacao_municipio, na.rm = TRUE),
    .groups = "drop"
  )

# 5. Novo Caged (202410-202609) -> saldo 2025 e 2026 (9m)
caged_rd <- read_pq("df_caged_municipios_cnae_pe.parquet") %>%
  mutate(ibge6 = as.character(cod_mun_ibge)) %>%
  inner_join(dem %>% select(ibge6, rd), by = "ibge6") %>%
  group_by(rd, ano) %>%
  summarise(saldo = sum(saldo_liquido, na.rm = TRUE), .groups = "drop") %>%
  filter(ano %in% c(2025, 2026)) %>%
  pivot_wider(names_from = ano, values_from = saldo, names_prefix = "caged_saldo_") %>%
  rename(caged_saldo_2026_9m = caged_saldo_2026)

# 6. Empresas ativas e MEI (2026)
emp_rd <- read_pq("df_empresas_resumo_municipal.parquet") %>%
  mutate(ibge6 = as.character(cod_ibge)) %>%
  inner_join(dem %>% select(ibge6, rd), by = "ibge6") %>%
  group_by(rd) %>%
  summarise(
    empresas_ativas_2026 = sum(total_ativas, na.rm = TRUE),
    empresas_mei_2026 = sum(total_mei, na.rm = TRUE),
    taxa_meizacao_2026 = 100 * empresas_mei_2026 / empresas_ativas_2026,
    empresas_saldo_12m_2026 = sum(saldo_12m, na.rm = TRUE),
    .groups = "drop"
  )

# 7. CadÚnico e Bolsa Família (último ano_mes disponível)
cad_raw <- read_pq("df_cadunico_familias_renda_pe.parquet") %>%
  mutate(ibge6 = as.character(cod_mun_ibge)) %>%
  inner_join(dem %>% select(ibge6, rd), by = "ibge6")
cad_max_mes <- max(cad_raw$ano_mes, na.rm = TRUE)
cad_rd <- cad_raw %>%
  filter(ano_mes == cad_max_mes) %>%
  group_by(rd) %>%
  summarise(
    cadunico_ano_mes = as.character(cad_max_mes),
    cadunico_fam_pobreza = sum(qtd_fam_pobreza, na.rm = TRUE),
    cadunico_fam_baixa_renda = sum(qtd_fam_baixa_renda, na.rm = TRUE),
    cadunico_fam_total = sum(total_familias_cadastradas_faixas, na.rm = TRUE),
    .groups = "drop"
  )

bf_raw <- read_pq("df_bolsa_familia_beneficios_tipo_pe.parquet") %>%
  mutate(ibge6 = as.character(cod_mun_ibge)) %>%
  inner_join(dem %>% select(ibge6, rd), by = "ibge6")
bf_max_mes <- max(bf_raw$ano_mes, na.rm = TRUE)
bf_rd <- bf_raw %>%
  filter(ano_mes == bf_max_mes) %>%
  group_by(rd) %>%
  summarise(
    bf_ano_mes = as.character(bf_max_mes),
    bf_familias = sum(ben_familiar_bf, na.rm = TRUE),
    bf_primeira_infancia = sum(ben_primeira_infancia_bpi, na.rm = TRUE),
    .groups = "drop"
  )

# 8. Finanças públicas (dados_fiscais.parquet: RREO 6º bimestre + receitas_municipais_pe.parquet)
fisc_rd <- read_pq("dados_fiscais.parquet") %>%
  mutate(ibge7 = as.character(cod_ibge), ano = as.integer(exercicio)) %>%
  filter(
    periodicidade == "Bimestral",
    periodo == 6,
    indicador %in% c("Receita Corrente Líquida", "Receitas de Impostos", "Investimentos - Liq.", "Despesas de Pessoal - Liq.")
  ) %>%
  inner_join(dem %>% select(ibge7, rd), by = "ibge7") %>%
  group_by(rd, ano, indicador) %>%
  summarise(
    val = sum(valor, na.rm = TRUE),
    n_mun_fisc = n_distinct(ibge7),
    .groups = "drop"
  ) %>%
  pivot_wider(names_from = indicador, values_from = val) %>%
  rename(
    siconfi_rcl = `Receita Corrente Líquida`,
    siconfi_impostos = `Receitas de Impostos`,
    siconfi_investimentos = `Investimentos - Liq.`,
    siconfi_pessoal = `Despesas de Pessoal - Liq.`
  ) %>%
  mutate(
    siconfi_impostos_rcl_pct = 100 * siconfi_impostos / siconfi_rcl,
    siconfi_invest_rcl_pct = 100 * siconfi_investimentos / siconfi_rcl,
    siconfi_pessoal_rcl_pct = 100 * siconfi_pessoal / siconfi_rcl
  )

rec_rd <- read_pq("receitas_municipais_pe.parquet") %>%
  mutate(ibge7 = as.character(cod_ibge), ano = as.integer(ano)) %>%
  inner_join(dem %>% select(ibge7, rd), by = "ibge7") %>%
  group_by(rd, ano) %>%
  summarise(
    cota_icms = sum(cota_icms, na.rm = TRUE),
    fpm = sum(fpm, na.rm = TRUE),
    .groups = "drop"
  )

# 9. Rodovias (extensão em km por RD)
rod_path <- out_path("rodovias_extensoes_sf.rds")
if (exists("s3_ensure_path")) s3_ensure_path(rod_path)
if (!file.exists(rod_path)) {
  stop("Arquivo obrigatório não encontrado: ", rod_path)
}
rod_rd <- readRDS(rod_path) %>%
  sf::st_drop_geometry() %>%
  group_by(rd) %>%
  summarise(rodovias_ext_km = sum(ext, na.rm = TRUE), .groups = "drop")

# 10. PNADC (escala UF - último trimestre disponível para PE)
pnadc_pe <- read_pq("df_pnadc_mercado_trabalho_pe.parquet") %>%
  filter(localidade == "Pernambuco") %>%
  arrange(desc(ano_trimestre)) %>%
  slice(1) %>%
  transmute(
    pnadc_uf_trimestre = as.character(ano_trimestre),
    pnadc_uf_desocupacao = taxa_desocupacao,
    pnadc_uf_subutilizacao = taxa_subutilizacao,
    pnadc_uf_participacao = taxa_participacao_ft,
    pnadc_uf_rend_real = rendimento_real_habitual_todos
  )

# 11. Painel consolidado (12 RDs x anos 2015:2025)
grid_rd_ano <- expand_grid(rd = rd_master$rd, ano = 2015:2025)

df_comp_rd <- grid_rd_ano %>%
  left_join(rd_master, by = "rd") %>%
  left_join(pop_rd_ano, by = c("rd", "ano")) %>%
  left_join(ind_sum_ano, by = c("rd", "ano")) %>%
  left_join(ind_wpop_ano, by = c("rd", "ano")) %>%
  left_join(fisc_rd, by = c("rd", "ano")) %>%
  left_join(rec_rd, by = c("rd", "ano")) %>%
  left_join(pib_2023_rd, by = "rd") %>%
  left_join(vab_2021_rd, by = "rd") %>%
  left_join(urb_2022_rd, by = "rd") %>%
  left_join(ivcad_2026_rd, by = "rd") %>%
  left_join(capag_2026_rd, by = "rd") %>%
  left_join(wide_rd, by = "rd") %>%
  left_join(caged_rd, by = "rd") %>%
  left_join(emp_rd, by = "rd") %>%
  left_join(cad_rd, by = "rd") %>%
  left_join(bf_rd, by = "rd") %>%
  left_join(rod_rd, by = "rd") %>%
  cross_join(pnadc_pe) %>%
  mutate(
    # Taxa MVI calculada pela razão das somas usando população do ano (ou pop_2026_demog se ano sem série em pop_mun)
    pop_mvi_ref = coalesce(pop_rd, pop_2026_demog),
    tx_mvi_razao = 100000 * mvi / pop_mvi_ref
  ) %>%
  arrange(cod_rd, ano)

# Validações fail-fast antes de gravar
if (nrow(df_comp_rd) == 0L) {
  stop("Tabela consolidada df_comp_rd vazia (0 linhas). Abortando.")
}
if (nrow(distinct(df_comp_rd, ano, rd)) != nrow(df_comp_rd)) {
  stop("Chave primária (ano, rd) duplicada em df_comp_rd. Abortando.")
}

num_cols <- names(df_comp_rd)[vapply(df_comp_rd, is.numeric, logical(1))]
has_nan_inf <- vapply(df_comp_rd[num_cols], function(x) any(is.nan(x) | is.infinite(x)), logical(1))
if (any(has_nan_inf)) {
  stop("Valores NaN/Inf detectados nas colunas: ", paste(names(has_nan_inf)[has_nan_inf], collapse = ", "))
}

arrow::write_parquet(df_comp_rd, out_parquet)

cat("SUCESSO: df_indicadores_complementares_rd.parquet gerado em ", out_parquet, "\n", sep = "")
cat("Linhas:", nrow(df_comp_rd), "| Colunas:", ncol(df_comp_rd), "\n")
cat("RDs:", n_distinct(df_comp_rd$rd), "| Anos:", min(df_comp_rd$ano), "-", max(df_comp_rd$ano), "\n")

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
