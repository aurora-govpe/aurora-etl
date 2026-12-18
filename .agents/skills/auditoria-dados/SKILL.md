---
name: auditoria-dados
description: >-
  Auditoria técnica somente leitura de bases, Parquets, dicionários e scripts de ETL
  no repositório aurora-etl para mapear cobertura territorial (185 municípios / 12 RDs de PE),
  granularidade setorial, série histórica, lacunas e conformidade com Garage S3 / paths.R.
  Salva o entregável em docs/audit/audit_<tematica>_<YYYYMMDD>_<HHMM>.md.
---

# Skill: Auditoria de Dados (`aurora-etl`)

Padroniza a execução de diagnósticos de viabilidade e auditorias de cobertura/lacunas sobre as bases do projeto `aurora-etl`, garantindo rigor metodológico, modo somente leitura durante a investigação e entrega estruturada em arquivo `.md`.

---

## 1. Guardrails (Somente Leitura na Investigação)

- **Não alterar dados nem pipelines:** durante a auditoria, não crie, edite, mova ou apague Parquets, RDS, planilhas ou scripts de ETL.
- **Sem consultas pesadas na nuvem:** não execute extrações no BigQuery (use apenas leitura de scripts/schemas/metadados locais ou *dry run* se explicitamente autorizado).
- **Sem comandos de infraestrutura:** não execute `git`, `docker` nem suba servidores locais sem solicitação explícita.
- **Não editar `.gitignore`.**

---

## 2. Onde Investigar

1. **Camada Curated / Gold (`DIR_OUT_AURORA` — `C:\dados\aurora\`):**
   - `parquet/*.parquet`: listar arquivos, número de linhas, colunas, anos (`min`..`max`), cobertura de municípios (`nunique`) e valores vazios (`0` linhas válidas).
   - `json/*.json`: metadados e deflatores (ex.: `fatores_ipca.json`).
2. **Camada Raw / Bronze (`DIR_RAW_AURORA` — `C:\dados\dados brutos\aurora\`):**
   - Dicionários oficiais (ex.: `indicadores/dicionario_cnae_divisoes.xlsx`), bases brutas e arquivos do Google Drive espelhados (`gdrive/`).
3. **Pipelines e Utilitários (`etl/`, `R/`, `Python/`):**
   - Scripts `.R` e `.py` para identificar origem, filtros aplicados, periodicidade e conformidade com `R/paths.R` e `R/garage_s3.R` / `Python/garage_s3.py`.

---

## 3. Verificações Transversais Obrigatórias

Para cada base ou indicador auditado, verificar:

1. **Cobertura territorial (PE):**
   - Cobre os **185 municípios** (184 + Fernando de Noronha)?
   - Qual a chave (`ibge7` 7 dígitos, `ibge6` 6 dígitos ou nome) e como cruza com o `de-para` oficial das **12 Regiões de Desenvolvimento (RDs)** em `df_demografia_pe.parquet`?
   - Para REGIC, considerar o join de arranjos conurbados via `arranjos_populacionais_pe.parquet`.
   - Para agregação em RD, classificar a regra: `soma`, `media_ponderada_pop`, `media_ponderada_vinculos`, `razao_somas` ou `nao_agregavel` (ex.: escalas exclusivamente `uf` ou `cidade_regic`).
2. **Granularidade setorial / temática:**
   - CNAE 2.0 (seção, divisão 2 dígitos, subclasse 7 dígitos), macrosetores ou produto.
3. **Série histórica e integridade:**
   - Ano mínimo, ano máximo, buracos na série e quebras metodológicas (ex.: fluxo mensal Caged vs. estoque anual RAIS; valores correntes vs. deflacionados pelo IPCA).
   - Sinalizar explicitamente colunas que existem no schema/dicionário mas possuem **0 linhas válidas** (não classificar como "Pronto").
4. **Conformidade técnica (`AGENTS.md`):**
   - Uso de `R/paths.R` (`DIR_RAW_AURORA`, `DIR_OUT_AURORA`), `# --- Garage S3 Setup ---`, `s3_ensure_path()` antes de ler insumos locais e `# --- Garage S3 Sync ---` (`s3_sync_recent()`).

---

## 4. Estrutura do Entregável

O relatório final deve conter, de forma objetiva:

1. **Contexto e bases já validadas** (o que já está pronto e não precisa ser reprocessado).
2. **Matriz de Cobertura e Lacunas** com as colunas:
   `Bloco` | `Eixo/Tema` | `Indicador` | `Status (Pronto / Parcial / Faltando)` | `Arquivo e coluna (ou script)` | `Granularidade e série` | `Observação`
3. **Resumo Executivo:** percentual aproximado de cobertura pronta vs. parcial por bloco.
4. **Top 5 Lacunas Prioritárias:** maior ganho analítico com menor esforço de ingestão.
5. **Proposta de Contrato de Handoff / Próximos Passos:** lista de arquivos ou tabelas-resumo para consumo pelos aplicativos/agentes e backlog da próxima onda, **aguardando aprovação explícita** antes de executar novos pipelines.

---

## 5. Onde Salvar o Arquivo de Auditoria (Obrigatório)

Todo produto gerado por esta skill **deve** ser salvo no diretório:

- `C:\Users\hugo.vasconcelos\Documents\projetos\aurora\aurora-etl\docs\audit\`

Seguindo rigorosamente o padrão de nomenclatura:

- `audit_<tematica>_<YYYYMMDD>_<HHMM>.md`
- **Exemplo:** `audit_desenvolvimento_regional_20261213_1142.md`
