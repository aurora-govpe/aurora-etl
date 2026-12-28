# Auditoria Técnica de Dados e ETLs — `aurora_iniciativas`

- **Data/Hora:** 2026-12-17 09:20
- **Escopo:** Pipelines do repositório `aurora-etl` que alimentam a aplicação `aurora_iniciativas` (`db/duckdb.go`, `handlers/data.go`, `handlers/iniciativas.go`, `handlers/pac.go`, `handlers/emendas.go`).
- **Modo:** Somente leitura (inspeção de código Go, scripts `.R`, schemas Parquet locais em `C:\dados\aurora\parquet\` e insumos em `C:\dados\dados brutos\`).

---

## 1. Contexto e Bases Já Validadas

A aplicação `aurora_iniciativas` opera sobre **7 views DuckDB** apontando para `data/parquet/*.parquet` e **2 arquivos estáticos** (`data/json/config.json` e `data/geojson/pe_municipios.geojson`). No ambiente local (`C:\dados\aurora\parquet\`), **4 dos 7 Parquets** estão presentes e populados:

- **`df_iniciativas.parquet`** (`4.939` linhas, `29` colunas, `mtime=2026-12-02 14:02`): cobre **185 municípios** (`ibge6`, `cod_ibge`, `municipio`), `9` fontes, `22` secretarias, `9` status e `13` valores distintos em `regiao_de_desenvolvimento` (12 RDs oficiais + 1 valor residual/especial).
- **`dados_emendas.parquet`** (`12.018` linhas, `31` colunas, `mtime=2026-12-11 10:14`): cobre **185 municípios** (`ibge6`, `cod_ibge`; `188` rótulos em `municipio` incluindo `"MÚLTIPLOS"`/`"-"`), série histórica **2012–2026** (`15` anos) e `7` status.
- **`ficha_municipal.parquet`** (`185` linhas, `4` colunas, `mtime=2026-11-29 07:57`): cobre **185 municípios** (`ibge7`, `municipio`, `ano=2025`, `populacao`).
- **`df_pcp.parquet`** (`107` linhas, `12` colunas, `mtime=2026-10-11 18:55`): cobre **82 municípios** (`ibge7`, `ibge6`, `cod_ibge`) em **11 RDs** (escopo regional do programa Chapéu de Palha), porém com carimbo antigo (`2026-10-11`).
- **`df_demografia_pe.parquet`** (referência territorial, `185` linhas, `21` colunas, `mtime=2026-12-10 16:00`): validada com **185 municípios** e **12 RDs**.

---

## 2. Matriz de Cobertura e Lacunas

| Bloco | Eixo/Tema | Indicador | Status | Arquivo e coluna (ou script) | Granularidade e série | Observação |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| Iniciativas | Carteira Estratégica PE | Projetos, obras, valores e execução por secretaria/eixo | **Pronto** | `df_iniciativas.parquet` (`ibge6`, `cod_ibge`, `regiao_de_desenvolvimento`, `valor_total`, `valor_pago`, `status`, `fonte`) — `etl_00`..`etl_05` | Municipal (185 mun. / 13 RDs dist.), atemporal/vigente (`mtime=2026-12-02`) | `etl_00` lê `ficha_municipal.parquet` hardcoded; `etl_02`/`etl_03` usam Drive/Sheets ao vivo; `etl_05` depende de `base_mulungu_aurora.parquet` (Mulungu comentado no `ETL_AUTO.R`). |
| Iniciativas | Metadados & Mapa | Data de atualização e URL de estilo Martin | **Pronto** | `json/config.json` (`update`, `martin`) — `etl/etl_05_iniciativas_join.R` | Global (`mtime=2026-12-02`) | Atualizado pelo `etl_05_iniciativas_join.R` e enviado via pasta `json` em `etl_carga_servidor.R`. |
| Fiscal / Emendas | Emendas Estaduais | Valor alocado, empenhado, pago e objeto resumido | **Pronto** | `dados_emendas.parquet` (`ibge6`, `cod_ibge`, `ano`, `parlamentar`, `valor`, `empenhado`, `pago`, `status`) — `etl/fiscal/etl_emendas.R` | Municipal (185 mun.), série 2012–2026 (`12.018` linhas) | Insumo `gdrive/fiscal/emendas_bd_geral.xlsx` via `s3_ensure_local()`; usa `with_garage_tunnel` em vez do padrão `s3_sync_recent()`. |
| Demografia | Ficha Municipal | População municipal de referência | **Pronto** | `ficha_municipal.parquet` (`ibge7`, `municipio`, `ano`, `populacao`) — `etl/municipios/etl_ficha_municipal.R` | Municipal (185 mun.), ano 2025 | Falta `s3_ensure_path()` antes de ler `municipios_pernambuco_populacao.csv`; roda no ciclo `mensal`, mas é lido por `etl_00` no `diario`. |
| Social / PCP | Chapéu de Palha (PCP) | Beneficiários e valor investido por segmento/município | **Parcial** | `df_pcp.parquet` (`ibge7`, `ibge6`, `regiao_de_desenvolvimento`, `valor_investido_no_municipio`, `numero_de_beneficiarios`) — `etl/etl_PCP.R` | Municipal (82 mun. / 11 RDs), exercício 2026 (`107` linhas) | Cobertura de 82 mun. condiz com o escopo do programa, mas Parquet local está parado em `2026-10-11`; L279 lê `ficha_municipal.parquet` hardcoded sem `mmap = FALSE`. |
| Receitas / Convênios | Convênios de Receita | Modalidade, ministério, situação e repasses | **Faltando** (Gold local) | `df_convenios_receita.parquet` (ausente em `C:\dados\aurora\parquet\`) — `etl/fiscal/etl_convenios_receita.R` | Insumo bruto presente (`gdrive/fiscal/convenios_receita.xlsx`, `2026-12-11`) | **Crítico:** script não está em `ETL_AUTO.R` e o Parquet **não está** na lista de deploy de `etl_carga_servidor.R`. |
| Segurança Alimentar | Cozinhas Comunitárias | Cadastro, status e coordenadas validadas | **Faltando** (Gold Parquet) | `df_cozinhas.parquet` (ausente em `C:\dados\aurora\parquet\`; existe apenas `df_cozinhas.json` de `2026-10-28`) — `etl/etl_cozinhas.R` | Municipal (esperado 185 mun.) | Depende de Trino JDBC (`equipamentos_combate_fome`) ou fallback no próprio Parquet ausente; falta `s3_ensure_path()` nos insumos. |
| Investimentos | Novo PAC | Empreendimentos, estágio, eixo e valor estimado | **Faltando** (Gold local) | `dados_pac.parquet` (ausente em `C:\dados\aurora\parquet\`) — `etl/etl_pac.R` | Insumo bruto presente (`gdrive/iniciativas/pac.xlsx`, `2026-12-11`) | `etl_pac.R` usa `s3_ensure_path()`, mas não possui `# --- Garage S3 Sync ---` (`s3_sync_recent()`) no final. |
| Mapas / PAC | Malha Municipal PE | Polígonos municipais para `/pac/geojson/pe` | **Faltando** (Gold local) | `geojson/pe_municipios.geojson` (ausente em `C:\dados\aurora\geojson\`) | Estadual (185 municípios) | Necessário garantir presença no Garage S3 / `C:\dados\aurora\geojson\` para o `handlers/data.go`. |

---

## 3. Resumo Executivo

- **Cobertura das 9 entradas da aplicação `aurora_iniciativas`:**
  - **Pronto (localmente validado):** `4/9` (**44,4%**) — `df_iniciativas.parquet`, `dados_emendas.parquet`, `ficha_municipal.parquet`, `json/config.json`.
  - **Parcial:** `1/9` (**11,1%**) — `df_pcp.parquet` (presente, porém desatualizado desde `2026-10-11` e com leitura hardcoded de `ficha_municipal.parquet`).
  - **Faltando localmente na camada Gold:** `4/9` (**44,4%**) — `df_convenios_receita.parquet`, `df_cozinhas.parquet`, `dados_pac.parquet` e `geojson/pe_municipios.geojson` (embora os insumos brutos de convênios e PAC já estejam espelhados em `C:\dados\dados brutos\gdrive\`).
- **Conformidade técnica (`AGENTS.md`):**
  - **Orquestração e Deploy:** `etl_convenios_receita.R` está órfão de `ETL_AUTO.R` e ausente de `etl_carga_servidor.R`; `ETL_AUTO_MULUNGU.R` está comentado no ciclo `semanal`.
  - **Paths & `mmap = FALSE`:** `etl_00_iniciativas_global.R` (L51) e `etl_PCP.R` (L279) contêm caminhos absolutos hardcoded (`"C:/dados/aurora/parquet/ficha_municipal.parquet"`) sem `mmap = FALSE`.
  - **Desacoplamento Google Drive (`rclone`):** `etl_02_iniciativas_secult_see.R` e `etl_03_iniciativas_ipa_sepe.R` ainda fazem leitura/download ao vivo via API Google; `etl_05`, `etl_pac.R` e `etl_PCP.R` ainda executam `drive_upload()`.
  - **Segurança:** `etl/mulungu/5_enriquecimento.R` (L49–58) mantém credenciais de PostgreSQL hardcoded no script.

---

## 4. Top 5 Lacunas Prioritárias

1. **Publicação e orquestração de `df_convenios_receita.parquet` (maior impacto imediato):** a view `convenios_receita` é servida diretamente por `GetIniciativasData`, mas o script `etl/fiscal/etl_convenios_receita.R` não está em `ETL_AUTO.R` nem o arquivo está em `etl_carga_servidor.R` (e falta localmente no Gold, apesar do `.xlsx` bruto existir em `gdrive/fiscal/`).
2. **Geração e sincronização S3 de `dados_pac.parquet` e `df_cozinhas.parquet`:** ambos os Parquets estão ausentes no Gold local (`C:\dados\aurora\parquet\`); além disso, `etl_pac.R` não chama `s3_sync_recent()` ao final.
3. **Remoção de caminhos absolutos e adição de `mmap = FALSE` (`etl_00` e `etl_PCP`):** substituir `"C:/dados/aurora/parquet/ficha_municipal.parquet"` por `out_path("parquet/ficha_municipal.parquet")` com `s3_ensure_path()` e `mmap = FALSE`, evitando falhas em Linux e `Windows error 1224`.
4. **Alinhamento do ciclo Mulungu (`ETL_AUTO_MULUNGU.R`) e remoção de credenciais hardcoded:** `etl_05_iniciativas_join.R` (ciclo `diario`) consome `base_mulungu_aurora.parquet`, cujo orquestrador está comentado no ciclo `semanal` e cujo script `5_enriquecimento.R` expõe senha de banco em texto claro.
5. **Desacoplamento completo de Google Drive/Sheets (`etl_02` e `etl_03`):** migrar a leitura ao vivo de SECULT (`read_sheet`) e IPA (`drive_download`) para o espelhamento via `rclone` (`gdrive/iniciativas/`) + `s3_ensure_path()`, eliminando falhas por expiração de token em execuções automatizadas.

---

## 5. Proposta de Contrato de Handoff e Próximos Passos

Para garantir integridade ponta a ponta entre `aurora-etl` e `aurora_iniciativas`, propõe-se a seguinte sequência de ajustes ( **aguardando aprovação explícita antes de editar scripts ou executar pipelines** ):

1. **Orquestração & Deploy:**
   - Registrar `fiscal/etl_convenios_receita.R` em `etl/ETL_AUTO.R` (ciclo `diario` ou `semanal`) e adicionar `"parquet/df_convenios_receita.parquet"` em `etl/etl_carga_servidor.R`.
   - Avaliar remoção de `"parquet/df_transporte.parquet"` do bloco `# Aurora Iniciativas` em `etl_carga_servidor.R` caso não seja mais consumido.
2. **Padronização S3 / `paths.R` / `mmap = FALSE`:**
   - Corrigir `etl_00_iniciativas_global.R` (L51) e `etl_PCP.R` (L279) para usar `out_path("parquet/ficha_municipal.parquet")`, `s3_ensure_path()` e `mmap = FALSE` (extraindo um helper compartilhado para `padronizar_municipio()` / `de_para_ibge`).
   - Adicionar `# --- Garage S3 Sync ---` (`s3_sync_recent()`) em `etl_pac.R` e `s3_ensure_path()` nos insumos de `etl_01_iniciativas_compesa.R`, `etl_05_iniciativas_join.R`, `etl_cozinhas.R` e `etl_ficha_municipal.R`.
3. **Materialização e Validação Pós-Execução:**
   - Executar/sincronizar via Garage S3 os Parquets faltantes (`df_convenios_receita.parquet`, `dados_pac.parquet`, `df_cozinhas.parquet`), atualizar `df_pcp.parquet` e verificar `geojson/pe_municipios.geojson` para confirmar cobertura dos **185 municípios / 12 RDs** e `nrow > 0` em todas as 7 views do DuckDB.
