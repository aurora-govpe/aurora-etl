# Contexto Destilado — Frente `varredura` (`aurora-etl`)

## 1. Arquitetura/Estrutura
- **Orquestração e Caminhos Centrais:**
  - `R/paths.R` centraliza `DIR_RAW_AURORA` (`C:/dados/dados brutos/aurora` no Windows; `/srv/dados_brutos/aurora` no Linux) e `DIR_OUT_AURORA` (`C:/dados/aurora`; `/srv/dados/aurora`).
  - `etl/ETL_AUTO.R` orquestra rotinas (`testes`, `diario`, `semanal`, `mensal`, `bimestral`, `anual`, `servidor`) com resolução em cascata (`pasta_scripts`, raiz e `..`).
  - `rpa/` (separada de `etl/`) organiza os 19 robôs Python/Playwright por temática: `agua/` (4), `fiscal/` (3), `beneficios_fiscais/` (6), `social/` (2), `transporte/` (1) e `tecnologia/` (3); `ref/inventario_etls_aurora.csv` e `etl/agua/etl_mananciais.R` apontam para esses caminhos.
- **Camada Gold Municipal (`etl/municipios/`):**
  - `etl/municipios/etl_demografia_pe.R`: consome `pernambuco_sf.rds`, API IBGE (população), `AR_BR_RG_UF_RGINT_RGI_MUN_2025.xls`, planilha de APLs, `biomas_pernambuco.geojson`, `semiarido_pernambuco.geojson`, `regic_pe_main.parquet` e `arranjos_populacionais_pe.parquet`; gera `df_demografia_pe.parquet` (185 linhas × 21 cols, 24.607 bytes, 100% tabular), `df_demografia_pe.rds` e `df_demografia_pe.geojson` (4.736.845 bytes).
  - Colunas de regionalização em `df_demografia_pe.parquet`: `regiao_de_desenvolvimento`, `regiao_de_saude` (GERES), `gerencia_regional_de_educacao` (GRE), `regiao_fiscal`, `Macrorregião`, `Mesorregião`, `Microrregião`, `bioma`, `aridez` (`Semiárido`/`Não Semiárido`) e `hierarquia_regic`; chave primária municipal `ibge7` / `ibge6` / `cod_ibge`.
  - `etl/municipios/etl_caracter_mun.R`: consolida indicadores municipais com chave `(cod_municipio/ibge6, sigla_indicador, ano)` e gera a tabela fato enxuta `df_indicadores.parquet` (146.129 linhas × 14 cols, 1.341.571 bytes) + `metadados_indicadores_mun.parquet` (329 indicadores × 20 cols, 63.095 bytes, chave `cd_indicador`/`sigla_indicador`) + `metadados_indicadores_mun.json` sincronizado (999.942 bytes).
  - `etl/educacao/etl_etes_municipios.R`: consome `df_indicadores.parquet` e faz `left_join` com `metadados_indicadores_mun.parquet` por `sigla_indicador` para recuperar `grupo` e `nm_fantasia`.
- **Rede Urbana REGIC (`etl/regic/`):**
  - `etl/regic/regic_main.R` e `etl/regic/etl_mapa_rede_regic.R` geram `regic_pe_fluxos.parquet` (951 rotas × 34 cols), preservando `peso_geral` e `peso_*` originais e acrescentando `pct_peso_geral`, `pct_intensidade_geral` e `pct_peso_<tema>` (escala 0–100%).
- **Obras (`etl/obras/`):**
  - `etl/obras/etl_obras_obraspe.R` conecta via JDBC Trino (`DIR_RAW_AURORA/config.yml` e `trino-jdbc-468.jar`) e grava/lê backups em `DIR_RAW_AURORA/obras/` (`obras_obraspe.parquet`, `contratos_obraspe.parquet`, `servicos_obraspe.parquet`).

