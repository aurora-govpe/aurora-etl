# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# Derivado de etl_04_seduh.R. --local usa exclusivamente o snapshot em disco.
local({
  offline <- "--local" %in% commandArgs(trailingOnly = TRUE)
  entrada <- function(nome) {
    arq <- out_path(nome)
    if (!offline) s3_ensure_path(arq)
    if (!file.exists(arq)) stop("Insumo ausente: ", arq)
    arq
  }
  ler <- function(nome, fonte, rotulo) {
    x <- arrow::read_parquet(entrada(paste0("parquet/", nome, ".parquet")), mmap = FALSE)
    campos <- c("ibge7", "municipio", "iniciativa_estrategica", "status", "latitude",
                "longitude", "indicador", rotulo)
    if (!nrow(x) || !all(campos %in% names(x))) stop("Entrada vazia ou incompleta: ", nome)
    data.frame(
      # Identificador da linha na versão lida, sem presumir uma chave de imóvel.
      id_registro = paste(fonte, seq_len(nrow(x)), sep = "-"), fonte = fonte,
      ibge7 = as.character(x$ibge7), municipio = x$municipio,
      iniciativa = x$iniciativa_estrategica, localidade = as.character(x[[rotulo]]),
      status = x$status, indicador_origem = as.character(x$indicador),
      latitude_original = as.character(x$latitude), longitude_original = as.character(x$longitude)
    )
  }
  d <- rbind(ler("df_habitacao", "SEHAB", "empreendimento"),
             ler("df_regularizacoes", "PERPART", "nc"))
  d$ibge6 <- substr(d$ibge7, 1, 6)
  pe <- sf::st_read(entrada("df_demografia_pe.geojson"), quiet = TRUE)
  stopifnot(nrow(pe) == 185L, !anyNA(pe$ibge7), !anyDuplicated(pe$ibge7),
            all(is.finite(pe$latitude)), all(is.finite(pe$longitude)))
  mun <- match(d$ibge7, pe$ibge7)

  # Só aceitar deslocamento decimal de inteiros grandes com sinal preservado.
  # O candidato ainda precisa passar pelo polígono do município declarado.
  numero <- function(x) suppressWarnings(as.numeric(chartr(",", ".", trimws(x))))
  ajustar <- function(x, digitos) {
    i <- which(is.finite(x) & x <= -1e6 & x == trunc(x))
    x[i] <- x[i] / 10^(floor(log10(abs(x[i]))) + 1 - digitos)
    x
  }
  lat <- numero(d$latitude_original)
  lon <- numero(d$longitude_original)
  y <- ajustar(lat, 1)
  x <- ajustar(lon, 2)
  vazio <- function(z) is.na(z) | !nzchar(trimws(z))
  ausente <- vazio(d$latitude_original) | vazio(d$longitude_original)
  faixa <- is.finite(y) & is.finite(x) & y > -10 & y < -3 & x > -42 & x < -32
  d$qualidade <- ifelse(ausente, "sem_coordenadas",
                        ifelse(!faixa, "invalida", "sem_municipio_valido"))
  i <- which(faixa & !is.na(mun))
  if (!length(i)) stop("Nenhum ponto candidato com município reconhecido.")
  pontos <- sf::st_as_sf(data.frame(x = x[i], y = y[i]), coords = c("x", "y"), crs = 4326)
  # SIRGAS 2000 / Brazil Polyconic para comparação com a malha municipal.
  malha <- sf::st_make_valid(sf::st_transform(pe, 5880))
  inter <- sf::st_intersects(sf::st_transform(pontos, 5880), malha)
  dentro <- i[mapply(function(m, ids) m %in% ids, mun[i], inter)]
  d$qualidade[i] <- "fora_do_municipio"
  d$qualidade[dentro] <- "informada"
  corrigida <- dentro[y[dentro] != lat[dentro] | x[dentro] != lon[dentro]]
  d$qualidade[corrigida] <- "decimal_corrigida"
  # Coincidência com a sede na precisão de cinco casas, sem inferir endereço.
  sede <- round(x, 5) == round(pe$longitude[mun], 5) &
          round(y, 5) == round(pe$latitude[mun], 5)
  d$qualidade[which(faixa & sede)] <- "sede_referencia"
  ok <- d$qualidade %in% c("informada", "decimal_corrigida")
  if (!any(ok)) stop("Nenhum ponto aprovado para o mapa.")
  d$latitude <- ifelse(ok, y, NA_real_)
  d$longitude <- ifelse(ok, x, NA_real_)
  # Preserva coincidências sem deslocar pontos ou somar beneficiários.
  chave <- sprintf("%.7f,%.7f", y[ok], x[ok])
  d$n_registros_ponto <- NA_integer_
  d$n_registros_ponto[ok] <- as.integer(table(chave)[chave])
  mapa <- sf::st_as_sf(d[ok, setdiff(names(d), c("latitude_original", "longitude_original"))],
                       coords = c("longitude", "latitude"), crs = 4326)
  stopifnot(!anyDuplicated(d$id_registro), !anyNA(d$qualidade),
            all(grepl("^26[0-9]{4}$", mapa$ibge6)), all(mapa$n_registros_ponto >= 1L),
            all(is.finite(sf::st_coordinates(mapa))), nrow(mapa) == sum(ok))
  tab <- out_path("parquet/df_habitacao_pontos.parquet")
  geo <- out_path("geojson/df_habitacao_pontos.geojson")
  for (dir in dirname(c(tab, geo))) dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  arrow::write_parquet(d, tab, compression = "zstd")
  sf::st_write(mapa, geo, driver = "GeoJSON", delete_dsn = TRUE, quiet = TRUE)
  conferir <- arrow::read_parquet(tab, mmap = FALSE)
  camada <- sf::st_read(geo, quiet = TRUE)
  stopifnot(identical(conferir$id_registro, d$id_registro),
            identical(camada$id_registro, mapa$id_registro),
            all(sf::st_geometry_type(camada) == "POINT"))
  print(table(d$fonte, d$qualidade))
  message(nrow(d), " linhas, ", sum(ok), " registros mapeados, ", length(unique(chave)),
          " pontos distintos, ", length(unique(mapa$ibge7)), "/185 municípios.")
  message("Municípios sem ponto: ", paste(setdiff(pe$ibge7, mapa$ibge7), collapse = ", "))
  if (offline) {
    message("Modo local solicitado. Garage S3 desativado nesta execução.")
  } else {
    s3_sync_recent(dirname(c(tab, geo)), since = .garage_t0)
  }
})
