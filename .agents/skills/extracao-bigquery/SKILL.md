---
name: extracao-bigquery
description: >-
  Runbook obrigatório de controle de custo para consultas no BigQuery / Base dos Dados
  no repositório aurora-etl: verificação prévia de cache local/S3, agregação no
  servidor SQL (WHERE e GROUP BY), dry run obrigatório com reporte de bytes/GB e
  aprovação humana antes da execução. Use antes de escrever ou rodar qualquer query BigQuery.
---

# Skill: Extração Segura no BigQuery (`aurora-etl`)

Evita custos inesperados e downloads desnecessários de microdados ao consultar BigQuery / Base dos Dados.

---

## 1. Passo a Passo Obrigatório

1. **Checar se a base já existe (sem reexecução desnecessária):**
   - Verifique primeiro se os dados já estão disponíveis em `DIR_RAW_AURORA`, `DIR_OUT_AURORA` ou no Garage S3 (`s3_list` / `s3_ensure_path`).
2. **Agregar e filtrar no servidor (SQL):**
   - Aplique `WHERE` (UF `PE` ou UFs de comparação, anos necessários) e `GROUP BY` (município, CNAE 2 dígitos, ano, etc.) diretamente no SQL.
   - **Nunca** traga microdados brutos para o R quando o objetivo for uma saída agregada.
3. **Dry run obrigatório:**
   - Antes de executar qualquer consulta nova ou expandida, rode o *dry run* da query no BigQuery e calcule/reporte os **bytes / GB estimados** a serem processados.
4. **Gate de aprovação humana:**
   - Apresente o plano curto (tabelas consultadas, filtros, granularidade da saída e volume estimado pelo *dry run*) e **aguarde aprovação explícita do usuário** antes de executar a consulta real.
5. **Persistência e sync:**
   - Grave o resultado localmente em `DIR_RAW_AURORA` ou `DIR_OUT_AURORA` (via `R/paths.R`) e garanta o sync com o Garage S3 (`s3_sync_recent`).
