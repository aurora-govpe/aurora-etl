# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: FASE 4 - PAINEL CONSOLIDADO MULTI-LENTE DAS REDES URBANAS DE PE
# Unifica Fases 1, 2 e 3 (Território, Saúde, Educação, Economia e Infraestrutura)
# ==============================================================================

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
  library(tidyr)
  library(cli)
})

options(scipen = 999)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

ler_gold <- function(nome_arq) {
  p <- out_path("parquet", nome_arq)
  if (exists("s3_ensure_path")) try(s3_ensure_path(p), silent = TRUE)
  if (!file.exists(p)) cli_abort("Insumo Gold obrigatório ausente: {.path {p}}")
  read_parquet(p, mmap = FALSE)
}

cli_alert_info("Carregando insumos das Fases 1, 2 e 3...")

df_part   <- ler_gold("regic_redes_particao_pe.parquet")
df_gen    <- ler_gold("df_censo2022_genero_domicilios_pe.parquet")
df_icsap  <- ler_gold("saude_icsap_mun_pe.parquet")
df_cnes   <- ler_gold("saude_cnes_leitos_mun_pe.parquet")
df_sih_cd <- ler_gold("saude_sih_condepe_ref_pe.parquet")
df_ed_bas <- ler_gold("educacao_basica_mun_redes_pe.parquet")
df_ed_sup <- ler_gold("educacao_superior_mun_redes_pe.parquet")
df_econ   <- ler_gold("economia_perfil_mun_redes_pe.parquet")
df_infra  <- ler_gold("infraestrutura_mun_redes_pe.parquet")
df_mf     <- ler_gold("economia_rede_matriz_filial_pe.parquet")

df_ed_bas_red <- ler_gold("educacao_basica_redes_pe.parquet")
df_ed_sup_red <- ler_gold("educacao_superior_redes_pe.parquet")
df_econ_red   <- ler_gold("economia_perfil_redes_pe.parquet")
df_infra_red  <- ler_gold("infraestrutura_redes_pe.parquet")

# ------------------------------------------------------------------------------
# 1. Consolidado Municipal (185 municípios)
# ------------------------------------------------------------------------------
df_sih_med <- df_sih_cd %>%
  filter(complexidade == "media") %>%
  select(ibge7, saude_m_tempo_med_min = tempo_medio_min, saude_m_pct_local = pct_local, saude_m_centro_ref = centro_ref_nome)

df_sih_alta <- df_sih_cd %>%
  filter(complexidade == "alta") %>%
  select(ibge7, saude_a_tempo_med_min = tempo_medio_min, saude_a_pct_local = pct_local, saude_a_centro_ref = centro_ref_nome)

df_painel_mun <- df_part %>%
  left_join(df_gen %>% select(ibge7, pct_mulheres_2022, pct_dom_resp_mulher_2022), by = "ibge7") %>%
  left_join(
    df_icsap %>% select(ibge7, internacoes_total, internacoes_media, internacoes_alta, icsap_total, pct_icsap, taxa_icsap_10k, partos_total, partos_alto_risco, pct_parto_local, pct_parto_ar_local),
    by = "ibge7"
  ) %>%
  left_join(
    df_cnes %>% select(ibge7, n_hospitais_sus, leitos_sus, leitos_uti_sus, max_grupos_hc, leitos_sus_por_mil),
    by = "ibge7"
  ) %>%
  left_join(df_sih_med, by = "ibge7") %>%
  left_join(df_sih_alta, by = "ibge7") %>%
  left_join(df_ed_bas %>% select(ibge7, ideb_5ano = valor_ideb_5ano, ideb_9ano = valor_ideb_9ano), by = "ibge7") %>%
  left_join(
    df_ed_sup %>% select(ibge7, destino_regic_ensino, n_ies_ofertantes, matriculas_sup_total = matriculas_total, matriculas_sup_pres = matriculas_pres, matriculas_sup_ead = matriculas_ead, pct_sup_presencial = pct_presencial, mat_pres_por_10k_hab),
    by = "ibge7"
  ) %>%
  left_join(
    df_econ %>% select(ibge7, total_ativas, total_mei, saldo_12m_empresas, rais_empregos, rais_salario_medio, caged_saldo, credito_rural_valor),
    by = "ibge7"
  ) %>%
  left_join(df_infra %>% select(ibge7, isolado_60km, ibc_anatel, pct_agua_rede, pct_esgoto_rede, any_of("fonte_saneamento")), by = "ibge7")

