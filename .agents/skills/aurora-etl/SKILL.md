---
name: aurora-etl
description: >-
  Padrões modulares de engenharia de dados no aurora-etl: criação/atualização de
  ETLs R, RPAs Python e consultas BigQuery, QA pós-ETL, auditorias somente
  leitura, mapeamento para NTs e operação Garage S3 / Google Drive. Carregue
  apenas o módulo da tarefa.
---

# Aurora ETL — Roteador de Módulos

Leia **somente** o módulo necessário para a tarefa atual (não carregue todos):

| Tarefa | Módulo |
| :--- | :--- |
| Criar/atualizar ETL R (`etl/`), RPA Python (`rpa/`), BigQuery ou `ETL_AUTO.R` | [criar-etl.md](./references/criar-etl.md) |
| Validar saída pós-execução e contrato Gold com apps Go (`aurora_municipios`) | [qa-pos-etl.md](./references/qa-pos-etl.md) |
| Auditoria somente leitura de cobertura/lacunas (`docs/audit/`) | [auditoria-dados.md](./references/auditoria-dados.md) |
| Mapear arquivos, colunas e filtros para uma Nota Técnica (NT) | [mapeamento-nt.md](./references/mapeamento-nt.md) |
| Configurar `.Renviron`, `GARAGE_SHADOW_PREFIX`, `rclone`, `sync_gdrive_*.bat` | [operacao-garage-gdrive.md](./references/operacao-garage-gdrive.md) |

Guardrails gerais (caminhos, UTF-8, `mmap = FALSE`, `cmd`, `git`/`docker`/`.gitignore`) ficam no `AGENTS.md`.