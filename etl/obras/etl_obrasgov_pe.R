# ETL ObrasGov (PE) via pacote obrasgovr + enriquecimento territorial/espacial
# Saidas (aditivas em DIR_OUT_AURORA/parquet/):
#   - df_obrasgov_pe.parquet
#   - df_obrasgov_execucao_pe.parquet
#   - df_obrasgov_empenhos_pe.parquet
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
  library(obrasgovr)
  library(purrr)
  library(stringr)
  library(tidyr)
  library(geocodebr)
})

# Helper geografico compartilhado
for (.h in c("etl/obras/_geo_helpers.R", "_geo_helpers.R")) {
  if (file.exists(.h)) { source(.h, encoding = "UTF-8"); break }
}

cli::cli_h1("ETL ObrasGov (PE)")
api_last_update <- tryCatch(as.character(obrasgovr::get_last_update()), error = function(e) NA_character_)
cli::cli_alert_info("Ultima atualizacao API ObrasGov: {.val {api_last_update}}")

pe_ref <- load_pe_municipios_ref()

# 1. Projetos / Obras em PE (com cache local .rds para reexecucoes rapidas) ----
cache_dir_og <- raw_path("obrasgov")
dir.create(cache_dir_og, recursive = TRUE, showWarnings = FALSE)
cache_proj <- file.path(cache_dir_og, "projects_pe.rds")
cache_geo  <- file.path(cache_dir_og, "geometries_pe.rds")

if (file.exists(cache_proj) && file.size(cache_proj) > 0 &&
    Sys.getenv("OBRASGOV_FORCE_REFRESH", "0") != "1") {
  cli::cli_alert_info("Carregando cache local de projetos PE: {.path {cache_proj}}")
  proj_raw <- readRDS(cache_proj)
} else {
  cli::cli_alert_info("Baixando projetos de PE (page_size = 200, all_pages = TRUE)...")
  proj_raw <- obrasgovr::get_projects(
    uf_principal = "PE",
    page_size = 200L,
    all_pages = TRUE
  )
  if (is.null(proj_raw) || nrow(proj_raw) == 0L) {
    cli::cli_abort("API ObrasGov retornou 0 projetos para PE.")
  }
  saveRDS(proj_raw, cache_proj)
}
cli::cli_alert_success("Projetos PE: {nrow(proj_raw)} linhas.")

# Extrai lat/lng nativo da list-column `pins` (primeiro pin valido)
extract_pin <- function(pin_list) {
  if (is.null(pin_list) || length(pin_list) == 0L) {
    return(c(NA_real_, NA_real_, NA_character_))
  }
  for (item in pin_list) {
    if (is.list(item)) {
      la <- suppressWarnings(as.numeric(item$latitude))
      lo <- suppressWarnings(as.numeric(item$longitude))
      pw <- if (!is.null(item$pin)) as.character(item$pin) else NA_character_
      if (!is.na(la) && !is.na(lo)) {
        return(c(la, lo, pw))
      }
    }
  }
  c(NA_real_, NA_real_, NA_character_)
}

extract_eixo_tipo <- function(et_list) {
  if (is.null(et_list) || length(et_list) == 0L) {
    return(c(NA_character_, NA_character_, NA_character_))
  }
  item <- et_list[[1L]]
  if (!is.list(item)) return(c(NA_character_, NA_character_, NA_character_))
  c(
    if (!is.null(item$eixo)) as.character(item$eixo) else NA_character_,
    if (!is.null(item$tipo)) as.character(item$tipo) else NA_character_,
    if (!is.null(item$subtipo)) as.character(item$subtipo) else NA_character_
  )
}

extract_valor_previsto <- function(inv_list) {
  if (is.null(inv_list) || length(inv_list) == 0L) return(NA_real_)
  vals <- vapply(inv_list, function(it) {
    if (!is.list(it)) return(NA_real_)
    cand <- it$valorInvestimentoPrevisto
    if (is.null(cand) || length(cand) == 0L) cand <- it$valor_investimento_previsto
    if (is.null(cand) || length(cand) == 0L) cand <- it$valor_previsto
    if (is.null(cand) || length(cand) == 0L) cand <- it$valor
    if (is.null(cand) || length(cand) == 0L) return(NA_real_)
    v <- suppressWarnings(as.numeric(cand[[1L]]))
    if (length(v) == 0L) NA_real_ else v
  }, numeric(1))
  if (all(is.na(vals))) NA_real_ else sum(vals, na.rm = TRUE)
}

