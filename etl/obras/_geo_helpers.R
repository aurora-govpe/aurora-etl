# Helper compartilhado para enriquecimento territorial e geocodificacao
# dos ETLs de obras (CNO, MCMV, ObrasGov) - Pernambuco.
# Encoding: UTF-8 sem BOM.

suppressPackageStartupMessages({
  library(arrow)
  library(cli)
  library(dplyr)
  library(stringr)
})

# Normalizacao de chaves municipais IBGE (caractere com zeros a esquerda)
normalize_ibge7 <- function(x) {
  s <- str_replace_all(as.character(x), "[^0-9]", "")
  s[is.na(s) | s == ""] <- NA_character_
  ok <- !is.na(s) & nchar(s) == 7L
  out <- rep(NA_character_, length(s))
  out[ok] <- s[ok]
  out
}

normalize_ibge6 <- function(x) {
  s <- str_replace_all(as.character(x), "[^0-9]", "")
  s[is.na(s) | s == ""] <- NA_character_
  out <- rep(NA_character_, length(s))
  ok6 <- !is.na(s) & nchar(s) == 6L
  ok7 <- !is.na(s) & nchar(s) == 7L
  out[ok6] <- s[ok6]
  out[ok7] <- substr(s[ok7], 1L, 6L)
  out
}

normalize_cep <- function(x) {
  s <- str_replace_all(as.character(x), "[^0-9]", "")
  s[is.na(s) | s == ""] <- NA_character_
  out <- rep(NA_character_, length(s))
  ok <- !is.na(s) & nchar(s) %in% 7L:8L
  s_pad <- ifelse(ok, str_pad(s, width = 8L, side = "left", pad = "0"), NA_character_)
  invalid <- is.na(s_pad) | str_detect(s_pad, "^0+$") | s_pad == "99999999"
  out[!invalid] <- s_pad[!invalid]
  out
}

haversine_km <- function(lat1, lng1, lat2, lng2) {
  rad <- pi / 180
  dlat <- (lat2 - lat1) * rad
  dlng <- (lng2 - lng1) * rad
  a <- sin(dlat / 2)^2 + cos(lat1 * rad) * cos(lat2 * rad) * sin(dlng / 2)^2
  6371 * 2 * asin(pmin(1, sqrt(a)))
}

# Tabela mestra de regionalizacao e centroides de PE (185 municipios)
load_pe_municipios_ref <- function() {
  path_demo <- out_path("parquet/df_demografia_pe.parquet")
  if (exists("s3_ensure_path")) s3_ensure_path(path_demo)
  if (!file.exists(path_demo)) {
    cli::cli_abort("Arquivo mestre nao encontrado: {.path {path_demo}}")
  }

  demo <- arrow::read_parquet(path_demo, mmap = FALSE) %>%
    transmute(
      ibge7 = normalize_ibge7(ibge7),
      ibge6 = normalize_ibge6(ibge6),
      nm_municipio_ref = as.character(municipio),
      regiao_de_desenvolvimento = as.character(regiao_de_desenvolvimento),
      macrorregiao = as.character(`Macrorregião`),
      regiao_de_saude = as.character(regiao_de_saude),
      gerencia_regional_de_educacao = as.character(gerencia_regional_de_educacao),
      mesorregiao = as.character(`Mesorregião`),
      microrregiao = as.character(`Microrregião`),
      regiao_fiscal = as.character(regiao_fiscal),
      hierarquia_regic = as.character(hierarquia_regic),
      centroide_lat = as.numeric(latitude),
      centroide_lng = as.numeric(longitude)
    ) %>%
    distinct(ibge7, .keep_all = TRUE)

  if (nrow(demo) != 185L) {
    cli::cli_abort("Esperados 185 municipios em df_demografia_pe.parquet, encontrados {nrow(demo)}.")
  }
  demo
}

# Decodificador vetorizado de Open Location Code (Plus Code) em R puro.
# Suporta codigos completos (8 chars antes do '+') e curtos (2/4/6 chars antes do '+')
# quando ref_lat e ref_lng (centroide municipal) sao fornecidos.
.OLC_ALPHABET <- strsplit("23456789CFGHJMPQRVWX", "")[[1]]
.OLC_LOOKUP <- setNames(0:19, .OLC_ALPHABET)
.OLC_PAIR_RES <- c(20, 1, 0.05, 0.0025, 0.000125)

