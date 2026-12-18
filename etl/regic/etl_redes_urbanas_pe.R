# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: PERNAMBUCO EM REDE - NÚCLEO REGIC, TEMAS, FLUXOS GT E ADERÊNCIA (FASE 1)
# Fonte primária: IBGE REGIC 2018 + CONDEPE/FIDEM (Pernambuco em Rede v1.8)
# ==============================================================================

suppressPackageStartupMessages({
  library(jsonlite)
  library(dplyr)
  library(tidyr)
  library(purrr)
  library(readr)
  library(arrow)
  library(cli)
})

options(scipen = 999)

dir_condepe <- raw_path("condepe_fidem")
dir.create(dir_condepe, recursive = TRUE, showWarnings = FALSE)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

path_json <- file.path(dir_condepe, "data.json")
path_2011 <- file.path(dir_condepe, "redes_2011_composicao.csv")

if (exists("s3_ensure_path")) {
  try(s3_ensure_path(path_json), silent = TRUE)
  try(s3_ensure_path(path_2011), silent = TRUE)
}

if (!file.exists(path_json)) {
  cli_alert_info("Baixando data.json da CONDEPE/FIDEM...")
  download.file(
    "https://cf.pe.gov.br/pernambuco-em-rede/dados/atual/data.json",
    destfile = path_json,
    mode = "wb",
    quiet = TRUE
  )
}
if (!file.exists(path_2011)) {
  cli_alert_info("Baixando redes_2011_composicao.csv da CONDEPE/FIDEM...")
  download.file(
    "https://cf.pe.gov.br/pernambuco-em-rede/dados/atual/redes_2011_composicao.csv",
    destfile = path_2011,
    mode = "wb",
    quiet = TRUE
  )
}

if (!file.exists(path_json) || !file.exists(path_2011)) {
  cli_abort("Arquivos fonte da CONDEPE/FIDEM não encontrados em {.path {dir_condepe}}.")
}

cli_alert_info("Lendo data.json ({round(file.info(path_json)$size / 1024^2, 2)} MB)...")
d <- jsonlite::fromJSON(path_json, simplifyVector = FALSE)

val_or_na <- function(x) {
  if (is.null(x) || length(x) == 0) return(NA)
  x[[1]]
}

chr_or_na <- function(x) {
  v <- val_or_na(x)
  if (is.na(v)) NA_character_ else as.character(v)
}

num_or_na <- function(x) {
  v <- val_or_na(x)
  if (is.na(v)) NA_real_ else as.numeric(v)
}

# ------------------------------------------------------------------------------
# 1. Partição Municipal REGIC 2018 + Regionalizações + Acessibilidade + Demografia
# ------------------------------------------------------------------------------
cli_alert_info("Construindo partição municipal (185 municípios)...")

