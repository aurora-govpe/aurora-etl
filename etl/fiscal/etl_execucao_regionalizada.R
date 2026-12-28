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

dir_base <- if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else "C:/dados/aurora"
dir_out_parquet <- file.path(dir_base, "parquet")

if (!dir.exists(dir_out_parquet)) dir.create(dir_out_parquet, recursive = TRUE)

with_garage_tunnel({
  try(s3_ensure_local(raw_path("efisco", "liquidacao_bdpe.parquet")), silent = TRUE)
  try(s3_ensure_local("C:/dados/dados brutos/aurora/efisco/cache_cnpj_rfb.parquet"), silent = TRUE)
  try(s3_ensure_local(raw_path("maes_raw.parquet")), silent = TRUE)
  try(s3_ensure_local(raw_path("mobilidade", "od_municipios.parquet")), silent = TRUE)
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
  mutate(
    is_ctm = coalesce(sg_ugc == "CTM", FALSE),
    is_hospital_reg = !is.na(cod_ibge_hosp),
    is_de_para_acao = !is.na(cod_ibge_de_para),
    cod_ibge_municipio_repasse = coalesce(cod_ibge_hosp, cod_ibge_de_para, cod_ibge_municipio_repasse),
    municipio_repasse = coalesce(mun_hosp, mun_de_para, municipio_repasse),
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
      is_ctm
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
        is_ctm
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
        criterio_regionalizacao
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
        criterio_regionalizacao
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