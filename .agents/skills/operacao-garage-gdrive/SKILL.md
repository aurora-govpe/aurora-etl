---
name: operacao-garage-gdrive
description: >-
  Runbook operacional para configuração e uso de Garage S3 e espelhamento do Google Drive
  via rclone no aurora-etl: variáveis .Renviron, homologação com GARAGE_SHADOW_PREFIX,
  sync_gdrive_all.bat / sync_gdrive_fiscal.bat, modo offline (allow_offline) e
  pendências de OAuth pessoal. Use ao configurar ambiente, migrar fontes do Drive
  ou diagnosticar sincronização S3/rclone.
---

# Skill: Operação Garage S3 e Google Drive (`aurora-etl`)

Padroniza a sincronização **Local-First + Garage S3** e o desacoplamento de planilhas do Google Drive via `rclone`.

---

## 1. Configuração de Ambiente (`.Renviron`)

Referência completa: [`docs/guia_setup_garage_dev.md`](../../docs/guia_setup_garage_dev.md) e [`README.md`](../../README.md).

Variáveis esperadas no `.Renviron`:
- `AURORA_RAW_DIR` / `AURORA_DATA_DIR` (e `ARGOS_RAW_DIR` / `ARGOS_DATA_DIR` se aplicável).
- `AWS_AURORA_KEY_ID`, `AWS_AURORA_ACCESS_KEY`, `GARAGE_SSH_HOST` (túnel SSH automático na porta `3900`, bucket `dados`).
- `GARAGE_SHADOW_PREFIX` (opcional): redireciona escritas para prefixo temporário no Garage durante homologações (ex.: `tmp/homolog_fiscal`).

---

## 2. Regras de Execução Local-First e Offline

- **Leitura:** usar `s3_ensure_path()` / `s3_ensure_local()` antes de ler insumos locais. Em caso de falha de túnel/VPN, o modo resiliente (`allow_offline = TRUE`) emite `warning()` e prossegue se houver cópia local.
- **Escrita:** usar `s3_sync_recent(..., since = .garage_t0)` ao final do ETL.
- **Executáveis externos (`rclone`, etc.):** **nunca** faça varredura recursiva no disco (`C:\`) para localizar executáveis fora do `PATH`. Se `rclone` não estiver no `PATH` nem na configuração do projeto, **pare e peça o caminho exato ao usuário**.

---

## 3. Google Drive Desacoplado (`rclone`)

- Scripts R automatizados **não** devem chamar APIs interativas do Google Drive/Sheets durante a execução.
- Planilhas são espelhadas para `C:\dados\dados brutos\gdrive\<dominio>\` e para `raw/gdrive/<dominio>/` no Garage via:
  - `sync_gdrive_all.bat` (`R/sync_gdrive_all.R`) — todos os domínios (`fiscal`, `iniciativas`, `municipios`, `saude`, `conectividade`, `regic`, `seguranca`).
  - `sync_gdrive_fiscal.bat` (suporta `--no-pause` para Agendador de Tarefas / `schtasks`).
- **Pendências conhecidas (OAuth pessoal):** `educacao_obras` (`etl/etl_educacao_escolas.R`) e `seduh_sehab_areas` (`etl/etl_iniciativas_areas.R`) aguardam compartilhamento com a conta de serviço (`r-sheets-hugo-5cbf046d3e22.json`).