df_particao <- map_dfr(names(d$mun), function(cod) {
  m <- d$mun[[cod]]
  c3_list <- m$ac$c3
  c3_centro <- if (!is.null(c3_list) && length(c3_list) >= 1) chr_or_na(c3_list[[1]]) else NA_character_
  c3_km     <- if (!is.null(c3_list) && length(c3_list) >= 2) num_or_na(c3_list[[2]]) else NA_real_
  c3_bypass <- if (!is.null(c3_list) && length(c3_list) >= 3) as.integer(val_or_na(c3_list[[3]])) else NA_integer_

  reg_dist <- if (!is.null(m$ac$reg) && length(m$ac$reg) >= 1) num_or_na(m$ac$reg[[1]]) else NA_real_
  reg_byp  <- if (!is.null(m$ac$reg) && length(m$ac$reg) >= 2) as.integer(val_or_na(m$ac$reg[[2]])) else NA_integer_

  tibble(
    ibge7                  = as.character(m$cod),
    ibge6                  = substr(as.character(m$cod), 1, 6),
    municipio              = chr_or_na(m$nome),
    cidade_regic           = chr_or_na(m$cidade),
    arranjo_populacional   = chr_or_na(m$arranjo),
    hierarquia_2018        = chr_or_na(m$hier),
    hierarquia_2007        = chr_or_na(m$h07),
    cgt                    = num_or_na(m$cgt),
    ia                     = num_or_na(m$ia),
    rede_imediata          = chr_or_na(m$redeImed),
    rede_regional          = chr_or_na(m$redeReg),
    rede_2011              = chr_or_na(m$rede11),
    vinculo_principal      = if (!is.null(m$vinc) && length(m$vinc) >= 1) chr_or_na(m$vinc[[1]]) else NA_character_,
    vinculos_multiplos     = isTRUE(m$multi),
    sem_questionario       = isTRUE(m$semQuest),
    noronha                = isTRUE(m$noronha),
    pop_2022               = num_or_na(m$pop),
    pop_urbana_2022        = num_or_na(m$urb),
    pop_rural_2022         = num_or_na(m$rur),
    area_km2               = num_or_na(m$area),
    pib_2010_mil           = num_or_na(m$pib10),
    pib_2023_mil           = num_or_na(m$pib23),
    homens_2022            = num_or_na(m$homens),
    mulheres_2022          = num_or_na(m$mulheres),
    domicilios_2022        = num_or_na(m$dom),
    domicilios_resp_mulher = num_or_na(m$domRespF),
    rd                     = chr_or_na(m$reg$rd),
    regiao_saude           = chr_or_na(m$reg$saude),
    macrorregiao_saude     = chr_or_na(m$reg$macro),
    gre                    = chr_or_na(m$reg$gre),
    reg_imediata_ibge      = chr_or_na(m$reg$imediata),
    reg_intermediaria_ibge = chr_or_na(m$reg$intermediaria),
    regiao_fiscal          = chr_or_na(m$reg$fiscal),
    dro                    = chr_or_na(m$reg$dro),
    dist_rede_regional_km  = reg_dist,
    bypass_rede_regional   = reg_byp,
    centro_nivel_3_mais    = c3_centro,
    dist_centro_3_mais_km  = c3_km,
    bypass_centro_3_mais   = c3_bypass
  )
})

if (nrow(df_particao) != 185L) {
  cli_abort("Esperados 185 municípios na partição REGIC; encontrados: {nrow(df_particao)}")
}

# Compatibilização com a tabela mestra de regionalização do Aurora (AGENTS.md §6.2)
path_demo <- out_path("parquet/df_demografia_pe.parquet")
if (exists("s3_ensure_path")) try(s3_ensure_path(path_demo), silent = TRUE)
if (file.exists(path_demo)) {
  df_demo_mestra <- arrow::read_parquet(path_demo, mmap = FALSE) %>%
    transmute(
      ibge7                        = as.character(ibge7),
      regiao_de_desenvolvimento    = as.character(regiao_de_desenvolvimento),
      regiao_de_saude              = as.character(regiao_de_saude),
      gerencia_regional_de_educacao = as.character(gerencia_regional_de_educacao),
      regiao_fiscal_aurora         = as.character(regiao_fiscal),
      macrorregiao_aurora          = as.character(`Macrorregião`),
      hierarquia_regic_aurora      = as.character(hierarquia_regic),
      pop_2026_aurora              = as.numeric(pop_2026),
      area_km2_aurora              = as.numeric(area_km2)
    )
  df_particao <- df_particao %>%
    left_join(df_demo_mestra, by = "ibge7")
}

