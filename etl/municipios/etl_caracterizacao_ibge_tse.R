# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# SCRIPT: etl_caracterizacao_ibge_tse.R
# OBJETIVO: Extração e consolidação dos indicadores de caracterização municipal:
#   1. Nome do Prefeito (TSE 2024)
#   2. Partido do Prefeito (TSE 2024)
#   3. Densidade Demográfica (IBGE Censo 2022 - Tabela 4714)
#   4. População Quilombola (IBGE Censo 2022 - Tabela 10089)
#   5. População Indígena (IBGE Censo 2022 - Tabela 9971)
#   6. Índice de Gini (Atlas Brasil / PNUD / IPEA)
#   7. Aniversário dos Municípios (Fontes Cívicas Oficiais / IBGE)
# SAÍDA: Formato empilhado oficial do aurora-etl (parquet e rds)
# ==============================================================================

# 1. Bibliotecas ----
suppressPackageStartupMessages({
  library(dplyr)
  library(purrr)
  library(tidyr)
  library(stringr)
  library(httr2)
  library(jsonlite)
  library(readxl)
  library(arrow)
})

# 2. Paths e Configuração de Ambiente ----
if (file.exists("R/paths.R")) {
  source("R/paths.R")
} else if (file.exists("paths.R")) {
  source("paths.R")
} else if (file.exists("../paths.R")) {
  source("../paths.R")
} else if (file.exists("etl/paths.R")) {
  source("etl/paths.R")
}

is_linux <- Sys.info()[["sysname"]] == "Linux"
if (!is_linux) {
  Sys.setenv(CURL_SSL_BACKEND = "openssl")
}

message(">>> Iniciando ETL de Caracterização Municipal (IBGE / TSE / Atlas)...")

# 3. Base Canônica de Municípios de Pernambuco ----
caminho_canonical <- file.path(DIR_OUT_AURORA, "municipios_pe_canonical.json")

if (file.exists(caminho_canonical)) {
  muns_canonical <- jsonlite::fromJSON(caminho_canonical) %>%
    transmute(
      cod_municipio = as.character(ibge7),
      cod_ibge      = as.character(ibge7),
      ibge6         = as.character(ibge6),
      nm_municipio  = as.character(municipio)
    )
} else {
  # Fallback direto via API de Localidades do IBGE
  url_loc <- "https://servicodados.ibge.gov.br/api/v1/localidades/estados/26/municipios"
  req_loc <- request(url_loc) %>% req_perform()
  loc_data <- resp_body_json(req_loc)
  muns_canonical <- map_dfr(loc_data, function(m) {
    tibble(
      cod_municipio = as.character(m$id),
      cod_ibge      = as.character(m$id),
      ibge6         = substr(as.character(m$id), 1, 6),
      nm_municipio  = as.character(m$nome)
    )
  })
}

message(sprintf("Base municipal carregada: %d municípios de PE.", nrow(muns_canonical)))

# 4. Extração IBGE Agregados (Censo 2022) ----
# Função utilitária para chamar a API de agregados v3
extrair_agregado_v3 <- function(tabela, variavel, classificacao = NULL, sigla, nm_ind, nm_fant, grupo, tipo, pol) {
  url <- sprintf("https://servicodados.ibge.gov.br/api/v3/agregados/%s/periodos/2022/variaveis/%s", tabela, variavel)
  query <- list(localidades = "N6[N3[26]]")
  if (!is.null(classificacao)) {
    query$classificacao <- classificacao
  }
  
  req <- request(url) %>%
    req_url_query(!!!query) %>%
    req_headers("User-Agent" = "aurora-etl") %>%
    req_perform()
  
  res_json <- resp_body_json(req)
  series <- res_json[[1]]$resultados[[1]]$series
  
  map_dfr(series, function(s) {
    val <- s$serie[["2022"]]
    val_clean <- ifelse(is.null(val) || val == "-" || val == "...", "0", as.character(val))
    tibble(
      cod_municipio   = as.character(s$localidade$id),
      ano             = 2022,
      nm_indicador    = nm_ind,
      nm_fantasia     = nm_fant,
      indicador       = val_clean,
      mes_referencia  = NA_character_,
      sigla_indicador = sigla,
      grupo           = grupo,
      tipo            = tipo,
      polaridade      = pol
    )
  })
}