.decode_olc_one <- function(code, ref_lat = NA_real_, ref_lng = NA_real_) {
  if (is.na(code) || !nzchar(code)) return(c(NA_real_, NA_real_, NA_real_))
  c_up <- toupper(trimws(code))
  # Remove sufixo textual se vier tipo "W4X9+CH Recife"
  c_up <- sub("\\s.*$", "", c_up)
  plus_pos <- regexpr("+", c_up, fixed = TRUE)[1]
  if (plus_pos <= 1L) return(c(NA_real_, NA_real_, NA_real_))

  is_short <- plus_pos < 9L
  if (is_short && (is.na(ref_lat) || is.na(ref_lng))) {
    return(c(NA_real_, NA_real_, NA_real_))
  }

  # Quantos digitos faltam antes do '+'
  pad_len <- 9L - plus_pos
  if (pad_len < 0L || (pad_len %% 2L) != 0L || pad_len > 6L) {
    return(c(NA_real_, NA_real_, NA_real_))
  }

  clean <- gsub("+", "", c_up, fixed = TRUE)
  # Remove padding '0' usado apenas em codigos de baixa precisao
  clean_nopad <- sub("0+$", "", clean)
  if (!nzchar(clean_nopad)) return(c(NA_real_, NA_real_, NA_real_))

  chars <- strsplit(clean_nopad, "")[[1]]
  vals <- unname(.OLC_LOOKUP[chars])
  if (any(is.na(vals))) return(c(NA_real_, NA_real_, NA_real_))

  # Para codigos curtos, prefixamos zeros logicos e depois ajustamos ao centroide
  if (is_short) {
    vals <- c(rep(0L, pad_len), vals)
  }

  n_vals <- length(vals)
  lat <- 0.0
  lng <- 0.0
  lat_res <- 20.0
  lng_res <- 20.0

  n_pair_chars <- min(n_vals, 10L)
  n_pairs <- n_pair_chars %/% 2L
  if (n_pairs < 1L) return(c(NA_real_, NA_real_, NA_real_))

  for (p in seq_len(n_pairs)) {
    res <- .OLC_PAIR_RES[p]
    lat <- lat + vals[2L * p - 1L] * res
    lng <- lng + vals[2L * p] * res
    lat_res <- res
    lng_res <- res
  }

  # Refinamento (grid 5x4) apos o 10o caractere
  if (n_vals > 10L) {
    for (k in 11L:min(n_vals, 15L)) {
      lat_res <- lat_res / 5.0
      lng_res <- lng_res / 4.0
      v <- vals[k]
      lat <- lat + (v %/% 4L) * lat_res
      lng <- lng + (v %% 4L) * lng_res
    }
  }

  if (is_short) {
    # Resolucao do bloco de referencia do codigo curto
    ref_res <- 20.0^(2.0 - (pad_len / 2.0))
    half_res <- ref_res / 2.0
    # Posicao relativa dentro do bloco [0, ref_res)
    lat_rel <- lat
    lng_rel <- lng
    # Base do bloco do ponto de referencia
    ref_lat_adj <- ref_lat + 90.0
    ref_lng_adj <- ref_lng + 180.0
    lat_base <- floor(ref_lat_adj / ref_res) * ref_res + lat_rel
    lng_base <- floor(ref_lng_adj / ref_res) * ref_res + lng_rel
    # Ajusta se ficou a mais de meio bloco do ponto de referencia
    if (lat_base - ref_lat_adj > half_res && lat_base - ref_res >= 0) {
      lat_base <- lat_base - ref_res
    } else if (ref_lat_adj - lat_base > half_res && lat_base + ref_res < 180) {
      lat_base <- lat_base + ref_res
    }
    if (lng_base - ref_lng_adj > half_res && lng_base - ref_res >= 0) {
      lng_base <- lng_base - ref_res
    } else if (ref_lng_adj - lng_base > half_res && lng_base + ref_res < 360) {
      lng_base <- lng_base + ref_res
    }
    lat <- lat_base
    lng <- lng_base
  }

  c_lat <- (lat + lat_res / 2.0) - 90.0
  c_lng <- (lng + lng_res / 2.0) - 180.0
  if (c_lat < -90 || c_lat > 90 || c_lng < -180 || c_lng > 180) {
    return(c(NA_real_, NA_real_, NA_real_))
  }
  c(c_lat, c_lng, if (is_short) 1.0 else 0.0)
}

