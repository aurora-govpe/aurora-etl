# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# Camada para o painel. Os dados de renda são contextuais, não dos beneficiários.
local({
  offline <- "--local" %in% commandArgs(trailingOnly = TRUE)
  ler <- function(nome, campos) {
    arq <- out_path("parquet", paste0(nome, ".parquet"))
    if (!offline) s3_ensure_path(arq)
    x <- arrow::read_parquet(arq, mmap = FALSE)
    if (!nrow(x) || !all(campos %in% names(x))) stop("Entrada inválida: ", nome)
    x[campos]
  }
  h <- ler("renda_h3_res8_pe", c("id_hex", "h3_res", "code_muni", "name_muni",
                                "pop_ph", "n_resp", "avg_inc_resp"))
  d <- ler("df_habitacao_pontos", c("id_registro", "fonte", "ibge7", "municipio", "iniciativa",
                                   "localidade", "status", "qualidade", "latitude", "longitude"))
  stopifnot(!anyNA(h$id_hex), !anyDuplicated(h$id_hex), all(h$h3_res == 8),
            all(grepl("^26[0-9]{5}$", h$code_muni)), length(unique(h$code_muni)) == 185,
            all(is.finite(h$pop_ph) & h$pop_ph >= 0), all(is.finite(h$n_resp) & h$n_resp >= 0),
            all(is.na(h$avg_inc_resp) | (is.finite(h$avg_inc_resp) & h$avg_inc_resp >= 0)),
            !anyNA(d$id_registro), !anyDuplicated(d$id_registro),
            setequal(d$fonte, c("SEHAB", "PERPART")))
  h$ibge7 <- as.character(h$code_muni)
  h$ibge6 <- substr(h$ibge7, 1, 6)
  h$code_muni <- NULL
  # Limiares da distribuição populacional estadual. Empates ficam na faixa inferior.
  elegivel <- h$pop_ph > 0 & h$n_resp > 0 & is.finite(h$avg_inc_resp)
  ord <- which(elegivel)
  ord <- ord[order(h$avg_inc_resp[ord])]
  acum <- cumsum(h$pop_ph[ord]) / sum(h$pop_ph[ord])
  cortes <- vapply(1:4, function(k) h$avg_inc_resp[ord[which(acum >= k / 5)[1]]], numeric(1))
  stopifnot(all(is.finite(cortes)), !anyDuplicated(cortes))
  h$quintil <- NA_integer_
  h$quintil[ord] <- 1L + findInterval(h$avg_inc_resp[ord], cortes, left.open = TRUE)
  message("Cortes Q1 a Q4: ", paste(cortes, collapse = ", "))

  p <- d[d$qualidade %in% c("informada", "decimal_corrigida"), ]
  stopifnot(nrow(p) > 0, all(is.finite(p$latitude)), all(is.finite(p$longitude)),
            all(p$ibge7 %in% h$ibge7))
  p$id_local <- sprintf("%.7f,%.7f", p$latitude, p$longitude)
  p$id_hex <- h3r::latLngToCell(p$latitude, p$longitude, rep(8L, nrow(p)))
  j <- match(p$id_hex, h$id_hex)
  p$ibge7_hex <- h$ibge7[j]
  p$quintil <- h$quintil[j]
  p$ativo <- p$status %in% c("Concluída", "Em execução")
  p$contexto <- ifelse(is.na(j), "fora_da_malha", ifelse(is.na(p$quintil), "sem_base", "classificado"))
  stopifnot(!anyNA(p$id_hex), !anyNA(p$ativo),
            nrow(unique(p[c("id_hex", "id_local")])) == length(unique(p$id_local)))
  print(table(p$fonte, p$contexto))
  message("Divergências município da fonte x dominante H3: ", sum(p$ibge7 != p$ibge7_hex, na.rm = TRUE))

  contar <- function(ids) tabulate(match(ids, h$id_hex), nbins = nrow(h))
  resumo <- list()
  for (cenario in c("carteira", "ativo")) {
    r <- if (cenario == "ativo") p[p$ativo, ] else p
    if (!nrow(r)) stop("Cenário vazio: ", cenario)
    locais <- r[!duplicated(r$id_local), ]
    ids <- unique(locais$id_hex)
    # Disco fechado de raio 1, incluindo vizinhos do outro lado de divisas.
    disco <- unique(unlist(h3r::gridDisk(ids, rep(1L, length(ids))), use.names = FALSE))
    n <- contar(locais$id_hex)
    prox <- h$id_hex %in% disco
    gap <- !prox & elegivel & h$quintil == 1L
    h[[paste0("registros_", cenario)]] <- contar(r$id_hex)
    h[[paste0("locais_", cenario)]] <- n
    h[[paste0("proximo_", cenario)]] <- prox
    h[[paste0("lacuna_q1_", cenario)]] <- gap
    stopifnot(all(prox[n > 0]), !anyNA(gap), sum(n) == sum(locais$contexto != "fora_da_malha"))
    message(cenario, ": ", nrow(r), " registros, ", nrow(locais), " locais, ",
            sum(is.na(locais$quintil)), " sem quintil")
    for (recorte in c("PE", "municipios_com_local")) {
      base <- elegivel
      if (recorte != "PE") base <- base & h$ibge7 %in% unique(h$ibge7[n > 0])
      if (!sum(n[base])) stop("Sem locais classificáveis em ", recorte)
      for (q in 1:5) {
        sel <- base & h$quintil == q
        fp <- sum(h$pop_ph[sel]) / sum(h$pop_ph[base])
        fl <- sum(n[sel]) / sum(n[base])
        resumo[[length(resumo) + 1L]] <- data.frame(
          cenario, recorte, quintil = q, renda_min = min(h$avg_inc_resp[sel]),
          renda_max = max(h$avg_inc_resp[sel]), hexagonos = sum(sel),
          populacao = sum(h$pop_ph[sel]), locais = sum(n[sel]), fracao_pop = fp,
          fracao_locais = fl, indice = fl / fp, pop_sem_proximidade = sum(h$pop_ph[sel & !prox]))
      }
    }
  }
  z <- do.call(rbind, resumo)
  stopifnot(!anyNA(z), all(is.finite(z$indice)), all(!h$lacuna_q1_carteira | h$lacuna_q1_ativo),
            all(h$locais_ativo <= h$locais_carteira))
  m <- do.call(rbind, lapply(split(h, h$ibge7), function(b) {
    q1 <- b$quintil %in% 1L
    data.frame(ibge7 = b$ibge7[1], ibge6 = b$ibge6[1], municipio = b$name_muni[1],
               pop_q1 = sum(b$pop_ph[q1]), locais_carteira = sum(b$locais_carteira),
               locais_ativo = sum(b$locais_ativo),
               pop_lacuna_carteira = sum(b$pop_ph[b$lacuna_q1_carteira]),
               pop_lacuna_ativo = sum(b$pop_ph[b$lacuna_q1_ativo]))
  }))
  stopifnot(nrow(m) == 185, !anyNA(m), all(m$pop_lacuna_ativo <= m$pop_q1),
            all(m$pop_lacuna_carteira <= m$pop_lacuna_ativo))
  for (s in c("ativo", "carteira")) {
    a <- z[z$cenario == s & z$recorte == "PE", ]
    stopifnot(abs(sum(a$fracao_pop) - 1) < 1e-8, abs(sum(a$fracao_locais) - 1) < 1e-8,
              abs(sum(m[[paste0("pop_lacuna_", s)]]) - a$pop_sem_proximidade[1]) < 0.01)
  }
  gravar <- function(x, nome, pk) {
    arq <- out_path("parquet", paste0("habitacao_h3_", nome, ".parquet"))
    stopifnot(nrow(x) > 0, !anyNA(x[pk]), !anyDuplicated(x[pk]))
    arrow::write_parquet(x, arq, compression = "zstd")
    y <- arrow::read_parquet(arq, mmap = FALSE)
    stopifnot(identical(names(x), names(y)), all(vapply(names(x), function(k)
      isTRUE(all.equal(x[[k]], y[[k]], check.attributes = FALSE)), logical(1))))
    message(nome, ": ", nrow(y), " linhas")
    arq
  }
  arquivos <- c(gravar(h, "hexagonos", "id_hex"), gravar(p, "pontos", "id_registro"),
                gravar(z, "quintis", c("cenario", "recorte", "quintil")), gravar(m, "municipios", "ibge7"))
  if (offline) message("Execução local, sem Garage S3.") else s3_sync_path(arquivos)
})
