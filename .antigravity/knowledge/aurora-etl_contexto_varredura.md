# Contexto — Frente `varredura` (`aurora-etl`)

> Regras fixas (`R/paths.R`, `cmd`, `R-4.3.2`, UTF-8 sem BOM, `mmap = FALSE`, fail-fast, Garage S3, aditividade): ver `AGENTS.md` e `.agents/skills/aurora-etl/references/criar-etl.md`.

## 1. Estrutura e Pipelines Mapeados
- **RPAs (`rpa/`):** 19 robôs Python/Playwright separados de `etl/` — `agua/` (4), `fiscal/` (3), `beneficios_fiscais/` (6), `social/` (2), `transporte/` (1) e `tecnologia/` (3); referenciados em `ref/inventario_etls_aurora.csv` e `etl/agua/etl_mananciais.R`.
- **Camada Gold Municipal (`etl/municipios/`):**
  - `etl_demografia_pe.R`: consome `pernambuco_sf.rds`, API IBGE, `AR_BR_RG_UF_RGINT_RGI_MUN_2025.xls`, planilha de APLs, `biomas_pernambuco.geojson`, `semiarido_pernambuco.geojson`, `regic_pe_main.parquet` e `arranjos_populacionais_pe.parquet` -> `df_demografia_pe.parquet` (185 × 21, tabular), `.rds` e `.geojson`. Colunas de regionalização: `regiao_de_desenvolvimento`, `regiao_de_saude`, `gerencia_regional_de_educacao`, `regiao_fiscal`, `Macrorregião`, `Mesorregião`, `Microrregião`, `bioma`, `aridez` (`Semiárido`/`Não Semiárido`) e `hierarquia_regic`.
  - `etl_caracter_mun.R`: gera `df_indicadores.parquet` (146.129 × 14) + `metadados_indicadores_mun.parquet` (329 × 20, chave `cd_indicador`/`sigla_indicador`) + `metadados_indicadores_mun.json`.
  - `etl/educacao/etl_etes_municipios.R`: faz `left_join` de `df_indicadores.parquet` com `metadados_indicadores_mun.parquet` por `sigla_indicador` (`grupo`, `nm_fantasia`).
- **Rede Urbana REGIC (`etl/regic/`):** `regic_main.R` e `etl_mapa_rede_regic.R` -> `regic_pe_fluxos.parquet` (951 × 34), mantendo `peso_geral`/`peso_*` e adicionando `pct_peso_geral`, `pct_intensidade_geral` e `pct_peso_<tema>` (0–100%).
- **Obras (`etl/obras/etl_obras_obraspe.R`):** Trino JDBC (`DIR_RAW_AURORA/config.yml`, `trino-jdbc-468.jar`, `jdbc.bigdata.pe.gov.br:8443`); backups em `DIR_RAW_AURORA/obras/` (`obras_obraspe.parquet`, `contratos_obraspe.parquet`, `servicos_obraspe.parquet`).
- **GeoJSON estático:** `empresas_municipios_pe.geojson` e `df_demografia_pe.geojson` têm `ibge6` de 6 dígitos nos 185 municípios (Fernando de Noronha `"260545"`).

## 2. Armadilhas Específicas Resolvidas
- `etl_caracter_mun.R`: usa `df_demografia_pe.parquet` no lugar da antiga `traducao.xlsx`; trata colunas opcionais ausentes em `credito_rural_sicor.parquet` (`valor_custeio`, `valor_investimento`, `valor_comercializacao`, `valor_industrializacao`).
- `etl_obras_obraspe.R`: guarda `cols_contratos` antes do `left_join` e checagem de tipo em `parse_br()` e `dmy()`.
- `etl_03_iniciativas_ipa_sepe.R`: na aba `"Carteira SEPE-CEHAB"`, a coluna `status_processo` foi trocada/renomeada para `"ETAPA/FASE"` (`etapa_fase` após `clean_names()`).

## 3. Pendências Atuais
- **Correção em `etl/etl_03_iniciativas_ipa_sepe.R`:** mapear `status_processo` -> `etapa_fase` (linhas 106, 134–136 e 150) e revalidar `etl_00_iniciativas_global.R` na fila diária.
- **Qualidade de `df_indicadores.parquet`:** auditar 155 duplicatas em `(cod_municipio, sigla_indicador, ano)`, 80 `NA`s e 1 registro de 2 dígitos na chave municipal (`cod_municipio` 6d, sem `ibge7`).
- **Desacoplamento do Google Drive:** migrar `etl/etl_educacao_escolas.R` e `etl/etl_iniciativas_areas.R` de `drive_auth(email = ...)` para `rclone` + `s3_ensure_path` após compartilhamento com a conta de serviço.
- **Segurança (AIS/RISP):** aguardando tabela município × AIS para integrar em `etl/municipios/etl_demografia_pe.R`.
- **Reexecuções pendentes:**
  - `etl/educacao/etl_etes_municipios.R` (apenas `parse()` validado).
  - `etl/obras/etl_obras_obraspe.R` (exige rede/VPN para `jdbc.bigdata.pe.gov.br:8443`).
  - Conferir presença de `df_cozinhas.json` e `ppcof_co_financiamento.json` em `out_path("json/")` (ausentes no último run de `etl_caracter_mun.R`).
- **Deploy `aurora_municipios`:** código Go já migrado para `GeoJSONFeaturesByIBGE6` em RAM e `v_metadados_mun` no DuckDB; pendente apenas confirmar rebuild/deploy da imagem Docker com os novos Parquets.