decode_olc_vec <- function(codes, ref_lat = NULL, ref_lng = NULL) {
  n <- length(codes)
  if (is.null(ref_lat)) ref_lat <- rep(NA_real_, n)
  if (is.null(ref_lng)) ref_lng <- rep(NA_real_, n)
  out_lat <- rep(NA_real_, n)
  out_lng <- rep(NA_real_, n)
  out_short <- rep(NA, n)

  # Cache de codigos unicos (quando completo) ou tupla (code, ref_lat, ref_lng)
  valid_idx <- which(!is.na(codes) & nzchar(trimws(codes)))
  if (length(valid_idx) == 0L) {
    return(tibble(olc_lat = out_lat, olc_lng = out_lng, olc_is_short = out_short))
  }

  keys <- paste(toupper(trimws(codes[valid_idx])),
                sprintf("%.4f", ref_lat[valid_idx]),
                sprintf("%.4f", ref_lng[valid_idx]),
                sep = "|")
  u_idx <- !duplicated(keys)
  u_keys <- keys[u_idx]
  u_pos <- valid_idx[u_idx]

  res_mat <- matrix(NA_real_, nrow = length(u_pos), ncol = 3L)
  for (i in seq_along(u_pos)) {
    j <- u_pos[i]
    res_mat[i, ] <- .decode_olc_one(codes[j], ref_lat[j], ref_lng[j])
  }

  m <- match(keys, u_keys)
  out_lat[valid_idx] <- res_mat[m, 1L]
  out_lng[valid_idx] <- res_mat[m, 2L]
  out_short[valid_idx] <- ifelse(is.na(res_mat[m, 3L]), NA, res_mat[m, 3L] == 1.0)

  tibble(olc_lat = out_lat, olc_lng = out_lng, olc_is_short = out_short)
}

# Bounding box folgada de Pernambuco (inclui Fernando de Noronha: ~ -3.85, -32.42)
in_pe_bbox <- function(lat, lng) {
  !is.na(lat) & !is.na(lng) &
    lat >= -10.0 & lat <= -3.0 &
    lng >= -42.0 & lng <= -31.5
}

# Geocodificacao segura de CEPs unicos via geocodebr::busca_por_cep()
geocode_ceps_brverse <- function(ceps, verbose = FALSE) {
  u_ceps <- sort(unique(normalize_cep(ceps)))
  u_ceps <- u_ceps[!is.na(u_ceps)]
  if (length(u_ceps) == 0L) {
    return(tibble(cep = character(), cep_lat = double(), cep_lng = double(), cep_precisao = character()))
  }
  cli::cli_alert_info("Consultando {length(u_ceps)} CEPs unicos via geocodebr::busca_por_cep()...")
  res <- tryCatch(
    geocodebr::busca_por_cep(cep = u_ceps, resultado_sf = FALSE, verboso = verbose, cache = TRUE),
    error = function(e) {
      cli::cli_alert_warning("Falha em busca_por_cep(): {conditionMessage(e)}")
      NULL
    }
  )
  if (is.null(res) || nrow(res) == 0L) {
    return(tibble(cep = character(), cep_lat = double(), cep_lng = double(), cep_precisao = character()))
  }
  res %>%
    mutate(cep = normalize_cep(cep)) %>%
    filter(!is.na(cep), !is.na(lat), !is.na(lon)) %>%
    distinct(cep, .keep_all = TRUE) %>%
    transmute(
      cep = cep,
      cep_lat = as.numeric(lat),
      cep_lng = as.numeric(lon),
      cep_precisao = if ("precisao" %in% names(.)) as.character(precisao) else "cep"
    )
}

