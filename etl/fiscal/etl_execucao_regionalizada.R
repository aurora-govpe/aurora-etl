# 1. Pacotes essenciais ----
library(arrow)
library(duckdb)
library(dplyr)
library(httr2)
library(purrr)
library(readr)
library(stringr)
library(writexl)
library(cli)

cli_h1("ETL e-Fisco: Liquidações de Convênios")

# 2. Resolução de caminhos ----
paths_candidates <- c("R/paths.R", "paths.R", "../paths.R", "etl/paths.R")
path_found <- paths_candidates[file.exists(paths_candidates)][1]

if (!is.na(path_found)) {
  source(path_found)
  cli_alert_info("Caminhos carregados de {.path {path_found}}")
}

garage_candidates <- c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")
garage_found <- garage_candidates[file.exists(garage_candidates)][1]
if (!is.na(garage_found)) source(garage_found)

with_garage_tunnel({
  try(s3_ensure_local(raw_path("efisco", "liquidacao_bdpe.parquet")), silent = TRUE)
  try(s3_ensure_local("C:/dados/dados brutos/aurora/efisco/cache_cnpj_rfb.parquet"), silent = TRUE)
})

dir_base <- if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else "C:/dados/aurora"
dir_out_parquet <- file.path(dir_base, "parquet")

if (!dir.exists(dir_out_parquet)) dir.create(dir_out_parquet, recursive = TRUE)

# 3. Extração e agregação base (DuckDB + Arrow) ----
cli_process_start("Lendo e agregando parquet via DuckDB")

liquidacao_convenios <- open_dataset(raw_path("efisco", "liquidacao_bdpe.parquet")) %>%
  to_duckdb() %>%
  select(
    ano, sg_ugc, gpoacao_cd, gpoacaocad_nm, gposubacao_cd, gposubcad_nm,
    fichafinan_in_dea, fonterecur_cd, fonterecur_nm, nu_documento_credor,
    pessoa_nm_razao_social, mes_liquidacao, grdesp_cd, modalidade_aplicacao,
    elemdesp_id, valor_liquido_le_2
  ) %>%
  filter(
    !grdesp_cd %in% c('1', '2', '6')
  ) %>%
  mutate(
    modalidade_despesa_cod = substr(modalidade_aplicacao, 1, 2)
  ) %>%
  filter(
    modalidade_despesa_cod %in% c("40", "41", "50", "70", "71", "72", "73", "74", "75", "76", "90")
  ) %>%
  summarise(
    valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
    .by = c(
      ano,
      sg_ugc,
      gpoacao_cd,
      gpoacaocad_nm,
      gposubacao_cd,
      gposubcad_nm,
      fichafinan_in_dea,
      fonterecur_cd,
      fonterecur_nm,
      nu_documento_credor,
      pessoa_nm_razao_social,
      mes_liquidacao,
      grdesp_cd,
      modalidade_aplicacao,
      modalidade_despesa_cod,
      elemdesp_id
    )
  ) %>%
  collect() %>%
  mutate(
    modalidade_despesa_cod = if_else(
      modalidade_despesa_cod %in% c("70", "71", "72", "73", "74", "75", "76"),
      "70",
      modalidade_despesa_cod
    ),
    chave_convenio = paste0(gpoacao_cd, "-", gposubacao_cd),
    pessoa_nm_razao_social = str_squish(pessoa_nm_razao_social)
  )

liquidacao_convenios %>% count(grdesp_cd)
liquidacao_convenios %>% count(modalidade_aplicacao, modalidade_despesa_cod)

cli_process_done()
cli_alert_success("{nrow(liquidacao_convenios)} linhas consolidadas em {.val liquidacao_convenios}")

# 4. Construção inicial da Dimensão Credor ----
cli_process_start("Construindo base inicial de credores")

