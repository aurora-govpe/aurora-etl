# AGENTS.md — `aurora-etl`

Guia operacional (*always-on*) para agentes trabalhando no repositório central de engenharia de dados e pipelines (`aurora-etl`). Procedimentos detalhados e templates ficam nas skills sob demanda em `.agents/skills/`.

---

## 1. Contexto, Skills e Memória do Projeto

- **`AGENTS.md` (raiz):** guardrails e invariantes deste repositório.
- **Skills do projeto (`.agents/skills/`):**
  - `auditoria-dados`: auditoria somente leitura de cobertura, lacunas e conformidade S3 (`docs/audit/audit_<tematica>_<YYYYMMDD>_<HHMM>.md`).
  - `mapeamento-dados-nt`: mapeamento exato de arquivos, colunas e filtros para subsidiar Notas Técnicas (`docs/refs/Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx`).
  - `criar-etl-aurora`: padrão completo para novos ETLs R (`etl/`) e RPAs Python (`rpa/`) — boilerplate Garage S3, `R/paths.R`, UTF-8 sem BOM, `mmap = FALSE`, modelagem Gold e `etl/ETL_AUTO.R`.
  - `qa-pos-etl`: validação pós-execução (linhas > 0, `NA`/`Inf`, PK, 185 municípios, identidades contábeis) e contrato com os apps Go (`aurora_municipios`).
  - `extracao-bigquery`: controle de custo em nuvem (*dry run* obrigatório, agregação no SQL e aprovação prévia).
  - `operacao-garage-gdrive`: setup `.Renviron`, homologação (`GARAGE_SHADOW_PREFIX`), espelhamento `rclone` e modo offline.
  - `destilar-knowledge`: manutenção do `CHANGELOG.md` e de `.antigravity/knowledge/aurora-etl_contexto_<frente>.md` (80–120 linhas).
- **Memória técnica persistente:** `.antigravity/knowledge/aurora-etl_contexto_<frente>.md` (consultar antes de alterações estruturais).
- **Documentação humana e guias:** `README.md`, `ref/inventario_etls_aurora.csv`, `docs/planos/plano_migracao_s3_garage_etl.md` e `docs/guia_setup_garage_dev.md`.

---

## 2. Stack e Ambiente Windows

- **R para ETLs (`etl/`):** coleta, tratamento, cruzamento territorial e saídas analíticas (`.parquet`, `.rds`, `.geojson`).
- **Python para RPAs (`rpa/`):** automação de navegador, scraping complexo e APIs específicas.
- **Orquestração (`etl/ETL_AUTO.R`):** registrar novos pipelines estáveis somente após validação e aprovação humana, mantendo política *fail-fast* (`stop()`).
- **Windows:** terminal padrão é **Prompt de Comando (`cmd`)**, não PowerShell. Atenção a versões de R exigidas por pacotes (ex.: `tidygraph` em `etl/regic/regic_main.R` usa `R-4.3.2`).
- **Executáveis externos (`rclone`, etc.):** **nunca** faça varredura recursiva no disco (`C:\`) para localizar executáveis fora do `PATH`. Se não estiver no `PATH` nem na configuração do projeto, **pare e peça o caminho exato ao usuário**.

---

## 3. Caminhos Dinâmicos e Integração Garage S3 (Invariantes)

- Este repositório **não armazena dados binários**.
- **Proibido** hardcodar caminhos absolutos: carregue `R/paths.R` (`DIR_RAW_AURORA` / `raw_path(...)`, `DIR_OUT_AURORA` / `out_path(...)`, `DIR_MULUNGU`, `DIR_OUT_ARGOS`) ou use `AURORA_RAW_DIR` / `AURORA_DATA_DIR` em Python.
- **Modo Local-First + Garage S3:** todo script R/Python deve integrar `R/garage_s3.R` (`s3_ensure_path()` na leitura + `s3_sync_recent()` na saída) ou `Python/garage_s3.py` (`enable_auto_sync()`). Consulte a skill `criar-etl-aurora` para os blocos exatos.
- **Google Drive desacoplado:** scripts R não devem depender de chamadas interativas ao Drive/Sheets em execução automatizada; consumir espelhos locais/Garage via `s3_ensure_path()` (ver skill `operacao-garage-gdrive`).

---

## 4. Integridade de Dados, Modelagem Gold e Custo em Nuvem

- **Fail-fast e Windows:** sem fallbacks silenciosos (`cli::cli_abort()` / `stop()`); nunca gravar 0 linhas; salvar `.R` em **UTF-8 sem BOM**; ler Parquets com `arrow::read_parquet(..., mmap = FALSE)`.
- **Chaves territoriais e Gold enxuta:** usar `out_path("parquet/df_demografia_pe.parquet")` para regionalizações (12 RDs, GERES, GRE, etc.) e chaves `ibge6`/`ibge7` como **caractere** cobrindo os **185 municípios** (REGIC via `arranjos_populacionais_pe.parquet`). Manter `df_indicadores.parquet` enxuta `(cod_municipio/ibge6, sigla_indicador, ano)` + metadados em `metadados_indicadores_mun.parquet`/`.json`, sem geometrias em tabelas. CNAE 2d via `dicionario_cnae_divisoes.xlsx`; explicitar nominal vs. real (`fatores_ipca.json`, nunca sobrescrever sem aprovação).
- **BigQuery / Base dos Dados:** conferir cache local/S3 antes, agregar no SQL e **rodar *dry run* com reporte de bytes/GB antes de executar** (ver skill `extracao-bigquery`).

---

## 5. Guardrails Operacionais e Proibições

- **Validar antes de executar:** para novos ETLs, mudanças de schema ou consultas em nuvem, apresente diagnóstico/plano curto e **aguarde aprovação** antes de rodar.
- **Aditividade estrita:** novos indicadores/tabelas devem ser gravados como novos arquivos em `DIR_OUT_AURORA/parquet/`. **Nunca** remova indicadores existentes, renomeie colunas em uso nem quebre schemas consumidos pelos apps Go (`df_demografia_pe.parquet`, `df_indicadores.parquet`, `metadados_indicadores_mun.parquet`). Execute a skill `qa-pos-etl` ao concluir.
- **Auditorias:** salvar relatórios em `docs/audit/audit_<tematica>_YYYYMMDD_HHMM.md` (scripts recorrentes em `R/audit/`).
- **Proibições absolutas:** **não** execute comandos de `git`, `docker` nem suba servidores locais automaticamente; **não** edite o `.gitignore` versionado (use `.git/info/exclude`); **nunca** commite dados binários (`.parquet`, `.rds`, `.xlsx`, `.geojson`) nem credenciais (`*.json`, `.Renviron`, `credentials.yml`).
