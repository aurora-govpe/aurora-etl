# Operação Garage S3 e Google Drive — `aurora-etl`

Referência completa: `docs/guia_setup_garage_dev.md` e `README.md`.

## 1. Variáveis `.Renviron`
- `AURORA_RAW_DIR` / `AURORA_DATA_DIR` (e `ARGOS_RAW_DIR` / `ARGOS_DATA_DIR` quando aplicável).
- `AWS_AURORA_KEY_ID`, `AWS_AURORA_ACCESS_KEY`, `GARAGE_SSH_HOST` (túnel SSH na porta `3900`, bucket `dados`).
- `GARAGE_SHADOW_PREFIX` (opcional): redireciona escritas para prefixo de homologação (ex.: `tmp/homolog_fiscal`).

## 2. Modo Local-First e Offline
- Leitura via `s3_ensure_path()` / `s3_ensure_local()`; com `allow_offline = TRUE`, falha de túnel/VPN emite `warning()` e segue com cópia local.
- Escrita via `s3_sync_recent(..., since = .garage_t0)` ao final do ETL.
- Bloqueios e boilerplate ficam em `AGENTS.md` e [criar-etl.md](./criar-etl.md).

## 3. Espelho Google Drive (`rclone`)
- Scripts automatizados não chamam APIs interativas do Drive/Sheets.
- O espelho grava localmente na pasta irmã `dirname(DIR_RAW_AURORA)/gdrive/<dominio>/` (exceção: `ibge/regic` e `seguranca`) e em `raw/gdrive/<dominio>/` no Garage via:
  - `sync_gdrive_all.bat` (`R/sync_gdrive_all.R`): `fiscal`, `iniciativas`, `municipios`, `saude`, `conectividade`, `regic`, `seguranca`.
  - `sync_gdrive_fiscal.bat` (aceita `--no-pause` para `schtasks`).
- **Pendências conhecidas (OAuth pessoal):** `educacao_obras` (`etl/etl_educacao_escolas.R`) e `seduh_sehab_areas` (`etl/etl_iniciativas_areas.R`) seguem presos a `drive_auth(email = ...)` sem `s3_ensure_path`, aguardando compartilhamento com a conta de serviço (arquivo JSON em `DIR_RAW_AURORA`, referenciado em `R/gerador_pdfs.R`).