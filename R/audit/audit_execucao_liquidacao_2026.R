# ==============================================================================
# Auditoria de Execucao x Liquidacao (2026)
# Executa os ETLs fiscais, valida conversoes e compara os objetos R em memoria,
# salvando o relatorio Markdown em docs/audit/audit_execucao_liquidacao_YYYYMMDD_HHMM.md
# ==============================================================================

options(scipen = 999, digits = 15)

# 1. Resolucao de raiz do repositorio e utilitarios ----
if (!exists(".audit_t0")) .audit_t0 <- Sys.time()

.args <- commandArgs(trailingOnly = FALSE)
.file_arg <- .args[grepl("^--file=", .args)]
if (length(.file_arg) > 0) {
  .script_dir <- dirname(normalizePath(sub("^--file=", "", .file_arg[1])))
  .repo_root  <- normalizePath(file.path(.script_dir, "..", ".."))
  if (file.exists(file.path(.repo_root, "R", "paths.R"))) setwd(.repo_root)
}

for (.p in c("R/paths.R", "../R/paths.R", "../../R/paths.R")) {
  if (file.exists(.p)) {
    if (.p == "../R/paths.R") setwd("..")
    if (.p == "../../R/paths.R") setwd("../..")
    source("R/paths.R")
    break
  }
}
if (!exists("raw_path")) stop("Nao foi possivel localizar R/paths.R a partir do diretorio atual.")
if (file.exists("R/garage_s3.R")) source("R/garage_s3.R")

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
  library(readr)
  library(stringr)
  library(cli)
})

cli_h1("Auditoria: Execucao x Liquidacao (2026)")

dir_audit_out <- "docs/audit"
if (!dir.exists(dir_audit_out)) dir.create(dir_audit_out, recursive = TRUE)

# 2. Execucao dos ETLs ----
exec_status <- list()

run_etl <- function(nome, script_path) {
  cli_process_start("Executando {.path {script_path}}")
  res <- tryCatch({
    source(script_path, encoding = "UTF-8")
    cli_process_done()
    list(ok = TRUE, msg = "Concluido com sucesso")
  }, error = function(e) {
    cli_process_failed()
    list(ok = FALSE, msg = conditionMessage(e))
  })
  exec_status[[nome]] <<- res
}

run_etl("etl_liquidacao_bdpe_atual.R",  "etl/fiscal/etl_liquidacao_bdpe_atual.R")
run_etl("etl_liquidacao_bdpe_geral.R",  "etl/fiscal/etl_liquidacao_bdpe_geral.R")
run_etl("etl_execucao_regionalizada.R", "etl/fiscal/etl_execucao_regionalizada.R")
run_etl("etl_execucao_bdpe.R",          "etl/fiscal/etl_execucao_bdpe.R")

# Fallbacks seguros caso algum script tenha falhado na etapa JDBC/Drive
if (!exists("liquidacao_2026_bdpe")) {
  liquidacao_2026_bdpe <- read_parquet(raw_path("efisco", "liquidacao_2026_bdpe.parquet"), mmap = FALSE)
}
if (!exists("liquidacao_convenios")) {
  liquidacao_convenios <- read_parquet(out_path("parquet", "efisco_liquidacao_convenios.parquet"), mmap = FALSE)
}
if (!exists("execucao_bdpe_vf")) {
  execucao_bdpe_vf <- read_parquet(out_path("parquet", "execucao_bdpe.parquet"), mmap = FALSE)
}

# 3. Validacao de conversao texto -> numero ----
raw_chr <- as.character(liquidacao_2026_bdpe$valor_liquido_le)
conv_simple <- suppressWarnings(as.numeric(str_replace(raw_chr, ",", ".")))
conv_readr  <- parse_number(raw_chr, locale = locale(decimal_mark = ",", grouping_mark = "."))
n_na_conv   <- sum(is.na(conv_simple) & !is.na(raw_chr) & str_trim(raw_chr) != "")

# 4. Preparacao dos objetos R (apenas 2026) ----
obj1 <- liquidacao_2026_bdpe %>%
  mutate(
    val = conv_simple,
    gd  = str_trim(as.character(grdesp_cd)),
    mod = substr(str_trim(as.character(modalidade_aplicacao)), 1, 2)
  )

obj2 <- liquidacao_convenios %>%
  filter(ano == 2026) %>%
  mutate(
    gd  = str_trim(as.character(grdesp_cd)),
    mod = str_trim(as.character(modalidade_despesa_cod))
  )

obj3 <- execucao_bdpe_vf %>%
  filter(ano == 2026) %>%
  mutate(
    gd  = str_trim(as.character(grupo_despesa_cod)),
    mod = str_trim(as.character(modalidade_despesa_cod))
  )

# Tabelas agregadas
tab_gd <- obj3 %>%
  summarise(
    exec_bdpe_liq  = sum(liquidado, na.rm = TRUE),
    exec_bdpe_comp = sum(liquidado_compet, na.rm = TRUE),
    .by = gd
  ) %>%
  full_join(obj1 %>% summarise(liq_atual = sum(val, na.rm = TRUE), .by = gd), by = "gd") %>%
  full_join(obj2 %>% summarise(exec_reg  = sum(valor_liquido_le_2, na.rm = TRUE), .by = gd), by = "gd") %>%
  arrange(gd)

tab_mod <- obj3 %>%
  summarise(
    exec_bdpe_liq  = sum(liquidado, na.rm = TRUE),
    exec_bdpe_comp = sum(liquidado_compet, na.rm = TRUE),
    .by = mod
  ) %>%
  full_join(obj1 %>% summarise(liq_atual = sum(val, na.rm = TRUE), .by = mod), by = "mod") %>%
  full_join(obj2 %>% summarise(exec_reg  = sum(valor_liquido_le_2, na.rm = TRUE), .by = mod), by = "mod") %>%
  arrange(mod)