if (nrow(df_painel_mun) != 185L) {
  cli_abort("Esperados 185 municípios no painel consolidado; obtidos: {nrow(df_painel_mun)}")
}
if (anyDuplicated(df_painel_mun$ibge7) > 0) {
  cli_abort("Chave primária 'ibge7' duplicada em painel_redes_municipios_pe.")
}

write_parquet(df_painel_mun, out_path("parquet/painel_redes_municipios_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 2. Consolidado por Rede Imediata (25 redes)
# ------------------------------------------------------------------------------
df_saude_red <- df_painel_mun %>%
  group_by(rede_imediata) %>%
  summarise(
    internacoes_total = sum(internacoes_total, na.rm = TRUE),
    icsap_total       = sum(icsap_total, na.rm = TRUE),
    partos_total      = sum(partos_total, na.rm = TRUE),
    n_hospitais_sus   = sum(n_hospitais_sus, na.rm = TRUE),
    leitos_sus        = sum(leitos_sus, na.rm = TRUE),
    leitos_uti_sus    = sum(leitos_uti_sus, na.rm = TRUE),
    pop_2022_saude    = sum(pop_2022, na.rm = TRUE),
    taxa_icsap_10k_rede = round((icsap_total / pop_2022_saude) * 10000, 2),
    leitos_sus_mil_rede = round((leitos_sus / pop_2022_saude) * 1000, 2),
    .groups = "drop"
  ) %>%
  select(-pop_2022_saude)

# Filiais comandadas por matrizes da rede vs. filiais instaladas na rede
df_mf_origem <- df_mf %>%
  filter(!is.na(rede_matriz)) %>%
  group_by(rede_imediata = rede_matriz) %>%
  summarise(filiais_comandadas_fora_ou_dentro = sum(n_filiais, na.rm = TRUE), .groups = "drop")

df_mf_destino <- df_mf %>%
  filter(!is.na(rede_filial)) %>%
  group_by(rede_imediata = rede_filial) %>%
  summarise(filiais_recebidas = sum(n_filiais, na.rm = TRUE), .groups = "drop")

df_painel_rede <- df_econ_red %>%
  left_join(df_saude_red, by = "rede_imediata") %>%
  left_join(df_ed_bas_red %>% select(rede_imediata, n_gres_atendidas, ideb_5ano_pond, ideb_9ano_pond), by = "rede_imediata") %>%
  left_join(df_ed_sup_red %>% select(rede_imediata, n_mun_com_pres, n_ies_sediadas, matriculas_sup_total = matriculas_total, matriculas_sup_pres = matriculas_pres, matriculas_sup_ead = matriculas_ead, mat_pres_por_10k, pct_sup_presencial = pct_presencial, pct_sup_publica = pct_publica), by = "rede_imediata") %>%
  left_join(df_infra_red %>% select(rede_imediata, dist_med_c3_km, n_mun_isolados_60km, pop_isolada_60km, ibc_anatel_pond, pct_agua_rede_pond, pct_esgoto_rede_pond, any_of("fonte_saneamento")), by = "rede_imediata") %>%
  left_join(df_mf_origem, by = "rede_imediata") %>%
  left_join(df_mf_destino, by = "rede_imediata")

if (nrow(df_painel_rede) == 0 || anyDuplicated(df_painel_rede$rede_imediata) > 0) {
  cli_abort("Falha na integridade de painel_redes_imediata_pe.")
}

write_parquet(df_painel_rede, out_path("parquet/painel_redes_imediata_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 4 concluída: painel_redes_municipios_pe ({nrow(df_painel_mun)}x{ncol(df_painel_mun)}) e painel_redes_imediata_pe ({nrow(df_painel_rede)}x{ncol(df_painel_rede)}).")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
