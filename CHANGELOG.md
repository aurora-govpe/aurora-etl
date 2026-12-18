# Changelog

Todas as mudanças relevantes deste repositório passam a ser registradas neste arquivo.

## [Não lançado] — Regionalização da Execução Orçamentária (2026-12-17 a 2026-12-18)

### Alterado
- **`etl/fiscal/etl_execucao_regionalizada.R`**:
  - **Filtros de limpeza:** exclusão de UGs fora do Executivo Estadual / encargos (`ALEPE`, `DPPE`, `ENCARGOS-SAD`, `ENCARGOS-SARE`, `ENCARGOS-SEFAZ`, `FUNAFIN`, `MPPE`, `TJPE`, `TCE`, `TCE-PE`, `TCPE`), remoção de credores de diárias/folha (`DIARIAS DE SERVIDOR`, `DIÁRIAS DE SERVIDOR`, `PESSOAL RELACIONADO EM FOLHA DE PAGAMENTO`) e exclusão da modalidade `90` com `is_credor_municipal == TRUE`.
  - **Atribuição por sede do CNPJ + ótica econômica:** `cod_ibge_municipio_repasse`/`municipio_repasse` passam a receber a localização do CNPJ em todas as modalidades não sobrescritas, e `efisco_bridge_convenio_credor.parquet` passa a exportar `cod_ibge_credor`, `municipio_credor`, `uf_credor` e `origem_estabelecimento` (`"PE"`, `"Fora de PE"`, `"Não identificado"`).
  - **Regionalizações qualificadas na modalidade `90` e De-Para por Ação:**
    - UGs hospitalares: `HAM`, `HBL`, `HGV`, `HOF`, `HR` → Recife (`2611606`); `HRA` → Caruaru (`2604106`).
    - De-Para incremental (`de_para_tricentenario_acoes.xlsx`): regionaliza subações do Hospital do Tricentenário (raiz CNPJ `10583920`) para os hospitais/UPAs reais quando `municipio_real` está preenchido (`De-Para Ação/Credor`), mantendo linhas vazias/`"-"` na regra geral e catalogando novas subações automaticamente.
    - Ação `4731-2335` (Mães de Pernambuco): rateio proporcional anual via `maes_raw.parquet` (`periodicidade == "a"`, fallback `"p"`).
    - UG `CTM`: rateio proporcional pela matriz O-D VEM (`od_municipios.parquet`, Critério A — demanda pura ponderada por `tipo_dia` `21/4/5` e alocação 50/50 Origem–Destino nos 15 municípios atendidos), com validações *fail-fast* de soma dos índices (`1.0 ± 1e-6`) e conservação do gasto total (`± 0,01`).
    - Ação `4094-0348` (Chapéu de Palha): rateio proporcional para todos os anos (`2020–2026`) via `df_pcp.parquet` (82 municípios, edição 2026 como proxy), com validações *fail-fast* (`1.0 ± 1e-6` e `± 0,01`).
  - **Controle para a aplicação:** adicionadas `is_regionalizado` (`1L`/`0L`) e `criterio_regionalizacao` em `efisco_bridge_convenio_credor.parquet`.
- **Documentação:** criado [`.antigravity/knowledge/aurora-etl_contexto_execucao_regionalizada.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_execucao_regionalizada.md) e atualizada a documentação no [`README.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/README.md).
- **Execução e QA:** pipeline executado via `R-4.4.0` (`efisco_liquidacao_convenios.parquet`: 1.366.107 linhas; `efisco_dim_credor_convenios.parquet`: 71.014 linhas; `efisco_bridge_convenio_credor.parquet`: 322.827 linhas, 0 `NA`/`Inf` em `valor_liquido_le_2`).

## [Não lançado] — Branch `feat/migracao-garage-s3` (2026-12-12 a 2026-12-13)

### Adicionado (Desenvolvimento Regional, Governança e Handoff)
- **`etl/economia/etl_economia_regional_rd.R`**: novo pipeline aditivo de economia regional por Região de Desenvolvimento (12 RDs de PE, RAIS 2015–2025 via BigQuery, CNAE 2.0 2 dígitos, IPCA base 2026, referências PE e BR), gerando `df_base_rd_setor.parquet` (26.895 linhas), `df_ql_rd.parquet` (17.930 linhas), `df_hhi_rd.parquet` (132 linhas) e `df_shift_share_rd.parquet` (50.624 linhas, janelas móveis `2a`–`5a` com identidade contábil validada).
- **`AGENTS.md`**: guia operacional consolidando regras de stack (R para ETLs, Python para RPAs), caminhos dinâmicos (`R/paths.R`), integração obrigatória com Garage S3 (`R/garage_s3.R` / `Python/garage_s3.py`), aditividade e padrão de arquivos de auditoria em `audit/`.
- **`audit/audit_desenvolvimento_regional_20261213_1142.md`**: auditoria completa de cobertura e lacunas para o diagnóstico dinâmico de Desenvolvimento Regional (Blocos A e B).
- **Contrato de Handoff (`C:\dados\aurora\json\catalogo_dados_des_reg.json` e `docs/catalogo_dados_des_reg.md`)**: catálogo v1.0.0 listando indicadores prontos/parciais utilizáveis, regras de agregação por RD, limitações metodológicas, lacunas conhecidas e backlog da v2.

### Alterado (Padronização S3 e Limpeza da Raiz)
- **Conformidade Garage S3 (`124/124` scripts R em `etl/`)**: adicionados `s3_ensure_path()` em `etl/economia/etl_economia_regional_rd.R`, blocos `# --- Garage S3 Setup ---` e `# --- Garage S3 Sync ---` em `etl/fiscal/etl_gtv_ckan.R` e `etl/fiscal/etl_cota_icms.R`.
- **Limpeza da raiz do projeto (`3dbb33a`)**: pastas residuais (`app_aurora_fiscal/`, `app_aurora_municipios/`) e arquivos soltos/temporários movidos para `_legado/`, mantendo `.RData` e `.Rhistory` na raiz e removendo `Rplots.pdf` do rastreamento Git.

## [Migração Garage S3] — Branch `feat/migracao-garage-s3` (2026-12-11)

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