tab_aud <- obj3 %>%
  filter(
    str_trim(acao_cod) == "4529",
    str_trim(subacao_cod) == "A140",
    str_trim(fonte_detalhada_cod) == "0540000000",
    gd == "3"
  ) %>%
  summarise(
    exec_bdpe_liq  = sum(liquidado, na.rm = TRUE),
    exec_bdpe_pago = sum(pago, na.rm = TRUE),
    .by = mod
  ) %>%
  full_join(
    obj1 %>%
      filter(gpoacao_cd == "4529", gposubacao_cd == "A140", fonterecur_cd == "0540000000", gd == "3") %>%
      summarise(liq_atual = sum(val, na.rm = TRUE), .by = mod),
    by = "mod"
  ) %>%
  full_join(
    obj2 %>%
      filter(gpoacao_cd == "4529", gposubacao_cd == "A140", fonterecur_cd == "0540000000", gd == "3") %>%
      summarise(exec_reg = sum(valor_liquido_le_2, na.rm = TRUE), .by = mod),
    by = "mod"
  ) %>%
  arrange(mod)

# 5. Formatacao e geracao do relatorio Markdown ----
fmt_brl <- function(x) {
  ifelse(is.na(x), "—", formatC(x, format = "f", digits = 2, big.mark = ".", decimal.mark = ","))
}

df_to_md <- function(df, num_cols) {
  df_fmt <- df
  for (c in num_cols) {
    if (c %in% names(df_fmt)) df_fmt[[c]] <- fmt_brl(df_fmt[[c]])
  }
  header <- paste0("| ", paste(names(df_fmt), collapse = " | "), " |")
  sep    <- paste0("| ", paste(rep("---", ncol(df_fmt)), collapse = " | "), " |")
  rows   <- apply(df_fmt, 1, function(r) paste0("| ", paste(r, collapse = " | "), " |"))
  c(header, sep, rows)
}

ts_now   <- Sys.time()
arq_nome <- sprintf("audit_execucao_liquidacao_%s.md", format(ts_now, "%Y%m%d_%H%M"))
arq_out  <- file.path(dir_audit_out, arq_nome)

linhas_md <- c(
  paste0("# Auditoria: Execucao x Liquidacao (2026)"),
  "",
  paste0("- **Data/Hora:** ", format(ts_now, "%Y-%m-%d %H:%M:%S")),
  paste0("- **Escopo:** Objetos R em memoria para o exercicio de `2026`"),
  "",
  "## 1. Status de Execucao dos ETLs",
  ""
)

for (nm in names(exec_status)) {
  st <- exec_status[[nm]]
  badge <- if (st$ok) "OK" else paste0("AVISO/ERRO: ", st$msg)
  linhas_md <- c(linhas_md, paste0("- `", nm, "`: **", badge, "**"))
}

linhas_md <- c(
  linhas_md,
  "",
  "## 2. Validacao de Conversao Texto -> Numero (`liquidacao_2026_bdpe$valor_liquido_le`)",
  "",
  paste0("- **Soma via `str_replace(',', '.')`:** R$ ", fmt_brl(sum(conv_simple, na.rm = TRUE))),
  paste0("- **Soma via `readr::parse_number()`:** R$ ", fmt_brl(sum(conv_readr, na.rm = TRUE))),
  paste0("- **NAs gerados na conversao:** ", n_na_conv),
  "",
  "## 3. Global 2026 (R$)",
  "",
  "| ETL | Objeto R | Linhas (2026) | Total 2026 (R$) |",
  "| :--- | :--- | ---: | ---: |",
  paste0("| `etl_execucao_bdpe.R` (`liquidado`) | `execucao_bdpe_vf` | ", nrow(obj3), " | ", fmt_brl(sum(obj3$liquidado, na.rm = TRUE)), " |"),
  paste0("| `etl_execucao_bdpe.R` (`liquidado_compet`) | `execucao_bdpe_vf` | ", nrow(obj3), " | ", fmt_brl(sum(obj3$liquidado_compet, na.rm = TRUE)), " |"),
  paste0("| `etl_liquidacao_bdpe_atual.R` | `liquidacao_2026_bdpe` | ", nrow(obj1), " | ", fmt_brl(sum(obj1$val, na.rm = TRUE)), " |"),
  paste0("| `etl_execucao_regionalizada.R` | `liquidacao_convenios` | ", nrow(obj2), " | ", fmt_brl(sum(obj2$valor_liquido_le_2, na.rm = TRUE)), " |"),
  "",
  "## 4. Por Grupo de Despesa (`GD`, 2026)",
  "",
  df_to_md(tab_gd, c("exec_bdpe_liq", "exec_bdpe_comp", "liq_atual", "exec_reg")),
  "",
  "## 5. Por Modalidade (`2 digitos`, 2026)",
  "",
  df_to_md(tab_mod, c("exec_bdpe_liq", "exec_bdpe_comp", "liq_atual", "exec_reg")),
  "",
  "## 6. Caso de Auditoria (`2026 / Acao 4529 / Subacao A140 / Fonte 0540000000 / GD 3`)",
  "",
  df_to_md(tab_aud, c("exec_bdpe_liq", "exec_bdpe_pago", "liq_atual", "exec_reg")),
  ""
)

writeLines(linhas_md, arq_out, useBytes = FALSE)
cli_alert_success("Relatorio de auditoria salvo em {.path {arq_out}}")
