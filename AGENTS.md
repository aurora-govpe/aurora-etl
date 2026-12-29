# AGENTS.md — `aurora-etl`

Guia operacional (*always-on*) do repositório central de pipelines (`aurora-etl`). Procedimentos e templates ficam sob demanda em `$aurora-etl` (`.agents/skills/aurora-etl/`).

## 1. Arquitetura, Ambiente e Caminhos
- **Stack:** R (`etl/`) para ETLs (`.parquet`, `.rds`, `.geojson`); Python (`rpa/`) para scraping/APIs específicas. Orquestração em `etl/ETL_AUTO.R` (registrar pipelines estáveis somente após validação e aprovação humana, mantendo *fail-fast* com `stop()`).
- **Windows:** terminal padrão é **Prompt de Comando (`cmd`)**, não PowerShell. Se `Rscript` não estiver no `PATH`, use a convenção dos `.bat`: `C:\Program Files\R\R-*\bin\Rscript.exe` (ex.: `R-4.4.0`; scripts com `tidygraph`, como `etl/regic/regic_main.R`, usam `R-4.3.2`).
- **Executáveis externos (`rclone`, etc.):** nunca faça varredura recursiva em `C:\` para localizar binários fora do `PATH`. Se ausente, pare e peça o caminho exato.
- **Sem dados binários no repositório e sem paths hardcoded:** carregue `R/paths.R` (`DIR_RAW_AURORA`/`raw_path()`, `DIR_OUT_AURORA`/`out_path()`, `DIR_MULUNGU`, `DIR_OUT_ARGOS`) ou `AURORA_RAW_DIR`/`AURORA_DATA_DIR` em Python. Insumos brutos, `credentials.yml` e caches ficam em `DIR_RAW_AURORA`/`AURORA_RAW_DIR`.
- **Local-First + Garage S3 + Drive desacoplado:** todo script R/Python integra `R/garage_s3.R` ou `Python/garage_s3.py`; não depender de chamadas interativas ao Google Drive/Sheets em rotinas automatizadas.

## 2. Invariantes de Dados, Custo e Entrega
- **Fail-fast e Windows:** sem fallbacks silenciosos (`cli::cli_abort()`/`stop()`); nunca gravar 0 linhas; `.R` em **UTF-8 sem BOM**; ler Parquets com `arrow::read_parquet(..., mmap = FALSE)`.
- **Aditividade estrita:** novos indicadores/tabelas entram como novos arquivos em `DIR_OUT_AURORA/parquet/`. Não remova indicadores nem quebre schemas consumidos pelos apps Go (`df_demografia_pe.parquet`, `df_indicadores.parquet`, `metadados_indicadores_mun.parquet`).
- **BigQuery / Base dos Dados:** conferir cache local/S3 antes, agregar no SQL (`WHERE` + `GROUP BY`), rodar *dry run* (reportando bytes/GB) e aguardar aprovação antes de executar.
- **Plano antes de executar:** para novos ETLs, mudanças de schema ou consultas em nuvem, apresente diagnóstico/plano curto e aguarde aprovação.
- **Auditorias e docs:** auditorias em `docs/audit/audit_<tematica>_YYYYMMDD_HHMM.md` (scripts recorrentes em `R/audit/`). Memória persistente em `.antigravity/knowledge/aurora-etl_contexto_<frente>.md` (ler apenas em alterações estruturais da frente). Docs humanos: `README.md`, `ref/inventario_etls_aurora.csv`, `docs/planos/plano_migracao_s3_garage_etl.md`, `docs/guia_setup_garage_dev.md`.

## 3. Proibições
- Não execute `git`, `docker` nem suba servidores locais automaticamente.
- Não edite o `.gitignore` versionado (use `.git/info/exclude`).
- Nunca commite dados binários (`.parquet`, `.rds`, `.xlsx`, `.geojson`) nem credenciais (`*.json`, `.Renviron`, `credentials.yml`).

## 4. Skills
- **`$aurora-etl`** (`.agents/skills/aurora-etl/`): roteador para `criar-etl.md` (incl. BigQuery), `qa-pos-etl.md`, `auditoria-dados.md`, `mapeamento-nt.md` e `operacao-garage-gdrive.md`. Carregue **apenas** o módulo da tarefa.
- **Handoff / `CHANGELOG.md`:** usar a skill global `agent-workflow` (mantendo `.antigravity/knowledge/aurora-etl_contexto_<frente>.md` com 80–120 linhas, contagem de linhas e cobertura no `CHANGELOG.md` quando aplicável, e planos concluídos em `docs/planos/`).