extract_first_name <- function(lst, fields = c("nome", "desc_nome", "razao_social")) {
  if (is.null(lst) || length(lst) == 0L) return(NA_character_)
  it <- lst[[1L]]
  if (!is.list(it)) return(NA_character_)
  for (f in fields) {
    v <- it[[f]]
    if (!is.null(v) && length(v) > 0L && !is.na(v[[1L]]) && nzchar(as.character(v[[1L]]))) {
      return(as.character(v[[1L]]))
    }
  }
  NA_character_
}

pins_df <- do.call(rbind, lapply(proj_raw$pins, function(p) {
  r <- extract_pin(p)
  data.frame(
    pin_lat = as.numeric(r[1]),
    pin_lng = as.numeric(r[2]),
    pin_wkt = as.character(r[3]),
    stringsAsFactors = FALSE
  )
})) %>% as_tibble()

et_df <- do.call(rbind, lapply(proj_raw$eixos_tipos, function(e) {
  r <- extract_eixo_tipo(e)
  data.frame(eixo = r[1], tipo_obra = r[2], subtipo_obra = r[3], stringsAsFactors = FALSE)
})) %>% as_tibble()

val_previsto <- vapply(proj_raw$investimentos_previstos, extract_valor_previsto, numeric(1))
repassador_1 <- vapply(proj_raw$repassadores, extract_first_name, character(1))
tomador_1    <- vapply(proj_raw$tomadores, extract_first_name, character(1))
executor_1   <- vapply(proj_raw$executores, extract_first_name, character(1))

# 2. Geometrias em PE (para obter cod_ibge e validar municipio) ----
if (file.exists(cache_geo) && file.size(cache_geo) > 0 &&
    Sys.getenv("OBRASGOV_FORCE_REFRESH", "0") != "1") {
  cli::cli_alert_info("Carregando cache local de geometrias PE: {.path {cache_geo}}")
  geo_raw <- readRDS(cache_geo)
} else {
  cli::cli_alert_info("Baixando geometrias de PE (page_size = 200, all_pages = TRUE)...")
  geo_raw <- obrasgovr::get_geometries(
    sg_uf = "PE",
    page_size = 200L,
    all_pages = TRUE
  )
  saveRDS(geo_raw, cache_geo)
}

geo_mun <- geo_raw %>%
  transmute(
    id_projeto_investimento = as.character(id_projeto_investimento),
    ibge7 = normalize_ibge7(cod_ibge),
    no_municipio_geo = as.character(no_municipio),
    origem_geometria = as.character(origem_geometria)
  ) %>%
  filter(!is.na(id_projeto_investimento)) %>%
  group_by(id_projeto_investimento) %>%
  summarise(
    n_geometrias = n(),
    n_municipios_geo = n_distinct(ibge7[!is.na(ibge7)]),
    ibge7 = first(ibge7[!is.na(ibge7)]),
    no_municipio_geo = first(no_municipio_geo[!is.na(no_municipio_geo)]),
    origem_geometria = first(origem_geometria[!is.na(origem_geometria)]),
    .groups = "drop"
  )

# 3. Tabela principal consolidada (sem list-columns nem geometrias sf) ----
df_obras <- proj_raw %>%
  select(-where(is.list)) %>%
  mutate(
    id_projeto_investimento = as.character(id_projeto_investimento),
    nr_cep_clean = normalize_cep(nr_cep),
    pin_lat = pins_df$pin_lat,
    pin_lng = pins_df$pin_lng,
    pin_wkt = pins_df$pin_wkt,
    eixo = et_df$eixo,
    tipo_obra = et_df$tipo_obra,
    subtipo_obra = et_df$subtipo_obra,
    valor_investimento_previsto = val_previsto,
    repassador_principal = repassador_1,
    tomador_principal = tomador_1,
    executor_principal = executor_1,
    api_last_update = api_last_update
  ) %>%
  distinct(id_projeto_investimento, .keep_all = TRUE) %>%
  left_join(geo_mun, by = "id_projeto_investimento") %>%
  mutate(ibge6 = normalize_ibge6(ibge7)) %>%
  left_join(pe_ref, by = c("ibge7", "ibge6"))

# Detecta pins suspeitos que caem exatamente no centro de Recife (-8.05389, -34.88111)
# para obras fora de Recife (2611606)
RECIFE_LAT <- -8.05389
RECIFE_LNG <- -34.88111

