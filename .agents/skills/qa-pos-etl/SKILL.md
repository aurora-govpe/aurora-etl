---
name: qa-pos-etl
description: >-
  Checklist obrigatório de validação pós-execução de ETLs no aurora-etl:
  integridade de linhas, ausência de NA/Inf, unicidade de chave primária, cobertura
  territorial (185 municípios / 12 RDs), identidades contábeis e verificação de
  contrato com os aplicativos Go (aurora_municipios). Use após criar, editar ou
  executar qualquer ETL antes de reportar conclusão.
---

# Skill: QA Pós-ETL e Contrato Gold (`aurora-etl`)

Garante que toda saída gerada em `DIR_OUT_AURORA` (`.parquet`, `.rds`, `.geojson`, `.json`) esteja íntegra e não quebre consumidores downstream (como `aurora_municipios`).

---

## 1. Validações Obrigatórias de Dados

Para cada arquivo/indicador gerado ou atualizado, verifique:

1. **Volume (> 0 linhas):** confirmar que todas as tabelas e cada `sigla_indicador` possuem `nrow > 0` (nunca gravar 0 linhas silenciosamente).
2. **Unicidade de chave primária:** confirmar ausência de duplicatas na PK esperada (ex.: `(cod_municipio/ibge6, sigla_indicador, ano)` em `df_indicadores.parquet`, ou `(id_credor)` / `(chave_convenio, id_credor)` no e-Fisco).
3. **Ausência de `NA` / `Inf` / `NaN` inesperados:** verificar colunas-chave (`ibge6`, `ibge7`, `ano`, `sigla_indicador`, valores numéricos principais) e sinalizar explicitamente se alguma coluna métrica ficou zerada ou `NaN` (ex.: acessibilidade em `regic_pe_main.parquet`).
4. **Cobertura territorial e temporal:**
   - Chaves `ibge6`/`ibge7` armazenadas como **caractere** com zeros à esquerda preservados.
   - Checar cobertura dos **185 municípios** de PE (184 + Fernando de Noronha) e reportar ausências no log.
   - Checar anos mínimo/máximo e continuidade da série histórica.
5. **Identidades contábeis e unidades:**
   - Somas parciais (por modalidade, RD ou setor) devem reconciliar com o total geral.
   - Valores monetários explicitados como **nominais** ou **reais** (IPCA).

---

## 2. Verificação de Contrato com Apps Go (`aurora_municipios`)

Antes de encerrar mudanças que toquem tabelas centrais da Camada Gold:

- **`df_indicadores.parquet`:** manter estrutura longa enxuta sem reintroduzir colunas textuais longas; garantir correspondência com `metadados_indicadores_mun.parquet` via `LOWER(sigla_indicador)`.
- **`df_demografia_pe.parquet`:** manter colunas de regionalização e **nunca** incluir `geojson_feature`.
- **Aditividade estrita:** confirmar que nenhum indicador existente foi removido ou teve sua `sigla_indicador` / coluna renomeada sem mapeamento nos handlers Go.
- **Geometrias:** confirmar que saídas tabulares (`.parquet`, `.rds`) estão 100% livres de geometrias e que `.geojson` mantêm `ibge6` consistente.

---

## 3. Sincronização e Entrega

- Confirmar que `# --- Garage S3 Sync ---` (`s3_sync_recent()` ou `enable_auto_sync()`) executou sem erros silenciosos (ou que o fallback offline emitiu `warning()` esperado).
- Reportar ao usuário os números observados na validação (linhas, municípios cobertos, período e arquivos atualizados).