message("Extraindo Densidade Demográfica (Censo 2022)...")
df_densidade <- extrair_agregado_v3(
  tabela         = "4714",
  variavel       = "614",
  sigla          = "densidade_demografica",
  nm_ind         = "Densidade Demográfica (hab/km²)",
  nm_fant        = "Densidade Demográfica",
  grupo          = "Demografia",
  tipo           = "absoluto",
  pol            = "neutra"
) %>% 
  mutate(subdimensao = "Dinâmica Territorial e Povos Tradicionais")

message("Extraindo População Quilombola (Censo 2022)...")
df_quilombola <- extrair_agregado_v3(
  tabela         = "10089",
  variavel       = "4709",
  classificacao  = "2[6794]|58[95253]|2661[32776]|1[6795]",
  sigla          = "pop_quilombola",
  nm_ind         = "População Quilombola",
  nm_fant        = "População Quilombola",
  grupo          = "Demografia",
  tipo           = "absoluto",
  pol            = "positiva"
)  %>% 
  mutate(subdimensao = "Dinâmica Territorial e Povos Tradicionais")

message("Extraindo População Indígena (Censo 2022)...")
df_indigena <- extrair_agregado_v3(
  tabela         = "9971",
  variavel       = "350",
  classificacao  = "2[6794]|58[95253]|2661[32776]|1[6795]",
  sigla          = "pop_indigena",
  nm_ind         = "População Indígena",
  nm_fant        = "População Indígena",
  grupo          = "Demografia",
  tipo           = "absoluto",
  pol            = "positiva"
)  %>% 
  mutate(subdimensao = "Dinâmica Territorial e Povos Tradicionais")

# 5. Extração Índice de Gini (Atlas Brasil / IPEADATA) ----
message("Extraindo Índice de Gini Municipal (Atlas Brasil / Ipea)...")
url_gini <- "http://www.ipeadata.gov.br/api/odata4/ValoresSerie(SERCODIGO='ADH_GINI')"
req_gini <- request(url_gini) %>% req_perform()
raw_gini <- resp_body_json(req_gini)$value

df_gini_raw <- bind_rows(raw_gini) %>%
  filter(startsWith(as.character(TERCODIGO), "26")) %>%
  mutate(
    ano = as.numeric(substr(as.character(VALDATA), 1, 4)),
    cod_municipio = as.character(TERCODIGO)
  )

# Considera o último ano do censo disponível (2010)
df_gini <- df_gini_raw %>%
  filter(ano == 2010) %>%
  transmute(
    cod_municipio   = cod_municipio,
    ano             = ano,
    nm_indicador    = "Índice de Gini",
    nm_fantasia     = "Índice de Gini",
    indicador       = as.character(VALVALOR),
    mes_referencia  = NA_character_,
    sigla_indicador = "indice_gini",
    grupo           = "Vulnerabilidade",
    tipo            = "índice",
    polaridade      = "negativa"
  )

# 6. Extração Prefeito e Partido (TSE - Eleições 2024) ----
message("Extraindo Prefeitos e Partidos Eleitos (TSE 2024)...")
url_tse_mun <- "https://resultados.tse.jus.br/oficial/ele2024/619/config/mun-e000619-cm.json"
req_tse_mun <- request(url_tse_mun) %>%
  req_headers("User-Agent" = "Mozilla/5.0") %>%
  req_perform()

data_tse_mun <- resp_body_json(req_tse_mun)
pe_tse_abr <- keep(data_tse_mun$abr, ~ .x$cd == "pe")[[1]]

df_tse_keys <- map_dfr(pe_tse_abr$mu, function(m) {
  tibble(
    cod_tse       = m$cd,
    cod_municipio = m$cdi,
    nm_tse        = m$nm
  )
})

# Requisições em lote paralelo para os 184 municípios (1º turno: 619)
reqs_tse_619 <- map(df_tse_keys$cod_tse, function(cd) {
  sprintf("https://resultados.tse.jus.br/oficial/ele2024/619/dados/pe/pe%s-c0011-e000619-u.json", cd) %>%
    request() %>%
    req_headers("User-Agent" = "Mozilla/5.0")
})

resps_tse_619 <- req_perform_parallel(reqs_tse_619, on_error = "continue", max_active = 10, progress = FALSE)