df_obras <- df_obras %>%
  mutate(
    dist_recife_centro_km = if_else(
      !is.na(pin_lat) & !is.na(pin_lng),
      haversine_km(pin_lat, pin_lng, RECIFE_LAT, RECIFE_LNG),
      NA_real_
    ),
    dist_centroide_mun_km = if_else(
      !is.na(pin_lat) & !is.na(pin_lng) & !is.na(centroide_lat) & !is.na(centroide_lng),
      haversine_km(pin_lat, pin_lng, centroide_lat, centroide_lng),
      NA_real_
    ),
    pin_valido_pe = in_pe_bbox(pin_lat, pin_lng),
    flag_coord_capital = !is.na(ibge7) & ibge7 != "2611606" &
      !is.na(dist_recife_centro_km) & dist_recife_centro_km < 0.5
  )

# Enriquecimento com geocodebr (endereco e CEP) para obras sem pin valido
# ou marcadas com flag_coord_capital
precisa_geo <- df_obras %>%
  filter((!pin_valido_pe | flag_coord_capital) & (!is.na(desc_endereco) | !is.na(nr_cep_clean)))

geo_addr_res <- tibble(
  id_projeto_investimento = character(),
  addr_lat = double(), addr_lng = double(), addr_precisao = character()
)

if (nrow(precisa_geo) > 0L) {
  addr_in <- precisa_geo %>%
    filter(!is.na(desc_endereco), nzchar(trimws(desc_endereco)), !is.na(nm_municipio_ref)) %>%
    transmute(
      id_projeto_investimento,
      estado = "PE",
      municipio = nm_municipio_ref,
      logradouro = as.character(desc_endereco),
      cep = nr_cep_clean
    )
  if (nrow(addr_in) > 0L) {
    cli::cli_alert_info("Geocodificando {nrow(addr_in)} obras ObrasGov via enderecobr + geocodebr...")
    geo_addr_res <- geocode_enderecos_brverse(addr_in, id_col = "id_projeto_investimento", verbose = FALSE)
  }
}

cep_lookup <- geocode_ceps_brverse(precisa_geo$nr_cep_clean, verbose = FALSE)

df_obras <- df_obras %>%
  left_join(geo_addr_res, by = "id_projeto_investimento") %>%
  left_join(cep_lookup, by = c("nr_cep_clean" = "cep")) %>%
  mutate(
    # Cascata de coordenadas:
    # 1. pin nativo valido e sem flag_coord_capital
    # 2. geocodebr endereco (precisao logradouro/numero/localidade/cep)
    # 3. geocodebr CEP
    # 4. centroide municipal IBGE
    # 5. pin nativo mesmo com flag (ultimo recurso antes de NA)
    lat = case_when(
      pin_valido_pe & !flag_coord_capital ~ pin_lat,
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lat,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lat,
      !is.na(centroide_lat) ~ centroide_lat,
      pin_valido_pe ~ pin_lat,
      TRUE ~ NA_real_
    ),
    lng = case_when(
      pin_valido_pe & !flag_coord_capital ~ pin_lng,
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ addr_lng,
      in_pe_bbox(cep_lat, cep_lng) ~ cep_lng,
      !is.na(centroide_lng) ~ centroide_lng,
      pin_valido_pe ~ pin_lng,
      TRUE ~ NA_real_
    ),
    geo_source = case_when(
      pin_valido_pe & !flag_coord_capital ~ "obrasgov_pin",
      in_pe_bbox(addr_lat, addr_lng) & addr_precisao != "municipio" ~ "geocodebr_endereco",
      in_pe_bbox(cep_lat, cep_lng) ~ "geocodebr_cep",
      !is.na(centroide_lat) ~ "centroide_municipio",
      pin_valido_pe ~ "obrasgov_pin_capital_fallback",
      TRUE ~ "sem_coord"
    ),
    geo_precisao = case_when(
      geo_source == "obrasgov_pin" ~ "pin_api",
      geo_source == "geocodebr_endereco" ~ addr_precisao,
      geo_source == "geocodebr_cep" ~ cep_precisao,
      geo_source == "centroide_municipio" ~ "municipio",
      geo_source == "obrasgov_pin_capital_fallback" ~ "capital_suspeito",
      TRUE ~ NA_character_
    )
  ) %>%
  select(-addr_lat, -addr_lng, -addr_precisao, -cep_lat, -cep_lng, -cep_precisao)

# 4. Salva tabela principal antes de baixar tabelas BR sem filtro de UF ----
if (nrow(df_obras) == 0L) cli::cli_abort("df_obrasgov_pe com 0 linhas!")

