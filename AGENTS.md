# AGENTS.md — `aurora-etl`

Guia operacional para agentes de código trabalhando no repositório central de engenharia de dados e pipelines (`aurora-etl`).

---

## 1. Stack e Escolha de Linguagem

- **Priorizar R para ETLs** (`etl/`): coleta, tratamento, cruzamento territorial, agregações e geração de saídas analíticas (`.parquet`, `.rds`, `.geojson`).
- **Priorizar Python para RPAs** (`rpa/`): automação de navegador, scraping complexo e rotinas de coleta que exijam Playwright/Selenium/APIs específicas.
- **Orquestração:** novos pipelines estáveis devem ser considerados para registro em `etl/ETL_AUTO.R` (conforme periodicidade `diario`, `semanal`, `mensal`, etc.).

---

## 2. Caminhos Dinâmicos (Nunca Hardcodar Caminhos Absolutos)

- Este repositório **não armazena dados binários**; os dados ficam fora do Git.
- Todo script R deve carregar `R/paths.R` logo no início e usar exclusivamente as variáveis e helpers padronizados:
  - `DIR_RAW_AURORA` (ou `raw_path(...)`): camada bruta (*Raw / Bronze*) — padrão `C:/dados/dados brutos/aurora` (Windows) ou `/srv/dados_brutos/aurora` (Linux).
  - `DIR_OUT_AURORA` (ou `out_path(...)`): camada tratada (*Curated / Gold*) — padrão `C:/dados/aurora` (Windows) ou `/srv/dados/aurora` (Linux).
  - Plataformas adicionais: `DIR_MULUNGU` / `DIR_RAW_MULUNGU`, `DIR_OUT_ARGOS` / `DIR_RAW_ARGOS`.
- **Proibido** gravar ou ler diretamente de caminhos fixos sem passar por `R/paths.R` (ou variáveis de ambiente equivalentes em Python: `AURORA_RAW_DIR`, `AURORA_DATA_DIR`).

---

## 3. Integração Obrigatória com Garage (S3)

Todos os ETLs operam em modo **Local-First + Garage S3** (bucket `dados`, acesso via túnel SSH automático na porta `3900`).

### 3.1 Padrão em Scripts R (`R/garage_s3.R`)

1. **Bloco de Setup no topo do script** (antes das bibliotecas ou logo no início):
```r
# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}
```

2. **Leitura *Local-First* (`s3_ensure_path` / `s3_ensure_local`):**
   - Sempre que o ETL ler insumos locais de `DIR_RAW_AURORA`, `DIR_OUT_AURORA` ou `gdrive/`, garanta a sincronização prévia:
   ```r
   if (exists("s3_ensure_path")) s3_ensure_path(caminho_insumo)
   ```
   - Isso usa o cache local se atualizado, baixa do Garage se ausente/mais novo e faz *fallback* offline com `warning()` se o túnel estiver indisponível e o arquivo existir localmente.

3. **Bloco de Sync no final do script** (após gravar todas as saídas):
```r
# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(
      if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_,
      if (exists("DIR_RAW_AURORA")) DIR_RAW_AURORA else NA_character_,
      if (exists("DIR_MULUNGU"))    DIR_MULUNGU    else NA_character_
    ),
    since = .garage_t0
  )
}
```

### 3.2 Padrão em Scripts Python (`Python/garage_s3.py`)

Todo script Python em `etl/` ou `rpa/` deve habilitar o auto-sync no topo:
```python
import pathlib as _p, sys as _s
for _parent in _p.Path(__file__).resolve().parents:
    if (_parent / "Python" / "garage_s3.py").is_file():
        _s.path.insert(0, str(_parent / "Python"))
        from garage_s3 import enable_auto_sync as _enable_auto_sync
        _enable_auto_sync()
        break
```

---

## 4. Google Drive Desacoplado (`rclone`)

- Scripts R não devem depender de chamadas interativas ao Google Drive/Sheets durante a execução automatizada.
- Planilhas do Drive são espelhadas para `C:\dados\dados brutos\gdrive\<dominio>\` e para `raw/gdrive/<dominio>/` no Garage via `sync_gdrive_all.bat` (ou `sync_gdrive_fiscal.bat`), e consumidas nos ETLs via `s3_ensure_path()` / `s3_ensure_local()`.

---

## 5. Boas Práticas de Saídas e Segurança

- **Aditividade:** novos indicadores e tabelas devem ser gravados como novos arquivos em `DIR_OUT_AURORA/parquet/` (sem quebrar o schema dos Parquets consumidos pelos aplicativos).
- **Arquivos de auditoria:** sempre que for solicitada a criação de um arquivo de auditoria, salvá-lo na pasta `audit/` (`audit/audit_<tematica>_YYYYMMDD_HHMM.md`).
- **Credenciais e dados:** nunca commitar arquivos de dados (`.parquet`, `.rds`, `.xlsx`, `.geojson`) nem credenciais (`*.json`, `.Renviron`, `credentials.yml`).
- **Referências:** detalhes da infraestrutura S3 em `docs/planos/plano_migracao_s3_garage_etl.md` e `docs/guia_setup_garage_dev.md`.