dim_credor_base <- liquidacao_convenios %>%
  filter(!is.na(nu_documento_credor), nu_documento_credor != "") %>%
  distinct(nu_documento_credor, pessoa_nm_razao_social, ano) %>%
  arrange(nu_documento_credor, desc(ano)) %>%
  distinct(nu_documento_credor, .keep_all = TRUE) %>%
  select(nu_documento_credor, pessoa_nm_razao_social) %>%
  arrange(nu_documento_credor) %>%
  mutate(id_credor = row_number(), .before = 1)

cli_process_done()

# 5. Tabela Auxiliar de CNPJs via BrasilAPI (Cache Incremental) ----
arq_cache_cnpj <- "C:/dados/dados brutos/aurora/efisco/cache_cnpj_rfb.parquet"

if (file.exists(arq_cache_cnpj)) {
  cache_cnpj <- read_parquet(arq_cache_cnpj)
  cli_alert_info("Cache de CNPJs carregado: {nrow(cache_cnpj)} registros existentes.")
} else {
  cache_cnpj <- tibble(
    nu_documento_credor = character(),
    cod_ibge_credor = character(),
    municipio_credor = character(),
    uf_credor = character(),
    codigo_natureza_juridica = character(),
    natureza_juridica = character(),
    situacao_cadastral = character(),
    status_consulta = character()
  )
  cli_alert_info("Nenhum cache encontrado. Criando nova tabela auxiliar de CNPJs.")
}

# Filtra apenas CNPJs (14 dígitos) que ainda não foram consultados
cnpjs_pendentes <- dim_credor_base %>%
  filter(nchar(nu_documento_credor) == 14) %>%
  anti_join(cache_cnpj, by = "nu_documento_credor") %>%
  pull(nu_documento_credor)

if (length(cnpjs_pendentes) > 0) {
  cli_alert_info("Consultando {length(cnpjs_pendentes)} novos CNPJs na BrasilAPI...")
  
  novos_cnpjs <- map(
    cnpjs_pendentes,
    \(cnpj) {
      resp <- request(paste0("https://brasilapi.com.br/api/cnpj/v1/", cnpj)) %>%
        req_throttle(rate = 3 / 1) %>% # Máximo 3 requisições por segundo
        req_retry(max_tries = 3) %>%
        req_error(is_error = \(r) FALSE) %>%
        req_perform()
      
      status <- resp_status(resp)
      
      if (status == 200) {
        d <- resp_body_json(resp)
        tibble(
          nu_documento_credor = cnpj,
          cod_ibge_credor = as.character(d$codigo_municipio_ibge %||% NA_character_),
          municipio_credor = as.character(d$municipio %||% NA_character_),
          uf_credor = as.character(d$uf %||% NA_character_),
          codigo_natureza_juridica = as.character(d$codigo_natureza_juridica %||% NA_character_),
          natureza_juridica = as.character(d$natureza_juridica %||% NA_character_),
          situacao_cadastral = as.character(d$descricao_situacao_cadastral %||% NA_character_),
          status_consulta = "OK"
        )
      } else {
        # Salva o status (ex: 404) para não ficar reconsultando CNPJs inválidos toda vez
        tibble(
          nu_documento_credor = cnpj,
          cod_ibge_credor = NA_character_,
          municipio_credor = NA_character_,
          uf_credor = NA_character_,
          codigo_natureza_juridica = NA_character_,
          natureza_juridica = NA_character_,
          situacao_cadastral = NA_character_,
          status_consulta = paste0("ERRO_", status)
        )
      }
    },
    .progress = "Consultando BrasilAPI"
  ) %>%
    list_rbind()
  
  cache_cnpj <- bind_rows(cache_cnpj, novos_cnpjs) %>%
    distinct(nu_documento_credor, .keep_all = TRUE)
  
  write_parquet(cache_cnpj, arq_cache_cnpj)
  cli_alert_success("Cache atualizado e salvo em {.path {arq_cache_cnpj}}")
} else {
  cli_alert_success("Todos os CNPJs já estão no cache. Nenhuma requisição necessária.")
}

