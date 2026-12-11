# Changelog

Todas as mudanças relevantes deste repositório passam a ser registradas neste arquivo.

## [Não lançado] — Branch `feat/migracao-garage-s3` (2026-12-11)

### Adicionado
- **`Python/garage_s3.py`**: módulo zero-dependências (stdlib + SigV4 + túnel SSH automático + leitura automática do `.Renviron` + `allow_offline = TRUE` + `enable_auto_sync()`) para integrar scripts Python ao Garage S3.
- **`R/sync_gdrive_all.R` e `sync_gdrive_all.bat`**: automação unificada via `rclone` + Garage cobrindo todas as entradas do Google Drive (`fiscal`, `iniciativas`, `municipios`, `saude`, `conectividade`, `regic` e `seguranca`).
- **`R/garage_s3.R`**: módulo completo de integração *Local-First* com o Garage (S3) via túnel SSH automático (`with_garage_tunnel`, `garage_s3`, `s3_list`, `s3_head`, `s3_get_file`, `s3_put_file` com *multipart upload* > 50 MB, `s3_delete`, `local_to_s3_key`, `s3_apply_shadow_prefix`, `s3_ensure_local`, `s3_sync_up`, `s3_is_mapped_path`, `s3_ensure_path`, `s3_ensure_shapefile`, `s3_sync_path` e `s3_sync_recent`).
- **Modo offline resiliente (`allow_offline = TRUE`)**: `with_garage_tunnel()`, `s3_ensure_local()` e `s3_sync_up()` emitem `warning()` e permitem que o ETL prossiga usando apenas os arquivos locais quando o Garage/SSH/VPN estiver inacessível.
- **Correção de locale PT-BR no Windows**: `s3_head()` força temporariamente `LC_TIME = "C"` ao chamar `paws.storage::s3()$head_object()` para evitar `LastModified = NA`.
- **`R/sync_gdrive_fiscal.R` e `sync_gdrive_fiscal.bat`**: automação via `rclone` + Garage para espelhar as 6 planilhas de `fiscal` do Google Drive para `C:\dados\dados brutos\gdrive\fiscal\` e `raw/gdrive/fiscal/` (com suporte a `--no-pause` para agendamento).
- **Documentação**:
  - [`docs/guia_setup_garage_dev.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/docs/guia_setup_garage_dev.md): guia passo a passo para configuração em máquinas de outros(as) desenvolvedores(as).
  - [`docs/planos/plano_migracao_s3_garage_etl.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/docs/planos/plano_migracao_s3_garage_etl.md): plano técnico da migração.
  - Atualização do [`README.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/README.md) com arquitetura Garage S3, variáveis `.Renviron`, fluxo `rclone` e pendências abertas.

### Alterado
- **Credencial Google (36+ scripts, commit `1e33696`)**: atualização de `r-sheets-hugo-0788cc358cb5.json` para `r-sheets-hugo-5cbf046d3e22.json`.
- **Migração completa dos ETLs em R (`123` scripts em `etl/`)**:
  - **`etl/fiscal/`** (`5358f8d`, `356dae4`, `478bb70`, `ff42a59`): todos os scripts (ativos, com Drive/Sheets e legados) integrados ao padrão `paths.R` + `R/garage_s3.R`.
  - **Domínios locais e `etl/economia/`** (`71b307c`, 47 scripts): `agua`, `cidadania`, `compesa`, `demografia`, `economia`, `educacao`, `energia`, `mapas`, `meio ambiente`, `mulungu`, `rais`, `seguranca`, `target`.
  - **Raiz `etl/`** (`d14630f`, `ff42a59`, 19 scripts): migração dos scripts da raiz e espelhamento de 10 fontes do Drive em `raw/gdrive/iniciativas/` (`secult.xlsx`, `convenios_educacao.xlsx`, `onibus_escolar.xlsx`, `sepe.xlsx`, `cehab.xlsx`, `seduh.xlsx`, `perpart.xlsx`, `seduh_sehab.xlsx`, `pac.xlsx`, `dic_sidra.xlsx`).
  - **Demais domínios setoriais** (`d017322`, 28 scripts): `conectividade`, `licitacoes`, `municipios`, `regic` e `saude`, incluindo substituição das leituras diretas do Google Drive por `s3_ensure_path()` + espelhamento `rclone` em `raw/gdrive/<dominio>/`.
  - **`etl/obras/`** (`ff42a59`, 2 scripts): `etl_obras_obraspe.R` e `etl_obraspe_efisco_linkage.R` integrados ao `R/garage_s3.R`.
  - **Scripts Python (`etl/*.py` e `rpa/**/*.py`, 23 scripts)**: `etl/consolidar_compesa_geojson.py`, `etl/economia/etl_empresas.py`, `etl/etl_apac.py`, `etl/generate_estradas_json.py` e todos os **19** scripts em `rpa/` integrados ao `Python/garage_s3.py` (`enable_auto_sync()`).
- **Segurança (`.gitignore`, `f98c7f1`)**: adicionados `.Renviron`, `rclone.conf` e `config.yml` às regras ignoradas pelo Git.
