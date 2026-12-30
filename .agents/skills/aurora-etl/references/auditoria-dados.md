# Auditoria de Dados (Somente Leitura) — `aurora-etl`

## 1. Escopo e Onde Investigar
- Modo estritamente **somente leitura**: não crie, edite, mova ou apague dados/scripts nem rode extrações no BigQuery (apenas metadados/scripts locais ou *dry run* se autorizado).
- **Gold (`DIR_OUT_AURORA`):** `parquet/*.parquet` (linhas, colunas, anos `min`..`max`, `nunique` de municípios, colunas com 0 linhas válidas) e `json/*.json` (ex.: `fatores_ipca.json`).
- **Raw (`DIR_RAW_AURORA`):** dicionários (ex.: `indicadores/dicionario_cnae_divisoes.xlsx`), bases brutas e espelho do Drive na pasta irmã `dirname(DIR_RAW_AURORA)/gdrive/<dominio>/` (exceção: `ibge/regic` e `seguranca`).
- **Código (`etl/`, `R/`, `Python/`):** origem, filtros, periodicidade e conformidade com `R/paths.R`, `# --- Garage S3 Setup ---`, `s3_ensure_path()` e `s3_sync_recent()`.

## 2. Verificações Transversais
- **Cobertura PE:** 185 municípios (184 + Fernando de Noronha), chave (`ibge7`/`ibge6`/nome) cruzando com `df_demografia_pe.parquet` (12 RDs); REGIC via `arranjos_populacionais_pe.parquet`.
- **Agregação para RD:** classificar cada indicador em `soma`, `media_ponderada_pop`, `media_ponderada_vinculos`, `razao_somas` ou `nao_agregavel` (ex.: escalas `uf` ou `cidade_regic`).
- **Granularidade setorial:** CNAE 2.0 (seção, divisão 2d, subclasse 7d), macrosetores ou produto.
- **Série e integridade:** lacunas anuais, quebras metodológicas (ex.: fluxo mensal CAGED vs. estoque anual RAIS; corrente vs. IPCA). Coluna com 0 linhas válidas **não** é `Pronto`.

## 3. Entrega Obrigatória
Salve em `docs/audit/audit_<tematica>_<YYYYMMDD>_<HHMM>.md` (relativo à raiz do repo) com:
1. Contexto e bases já validadas (não reprocessar).
2. Matriz: `Bloco | Eixo/Tema | Indicador | Status (Pronto / Parcial / Faltando) | Arquivo e coluna (ou script) | Granularidade e série | Observação`.
3. Resumo executivo (% pronta vs. parcial por bloco).
4. Top 5 lacunas prioritárias (maior ganho analítico × menor esforço).
5. Proposta de handoff/próximos passos aguardando aprovação antes de rodar novos ETLs.