# 6. Enriquecimento da Dimensão Credor (Município do Credor vs Município do Repasse) ----
# Códigos de Natureza Jurídica de Órgãos/Fundos/Autarquias Municipais:
# 1031 = Executivo Municipal (Prefeituras/Secretarias)
# 1066 = Legislativo Municipal (Câmaras)
# 1120 = Autarquia Municipal
# 1155 = Fundação Pública Municipal
# 1201 = Fundo Público da Administração Direta Municipal (FMS, FMAS, etc.)
# 1244 = Município
codigos_nat_municipal <- c("1031", "1066", "1120", "1155", "1201", "1244")

dim_credor_convenios <- dim_credor_base %>%
  left_join(
    cache_cnpj %>%
      select(
        nu_documento_credor,
        cod_ibge_credor,
        municipio_credor,
        uf_credor,
        codigo_natureza_juridica,
        natureza_juridica
      ),
    by = "nu_documento_credor"
  ) %>%
  mutate(
    is_credor_municipal = codigo_natureza_juridica %in% codigos_nat_municipal,
    cod_ibge_municipio_repasse = if_else(is_credor_municipal, cod_ibge_credor, NA_character_),
    municipio_repasse = if_else(is_credor_municipal, municipio_credor, NA_character_),
    uf_repasse = if_else(is_credor_municipal, uf_credor, NA_character_)
  )

# 7. Construção da Bridge Convênio x Credor ----
bridge_convenio_credor <- liquidacao_convenios %>%
  summarise(
    valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
    .by = c(
      chave_convenio,
      ano,
      gpoacao_cd,
      gposubacao_cd,
      modalidade_despesa_cod,
      nu_documento_credor
    )
  ) %>%
  left_join(
    dim_credor_convenios %>%
      select(
        id_credor,
        nu_documento_credor,
        is_credor_municipal,
        cod_ibge_municipio_repasse,
        municipio_repasse
      ),
    by = "nu_documento_credor"
  ) %>%
  select(
    chave_convenio,
    ano,
    gpoacao_cd,
    gposubacao_cd,
    modalidade_despesa_cod,
    id_credor,
    nu_documento_credor,
    is_credor_municipal,
    cod_ibge_municipio_repasse,
    municipio_repasse,
    valor_liquido_le_2
  )

# 8. Exportação explícita das saídas ----
cli_process_start("Salvando arquivos de saída")

write_xlsx(
  dim_credor_convenios,
  "C:/dados/dados brutos/aurora/efisco/lista_credor_convenios.xlsx"
)

write_parquet(
  liquidacao_convenios,
  file.path(dir_out_parquet, "efisco_liquidacao_convenios.parquet")
)
cli_alert_info("Salvo: efisco_liquidacao_convenios.parquet ({nrow(liquidacao_convenios)} linhas)")

write_parquet(
  dim_credor_convenios,
  file.path(dir_out_parquet, "efisco_dim_credor_convenios.parquet")
)
cli_alert_info("Salvo: efisco_dim_credor_convenios.parquet ({nrow(dim_credor_convenios)} linhas)")

write_parquet(
  bridge_convenio_credor,
  file.path(dir_out_parquet, "efisco_bridge_convenio_credor.parquet")
)
cli_alert_info("Salvo: efisco_bridge_convenio_credor.parquet ({nrow(bridge_convenio_credor)} linhas)")

with_garage_tunnel({
  purrr::walk(
    list(
      "C:/dados/dados brutos/aurora/efisco/cache_cnpj_rfb.parquet",
      "C:/dados/dados brutos/aurora/efisco/lista_credor_convenios.xlsx",
      file.path(dir_out_parquet, "efisco_liquidacao_convenios.parquet"),
      file.path(dir_out_parquet, "efisco_dim_credor_convenios.parquet"),
      file.path(dir_out_parquet, "efisco_bridge_convenio_credor.parquet")
    ),
    ~ if (file.exists(.x)) s3_sync_up(.x)
  )
})

cli_process_done()
cli_alert_success("ETL finalizado com sucesso!")