## 2. Decisões e Armadilhas Resolvidas
- **Fail-fast no `ETL_AUTO.R`:** mantida interrupção imediata com `stop()` em erro de script R/Python ou arquivo ausente, evitando efeito cascata entre pipelines dependentes; backup original preservado em `_legado/ETL_AUTO_backup_20261130_062012.R`.
- **Sem fallbacks silenciosos em carga:** política estrita de falhar explicitamente quando arquivos/bases obrigatórias faltam (`cli_abort` / `stop`), sem mascarar dados incompletos.
- **UTF-8 com BOM em scripts R:** removidos bytes BOM (`\xef\xbb\xbf`) de `R/utils.R`, `R/esquemas_de_dados.R` e outros `.R` que causavam `invalid token inesperado` no `source()`/`parse()` no Windows.
- **Arrow mmap no Windows (`etl_obras_obraspe.R`):** leitura de Parquets locais com `mmap = FALSE` para evitar erro `Windows error 1224` (seção mapeada aberta); adicionada guarda `cols_contratos` antes do `left_join` e checagem de tipo em `parse_br()` e `dmy()`.
- **Fontes reais de `etl_caracter_mun.R`:** substituída leitura antiga de `traducao.xlsx` (sem coluna `regiao_desenvolvimento`) por `df_demografia_pe.parquet`; tratadas colunas opcionais ausentes em `credito_rural_sicor.parquet` (`valor_custeio`, `valor_investimento`, `valor_comercializacao`, `valor_industrializacao`).
- **Google Sheet SEPE (`etl_03_iniciativas_ipa_sepe.R`):** diagnosticado que a aba `"Carteira SEPE-CEHAB"` renomeou/usa a coluna `"ETAPA/FASE"` (`etapa_fase` após `clean_names()`), não existindo `status_processo`.
- **Versão de R para `tidygraph`:** `etl/regic/regic_main.R` requer `R-4.3.2` (`tidygraph` ausente no `R-4.4.0`).
- **Desnormalização Gold:** removidas 14 colunas textuais repetidas de `df_indicadores.parquet` (consolidadas 1x por indicador em `metadados_indicadores_mun.parquet`/`.json`) e removida `geojson_feature` de `df_demografia_pe.parquet` (redução de ~80,7%).
- **GeoJSON estático validado:** `empresas_municipios_pe.geojson` e `df_demografia_pe.geojson` já possuem `ibge6` de 6 dígitos preenchido para todos os 185 municípios (incluindo Fernando de Noronha `"260545"`).

## 3. Pendências Atuais
- **Correção pendente em `etl/etl_03_iniciativas_ipa_sepe.R`:** apenas diagnosticado em modo leitura; falta substituir/mapear `status_processo` para `etapa_fase` (linhas 106, 134–136 e 150) e reexecutar o pipeline diário.
- **Regionalização de Segurança (AIS/RISP):** aguardando usuário fornecer a tabela de município por **AIS** para integrar em `etl/municipios/etl_demografia_pe.R`.
- **Reexecução e testes de carga:**
  - Executar `etl/educacao/etl_etes_municipios.R` (após alteração do `left_join`, apenas `parse()` foi validado).
  - Reexecutar `etl/obras/etl_obras_obraspe.R` com acesso de rede/VPN ao servidor Trino (`jdbc.bigdata.pe.gov.br:8443`, inacessível durante o teste local).
  - Validar `etl_00_iniciativas_global.R` na fila completa com `etl_03` corrigido; no último run de `etl_caracter_mun.R`, `df_cozinhas.json` e `ppcof_co_financiamento.json` não estavam presentes em `C:/dados/aurora/json/`.
- **Acoplamento com `aurora_municipios` (app Go):** `handlers/base.go`, `handlers/ficha.go` e `handlers/regioes.go` ainda consultam `geojson_feature` em `v_demografia`; necessário atualizar o backend Go para ler geometrias dos `.geojson` estáticos por `ibge6` (e opcionalmente ler `metadados_indicadores_mun.parquet` via DuckDB) antes de subir o app com os novos Parquets.
