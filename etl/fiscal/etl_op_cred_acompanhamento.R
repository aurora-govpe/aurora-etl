# ==============================================================================
# SCRIPT: etl_op_cred_acompanhamento.R
# Objetivo: Leitura dos Parquets espelhados do Google Drive (acompanhamento de
#           operações de crédito e detalhamento por secretaria), validação
#           fail-fast e exportação para a Camada Gold (DIR_OUT_AURORA/parquet)
#           com sincronização Garage S3.
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. GARAGE S3 SETUP E CAMINHOS DINÂMICOS
# ------------------------------------------------------------------------------
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()

for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

if (!exists("DIR_RAW_AURORA") || !exists("DIR_OUT_AURORA")) {
  cli::cli_abort("R/paths.R não carregado corretamente (DIR_RAW_AURORA / DIR_OUT_AURORA ausentes).")
}

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
  library(janitor)
  library(readxl)
  library(stringr)
  library(cli)
})

# ------------------------------------------------------------------------------
# 2. DEFINIÇÃO DE ENTRADAS E SAÍDAS
# ------------------------------------------------------------------------------
dir_in_drive <- file.path(dirname(DIR_RAW_AURORA), "gdrive", "fiscal", "op_cred_acompanhamento")
path_in_ops   <- file.path(dir_in_drive, "acompanhamento_operacoes.parquet")
path_in_sec   <- file.path(dir_in_drive, "acompanhamento_secretarias.parquet")
path_in_obras <- raw_path("efisco", "Base Operações de Crédito GOVPE.xlsx")
path_in_exec  <- raw_path("efisco", "execucao", "execucao_bdpe.parquet")

dir_parquet_out <- out_path("parquet")
dir_efisco_parquet_raw <- raw_path("efisco", "parquet")
dir.create(dir_parquet_out, recursive = TRUE, showWarnings = FALSE)
dir.create(dir_efisco_parquet_raw, recursive = TRUE, showWarnings = FALSE)

path_out_ops    <- file.path(dir_parquet_out, "acompanhamento_operacoes.parquet")
path_out_sec    <- file.path(dir_parquet_out, "acompanhamento_secretarias.parquet")
path_out_obras  <- file.path(dir_parquet_out, "op_cred_obras.parquet")
path_out_legado <- file.path(dir_parquet_out, "dados_op_cred.parquet")
path_bkp_legado <- file.path(dir_efisco_parquet_raw, "dados_op_cred.parquet")

req_cols_ops <- c(
  "fonte_detalhada", "operacao", "numero_contrato", "exercicio_referencia",
  "contratado", "desembolsado", "a_desembolsar", "liquidado", "a_liquidar",
  "saldo_executar", "detalhado"
)

req_cols_sec <- c(
  "fonte_detalhada", "operacao", "exercicio", "secretaria",
  "acao", "subacao", "credito_detalhado", "liquidado"
)

ler_e_validar_parquet <- function(path_in, req_cols, nome_tabela) {
  if (exists("s3_ensure_path")) {
    s3_ensure_path(path_in)
  } else if (exists("s3_ensure_local")) {
    s3_ensure_local(path_in)
  }

  if (!file.exists(path_in)) {
    cli::cli_abort("Arquivo de entrada não encontrado para {nome_tabela}: {.path {path_in}}")
  }

  df <- tryCatch(
    arrow::read_parquet(path_in, mmap = FALSE) %>%
      janitor::clean_names() %>%
      dplyr::mutate(dplyr::across(where(is.character), ~ stringr::str_squish(.x))),
    error = function(e) {
      cli::cli_abort("Falha ao ler Parquet {nome_tabela} ({.path {path_in}}): {.val {e$message}}")
    }
  )

  if (nrow(df) == 0) {
    cli::cli_abort("Tabela {nome_tabela} possui 0 linhas. Abortando gravação.")
  }

  faltantes <- setdiff(req_cols, names(df))
  if (length(faltantes) > 0) {
    cli::cli_abort(
      "Colunas obrigatórias ausentes em {nome_tabela}: {.val {paste(faltantes, collapse = ', ')}}"
    )
  }

  df
}

