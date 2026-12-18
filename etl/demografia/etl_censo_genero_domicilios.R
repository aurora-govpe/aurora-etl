# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

# ==============================================================================
# ETL: CENSO 2022 - SEXO E RESPONSÁVEL MULHER POR DOMICÍLIO (SIDRA 9514 e 9880)
# ==============================================================================

suppressPackageStartupMessages({
  library(jsonlite)
  library(dplyr)
  library(tidyr)
  library(arrow)
  library(cli)
})

options(scipen = 999)
dir.create(out_path("parquet"), recursive = TRUE, showWarnings = FALSE)

ler_sidra_api <- function(url) {
  raw <- jsonlite::fromJSON(url, simplifyDataFrame = TRUE)
  if (nrow(raw) < 2) cli_abort("Resposta vazia da API SIDRA: {url}")
  names(raw) <- as.character(raw[1, ])
  raw[-1, , drop = FALSE]
}

cli_alert_info("Consultando API SIDRA 9514 (População por sexo - Censo 2022) para PE...")
url_9514 <- "https://apisidra.ibge.gov.br/values/t/9514/n6/in%20n3%2026/v/93/p/2022/c2/4,5,6794/c287/100362/c286/113635"
raw_sexo <- ler_sidra_api(url_9514)

df_sexo <- raw_sexo %>%
  transmute(
    ibge7     = as.character(`Município (Código)`),
    ibge6     = substr(as.character(`Município (Código)`), 1, 6),
    municipio = as.character(`Município`),
    sexo_cod  = as.character(`Sexo (Código)`),
    sexo_cat  = case_when(
      sexo_cod == "6794" ~ "pop_total_2022",
      sexo_cod == "4"    ~ "homens_2022",
      sexo_cod == "5"    ~ "mulheres_2022",
      TRUE ~ NA_character_
    ),
    valor = suppressWarnings(as.numeric(Valor))
  ) %>%
  filter(!is.na(sexo_cat)) %>%
  distinct(ibge7, sexo_cat, .keep_all = TRUE) %>%
  pivot_wider(id_cols = c(ibge7, ibge6, municipio), names_from = sexo_cat, values_from = valor) %>%
  mutate(pct_mulheres_2022 = round((mulheres_2022 / pop_total_2022) * 100, 2))

cli_alert_info("Consultando API SIDRA 9880 (Domicílios por sexo do responsável - Censo 2022) para PE...")
url_9880 <- "https://apisidra.ibge.gov.br/values/t/9880/n6/in%20n3%2026/v/800/p/2022/c125/2932/c68/9902/c11561/100679,100681/c12237/104570/c11562/72593"
raw_dom <- ler_sidra_api(url_9880)

df_dom <- raw_dom %>%
  transmute(
    ibge7   = as.character(`Município (Código)`),
    sex_cod = as.character(`Sexo da pessoa responsável pelo domicílio (Código)`),
    dom_cat = case_when(
      sex_cod == "100679" ~ "domicilios_2022",
      sex_cod == "100681" ~ "domicilios_resp_mulher_2022",
      TRUE ~ NA_character_
    ),
    valor   = suppressWarnings(as.numeric(Valor))
  ) %>%
  filter(!is.na(dom_cat)) %>%
  distinct(ibge7, dom_cat, .keep_all = TRUE) %>%
  pivot_wider(id_cols = ibge7, names_from = dom_cat, values_from = valor)

df_out <- df_sexo %>%
  left_join(df_dom, by = "ibge7") %>%
  mutate(
    pct_dom_resp_mulher_2022 = round((domicilios_resp_mulher_2022 / domicilios_2022) * 100, 2)
  )

if (nrow(df_out) != 185L) {
  cli_abort("Esperados 185 municípios; obtidos: {nrow(df_out)}")
}

write_parquet(df_out, out_path("parquet/df_censo2022_genero_domicilios_pe.parquet"), compression = "snappy")
cli_alert_success("Censo 2022 gênero e domicílios gravado com sucesso ({nrow(df_out)} municípios).")

# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_),
    since = .garage_t0
  )
}
