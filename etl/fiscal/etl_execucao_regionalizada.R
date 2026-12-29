# 1. Pacotes essenciais ----
library(arrow)
library(duckdb)
library(dplyr)
library(httr2)
library(purrr)
library(readr)
library(stringr)
library(tidyr)
library(sf)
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

dir_base <- if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else "C:/dados/aurora"
dir_out_parquet <- file.path(dir_base, "parquet")

if (!dir.exists(dir_out_parquet)) dir.create(dir_out_parquet, recursive = TRUE)

with_garage_tunnel({
  try(s3_ensure_local(raw_path("efisco", "liquidacao_bdpe.parquet")), silent = TRUE)
  try(s3_ensure_local("C:/dados/dados brutos/aurora/efisco/cache_cnpj_rfb.parquet"), silent = TRUE)
  try(s3_ensure_local(raw_path("maes_raw.parquet")), silent = TRUE)
  try(s3_ensure_local(raw_path("mobilidade", "od_municipios.parquet")), silent = TRUE)
  try(s3_ensure_local(raw_path("mulungu", "rodovias.rds")), silent = TRUE)
  try(s3_ensure_local(raw_path("ibge", "pernambuco_malha.rds")), silent = TRUE)
  try(s3_ensure_local(raw_path("efisco", "de_para_tricentenario_acoes.xlsx")), silent = TRUE)
  try(s3_ensure_local(file.path(dir_out_parquet, "df_pcp.parquet")), silent = TRUE)
  try(s3_ensure_local(file.path(dir_out_parquet, "df_demografia_pe.parquet")), silent = TRUE)
})

# 3. Extração e agregação base (DuckDB + Arrow) ----
cli_process_start("Lendo e agregando parquet via DuckDB")

ugs_nao_executivo <- c(
  "ALEPE",
  "DPPE",
  'ENCARGOS-SAD', 'ENCARGOS-SARE', 'ENCARGOS-SEFAZ',
  "FUNAFIN",
  "MPPE",
  "TJPE", "TCE", "TCE-PE", "TCPE")
credores_removidos <- c(
  "DIARIAS DE SERVIDOR",
  "DIÁRIAS DE SERVIDOR",
  "PESSOAL RELACIONADO EM FOLHA DE PAGAMENTO"
)

liquidacao_convenios <- open_dataset(raw_path("efisco", "liquidacao_bdpe.parquet")) %>%
  to_duckdb() %>%
  select(
    ano, sg_ugc, gpoacao_cd, gpoacaocad_nm, gposubacao_cd, gposubcad_nm,
    fichafinan_in_dea, fonterecur_cd, fonterecur_nm, nu_documento_credor,
    pessoa_nm_razao_social, mes_liquidacao, grdesp_cd, modalidade_aplicacao,
    elemdesp_id, valor_liquido_le_2
  ) %>%
  filter(
    !grdesp_cd %in% c('1', '2', '6'),
    is.na(sg_ugc) | !sg_ugc %in% ugs_nao_executivo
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
    pessoa_nm_razao_social = str_squish(pessoa_nm_razao_social),
    fonte_agregada = case_when(
      is.na(fonterecur_cd) | str_trim(as.character(fonterecur_cd)) == "" ~ NA_character_,
      substr(as.character(fonterecur_cd), 2, 4) %in% c("500", "501") ~ "Recursos Próprios",
      substr(as.character(fonterecur_cd), 2, 4) %in% c("754", "574", "634") ~ "Operações de Crédito",
      substr(as.character(fonterecur_cd), 2, 4) %in% c("700", "706", "570", "631", "665") ~ "Convênios e Emendas União",
      TRUE ~ "Recursos Vinculados"
    )
  ) %>%
  filter(
    is.na(pessoa_nm_razao_social) | !str_to_upper(pessoa_nm_razao_social) %in% credores_removidos
  )

liquidacao_convenios %>% count(grdesp_cd)
liquidacao_convenios %>% count(modalidade_aplicacao, modalidade_despesa_cod)

cli_process_done()
cli_alert_success("{nrow(liquidacao_convenios)} linhas consolidadas em {.val liquidacao_convenios}")

# 3.1 Qualificação de credores genéricos (^PF) via Ordens Bancárias (OBs) ----
dir_obs_efisco <- raw_path("efisco", "obs")
arqs_obs_efisco <- if (dir.exists(dir_obs_efisco)) {
  sort(list.files(dir_obs_efisco, pattern = "^ordembancaria_com_dh_\\d{4}\\.csv$", full.names = TRUE))
} else {
  character()
}