parse_tse_cand <- function(resp) {
  if (is.null(resp) || resp_status(resp) != 200) {
    return(list(prefeito = NA_character_, partido = NA_character_))
  }
  json <- resp_body_json(resp)
  carg <- json$carg[[1]]
  
  candidatos <- list()
  for (agr in carg$agr) {
    for (par in agr$par) {
      for (cand in par$cand) {
        candidatos[[length(candidatos) + 1]] <- list(
          nome    = cand$nmu,
          partido = par$sg,
          eleito  = !is.null(cand$e) && cand$e == "s",
          votos   = suppressWarnings(as.numeric(cand$vap))
        )
      }
    }
  }
  
  if (length(candidatos) == 0) {
    return(list(prefeito = NA_character_, partido = NA_character_))
  }
  
  # 1. Procura explicitamente eleito
  eleitos <- keep(candidatos, ~ .x$eleito)
  if (length(eleitos) > 0) {
    return(list(prefeito = eleitos[[1]]$nome, partido = eleitos[[1]]$partido))
  }
  
  # 2. Fallback: candidato com maior votação nominal
  ord <- order(map_dbl(candidatos, ~ ifelse(is.na(.x$votos), 0, .x$votos)), decreasing = TRUE)
  top <- candidatos[[ord[1]]]
  return(list(prefeito = top$nome, partido = top$partido))
}

tse_parsed <- map(resps_tse_619, parse_tse_cand)
df_tse_keys$nm_prefeito <- map_chr(tse_parsed, "prefeito")
df_tse_keys$sg_partido  <- map_chr(tse_parsed, "partido")

# Caso de municípios com 2º turno (Olinda: 24910, Paulista: 25135)
cidades_2t <- c("24910", "25135")
for (cd_2t in cidades_2t) {
  tryCatch({
    url_2t <- sprintf("https://resultados.tse.jus.br/oficial/ele2024/620/dados/pe/pe%s-c0011-e000620-u.json", cd_2t)
    r_2t <- request(url_2t) %>% req_headers("User-Agent" = "Mozilla/5.0") %>% req_perform()
    p_2t <- parse_tse_cand(r_2t)
    idx <- which(df_tse_keys$cod_tse == cd_2t)
    if (length(idx) > 0 && !is.na(p_2t$prefeito)) {
      df_tse_keys$nm_prefeito[idx] <- p_2t$prefeito
      df_tse_keys$sg_partido[idx]  <- p_2t$partido
    }
  }, error = function(e) NULL)
}

# 6.1. Aplicação de Exceções de Gestão em Exercício (Renúncias / Sucessões) ----
caminho_excecoes <- file.path(DIR_RAW_AURORA, "ibge/excecoes_gestores_pe.xlsx")

if (file.exists(caminho_excecoes)) {
  message("Verificando camada de exceções de gestores em exercício (ibge/excecoes_gestores_pe.xlsx)...")
  df_excecoes <- readxl::read_excel(caminho_excecoes) %>%
    mutate(
      cod_municipio = as.character(cod_municipio),
      ativo_norm    = tolower(str_squish(as.character(ativo)))
    ) %>%
    filter(ativo_norm %in% c("sim", "s", "true", "1"))
  
  if (nrow(df_excecoes) > 0) {
    df_tse_keys <- df_tse_keys %>%
      left_join(
        df_excecoes %>% select(cod_municipio, prefeito_em_exercicio, partido_em_exercicio),
        by = "cod_municipio"
      ) %>%
      mutate(
        nm_prefeito = ifelse(!is.na(prefeito_em_exercicio) & str_trim(prefeito_em_exercicio) != "",
                             as.character(prefeito_em_exercicio), nm_prefeito),
        sg_partido  = ifelse(!is.na(partido_em_exercicio) & str_trim(partido_em_exercicio) != "",
                             as.character(partido_em_exercicio), sg_partido)
      ) %>%
      select(-any_of(c("prefeito_em_exercicio", "partido_em_exercicio")))
    
    message(sprintf("Exceções aplicadas com sucesso para %d município(s) (ex.: Recife -> %s / %s).",
                    nrow(df_excecoes),
                    df_tse_keys$nm_prefeito[df_tse_keys$cod_municipio == "2611606"],
                    df_tse_keys$sg_partido[df_tse_keys$cod_municipio == "2611606"]))
  }
}

df_prefeito <- df_tse_keys %>%
  transmute(
    cod_municipio   = cod_municipio,
    ano             = 2024,
    nm_indicador    = "Nome do Prefeito",
    nm_fantasia     = "Nome do Prefeito",
    indicador       = as.character(nm_prefeito),
    mes_referencia  = NA_character_,
    sigla_indicador = "nome_prefeito",
    grupo           = "Institucional",
    tipo            = "texto",
    polaridade      = "neutra"
  )