write_parquet(df_particao, out_path("parquet/regic_redes_particao_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 2. Redes Temáticas (8 temas x 185 municípios)
# ------------------------------------------------------------------------------
cli_alert_info("Extraindo as 8 redes temáticas...")

temas_ids <- names(d$temas)
df_temas <- map_dfr(names(d$mun), function(cod) {
  m <- d$mun[[cod]]
  if (is.null(m$t) || length(m$t) == 0) return(tibble())
  map_dfr(names(m$t), function(tm) {
    obj <- m$t[[tm]]
    ac_t <- if (!is.null(m$ac$t[[tm]])) m$ac$t[[tm]] else NULL
    dist_km <- if (!is.null(ac_t) && length(ac_t) >= 2) num_or_na(ac_t[[2]]) else NA_real_
    tibble(
      ibge7           = as.character(m$cod),
      ibge6           = substr(as.character(m$cod), 1, 6),
      municipio       = chr_or_na(m$nome),
      tema            = tm,
      destino_tema    = chr_or_na(obj$f),
      rede_reg_tema   = chr_or_na(obj$r),
      criterio_tema   = if (!is.null(obj$c)) as.integer(val_or_na(obj$c)) else NA_integer_,
      sem_destino     = if (!is.null(obj$s)) as.integer(val_or_na(obj$s)) else NA_integer_,
      dist_destino_km = dist_km
    )
  })
})

if (nrow(df_temas) == 0) cli_abort("Tabela de redes temáticas resultou em 0 linhas.")
write_parquet(df_temas, out_path("parquet/regic_redes_tematicas_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 3. Resumo das 20 Redes Imediatas
# ------------------------------------------------------------------------------
df_redes_resumo <- map_dfr(d$redes, function(r) {
  tibble(
    rede_id         = chr_or_na(r$id),
    rede_nome       = chr_or_na(r$nome),
    cidade_polo     = chr_or_na(r$cidade),
    nucleo_ibge7    = chr_or_na(r$nucleo),
    hierarquia_2018 = chr_or_na(r$hier),
    hierarquia_2007 = chr_or_na(r$h07),
    n_membros_2018  = length(r$membros),
    n_membros_2011  = length(r$membros11),
    km_medio_rede   = num_or_na(r$km)
  )
})
if (nrow(df_redes_resumo) == 0) cli_abort("Resumo das redes resultou em 0 linhas.")
write_parquet(df_redes_resumo, out_path("parquet/regic_redes_resumo_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 4. Aderência Espacial entre as 27 Divisões Territoriais
# ------------------------------------------------------------------------------
cli_alert_info("Calculando matriz de aderência entre as {length(d$divisoes)} divisões...")

pop_map <- setNames(df_particao$pop_2022, df_particao$ibge7)
div_keys <- map_chr(d$divisoes, "key")
div_labels <- map_chr(d$divisoes, "label")
div_grupos <- map_chr(d$divisoes, "grupo")

# Matriz de classes (184 municípios continentais)
muns_div <- names(d$divisoes[[1]]$cls)
cls_mat <- lapply(d$divisoes, function(dv) {
  vapply(muns_div, function(k) {
    val <- dv$cls[[k]]
    if (is.null(val)) NA_character_ else as.character(val)
  }, character(1))
})
names(cls_mat) <- div_keys

# Calcula concordância par a par usando a classe modal de cada região A em B
calc_aderencia <- function(vec_a, vec_b, pops) {
  valid <- !is.na(vec_a) & !is.na(vec_b)
  if (!any(valid)) return(list(pct_mun = NA_real_, pct_pop = NA_real_, n_valid = 0L))
  va <- vec_a[valid]
  vb <- vec_b[valid]
  vp <- pops[valid]
  
  # Para cada classe de A, encontra a classe de B que soma mais população (desempate por contagem)
  grupos_a <- split(seq_along(va), va)
  acertos <- logical(length(va))
  for (idx in grupos_a) {
    tb_pop <- tapply(vp[idx], vb[idx], sum, na.rm = TRUE)
    modal_b <- names(tb_pop)[which.max(tb_pop)]
    acertos[idx] <- (vb[idx] == modal_b)
  }
  list(
    pct_mun = round(mean(acertos) * 100, 2),
    pct_pop = round(sum(vp[acertos], na.rm = TRUE) / sum(vp, na.rm = TRUE) * 100, 2),
    n_valid = length(va)
  )
}

pops_vec <- as.numeric(pop_map[muns_div])
aderencia_rows <- list()
idx_row <- 1L
for (i in seq_along(div_keys)) {
  for (j in seq_along(div_keys)) {
    if (i == j) next
    res <- calc_aderencia(cls_mat[[i]], cls_mat[[j]], pops_vec)
    aderencia_rows[[idx_row]] <- tibble(
      divisao_origem_key   = div_keys[i],
      divisao_origem_label = div_labels[i],
      divisao_origem_grupo = div_grupos[i],
      divisao_alvo_key     = div_keys[j],
      divisao_alvo_label   = div_labels[j],
      divisao_alvo_grupo   = div_grupos[j],
      n_municipios         = res$n_valid,
      pct_municipios_match = res$pct_mun,
      pct_populacao_match  = res$pct_pop
    )
    idx_row <- idx_row + 1L
  }
}
df_aderencia <- bind_rows(aderencia_rows)
write_parquet(df_aderencia, out_path("parquet/regic_aderencia_divisoes_pe.parquet"), compression = "snappy")

# Tabela wide por município com as 27 divisões territoriais (185 x 30)
df_cls_wide <- as_tibble(cls_mat) %>%
  mutate(ibge7 = as.character(muns_div), .before = 1)

df_divisoes_mun <- df_particao %>%
  select(ibge7, ibge6, municipio) %>%
  left_join(df_cls_wide, by = "ibge7")

if (nrow(df_divisoes_mun) != 185L || ncol(df_divisoes_mun) != 30L || anyDuplicated(df_divisoes_mun$ibge7) > 0) {
  cli_abort("Falha na integridade de regic_divisoes_municipios_pe ({nrow(df_divisoes_mun)}x{ncol(df_divisoes_mun)}).")
}
write_parquet(df_divisoes_mun, out_path("parquet/regic_divisoes_municipios_pe.parquet"), compression = "snappy")
cli_alert_success("Tabela wide de divisões salva: regic_divisoes_municipios_pe ({nrow(df_divisoes_mun)}x{ncol(df_divisoes_mun)}).")

# ------------------------------------------------------------------------------
# 5. Fluxos de Gestão do Território (Empresarial + Pública 9 órgãos)
# ------------------------------------------------------------------------------
cli_alert_info("Extraindo fluxos de Gestão do Território...")

nos_map <- d$fluxos$nos
get_no_info <- function(cod, campo) {
  obj <- nos_map[[as.character(cod)]]
  if (is.null(obj)) return(NA_character_)
  chr_or_na(obj[[campo]])
}

orgaos_nomes <- unlist(d$fluxos$orgaos)

df_emp <- map_dfr(d$fluxos$emp, function(e) {
  tibble(
    tipo_fluxo  = "gestao_empresarial",
    origem      = as.character(e[[1]]),
    destino     = as.character(e[[2]]),
    intensidade = as.integer(e[[3]]),
    orgao       = NA_character_
  )
})

df_pub <- map_dfr(d$fluxos$pub, function(p) {
  org_idx <- as.integer(p[[4]])
  org_nm  <- if (!is.na(org_idx) && org_idx >= 1 && org_idx <= length(orgaos_nomes)) orgaos_nomes[org_idx] else as.character(org_idx)
  tibble(
    tipo_fluxo  = "gestao_publica",
    origem      = as.character(p[[1]]),
    destino     = as.character(p[[2]]),
    intensidade = as.integer(p[[3]]),
    orgao       = org_nm
  )
})

df_gt_fluxos <- bind_rows(df_emp, df_pub) %>%
  mutate(
    origem_nome  = vapply(origem, get_no_info, character(1), campo = "n"),
    origem_uf    = vapply(origem, get_no_info, character(1), campo = "uf"),
    destino_nome = vapply(destino, get_no_info, character(1), campo = "n"),
    destino_uf   = vapply(destino, get_no_info, character(1), campo = "uf")
  )

if (nrow(df_gt_fluxos) == 0) cli_abort("Fluxos de Gestão do Território resultaram em 0 linhas.")
write_parquet(df_gt_fluxos, out_path("parquet/regic_fluxos_gestao_territorio_pe.parquet"), compression = "snappy")

# ------------------------------------------------------------------------------
# 6. Alcance Populacional (50 / 100 / 150 km) e Redes 2011
# ------------------------------------------------------------------------------
df_alcance <- map_dfr(names(d$acessibilidade$alcance), function(centro) {
  vals <- d$acessibilidade$alcance[[centro]]
  tibble(
    centro_urbano = centro,
    pop_50km      = as.numeric(vals[[1]]),
    pop_100km     = as.numeric(vals[[2]]),
    pop_150km     = as.numeric(vals[[3]])
  )
})
write_parquet(df_alcance, out_path("parquet/regic_alcance_polos_pe.parquet"), compression = "snappy")

df_2011 <- readr::read_csv(path_2011, show_col_types = FALSE)
write_parquet(df_2011, out_path("parquet/regic_redes_2011_composicao_pe.parquet"), compression = "snappy")

cli_alert_success("Fase 1 (Núcleo REGIC, Temas, Fluxos GT e Aderência) concluída com sucesso!")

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