if (length(arqs_obs_efisco) > 0) {
  cli_process_start("Qualificando credores genéricos (^PF) via OBs ({length(arqs_obs_efisco)} arquivo(s))")

  de_para_ug_ob <- tibble::tribble(
    ~sg_ugc,     ~ug_cd,
    "SEE",       "140101",
    "FACEPE",    "600301",
    "FES-PE",    "530401",
    "HR",        "530407",
    "HOF",       "530408",
    "SEAP",      "130201",
    "PGE",       "370101",
    "PGE-PE",    "370101",
    "SECTI",     "310101",
    "SESP",      "280101",
    "DETRAN-PE", "651001",
    "SDS",       "390301",
    "SDS",       "390401",
    "SDS",       "390501",
    "SDS",       "390601",
    "SDS",       "390901",
    "UPE",       "440702",
    "UPE",       "440703",
    "UPE",       "440704",
    "UPE",       "440705",
    "UPE",       "440706",
    "UPE",       "440707",
    "UPE",       "440708",
    "UPE",       "440709",
    "UPE",       "440710",
    "UPE",       "440711",
    "UPE",       "440712",
    "UPE",       "440713",
    "UPE",       "440714",
    "UPE",       "440715",
    "FESP-UPE",  "440702",
    "FESP-UPE",  "440703",
    "FESP-UPE",  "440704",
    "FESP-UPE",  "440705",
    "FESP-UPE",  "440706",
    "FESP-UPE",  "440707",
    "FESP-UPE",  "440708",
    "FESP-UPE",  "440709",
    "FESP-UPE",  "440710",
    "FESP-UPE",  "440711",
    "FESP-UPE",  "440712",
    "FESP-UPE",  "440713",
    "FESP-UPE",  "440714",
    "FESP-UPE",  "440715"
  )

  # Identifica chaves (ano, sg_ugc, acao, subacao, modalidade) que efetivamente têm PF* na liquidação
  liq_pf_mask <- grepl("^PF", coalesce(liquidacao_convenios$nu_documento_credor, ""))
  chaves_pf <- liquidacao_convenios %>%
    filter(liq_pf_mask) %>%
    distinct(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod) %>%
    inner_join(de_para_ug_ob, by = "sg_ugc", relationship = "many-to-many")

  anos_ob_alvo <- unique(as.integer(chaves_pf$ano))
  arqs_obs_uso <- arqs_obs_efisco[
    as.integer(stringr::str_extract(basename(arqs_obs_efisco), "\\d{4}")) %in% anos_ob_alvo
  ]

  if (nrow(chaves_pf) > 0 && length(arqs_obs_uso) > 0) {
    # Documentos reais (não-PF) já presentes na liquidação nessas mesmas chaves
    docs_existentes_liq <- liquidacao_convenios %>%
      filter(!liq_pf_mask, !is.na(nu_documento_credor), nu_documento_credor != "") %>%
      semi_join(
        chaves_pf %>% distinct(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod),
        by = c("ano", "sg_ugc", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod")
      ) %>%
      distinct(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod, nu_documento_credor)

    con_ob <- dbConnect(duckdb::duckdb())
    on.exit(dbDisconnect(con_ob, shutdown = TRUE), add = TRUE)

    ugs_sql <- paste0("'", unique(chaves_pf$ug_cd), "'", collapse = ", ")

    ob_pesos_list <- purrr::map(arqs_obs_uso, \(arq_ob) {
      arq_sql <- gsub("'", "''", arq_ob)
      qry <- sprintf("
        WITH ob_dedup AS (
          SELECT DISTINCT
            TRY_CAST(CTBEXERC_DT_ANO AS INTEGER) AS ano,
            TRIM(UG_CD) AS ug_cd,
            TRIM(GFUGESTAO_CD) AS gfu_cd,
            TRIM(OB_SQ) AS ob_sq,
            TRIM(GPOACAO_CD) AS gpoacao_cd,
            TRIM(GPOSUBACAO_CD) AS gposubacao_cd,
            SUBSTR(TRIM(NATDESPCOMP_CD), 3, 2) AS mod_raw,
            TRIM(PESSDOC_NU_DOCUMENTO) AS doc_ob,
            TRIM(PESSOA_NM_RAZAO_SOCIAL) AS razao_ob,
            TRY_CAST(REPLACE(OB_VL, ',', '.') AS DOUBLE) AS vl_ob
          FROM read_csv('%s',
            delim = '|',
            header = true,
            all_varchar = true,
            ignore_errors = true,
            quote = ''
          )
          WHERE OB_SI = 'P'
            AND GRDESP_CD_ORC IN ('3', '4', '5')
            AND TPDOCIDNT_CD IN ('2', '3')
            AND TRIM(UG_CD) IN (%s)
            AND SUBSTR(TRIM(NATDESPCOMP_CD), 3, 2) IN ('40', '41', '50', '70', '71', '72', '73', '74', '75', '76', '90')
            AND NULLIF(TRIM(PESSDOC_NU_DOCUMENTO), '') IS NOT NULL
        )
        SELECT
          ano,
          ug_cd,
          gpoacao_cd,
          gposubacao_cd,
          CASE
            WHEN mod_raw IN ('70', '71', '72', '73', '74', '75', '76') THEN '70'
            ELSE mod_raw
          END AS modalidade_despesa_cod,
          doc_ob,
          MAX(razao_ob) AS razao_ob,
          SUM(vl_ob) AS valor_ob
        FROM ob_dedup
        WHERE vl_ob > 0
          AND doc_ob NOT LIKE 'PF%%'
        GROUP BY 1, 2, 3, 4, 5, 6
      ", arq_sql, ugs_sql)
      DBI::dbGetQuery(con_ob, qry)
    })

    ob_cred_agg <- bind_rows(ob_pesos_list) %>%
      inner_join(
        chaves_pf %>% distinct(ano, sg_ugc, ug_cd, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod),
        by = c("ano", "ug_cd", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod")
      ) %>%
      summarise(
        valor_ob = sum(valor_ob, na.rm = TRUE),
        razao_ob = first(razao_ob),
        .by = c(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod, doc_ob)
      ) %>%
      # Mantém apenas credores reais (CNPJ ou CPF) que ainda não estão presentes na liquidação daquela chave
      anti_join(
        docs_existentes_liq,
        by = c("ano", "sg_ugc", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod", "doc_ob" = "nu_documento_credor")
      ) %>%
      filter(valor_ob > 0) %>%
      mutate(
        peso_ob = valor_ob / sum(valor_ob),
        razao_ob = str_squish(razao_ob),
        .by = c(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod)
      ) %>%
      select(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod, doc_ob, razao_ob, peso_ob)

    if (nrow(ob_cred_agg) > 0) {
      chk_pesos <- ob_cred_agg %>%
        summarise(
          soma_peso = sum(peso_ob),
          .by = c(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod)
        )
      if (any(abs(chk_pesos$soma_peso - 1) > 1e-6)) {
        cli_abort("Soma dos pesos de qualificação via OB difere de 1.0 além da tolerância 1e-6.")
      }

      total_liq_antes <- sum(liquidacao_convenios$valor_liquido_le_2, na.rm = TRUE)

      liq_nao_pf <- liquidacao_convenios %>% filter(!liq_pf_mask)
      liq_pf <- liquidacao_convenios %>% filter(liq_pf_mask)

      chaves_qualificaveis <- ob_cred_agg %>%
        distinct(ano, sg_ugc, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod)

      liq_pf_mantido <- liq_pf %>%
        anti_join(
          chaves_qualificaveis,
          by = c("ano", "sg_ugc", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod")
        )

      liq_pf_alvo <- liq_pf %>%
        semi_join(
          chaves_qualificaveis,
          by = c("ano", "sg_ugc", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod")
        )

      val_pf_alvo_antes <- sum(liq_pf_alvo$valor_liquido_le_2, na.rm = TRUE)

      liq_pf_qualificado <- liq_pf_alvo %>%
        inner_join(
          ob_cred_agg,
          by = c("ano", "sg_ugc", "gpoacao_cd", "gposubacao_cd", "modalidade_despesa_cod"),
          relationship = "many-to-many"
        ) %>%
        mutate(
          nu_documento_credor = doc_ob,
          pessoa_nm_razao_social = razao_ob,
          valor_liquido_le_2 = valor_liquido_le_2 * peso_ob
        ) %>%
        select(-doc_ob, -razao_ob, -peso_ob)

      val_pf_alvo_depois <- sum(liq_pf_qualificado$valor_liquido_le_2, na.rm = TRUE)
      if (abs(val_pf_alvo_depois - val_pf_alvo_antes) > 1e-2) {
        cli_abort("Divergência contábil na qualificação via OB: antes={val_pf_alvo_antes}, depois={val_pf_alvo_depois}.")
      }

      liquidacao_convenios <- bind_rows(liq_nao_pf, liq_pf_mantido, liq_pf_qualificado)

      total_liq_depois <- sum(liquidacao_convenios$valor_liquido_le_2, na.rm = TRUE)
      if (abs(total_liq_depois - total_liq_antes) > 1e-2) {
        cli_abort("Divergência no total geral após qualificação via OB: antes={total_liq_antes}, depois={total_liq_depois}.")
      }

      n_docs_novos <- n_distinct(ob_cred_agg$doc_ob)
      n_cnpj_novos <- n_distinct(ob_cred_agg$doc_ob[nchar(ob_cred_agg$doc_ob) == 14])
      n_cpf_novos <- n_distinct(ob_cred_agg$doc_ob[nchar(ob_cred_agg$doc_ob) == 11])
      cli_process_done()
      cli_alert_success(
        "Qualificados R$ {round(val_pf_alvo_antes / 1e6, 2)} mi ({nrow(liq_pf_alvo)} linhas PF*) em {n_docs_novos} credores reais ({n_cnpj_novos} CNPJs, {n_cpf_novos} CPFs)."
      )
    } else {
      cli_process_done()
      cli_alert_info("Nenhum credor real adicional encontrado nas OBs para as chaves PF* selecionadas.")
    }
  } else {
    cli_process_done()
    cli_alert_info("Sem chaves PF* elegíveis com arquivo OB correspondente.")
  }
} else {
  cli_alert_info("Diretório/arquivos de OBs não encontrados em {.path {dir_obs_efisco}}. Prosseguindo sem qualificação via OB.")
}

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
  cache_cnpj <- read_parquet(arq_cache_cnpj, mmap = FALSE)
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
    # Atribui sempre o município pela localização do CNPJ, mesmo sem repasse direto ao município
    cod_ibge_municipio_repasse = cod_ibge_credor,
    municipio_repasse = municipio_credor,
    uf_repasse = uf_credor
  )

# Remove modalidade 90 com repasse direto para municípios (em geral, pagamento de impostos)
liquidacao_convenios <- liquidacao_convenios %>%
  left_join(
    dim_credor_convenios %>% select(nu_documento_credor, is_credor_municipal),
    by = "nu_documento_credor"
  ) %>%
  filter(!(modalidade_despesa_cod == "90" & coalesce(is_credor_municipal, FALSE))) %>%
  select(-is_credor_municipal)

dim_credor_convenios <- dim_credor_convenios %>%
  semi_join(liquidacao_convenios, by = "nu_documento_credor")

# 6.1 De-Para Incremental por Ação/Subação (Hospital do Tricentenário) ----
norm_mun_etls <- function(x) {
  x %>%
    as.character() %>%
    stringi::stri_trans_general("Latin-ASCII") %>%
    str_squish() %>%
    str_to_upper()
}

raiz_cnpj_tricentenario <- "10583920"
arq_de_para_tri <- raw_path("efisco", "de_para_tricentenario_acoes.xlsx")

acoes_tri_atual <- liquidacao_convenios %>%
  filter(substr(nu_documento_credor, 1, 8) == raiz_cnpj_tricentenario) %>%
  summarise(
    valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
    .by = c(chave_convenio, gpoacao_cd, gpoacaocad_nm, gposubacao_cd, gposubcad_nm)
  ) %>%
  arrange(desc(valor_liquido_le_2))

if (file.exists(arq_de_para_tri)) {
  de_para_tri <- readxl::read_excel(arq_de_para_tri, col_types = "text") %>%
    mutate(valor_liquido_le_2 = suppressWarnings(as.numeric(valor_liquido_le_2)))
} else {
  de_para_tri <- tibble(
    chave_convenio = character(),
    gpoacao_cd = character(),
    gpoacaocad_nm = character(),
    gposubacao_cd = character(),
    gposubcad_nm = character(),
    valor_liquido_le_2 = numeric(),
    entidade_real = character(),
    municipio_real = character()
  )
}

novas_chaves_tri <- acoes_tri_atual %>%
  anti_join(de_para_tri, by = "chave_convenio") %>%
  mutate(entidade_real = "", municipio_real = "")

if (nrow(novas_chaves_tri) > 0 || !file.exists(arq_de_para_tri)) {
  de_para_tri <- bind_rows(de_para_tri, novas_chaves_tri) %>%
    distinct(chave_convenio, .keep_all = TRUE)
  write_xlsx(de_para_tri, arq_de_para_tri)
  cli_alert_info("Planilha Tricentenário atualizada em {.path {arq_de_para_tri}}: {nrow(novas_chaves_tri)} novas ações/subações catalogadas.")
}

de_para_tri_preenchido <- de_para_tri %>%
  filter(
    !is.na(municipio_real),
    !str_trim(as.character(municipio_real)) %in% c("", "-")
  ) %>%
  distinct(chave_convenio, .keep_all = TRUE)

if (nrow(de_para_tri_preenchido) > 0) {
  arq_demo_tri <- file.path(dir_out_parquet, "df_demografia_pe.parquet")
  if (!file.exists(arq_demo_tri)) {
    cli_abort("Base demográfica de PE não encontrada em {.path {arq_demo_tri}}.")
  }

  ref_mun_norm <- read_parquet(arq_demo_tri, mmap = FALSE) %>%
    transmute(
      cod_ibge_de_para = as.character(ibge7),
      mun_de_para = str_to_upper(as.character(municipio)),
      mun_norm = norm_mun_etls(municipio)
    ) %>%
    distinct(mun_norm, .keep_all = TRUE)

  de_para_tri_ativo <- de_para_tri_preenchido %>%
    mutate(mun_norm = norm_mun_etls(municipio_real)) %>%
    left_join(ref_mun_norm, by = "mun_norm")

  muns_invalidos <- de_para_tri_ativo %>%
    filter(is.na(cod_ibge_de_para)) %>%
    pull(municipio_real) %>%
    unique()

  if (length(muns_invalidos) > 0) {
    cli_abort("Município(s) não encontrado(s) em df_demografia_pe.parquet na planilha Tricentenário: {.val {muns_invalidos}}")
  }

  de_para_tri_ativo <- de_para_tri_ativo %>%
    transmute(
      is_tricentenario = TRUE,
      chave_convenio,
      cod_ibge_de_para,
      mun_de_para
    )
} else {
  de_para_tri_ativo <- tibble(
    is_tricentenario = logical(),
    chave_convenio = character(),
    cod_ibge_de_para = character(),
    mun_de_para = character()
  )
}

# 7. Construção da Bridge Convênio x Credor ----
# Despesas dos grandes hospitais estaduais são atribuídas diretamente aos respectivos municípios
hospitais_ug_mun <- tibble::tribble(
  ~sg_ugc, ~cod_ibge_hosp, ~mun_hosp,
  "HAM",   "2611606",      "RECIFE",
  "HBL",   "2611606",      "RECIFE",
  "HGV",   "2611606",      "RECIFE",
  "HOF",   "2611606",      "RECIFE",
  "HR",    "2611606",      "RECIFE",
  "HRA",   "2604106",      "CARUARU"
)

# Regionalização customizada por ação + subação (independe do credor/UG)
de_para_acao_mun <- tibble::tribble(
  ~chave_convenio, ~cod_ibge_acao_custom, ~mun_acao_custom,
  "4553-0585",     "2611606",              "RECIFE",      # Ampliação, reforma e equipagem - Hospital da Restauração
  "4061-1490",     "2607802",              "ITAQUITINGA", # Implantação do Centro Integrado de Ressocialização de Itaquitinga
  "4214-B364",     "2604106",              "CARUARU",     # Construção da Escola Técnica Estadual de Caruaru
  "4214-3861",     "2607208",              "IPOJUCA"      # Construção da Escola Técnica de Ipojuca
)

bridge_convenio_credor <- liquidacao_convenios %>%
  left_join(
    dim_credor_convenios %>%
      select(
        id_credor,
        nu_documento_credor,
        is_credor_municipal,
        cod_ibge_credor,
        municipio_credor,
        uf_credor,
        cod_ibge_municipio_repasse,
        municipio_repasse
      ),
    by = "nu_documento_credor"
  ) %>%
  left_join(hospitais_ug_mun, by = "sg_ugc") %>%
  mutate(
    is_tricentenario = coalesce(substr(nu_documento_credor, 1, 8) == raiz_cnpj_tricentenario, FALSE)
  ) %>%
  left_join(de_para_tri_ativo, by = c("is_tricentenario", "chave_convenio")) %>%
  left_join(de_para_acao_mun, by = "chave_convenio") %>%
  mutate(
    is_ctm = coalesce(sg_ugc == "CTM", FALSE),
    is_der = coalesce(sg_ugc == "DER-PE", FALSE),
    is_hospital_reg = !is.na(cod_ibge_hosp),
    is_de_para_acao = !is.na(cod_ibge_de_para) | !is.na(cod_ibge_acao_custom),
    cod_ibge_municipio_repasse = coalesce(cod_ibge_hosp, cod_ibge_de_para, cod_ibge_acao_custom, cod_ibge_municipio_repasse),
    municipio_repasse = coalesce(mun_hosp, mun_de_para, mun_acao_custom, municipio_repasse),
    origem_estabelecimento = case_when(
      is.na(uf_credor) | str_trim(uf_credor) == "" ~ "Não identificado",
      uf_credor == "PE" ~ "PE",
      TRUE ~ "Fora de PE"
    ),
    is_regionalizado = if_else(
      (modalidade_despesa_cod %in% c("40", "41", "50", "70") & !is.na(cod_ibge_municipio_repasse)) |
        is_hospital_reg |
        is_de_para_acao,
      1L,
      0L
    ),
    criterio_regionalizacao = case_when(
      is_hospital_reg ~ "UG Hospitalar",
      is_de_para_acao ~ "De-Para Ação/Credor",
      modalidade_despesa_cod %in% c("40", "41", "50", "70") & !is.na(cod_ibge_municipio_repasse) ~ "Transferência",
      TRUE ~ "Sede CNPJ (não regionalizado)"
    )
  ) %>%
  summarise(
    valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
    .by = c(
      chave_convenio,
      ano,
      gpoacao_cd,
      gposubacao_cd,
      modalidade_despesa_cod,
      id_credor,
      nu_documento_credor,
      is_credor_municipal,
      cod_ibge_credor,
      municipio_credor,
      uf_credor,
      origem_estabelecimento,
      cod_ibge_municipio_repasse,
      municipio_repasse,
      is_regionalizado,
      criterio_regionalizacao,
      is_ctm,
      is_der
    )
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
    cod_ibge_credor,
    municipio_credor,
    uf_credor,
    origem_estabelecimento,
    cod_ibge_municipio_repasse,
    municipio_repasse,
    is_regionalizado,
    criterio_regionalizacao,
    is_ctm,
    is_der,
    valor_liquido_le_2
  )

# 7.1 Regionalização proporcional da Ação 4731-2335 (Mães de Pernambuco) ----
bridge_maes <- bridge_convenio_credor %>%
  filter(chave_convenio == "4731-2335")

if (nrow(bridge_maes) > 0) {
  arq_maes <- raw_path("maes_raw.parquet")
  arq_demo <- file.path(dir_out_parquet, "df_demografia_pe.parquet")

  if (!file.exists(arq_maes)) {
    cli_abort("Base do Mães de Pernambuco não encontrada em {.path {arq_maes}} para regionalizar a ação 4731-2335.")
  }
  if (!file.exists(arq_demo)) {
    cli_abort("Base demográfica de PE não encontrada em {.path {arq_demo}}.")
  }

  maes_raw <- read_parquet(arq_maes, mmap = FALSE)
  ref_mun_pe <- read_parquet(arq_demo, mmap = FALSE) %>%
    transmute(
      cod_mun_ibge = as.character(ibge7),
      municipio_pe = str_to_upper(as.character(municipio))
    ) %>%
    distinct(cod_mun_ibge, .keep_all = TRUE)

  pesos_maes_anual <- maes_raw %>%
    filter(periodicidade == "a") %>%
    mutate(
      ano_ref = as.integer(periodo),
      cod_mun_ibge = as.character(cod_mun_ibge),
      valor_base = as.numeric(if_else(valor_pago > 0, valor_pago, valor_total))
    ) %>%
    filter(valor_base > 0) %>%
    mutate(peso = valor_base / sum(valor_base), .by = ano_ref) %>%
    select(ano_ref, cod_mun_ibge, peso)

  pesos_maes_prog <- maes_raw %>%
    filter(periodicidade == "p") %>%
    mutate(
      cod_mun_ibge = as.character(cod_mun_ibge),
      valor_base = as.numeric(if_else(valor_pago > 0, valor_pago, valor_total))
    ) %>%
    filter(valor_base > 0) %>%
    mutate(peso = valor_base / sum(valor_base)) %>%
    select(cod_mun_ibge, peso)

  anos_4731 <- unique(as.integer(bridge_maes$ano))
  anos_faltantes <- setdiff(anos_4731, unique(pesos_maes_anual$ano_ref))

  pesos_maes <- pesos_maes_anual
  if (length(anos_faltantes) > 0) {
    pesos_fallback <- tidyr::crossing(ano_ref = anos_faltantes, pesos_maes_prog)
    pesos_maes <- bind_rows(pesos_maes, pesos_fallback)
  }

  bridge_maes_reg <- bridge_maes %>%
    mutate(ano_ref = as.integer(ano)) %>%
    inner_join(pesos_maes, by = "ano_ref", relationship = "many-to-many") %>%
    left_join(ref_mun_pe, by = "cod_mun_ibge") %>%
    mutate(
      cod_ibge_municipio_repasse = cod_mun_ibge,
      municipio_repasse = coalesce(municipio_pe, cod_mun_ibge),
      is_regionalizado = 1L,
      criterio_regionalizacao = "Rateio Mães PE",
      valor_liquido_le_2 = valor_liquido_le_2 * peso
    ) %>%
    summarise(
      valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
      .by = c(
        chave_convenio,
        ano,
        gpoacao_cd,
        gposubacao_cd,
        modalidade_despesa_cod,
        id_credor,
        nu_documento_credor,
        is_credor_municipal,
        cod_ibge_credor,
        municipio_credor,
        uf_credor,
        origem_estabelecimento,
        cod_ibge_municipio_repasse,
        municipio_repasse,
        is_regionalizado,
        criterio_regionalizacao,
        is_ctm,
        is_der
      )
    )

  bridge_convenio_credor <- bridge_convenio_credor %>%
    filter(chave_convenio != "4731-2335") %>%
    bind_rows(bridge_maes_reg)

  cli_alert_info("Ação 4731-2335 regionalizada em {nrow(bridge_maes_reg)} registros municipais via Mães de Pernambuco.")
}

# 7.2 Regionalização proporcional da UG CTM (Base O-D VEM - Critério A) ----
bridge_ctm <- bridge_convenio_credor %>%
  filter(is_ctm)

if (nrow(bridge_ctm) > 0) {
  arq_od <- raw_path("mobilidade", "od_municipios.parquet")
  arq_demo <- file.path(dir_out_parquet, "df_demografia_pe.parquet")

  if (!file.exists(arq_od)) {
    cli_abort("Base O-D de mobilidade não encontrada em {.path {arq_od}} para regionalizar a UG CTM.")
  }
  if (!file.exists(arq_demo)) {
    cli_abort("Base demográfica de PE não encontrada em {.path {arq_demo}}.")
  }

  od_raw <- read_parquet(arq_od, mmap = FALSE)
  ref_mun_pe <- read_parquet(arq_demo, mmap = FALSE) %>%
    transmute(
      cod_mun_ibge = as.character(ibge7),
      municipio_pe = str_to_upper(as.character(municipio))
    ) %>%
    distinct(cod_mun_ibge, .keep_all = TRUE)

  od_ponderado <- od_raw %>%
    mutate(
      qtd_dias_tipo_dia = case_when(
        tipo_dia == "util" ~ 21,
        tipo_dia == "sabado" ~ 4,
        tipo_dia == "domingo_feriado" ~ 5,
        TRUE ~ NA_real_
      ),
      jornadas_periodo = as.numeric(jornadas_dia) * qtd_dias_tipo_dia
    )

  if (any(is.na(od_ponderado$qtd_dias_tipo_dia))) {
    cli_abort("Valor desconhecido de {.var tipo_dia} em {.path {arq_od}}.")
  }

  # Alocação 50/50 entre Origem e Destino (Critério A: demanda pura)
  pesos_ctm <- bind_rows(
    od_ponderado %>% transmute(cod_mun_ibge = as.character(o_cd_mun), mun_od = str_to_upper(as.character(o_mun)), peso_alocado = 0.5 * jornadas_periodo),
    od_ponderado %>% transmute(cod_mun_ibge = as.character(d_cd_mun), mun_od = str_to_upper(as.character(d_mun)), peso_alocado = 0.5 * jornadas_periodo)
  ) %>%
    filter(!is.na(cod_mun_ibge), cod_mun_ibge != "") %>%
    summarise(
      peso_mun = sum(peso_alocado, na.rm = TRUE),
      mun_od = first(mun_od),
      .by = cod_mun_ibge
    ) %>%
    mutate(indice_rateio = peso_mun / sum(peso_mun))

  soma_indices_ctm <- sum(pesos_ctm$indice_rateio)
  if (abs(soma_indices_ctm - 1) > 1e-6) {
    cli_abort("Soma dos índices de rateio do CTM ({soma_indices_ctm}) difere de 1.0 além da tolerância 1e-6.")
  }

  total_ctm_antes <- sum(bridge_ctm$valor_liquido_le_2, na.rm = TRUE)

  bridge_ctm_reg <- bridge_ctm %>%
    tidyr::crossing(
      pesos_ctm %>%
        left_join(ref_mun_pe, by = "cod_mun_ibge") %>%
        transmute(
          cod_mun_ibge,
          municipio_ctm = coalesce(municipio_pe, mun_od),
          indice_rateio
        )
    ) %>%
    mutate(
      cod_ibge_municipio_repasse = cod_mun_ibge,
      municipio_repasse = municipio_ctm,
      is_regionalizado = 1L,
      criterio_regionalizacao = "Rateio O-D CTM",
      valor_liquido_le_2 = valor_liquido_le_2 * indice_rateio
    ) %>%
    summarise(
      valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
      .by = c(
        chave_convenio,
        ano,
        gpoacao_cd,
        gposubacao_cd,
        modalidade_despesa_cod,
        id_credor,
        nu_documento_credor,
        is_credor_municipal,
        cod_ibge_credor,
        municipio_credor,
        uf_credor,
        origem_estabelecimento,
        cod_ibge_municipio_repasse,
        municipio_repasse,
        is_regionalizado,
        criterio_regionalizacao,
        is_der
      )
    )

  total_ctm_depois <- sum(bridge_ctm_reg$valor_liquido_le_2, na.rm = TRUE)
  if (abs(total_ctm_depois - total_ctm_antes) > 1e-2) {
    cli_abort("Divergência no total rateado do CTM: antes={total_ctm_antes}, depois={total_ctm_depois}.")
  }

  bridge_convenio_credor <- bridge_convenio_credor %>%
    filter(!is_ctm) %>%
    select(-is_ctm) %>%
    bind_rows(bridge_ctm_reg)

  cli_alert_info("UG CTM regionalizada em {nrow(bridge_ctm_reg)} registros municipais via O-D VEM (Critério A).")
} else {
  bridge_convenio_credor <- bridge_convenio_credor %>%
    select(-is_ctm)
}

# 7.3 Regionalização proporcional da Ação 4094-0348 (Chapéu de Palha) ----
bridge_pcp <- bridge_convenio_credor %>%
  filter(chave_convenio == "4094-0348")

if (nrow(bridge_pcp) > 0) {
  arq_pcp <- file.path(dir_out_parquet, "df_pcp.parquet")
  arq_demo <- file.path(dir_out_parquet, "df_demografia_pe.parquet")

  if (!file.exists(arq_pcp)) {
    cli_abort("Base do Chapéu de Palha não encontrada em {.path {arq_pcp}} para regionalizar a ação 4094-0348.")
  }
  if (!file.exists(arq_demo)) {
    cli_abort("Base demográfica de PE não encontrada em {.path {arq_demo}}.")
  }

  pcp_raw <- read_parquet(arq_pcp, mmap = FALSE)
  ref_mun_pe <- read_parquet(arq_demo, mmap = FALSE) %>%
    transmute(
      cod_mun_ibge = as.character(ibge7),
      municipio_pe = str_to_upper(as.character(municipio))
    ) %>%
    distinct(cod_mun_ibge, .keep_all = TRUE)

  pesos_pcp <- pcp_raw %>%
    mutate(
      cod_mun_ibge = as.character(cod_ibge),
      mun_pcp = str_to_upper(as.character(municipio)),
      valor_base = as.numeric(valor_pago_no_municipio)
    ) %>%
    filter(!is.na(cod_mun_ibge), cod_mun_ibge != "", valor_base > 0) %>%
    summarise(
      valor_base = sum(valor_base, na.rm = TRUE),
      mun_pcp = first(mun_pcp),
      .by = cod_mun_ibge
    ) %>%
    mutate(peso = valor_base / sum(valor_base))

  soma_pesos_pcp <- sum(pesos_pcp$peso)
  if (abs(soma_pesos_pcp - 1) > 1e-6) {
    cli_abort("Soma dos pesos do Chapéu de Palha ({soma_pesos_pcp}) difere de 1.0 além da tolerância 1e-6.")
  }

  total_pcp_antes <- sum(bridge_pcp$valor_liquido_le_2, na.rm = TRUE)

  bridge_pcp_reg <- bridge_pcp %>%
    tidyr::crossing(
      pesos_pcp %>%
        left_join(ref_mun_pe, by = "cod_mun_ibge") %>%
        transmute(
          cod_mun_ibge,
          municipio_pcp = coalesce(municipio_pe, mun_pcp),
          peso
        )
    ) %>%
    mutate(
      cod_ibge_municipio_repasse = cod_mun_ibge,
      municipio_repasse = municipio_pcp,
      is_regionalizado = 1L,
      criterio_regionalizacao = "Rateio Chapéu de Palha",
      valor_liquido_le_2 = valor_liquido_le_2 * peso
    ) %>%
    summarise(
      valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
      .by = c(
        chave_convenio,
        ano,
        gpoacao_cd,
        gposubacao_cd,
        modalidade_despesa_cod,
        id_credor,
        nu_documento_credor,
        is_credor_municipal,
        cod_ibge_credor,
        municipio_credor,
        uf_credor,
        origem_estabelecimento,
        cod_ibge_municipio_repasse,
        municipio_repasse,
        is_regionalizado,
        criterio_regionalizacao,
        is_der
      )
    )

  total_pcp_depois <- sum(bridge_pcp_reg$valor_liquido_le_2, na.rm = TRUE)
  if (abs(total_pcp_depois - total_pcp_antes) > 1e-2) {
    cli_abort("Divergência no total rateado do Chapéu de Palha: antes={total_pcp_antes}, depois={total_pcp_depois}.")
  }

  bridge_convenio_credor <- bridge_convenio_credor %>%
    filter(chave_convenio != "4094-0348") %>%
    bind_rows(bridge_pcp_reg)

  cli_alert_info("Ação 4094-0348 regionalizada em {nrow(bridge_pcp_reg)} registros municipais via Chapéu de Palha.")
}

# 7.4 Regionalização proporcional do DER-PE (Mulungu / km por município) ----
bridge_der <- bridge_convenio_credor %>%
  filter(is_der)

if (nrow(bridge_der) > 0) {
  arq_rodovias <- raw_path("mulungu", "rodovias.rds")
  arq_malha <- raw_path("ibge", "pernambuco_malha.rds")
  arq_pne <- if (exists("DIR_MULUNGU")) file.path(DIR_MULUNGU, "tabela_pe_na_estrada.parquet") else NA_character_

  if (!file.exists(arq_rodovias)) {
    cli_abort("Base de rodovias do Mulungu não encontrada em {.path {arq_rodovias}} para regionalizar o DER-PE.")
  }
  if (!file.exists(arq_malha)) {
    cli_abort("Malha municipal de PE não encontrada em {.path {arq_malha}} para regionalizar o DER-PE.")
  }

  cli_process_start("Regionalizando ações do DER-PE por km dentro de cada município")

  malha_der <- readRDS(arq_malha) %>%
    st_transform(5880) %>%
    st_make_valid() %>%
    transmute(
      ibge7 = as.character(ibge7),
      municipio = str_to_upper(as.character(`Município`)),
      mun_norm = norm_mun_etls(`Município`)
    )

  rodovias_der <- readRDS(arq_rodovias) %>%
    st_transform(5880) %>%
    st_make_valid() %>%
    transmute(
      rodovia_norm = str_to_upper(str_replace_all(as.character(nome), "[^A-Z0-9]", "")),
      dro_num = suppressWarnings(as.integer(str_extract(as.character(dro), "^\\d+")))
    )

  inter_der <- suppressWarnings(st_intersection(rodovias_der, malha_der %>% select(ibge7, municipio))) %>%
    mutate(km_no_mun = as.numeric(st_length(geometry)) / 1000) %>%
    st_drop_geometry() %>%
    filter(km_no_mun > 0.01)

  der_rod_mun_km <- inter_der %>%
    summarise(
      km_no_mun = sum(km_no_mun, na.rm = TRUE),
      municipio = first(municipio),
      .by = c(rodovia_norm, ibge7)
    ) %>%
    mutate(
      peso_km = km_no_mun / sum(km_no_mun),
      .by = rodovia_norm
    )

  der_dro_mun_km <- inter_der %>%
    filter(!is.na(dro_num)) %>%
    summarise(
      km_no_mun = sum(km_no_mun, na.rm = TRUE),
      municipio = first(municipio),
      .by = c(dro_num, ibge7)
    ) %>%
    mutate(
      peso_km = km_no_mun / sum(km_no_mun),
      .by = dro_num
    )

  # Nível 1: match exato via PE na Estrada (quando disponível)
  if (!is.na(arq_pne) && file.exists(arq_pne)) {
    pne_map <- read_parquet(arq_pne, mmap = FALSE) %>%
      filter(!is.na(acao_subacao), str_trim(acao_subacao) != "", !is.na(municipios), str_trim(municipios) != "") %>%
      mutate(
        rodovia_pne = str_to_upper(str_replace_all(as.character(rodovia), "[^A-Z0-9]", "")),
        chaves = str_extract_all(str_to_upper(acao_subacao), "[0-9]{4}\\.[0-9A-Z]{4}")
      ) %>%
      unnest(chaves) %>%
      mutate(chave_convenio = str_replace(chaves, "\\.", "-")) %>%
      separate_rows(municipios, sep = ",\\s*") %>%
      mutate(mun_norm = norm_mun_etls(municipios)) %>%
      left_join(malha_der %>% st_drop_geometry() %>% distinct(mun_norm, ibge7, municipio), by = "mun_norm") %>%
      filter(!is.na(ibge7)) %>%
      distinct(chave_convenio, rodovia_pne, ibge7, municipio)

    pesos_der_n1 <- pne_map %>%
      left_join(
        der_rod_mun_km %>% select(rodovia_norm, ibge7, km_no_mun),
        by = c("rodovia_pne" = "rodovia_norm", "ibge7")
      ) %>%
      summarise(
        km_obra = sum(coalesce(km_no_mun, 0), na.rm = TRUE),
        municipio = first(municipio),
        .by = c(chave_convenio, ibge7)
      ) %>%
      mutate(
        soma_km = sum(km_obra),
        peso_km = if_else(soma_km > 0, km_obra / soma_km, 1 / n()),
        criterio_der = if_else(soma_km > 0, "Rateio DER (PE na Estrada km)", "Rateio DER (PE na Estrada igual)"),
        .by = chave_convenio
      ) %>%
      select(chave_convenio, ibge7, municipio, peso_km, criterio_der)
  } else {
    pesos_der_n1 <- tibble(
      chave_convenio = character(),
      ibge7 = character(),
      municipio = character(),
      peso_km = numeric(),
      criterio_der = character()
    )
  }

  # Ações do DER-PE consolidadas (normalizando maiúsculas/minúsculas)
  der_acoes_meta <- liquidacao_convenios %>%
    filter(sg_ugc == "DER-PE") %>%
    summarise(
      val_total = sum(valor_liquido_le_2, na.rm = TRUE),
      texto_ref = first(norm_mun_etls(paste(gposubcad_nm, gpoacaocad_nm))),
      .by = chave_convenio
    ) %>%
    mutate(
      txt_obj = str_replace(texto_ref, "\\b(ENTR\\.?|ENT\\.|TRECHO:?|ACESSO).*$", ""),
      rod_obj = str_extract(txt_obj, "\\b(V?PE|A?PE|BR)[- ]?\\d{2,3}\\b"),
      rod_any = str_extract(texto_ref, "\\b(V?PE|A?PE|BR)[- ]?\\d{2,3}\\b"),
      rod_raw = coalesce(rod_obj, rod_any),
      rodovia_norm = str_replace_all(rod_raw, "[^A-Z0-9]", ""),
      rodovia_norm = if_else(grepl("^PE\\d{2}$", rodovia_norm), paste0("PE0", substr(rodovia_norm, 3, 4)), rodovia_norm),
      dro_match = if_else(
        grepl("RODOVIA", texto_ref) & grepl("DRO|DOD|DISTRITO", texto_ref),
        str_extract(texto_ref, "[1-8]\\s*[^0-9A-Z]{0,3}\\s*(?:DRO|DOD|DISTRITO)"),
        NA_character_
      ),
      dro_num = suppressWarnings(as.integer(str_extract(dro_match, "[1-8]"))),
      has_n1 = chave_convenio %in% pesos_der_n1$chave_convenio,
      has_n2 = !has_n1 & !is.na(rodovia_norm) & rodovia_norm %in% der_rod_mun_km$rodovia_norm,
      has_n3 = !has_n1 & !has_n2 & !is.na(dro_num) & dro_num %in% der_dro_mun_km$dro_num
    )

  pesos_der_n2 <- der_acoes_meta %>%
    filter(has_n2) %>%
    select(chave_convenio, rodovia_norm) %>%
    inner_join(
      der_rod_mun_km %>% select(rodovia_norm, ibge7, municipio, peso_km),
      by = "rodovia_norm",
      relationship = "many-to-many"
    ) %>%
    transmute(chave_convenio, ibge7, municipio, peso_km, criterio_der = "Rateio DER (Rodovia km)")

  pesos_der_n3 <- der_acoes_meta %>%
    filter(has_n3) %>%
    select(chave_convenio, dro_num) %>%
    inner_join(
      der_dro_mun_km %>% select(dro_num, ibge7, municipio, peso_km),
      by = "dro_num",
      relationship = "many-to-many"
    ) %>%
    transmute(chave_convenio, ibge7, municipio, peso_km, criterio_der = "Rateio DER (DRO km)")

  pesos_der <- bind_rows(
    pesos_der_n1 %>% semi_join(der_acoes_meta, by = "chave_convenio"),
    pesos_der_n2,
    pesos_der_n3
  )

  if (nrow(pesos_der) > 0) {
    chk_pesos_der <- pesos_der %>%
      summarise(soma_peso = sum(peso_km), .by = chave_convenio)
    if (any(abs(chk_pesos_der$soma_peso - 1) > 1e-6)) {
      cli_abort("Soma dos pesos do rateio DER-PE difere de 1.0 além da tolerância 1e-6.")
    }

    # Aplica somente em linhas ainda não regionalizadas do DER-PE
    bridge_der_alvo <- bridge_der %>%
      filter(is_regionalizado == 0L) %>%
      semi_join(chk_pesos_der, by = "chave_convenio")

    bridge_der_mantido <- bridge_der %>%
      anti_join(
        bridge_der_alvo %>% distinct(chave_convenio, ano, nu_documento_credor, modalidade_despesa_cod),
        by = c("chave_convenio", "ano", "nu_documento_credor", "modalidade_despesa_cod")
      )

    total_der_antes <- sum(bridge_der_alvo$valor_liquido_le_2, na.rm = TRUE)

    bridge_der_reg <- bridge_der_alvo %>%
      inner_join(pesos_der, by = "chave_convenio", relationship = "many-to-many") %>%
      mutate(
        cod_ibge_municipio_repasse = ibge7,
        municipio_repasse = municipio,
        is_regionalizado = 1L,
        criterio_regionalizacao = criterio_der,
        valor_liquido_le_2 = valor_liquido_le_2 * peso_km
      ) %>%
      summarise(
        valor_liquido_le_2 = sum(valor_liquido_le_2, na.rm = TRUE),
        .by = c(
          chave_convenio,
          ano,
          gpoacao_cd,
          gposubacao_cd,
          modalidade_despesa_cod,
          id_credor,
          nu_documento_credor,
          is_credor_municipal,
          cod_ibge_credor,
          municipio_credor,
          uf_credor,
          origem_estabelecimento,
          cod_ibge_municipio_repasse,
          municipio_repasse,
          is_regionalizado,
          criterio_regionalizacao
        )
      )

    total_der_depois <- sum(bridge_der_reg$valor_liquido_le_2, na.rm = TRUE)
    if (abs(total_der_depois - total_der_antes) > 1e-2) {
      cli_abort("Divergência no total rateado do DER-PE: antes={total_der_antes}, depois={total_der_depois}.")
    }

    bridge_convenio_credor <- bridge_convenio_credor %>%
      filter(!is_der) %>%
      select(-is_der) %>%
      bind_rows(
        bridge_der_mantido %>% select(-is_der),
        bridge_der_reg
      )

    cli_process_done()
    cli_alert_info("DER-PE regionalizado em {nrow(bridge_der_reg)} registros municipais ({nrow(chk_pesos_der)} ações, R$ {round(total_der_depois / 1e6, 2)} mi, conservação exata).")
  } else {
    cli_process_done()
    bridge_convenio_credor <- bridge_convenio_credor %>%
      select(-is_der)
    cli_alert_info("Nenhuma ação do DER-PE elegível para rateio espacial.")
  }
} else {
  bridge_convenio_credor <- bridge_convenio_credor %>%
    select(-is_der)
}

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
      arq_de_para_tri,
      file.path(dir_out_parquet, "efisco_liquidacao_convenios.parquet"),
      file.path(dir_out_parquet, "efisco_dim_credor_convenios.parquet"),
      file.path(dir_out_parquet, "efisco_bridge_convenio_credor.parquet")
    ),
    ~ if (file.exists(.x)) s3_sync_up(.x)
  )
})

cli_process_done()
cli_alert_success("ETL finalizado com sucesso!")