df_partido <- df_tse_keys %>%
  transmute(
    cod_municipio   = cod_municipio,
    ano             = 2024,
    nm_indicador    = "Partido do Prefeito",
    nm_fantasia     = "Partido do Prefeito",
    indicador       = as.character(sg_partido),
    mes_referencia  = NA_character_,
    sigla_indicador = "partido_prefeito",
    grupo           = "Institucional",
    tipo            = "texto",
    polaridade      = "neutra"
  )

# 7. Extração Aniversário dos Municípios ----
message("Extraindo Datas Oficiais de Aniversário Municipal...")
base_a77 <- "https://cidades.a77.com.br/aniversarios/"
paginas_a77 <- c(
  "datas-de-aniversarios-de-cidades-de-pernambuco-53.php",
  "datas-de-aniversarios-de-cidades-de-pernambuco-54.php",
  "datas-de-aniversarios-de-cidades-de-pernambuco-55.php"
)

aniversarios_lista <- list()

for (pg in paginas_a77) {
  tryCatch({
    url_pg <- paste0(base_a77, pg)
    req_pg <- request(url_pg) %>%
      req_headers("User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0") %>%
      req_perform()
    html_pg <- resp_body_string(req_pg)
    
    matches <- str_match_all(html_pg, "<tr><td>(.*?)</td><td>(.*?)</td></tr>")[[1]]
    if (nrow(matches) > 0) {
      aniversarios_lista[[length(aniversarios_lista) + 1]] <- tibble(
        nm_clean    = tolower(str_squish(matches[, 2])),
        aniversario = str_squish(matches[, 3])
      )
    }
  }, error = function(e) {
    message("Aviso ao extrair página de aniversários: ", conditionMessage(e))
  })
}

df_aniversarios_raw <- bind_rows(aniversarios_lista) %>%
  distinct(nm_clean, .keep_all = TRUE)

# Função para normalizar strings para matching
normalizar_texto <- function(txt) {
  txt %>%
    tolower() %>%
    iconv(to = "ASCII//TRANSLIT") %>%
    str_replace_all("[^a-z0-9]", "")
}

df_aniv_norm <- df_aniversarios_raw %>%
  mutate(key = normalizar_texto(nm_clean))

df_aniversario <- muns_canonical %>%
  mutate(key = normalizar_texto(nm_municipio)) %>%
  left_join(df_aniv_norm %>% select(key, aniversario), by = "key") %>%
  transmute(
    cod_municipio   = cod_municipio,
    ano             = 2024,
    nm_indicador    = "Aniversário do Município",
    nm_fantasia     = "Aniversário do Município",
    indicador       = as.character(aniversario),
    mes_referencia  = NA_character_,
    sigla_indicador = "aniversario_municipio",
    grupo           = "Institucional",
    tipo            = "texto",
    polaridade      = "neutra"
  )

# 7.1. Extração Bandeiras dos Municípios (Wikidata / Wikimedia Commons + Override Local) ----
message("Extraindo URLs das Bandeiras dos Municípios de Pernambuco (Wikidata)...")

sparql_query <- '
SELECT ?ibge ?flag WHERE {
  ?mun wdt:P31/wdt:P279* wd:Q3184121;   # Município do Brasil
       wdt:P131 wd:Q40942;              # Localizado em Pernambuco
       wdt:P1585 ?ibge.                 # Código IBGE
  OPTIONAL { ?mun wdt:P41 ?flag. }      # Imagem da bandeira
}
'

df_bandeiras_wiki <- tryCatch({
  req_wiki <- request("https://query.wikidata.org/sparql") %>%
    req_url_query(query = sparql_query, format = "json") %>%
    req_headers("User-Agent" = "aurora-etl/1.0 (SEPLAG-PE)") %>%
    req_perform()
  
  bindings <- resp_body_json(req_wiki)$results$bindings
  
  map_dfr(bindings, function(b) {
    tibble(
      cod_municipio = as.character(b$ibge$value),
      url_bandeira  = if (!is.null(b$flag$value)) as.character(b$flag$value) else NA_character_
    )
  }) %>%
    filter(!is.na(url_bandeira)) %>%
    # Garante HTTPS e remove duplicatas mantendo a primeira ocorrência
    mutate(url_bandeira = sub("^http://", "https://", url_bandeira)) %>%
    distinct(cod_municipio, .keep_all = TRUE)
}, error = function(e) {
  message("Aviso ao consultar Wikidata para bandeiras: ", conditionMessage(e))
  tibble(cod_municipio = character(), url_bandeira = character())
})

