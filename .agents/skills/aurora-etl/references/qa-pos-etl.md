# QA Pós-ETL e Contrato Gold — `aurora-etl`

## 1. Validações de Dados (saídas em `DIR_OUT_AURORA`)
1. **Volume:** `nrow > 0` em todo arquivo gerado e em cada `sigla_indicador`.
2. **Chave primária:** sem duplicatas na PK esperada — ex.: `(cod_municipio, sigla_indicador, ano)` em `df_indicadores.parquet` (6 dígitos, sem `ibge7`; dívida técnica aberta de 155 duplicatas, 1 registro de 2 dígitos e 80 `NA`s) e `(chave_convenio, id_credor, ano, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod, cod_ibge_municipio_repasse, criterio_regionalizacao)` em `efisco_bridge_convenio_credor.parquet` (a dupla `(chave_convenio, id_credor)` não é única; `DUP_all_except_val: 0` confirmado na verificação atual).
3. **`NA` / `Inf` / `NaN`:** checar colunas-chave (`ibge6`, `ibge7`, `ano`, `sigla_indicador`, métricas) e sinalizar métricas zeradas ou `NaN` (ex.: acessibilidade em `regic_pe_main.parquet`).
4. **Cobertura territorial e temporal:** `ibge6`/`ibge7` em caractere com zeros à esquerda; cobertura dos **185 municípios** (reportar ausências); anos `min`..`max` e continuidade da série.
5. **Reconciliação e moeda:** somas parciais (modalidade, RD, setor) fechando com o total; explicitar valores **nominais vs. reais** (IPCA).

## 2. Contrato com Apps Go (`aurora_municipios`)
- `df_indicadores.parquet` enxuta (sem colunas textuais longas), correspondendo a `metadados_indicadores_mun.parquet` via `LOWER(sigla_indicador)`.
- `df_demografia_pe.parquet` mantém regionalizações e **não** contém `geojson_feature`.
- Aditividade: nenhum indicador removido ou renomeado sem mapeamento nos handlers Go.
- Tabelas (`.parquet`, `.rds`) 100% livres de geometrias; `.geojson` mantém `ibge6` consistente.

## 3. Sync e Relato
- Confirme que `s3_sync_recent()` / `enable_auto_sync()` rodou sem erro silencioso (ou que o modo offline emitiu `warning()` esperado).
- Reporte os números observados: linhas, municípios cobertos, período e arquivos atualizados.