out_dir <- out_path("parquet")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
arrow::write_parquet(df_obras, file.path(out_dir, "df_obrasgov_pe.parquet"))
cli::cli_alert_success("df_obrasgov_pe.parquet salvo: {nrow(df_obras)} obras.")
print(table(df_obras$geo_source, useNA = "ifany"))

# 5. Execucao fisica e empenhos filtrados para IDs de PE ----
include_details <- Sys.getenv("OBRASGOV_INCLUDE_DETAILS", "1") != "0"
if (include_details) {
  ids_pe <- unique(df_obras$id_projeto_investimento)
  force_refresh <- Sys.getenv("OBRASGOV_FORCE_REFRESH", "0") == "1"

  path_exec_out <- file.path(out_dir, "df_obrasgov_execucao_pe.parquet")
  if (file.exists(path_exec_out) && file.size(path_exec_out) > 0 && !force_refresh) {
    cli::cli_alert_info("df_obrasgov_execucao_pe.parquet ja existe em cache; pulando download.")
  } else {
    cli::cli_alert_info("Baixando execucao fisica (API BR, page_size = 200, filtrando para PE)...")
    exec_raw <- obrasgovr::get_physical_execution(page_size = 200L, all_pages = TRUE)
    df_exec_pe <- exec_raw %>%
      mutate(id_projeto_investimento = as.character(id_projeto_investimento)) %>%
      filter(id_projeto_investimento %in% ids_pe) %>%
      select(-where(is.list))
    arrow::write_parquet(df_exec_pe, path_exec_out)
    cli::cli_alert_success("df_obrasgov_execucao_pe.parquet salvo: {nrow(df_exec_pe)} linhas.")
  }

  path_emp_out <- file.path(out_dir, "df_obrasgov_empenhos_pe.parquet")
  if (file.exists(path_emp_out) && file.size(path_emp_out) > 0 && !force_refresh) {
    cli::cli_alert_info("df_obrasgov_empenhos_pe.parquet ja existe em cache; pulando download.")
  } else {
    cli::cli_alert_info("Baixando empenhos pagina a pagina com retry (API BR, page_size = 200)...")
    fetch_page_retry <- function(pg, retries = 4L) {
      for (a in seq_len(retries)) {
        res <- tryCatch(
          obrasgovr::get_commitments(page = as.integer(pg), page_size = 200L, all_pages = FALSE),
          error = function(e) e
        )
        if (!inherits(res, "error")) return(res)
        msg <- conditionMessage(res)
        if (a < retries) {
          wait_s <- min(20, 2 * a)
          cli::cli_alert_warning("Pagina {pg} falhou (tentativa {a}/{retries}): {msg}. Aguardando {wait_s}s...")
          Sys.sleep(wait_s)
        } else {
          stop(res)
        }
      }
    }

    p1 <- fetch_page_retry(1L)
    tot_pages <- as.integer(obrasgovr::result_metadata(p1)$total_pages)
    cli::cli_alert_info("Empenhos: {tot_pages} paginas no total.")

    emp_chunks <- vector("list", tot_pages)
    emp_chunks[[1L]] <- p1 %>%
      mutate(id_projeto_investimento = as.character(id_projeto_investimento)) %>%
      filter(id_projeto_investimento %in% ids_pe) %>%
      select(-where(is.list))

    if (tot_pages > 1L) {
      for (pg in 2L:tot_pages) {
        chunk <- fetch_page_retry(pg)
        emp_chunks[[pg]] <- chunk %>%
          mutate(id_projeto_investimento = as.character(id_projeto_investimento)) %>%
          filter(id_projeto_investimento %in% ids_pe) %>%
          select(-where(is.list))
        if (pg %% 50L == 0L || pg == tot_pages) {
          n_acc <- sum(vapply(emp_chunks[1L:pg], nrow, integer(1)))
          cli::cli_alert_info("Empenhos: pagina {pg}/{tot_pages} ({n_acc} linhas PE acumuladas)")
        }
      }
    }

    df_emp_pe <- bind_rows(emp_chunks)
    if (nrow(df_emp_pe) == 0L) cli::cli_abort("df_obrasgov_empenhos_pe com 0 linhas!")
    arrow::write_parquet(df_emp_pe, path_emp_out)
    cli::cli_alert_success("df_obrasgov_empenhos_pe.parquet salvo: {nrow(df_emp_pe)} linhas.")
  }
}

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