# Geocodificacao segura de enderecos via enderecobr + geocodebr
# Espera data.frame com colunas: id_col, estado, municipio, logradouro, (opcional: numero, localidade, cep)
geocode_enderecos_brverse <- function(df, id_col = "addr_key", verbose = FALSE) {
  empty <- tibble(
    .id = character(),
    addr_lat = double(),
    addr_lng = double(),
    addr_precisao = character()
  )
  names(empty)[1] <- id_col
  if (is.null(df) || nrow(df) == 0L) return(empty)

  has_num <- "numero" %in% names(df) && any(!is.na(df$numero))
  has_loc <- "localidade" %in% names(df) && any(!is.na(df$localidade))
  has_cep <- "cep" %in% names(df) && any(!is.na(df$cep))

  df_clean <- df %>%
    transmute(
      addr_id = as.character(.data[[id_col]]),
      estado = as.character(estado),
      municipio = as.character(municipio),
      logradouro = as.character(logradouro),
      numero = if (has_num) as.character(numero) else NA_character_,
      bairro = if (has_loc) as.character(localidade) else NA_character_,
      cep = if (has_cep) as.character(cep) else NA_character_
    )

  campos_end <- enderecobr::correspondencia_campos(
    estado = "estado",
    municipio = "municipio",
    logradouro = "logradouro",
    numero = "numero",
    bairro = "bairro",
    cep = "cep"
  )

  pad <- tryCatch(
    enderecobr::padronizar_enderecos(
      enderecos = df_clean,
      campos_do_endereco = campos_end,
      formato_estados = "sigla",
      formato_numeros = "integer",
      manter_cols_extras = TRUE,
      combinar_logradouro = FALSE,
      checar_tipos = FALSE
    ),
    error = function(e) {
      cli::cli_alert_warning("Falha em enderecobr::padronizar_enderecos(): {conditionMessage(e)}")
      NULL
    }
  )
  if (is.null(pad) || nrow(pad) == 0L) return(empty)

  # geocodebr 0.6.2 exige TODAS as 6 colunas *_padr no input
  pad_in <- pad %>%
    transmute(
      addr_id = as.character(addr_id),
      estado = as.character(estado),
      municipio = as.character(municipio),
      logradouro = as.character(logradouro),
      numero = as.character(numero),
      bairro = as.character(bairro),
      cep = as.character(cep),
      estado_padr = if ("estado_padr" %in% names(.)) as.character(estado_padr) else NA_character_,
      municipio_padr = if ("municipio_padr" %in% names(.)) as.character(municipio_padr) else NA_character_,
      logradouro_padr = if ("logradouro_padr" %in% names(.)) as.character(logradouro_padr) else NA_character_,
      numero_padr = if ("numero_padr" %in% names(.)) suppressWarnings(as.integer(numero_padr)) else NA_integer_,
      bairro_padr = if ("bairro_padr" %in% names(.)) as.character(bairro_padr) else NA_character_,
      cep_padr = if ("cep_padr" %in% names(.)) as.character(cep_padr) else NA_character_
    )

  g_out <- tryCatch(
    geocodebr::geocode(
      enderecos = pad_in,
      campos_endereco = geocodebr::definir_campos(
        estado = "estado",
        municipio = "municipio",
        logradouro = "logradouro",
        numero = "numero",
        localidade = "bairro",
        cep = "cep"
      ),
      resultado_completo = FALSE,
      resolver_empates = TRUE,
      resultado_sf = FALSE,
      padronizar_enderecos = FALSE,
      verboso = verbose,
      cache = TRUE
    ),
    error = function(e) {
      cli::cli_alert_warning("Falha em geocodebr::geocode(): {conditionMessage(e)}")
      NULL
    }
  )
  if (is.null(g_out) || nrow(g_out) == 0L) return(empty)

  out <- g_out %>%
    filter(!is.na(lat), !is.na(lon)) %>%
    distinct(addr_id, .keep_all = TRUE) %>%
    transmute(
      .id = as.character(addr_id),
      addr_lat = as.numeric(lat),
      addr_lng = as.numeric(lon),
      addr_precisao = if ("precisao" %in% names(.)) as.character(precisao) else "endereco"
    )
  names(out)[1] <- id_col
  out
}

# Download local-first dos Parquets de release do realestatebr (evita trava
# de versao do DuckDB >= 1.5.5 em query_dataset() e guarda cache em DIR_RAW_AURORA).
fetch_realestatebr_parquet <- function(dataset_name, table_name) {
  ns <- asNamespace("realestatebr")
  reg <- ns$load_dataset_registry()
  if (!dataset_name %in% names(reg$datasets)) {
    cli::cli_abort("Dataset {.val {dataset_name}} nao encontrado no registry do realestatebr.")
  }
  info <- reg$datasets[[dataset_name]]
  manifest_url <- ns$resolve_query_manifest_location(dataset_name, info, "latest")
  mf <- ns$read_query_manifest(manifest_url)
  ver <- as.character(mf$version)
  resolved_manifest_url <- attr(mf, "manifest_location")
  if (is.null(resolved_manifest_url) || !nzchar(resolved_manifest_url)) {
    resolved_manifest_url <- manifest_url
  }

  if (!table_name %in% names(mf$tables)) {
    cli::cli_abort("Tabela {.val {table_name}} nao encontrada no manifesto de {.val {dataset_name}}.")
  }
  rel_files <- unlist(mf$tables[[table_name]]$files, use.names = FALSE)
  if (length(rel_files) == 0L) {
    cli::cli_abort("Nenhum arquivo listado para {dataset_name}${table_name}.")
  }

  base_url <- sub("/[^/]+$", "/", resolved_manifest_url)
  cache_dir <- raw_path(file.path("realestatebr", dataset_name, ver))
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

  local_paths <- character(length(rel_files))
  for (i in seq_along(rel_files)) {
    rf <- rel_files[i]
    dest <- file.path(cache_dir, basename(rf))
    if (exists("s3_ensure_path")) {
      tryCatch(s3_ensure_path(dest), error = function(e) NULL)
    }
    if (!file.exists(dest) || file.size(dest) == 0) {
      url <- paste0(base_url, rf)
      cli::cli_alert_info("Baixando {dataset_name}/{basename(rf)} ({ver})...")
      old_to <- getOption("timeout")
      options(timeout = max(600L, as.integer(old_to)))
      on.exit(options(timeout = old_to), add = TRUE)
      utils::download.file(url, destfile = dest, mode = "wb", quiet = FALSE)
      if (!file.exists(dest) || file.size(dest) == 0) {
        cli::cli_abort("Download vazio ou falhou para {.url {url}}")
      }
    } else {
      cli::cli_alert_info("Usando cache local: {.path {dest}}")
    }
    local_paths[i] <- dest
  }

  arrow::open_dataset(local_paths)
}