# Camada opcional de exceções / bandeiras locais (caso algum município falte no Wikimedia)
caminho_bandeiras_local <- file.path(DIR_RAW_AURORA, "ibge/bandeiras_override_pe.xlsx")

df_bandeiras_base <- muns_canonical %>%
  select(cod_municipio) %>%
  left_join(df_bandeiras_wiki, by = "cod_municipio")

if (file.exists(caminho_bandeiras_local)) {
  df_band_local <- readxl::read_excel(caminho_bandeiras_local) %>%
    transmute(
      cod_municipio      = as.character(cod_municipio),
      url_bandeira_local = str_trim(as.character(url_bandeira))
    )
  
  df_bandeiras_base <- df_bandeiras_base %>%
    left_join(df_band_local, by = "cod_municipio") %>%
    mutate(
      url_bandeira = ifelse(!is.na(url_bandeira_local) & url_bandeira_local != "",
                            url_bandeira_local, url_bandeira)
    ) %>%
    select(-url_bandeira_local)
}

df_bandeira <- df_bandeiras_base %>%
  filter(!is.na(url_bandeira)) %>%
  transmute(
    cod_municipio   = cod_municipio,
    ano             = 2024,
    nm_indicador    = "Bandeira do Município",
    nm_fantasia     = "Bandeira do Município",
    indicador       = as.character(url_bandeira),
    mes_referencia  = NA_character_,
    sigla_indicador = "bandeira_municipio",
    grupo           = "Institucional",
    tipo            = "imagem",
    polaridade      = "neutra"
  )

message(sprintf("Bandeiras mapeadas com sucesso: %d de %d municípios.", nrow(df_bandeira), nrow(muns_canonical)))

# 8. Empilhamento e Enriquecimento ----
message("Empilhando novos indicadores de caracterização...")

df_empilhado_novos <- bind_rows(
  df_prefeito,
  df_partido,
  df_densidade,
  df_quilombola,
  df_indigena,
  df_gini,
  df_aniversario,
  df_bandeira
) %>%
  left_join(
    muns_canonical %>% select(cod_municipio, nm_municipio, cod_ibge, ibge6),
    by = "cod_municipio"
  ) %>%
  filter(!is.na(indicador)) %>%
  select(
    cod_municipio,
    nm_municipio,
    ano,
    nm_indicador,
    nm_fantasia,
    indicador,
    mes_referencia,
    sigla_indicador,
    grupo,
    tipo,
    polaridade,
    cod_ibge,
    ibge6
  )

# 9. Cálculo de Ranking PE ----
df_final_novos <- df_empilhado_novos %>%
  group_by(sigla_indicador, ano) %>%
  mutate(
    val_num_temp = suppressWarnings(as.numeric(indicador)),
    rank_pe      = ifelse(is.na(val_num_temp), NA_integer_, as.integer(min_rank(desc(val_num_temp))))
  ) %>%
  select(-val_num_temp) %>%
  ungroup()

message(sprintf("Total de registros consolidados: %d linhas.", nrow(df_final_novos)))


# 10. Gravação do Arquivo Intermediário (Consumido pelo etl_caracter_mun.R) ----
dir_parquet_out <- file.path(DIR_OUT_AURORA, "parquet")
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)

path_pqt_extra <- file.path(dir_parquet_out, "df_caracterizacao_ibge_tse.parquet")
path_pqt_tmp   <- paste0(path_pqt_extra, ".tmp")

# Gravação atômica para evitar file-lock no Windows
arrow::write_parquet(df_final_novos, path_pqt_tmp, compression = "snappy")
if (!file.rename(path_pqt_tmp, path_pqt_extra)) {
  file.copy(path_pqt_tmp, path_pqt_extra, overwrite = TRUE)
  unlink(path_pqt_tmp)
}

# Cópia defensiva em DIR_RAW_AURORA/ibge (opcional)
dir_raw_ibge <- file.path(DIR_RAW_AURORA, "ibge")
if (dir.exists(dir_raw_ibge)) {
  arrow::write_parquet(
    df_final_novos,
    file.path(dir_raw_ibge, "df_caracterizacao_ibge_tse.parquet"),
    compression = "snappy"
  )
}

message(sprintf("Parquet intermediário salvo com sucesso em: %s (%d linhas)", path_pqt_extra, nrow(df_final_novos)))
message(">>> ETL de Caracterização (IBGE/TSE) concluído com êxito!")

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