# ------------------------------------------------------------------------------
# 3. EXECUÇÃO (LOCAL-FIRST + GARAGE S3)
# ------------------------------------------------------------------------------
executar_etl <- function() {
  df_ops <- ler_e_validar_parquet(path_in_ops, req_cols_ops, "acompanhamento_operacoes")
  df_sec <- ler_e_validar_parquet(path_in_sec, req_cols_sec, "acompanhamento_secretarias")

  # Garantir remoção de linhas sem chave de operação
  df_ops <- df_ops %>% dplyr::filter(!is.na(fonte_detalhada), !is.na(operacao))
  df_sec <- df_sec %>% dplyr::filter(!is.na(fonte_detalhada), !is.na(operacao))

  if (nrow(df_ops) == 0 || nrow(df_sec) == 0) {
    cli::cli_abort("Após filtragem de chaves nulas, uma das tabelas ficou com 0 linhas.")
  }

  n_ops_orig <- nrow(df_ops)
  n_sec_orig <- nrow(df_sec)
  liq_ops_orig <- sum(df_ops$liquidado, na.rm = TRUE)
  liq_sec_orig <- sum(df_sec$liquidado, na.rm = TRUE)

  # 3.1 Enriquecimento aditivo: empenhado_2026_exec via execucao_bdpe.parquet (ano == 2026)
  if (exists("s3_ensure_local")) try(s3_ensure_local(path_in_exec), silent = TRUE)
  if (!file.exists(path_in_exec)) {
    cli::cli_abort("Base de execução não encontrada para empenhado 2026: {.path {path_in_exec}}")
  }

  norm_fonte10 <- function(x) {
    stringr::str_pad(stringr::str_remove(stringr::str_trim(as.character(x)), "^0+"), 10, pad = "0")
  }
  norm_cod4 <- function(x) {
    stringr::str_pad(stringr::str_remove(stringr::str_trim(as.character(x)), "^0+"), 4, pad = "0")
  }

  fontes_op_cred <- unique(norm_fonte10(df_ops$fonte_detalhada))

  exec_2026 <- arrow::open_dataset(path_in_exec) %>%
    dplyr::filter(ano == 2026) %>%
    dplyr::select(fonte_detalhada_cod, acao_cod, subacao_cod, empenhado) %>%
    dplyr::collect() %>%
    dplyr::mutate(
      fonte_norm = norm_fonte10(fonte_detalhada_cod),
      acao_sub   = paste0(norm_cod4(acao_cod), "-", norm_cod4(subacao_cod))
    ) %>%
    dplyr::filter(fonte_norm %in% fontes_op_cred)

  emp_2026_fas <- exec_2026 %>%
    dplyr::summarise(
      empenhado_2026_exec = sum(empenhado, na.rm = TRUE),
      .by = c(fonte_norm, acao_sub)
    )

  emp_2026_fonte <- exec_2026 %>%
    dplyr::summarise(
      empenhado_2026_exec = sum(empenhado, na.rm = TRUE),
      .by = fonte_norm
    )

  df_ops <- df_ops %>%
    dplyr::mutate(fonte_norm = norm_fonte10(fonte_detalhada)) %>%
    dplyr::left_join(emp_2026_fonte, by = "fonte_norm") %>%
    dplyr::select(-fonte_norm)

  df_sec <- df_sec %>%
    dplyr::mutate(
      fonte_norm = norm_fonte10(fonte_detalhada),
      acao_sub   = paste0(norm_cod4(acao), "-", norm_cod4(subacao))
    ) %>%
    dplyr::left_join(emp_2026_fas, by = c("fonte_norm", "acao_sub")) %>%
    dplyr::mutate(
      empenhado_2026_exec = dplyr::if_else(exercicio == 2026, empenhado_2026_exec, NA_real_)
    ) %>%
    dplyr::select(-fonte_norm, -acao_sub)

  if (nrow(df_ops) != n_ops_orig || abs(sum(df_ops$liquidado, na.rm = TRUE) - liq_ops_orig) > 1e-2) {
    cli::cli_abort("Violação de integridade em acompanhamento_operacoes após join de empenhado_2026_exec.")
  }
  if (nrow(df_sec) != n_sec_orig || abs(sum(df_sec$liquidado, na.rm = TRUE) - liq_sec_orig) > 1e-2) {
    cli::cli_abort("Violação de integridade em acompanhamento_secretarias após join de empenhado_2026_exec.")
  }

  # 3.2 Nova tabela aditiva: op_cred_obras.parquet (aba BD, apenas DEFINIDO)
  if (exists("s3_ensure_local")) try(s3_ensure_local(path_in_obras), silent = TRUE)
  if (!file.exists(path_in_obras)) {
    cli::cli_abort("Planilha de obras de operações de crédito não encontrada: {.path {path_in_obras}}")
  }

  de_para_op_obras <- tibble::tribble(
    ~operacao_bd,       ~fonte_detalhada, ~operacao_acomp,
    "01. BB 197",       "0754005321",     "BB 197",
    "02. BB 900",       "0754005271",     "BB 900",
    "03. CEF 650",      "0754005325",     "CAIXA 650",
    "04. CEF 1,7",      "0754005292",     "CAIXA 1,7",
    "05. CEF 288",      "0754005666",     "CAIXA 288",
    "06. BB 1BI",       "0754005673",     "BB 1 BI",
    "07. BB 252",       "0754005725",     "BB 252",
    "08. BB 1,1 BI",    "0754005719",     "BB 1,1 BI",
    "09. CC BRADESCO",  "0754005910",     "BRADESCO",
    "10. CEF 985",      "0754006019",     "CAIXA 985mi (PEF)",
    "11. BB 1,7 BI",    "0754006020",     "BB 1,7"
  )

  df_obras <- readxl::read_excel(path_in_obras, sheet = "BD", skip = 1) %>%
    janitor::clean_names() %>%
    dplyr::mutate(dplyr::across(where(is.character), ~ stringr::str_squish(.x))) %>%
    dplyr::filter(stringr::str_to_upper(status_quanto_a_operacao_de_credito) == "DEFINIDO") %>%
    dplyr::left_join(de_para_op_obras, by = c("operacao" = "operacao_bd")) %>%
    dplyr::transmute(
      fonte_detalhada,
      operacao_acomp,
      operacao_bd = operacao,
      nome_detalhado_da_operacao,
      orgao,
      orgao_executor,
      cod_acao = dplyr::if_else(!is.na(cod_acao) & cod_acao != "", norm_cod4(cod_acao), NA_character_),
      cod_subacao = dplyr::if_else(!is.na(cod_subacao) & cod_subacao != "", norm_cod4(cod_subacao), NA_character_),
      acao_sub = dplyr::if_else(
        !is.na(cod_acao) & cod_acao != "" & !is.na(cod_subacao) & cod_subacao != "",
        paste0(norm_cod4(cod_acao), "-", norm_cod4(cod_subacao)),
        NA_character_
      ),
      tema,
      natureza,
      objeto,
      status,
      status_quanto_a_operacao_de_credito,
      investimento_total = suppressWarnings(as.numeric(investimento_total)),
      liquidado = suppressWarnings(as.numeric(liquidado_8)),
      a_executar = suppressWarnings(as.numeric(a_executar)),
      a_executar_2026 = suppressWarnings(as.numeric(a_executar_2026)),
      a_executar_2027 = suppressWarnings(as.numeric(a_executar_2027)),
      a_executar_2028 = suppressWarnings(as.numeric(a_executar_2028)),
      data_da_os,
      previsao_de_termino,
      art_42o,
      atas
    )

  if (nrow(df_obras) == 0) {
    cli::cli_abort("Tabela op_cred_obras ficou com 0 linhas após filtro DEFINIDO.")
  }

  arrow::write_parquet(df_ops, path_out_ops, compression = "snappy")
  arrow::write_parquet(df_sec, path_out_sec, compression = "snappy")
  arrow::write_parquet(df_obras, path_out_obras, compression = "snappy")

  # Montagem do dados_op_cred.parquet (compatibilidade com apps Go: aurora_fiscal / aurora_orcamento)
  sec_agg <- df_sec %>%
    dplyr::group_by(fonte_detalhada) %>%
    dplyr::summarise(
      liquidado_23_a_25_c = sum(liquidado[exercicio %in% 2023:2025], na.rm = TRUE),
      liquidado_2026_d    = sum(liquidado[exercicio == 2026], na.rm = TRUE),
      .groups = "drop"
    )

  dados_op_cred <- df_ops %>%
    dplyr::left_join(sec_agg, by = "fonte_detalhada") %>%
    dplyr::mutate(
      liquidado_23_a_25_c = dplyr::coalesce(liquidado_23_a_25_c, 0),
      liquidado_2026_d    = dplyr::coalesce(liquidado_2026_d, 0),
      cod_operacao        = stringr::str_remove(fonte_detalhada, "^0+"),
      chave               = operacao,
      no_contrato         = numero_contrato,
      contratado_x        = contratado,
      desembolsado_a      = desembolsado,
      a_desembolsar_b     = a_desembolsar,
      detalhado_qlik_2026_e    = NA_real_,
      detalhado_sintese_2026_f = detalhado,
      liquidado_total_g_c_d    = liquidado,
      alocado_h_c_f            = liquidado_23_a_25_c + detalhado_sintese_2026_f,
      a_liquidar_i_a_g         = a_liquidar,
      saldo_a_executar_j_b_i   = saldo_executar,
      saldo_a_distribuir_k_x_h = contratado_x - alocado_h_c_f,
      saldo_a_distribuir_considerando_operacoes_vigentes_sob_responsabilidade_da_ggcr_k_x_h = saldo_a_distribuir_k_x_h,
      data_desembolso = ifelse(is.na(data_desembolso), NA_character_, format(data_desembolso, "%d/%m/%Y"))
    ) %>%
    dplyr::select(
      cod_operacao, chave, operacao, no_contrato,
      contratado_x, desembolsado_a, valor_desembolso, data_desembolso,
      prestado_contas, a_desembolsar_b,
      liquidado_23_a_25_c, liquidado_2026_d,
      detalhado_qlik_2026_e, detalhado_sintese_2026_f,
      liquidado_total_g_c_d, alocado_h_c_f,
      a_liquidar_i_a_g, saldo_a_executar_j_b_i,
      saldo_a_distribuir_k_x_h,
      saldo_a_distribuir_considerando_operacoes_vigentes_sob_responsabilidade_da_ggcr_k_x_h
    ) %>%
    dplyr::mutate(
      dplyr::across(
        where(is.numeric),
        ~ ifelse(is.na(.x), NA_character_, format(.x, scientific = FALSE, trim = TRUE, digits = 15))
      )
    )

  if (nrow(dados_op_cred) == 0) {
    cli::cli_abort("dados_op_cred gerado com 0 linhas. Abortando gravação.")
  }

  arrow::write_parquet(dados_op_cred, path_out_legado, compression = "snappy")
  arrow::write_parquet(dados_op_cred, path_bkp_legado, compression = "snappy")

  cli::cli_alert_success(
    "acompanhamento_operacoes.parquet gravado ({nrow(df_ops)} linhas) em {.path {path_out_ops}}"
  )
  cli::cli_alert_success(
    "acompanhamento_secretarias.parquet gravado ({nrow(df_sec)} linhas) em {.path {path_out_sec}}"
  )
  cli::cli_alert_success(
    "op_cred_obras.parquet gravado ({nrow(df_obras)} linhas DEFINIDO) em {.path {path_out_obras}}"
  )
  cli::cli_alert_success(
    "dados_op_cred.parquet gravado ({nrow(dados_op_cred)} linhas) em {.path {path_out_legado}} e {.path {path_bkp_legado}}"
  )
}

if (exists("with_garage_tunnel")) {
  with_garage_tunnel({
    executar_etl()
  })
} else {
  executar_etl()
}

# ------------------------------------------------------------------------------
# 4. GARAGE S3 SYNC
# ------------------------------------------------------------------------------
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
