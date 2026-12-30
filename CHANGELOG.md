# Changelog

Todas as mudanças relevantes deste repositório passam a ser registradas neste arquivo.

## [Não lançado] — Frente Obras, Habitação, Censo 2022 e Painel H3 res 8 (`etl/obras/`) (2026-12-26 a 2026-12-29)

### Adicionado
- **6 pipelines/helpers em `etl/obras/`** (UTF-8 sem BOM, `R/paths.R`, `R/garage_s3.R`, `mmap = FALSE`, chaves `ibge6`/`ibge7` como caractere, *fail-fast*):
  - `etl/obras/_geo_helpers.R`: decodificador OLC (Plus Code completo/curto), `geocode_enderecos_brverse()` (`enderecobr 0.5.0` + `geocodebr 0.6.2`), `geocode_ceps_brverse()`, `fetch_realestatebr_parquet()` (contorno *Local-First* para trava `duckdb >= 1.5.5`), `load_pe_municipios_ref()`, `haversine_km()`.
  - `etl/obras/etl_cno_pe.R`: `df_cno_pe.parquet` (53.935 × 50, PK `cno`, 185 munis, 100% `lat`/`lng`, 98,4% sub-mun.), `df_cno_areas_pe.parquet` (58.908 × 7) e `df_cno_cnaes_pe.parquet` (63.969 × 3).
  - `etl/obras/etl_mcmv_pe.R`: `df_mcmv_projects_pe.parquet` (1.005 × 40, 98,2% `lat`/`lng`, 50,8% sub-mun.), `df_mcmv_financing_summary_pe.parquet` (2.148 × 28, 179 munis) e `df_mcmv_financing_pe.parquet` (260.263 × 40, 179 munis).
  - `etl/obras/etl_obrasgov_pe.R`: `df_obrasgov_pe.parquet` (6.689 × 66, PK `id_projeto_investimento`, 185 munis, 99,9% `lat`/`lng`, cache `.rds` e retry por página contra `HTTP 502`), `df_obrasgov_execucao_pe.parquet` (3.883 × 10) e `df_obrasgov_empenhos_pe.parquet` (4.427 × 28).
  - `etl/obras/etl_perpart_pe.R`: `df_perpart_pe.parquet` (2.952 × 30, lendo `gdrive/iniciativas/perpart.xlsx` aba `BASE ANA_NT`; 267 com município, 48 sub-municipais).
  - `etl/obras/etl_censo2022_qualidade_habitacao_pe.R`: `df_censo2022_qualidade_hab_setor_pe.parquet` (19.578 × 48, PK `code_tract`, 185 munis) e `df_censo2022_qualidade_hab_mun_pe.parquet` (185 × 29, PK `ibge7`) com códigos oficiais de `2022_dictionary_tracts.xlsx` (`domicilio01`/`domicilio02`) e `indice_precariedade_hab`.
  - `etl/obras/etl_painel_h3_res8_pe.R`: `df_painel_obras_h3_res8_pe.parquet` (114.336 × 72, PK `id_hex`, 185 munis) unindo colunas independentes por fonte (sem soma entre sobrepostas), 3 quintis populacionais de renda (`quintil_pe`, `quintil_rd`, `quintil_mun`), `flag_fcu` (FCUs 2022 + não setorizadas + Censo 2022), `flag_rural`, precariedade viária (`malha_precariedade_PE.parquet`), Censo 2022 domiciliar, infraestrutura (`escolas_pe`, `hospitais_sus_pe`, `compesa_sistemas`) e `flag_descompasso_rd_q12`.
- **Aplicativo explorador externo (somente leitura):** `C:\Users\hugo.vasconcelos\Documents\projetos\ferramentas\exploradores\explorador_obras_hab\` (Streamlit: Visão Geral, Explorar Tabela, Perfil de Coluna com 5 números de Tukey/moda, Mapa Rápido e Censo 2022 & Painel H3).
- **Documentação:** criado [`.antigravity/knowledge/aurora-etl_contexto_obras_habitacao_h3.md`](file:///c:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_obras_habitacao_h3.md) e adicionada seção `## 7. Backlog` no `README.md` (GTFS Grande Recife Consórcio).

### Validação
- Todos os 6 ETLs executados com código `0`, gerando 13 Parquets íntegros em `C:/dados/aurora/parquet/` (e presentes em `aurora_municipios/data/parquet/`), sem `list-columns` nem geometrias `sf`.
- QA pós-ETL confirmado: PKs únicas (`cno`, `id_projeto_investimento`, `code_tract`, `ibge7`, `id_hex`), 185/185 municípios nas bases estaduais, remoção de 1.698 pontos empilhados no centro de Recife (`ObrasGov`) e winsorização de área (`CNO`, outlier bruto de 187 km²).
- Sintaxe e catálogo (`OK: 13 / 13`) validados no explorador Streamlit.
- *Pendente:* sync com Garage S3 (túnel SSH porta `3900` estava offline durante a geração) e registro em `etl/ETL_AUTO.R`.

## [Não lançado] — Operações de Crédito (`etl_op_cred_acompanhamento.R`) e Correção Histórica em `etl_execucao_bdpe.R` (2026-12-21)

### Adicionado
- **`etl/fiscal/etl_op_cred_acompanhamento.R`**: novo pipeline (registrado em `etl/ETL_AUTO.R` na fila `diario`) que consome os Parquets espelhados da pasta do Google Drive `1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L` e grava na Camada Gold (`DIR_OUT_AURORA/parquet/`) e Garage S3:
  - `acompanhamento_operacoes.parquet` (13 linhas, 18 colunas);
  - `acompanhamento_secretarias.parquet` (2.245 linhas, 11 colunas, exercícios `2023`–`2026`);
  - `dados_op_cred.parquet` (13 linhas, 20 colunas em schema de compatibilidade legado, gravado também em `DIR_RAW_AURORA/efisco/parquet/`).
- **Documentação:** criado [`.antigravity/knowledge/aurora-etl_contexto_fiscal_op_credito.md`](file:///c:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_fiscal_op_credito.md) com mapeamento de consumidores (`aurora_fiscal`, `aurora_orcamento`), regras contábeis (`liquidado` vs. `liquidado_compet` vs. razão) e cobertura (`35` fontes `0754*` vs. `13` prioritárias).

### Alterado
- **`R/sync_gdrive_fiscal.R` e `R/sync_gdrive_all.R`**: adicionado espelhamento da pasta `1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L` via `rclone` para `gdrive/fiscal/op_cred_acompanhamento/` e `raw/gdrive/fiscal/op_cred_acompanhamento/`.
- **`etl/fiscal/etl_op_cred.R`**: movido para `_legado/fiscal/etl_op_cred.R` e substituído em `etl/ETL_AUTO.R` por `fiscal/etl_op_cred_acompanhamento.R`.
- **`etl/fiscal/etl_execucao_bdpe.R`**:
  - `is_op_cred` alterado para capturar todas as fontes `^754` após remoção de zeros à esquerda (ampliando de 13 para 35 fontes `0754*`).
  - Substituído `filter(mes != 99)` por `mutate(mes = ifelse(mes == 99, 1, mes))` em `execucao_base_filtrada`, preservando `dotacao_autorizada` e `empenhado` dos anos históricos (`2015`–`2025`).

### Validação
- `sync_gdrive_fiscal.bat --no-pause`, `etl/fiscal/etl_op_cred_acompanhamento.R` e `etl/fiscal/etl_execucao_bdpe.R` executados com sucesso (código `0`).
- Totais validados em `execucao_bdpe.parquet` (`is_op_cred == TRUE`, 35 fontes): Dotação Aut. R\$ 16,57 bi ≥ Empenhado R\$ 11,26 bi ≥ Liquidado R\$ 10,13 bi ≥ Pago R\$ 9,74 bi (`liquidado_compet` = R\$ 8,03 bi).
- Cópias locais de `execucao_bdpe.parquet` e `dados_op_cred.parquet` sincronizadas em `aurora_fiscal/data/parquet/`.

## [Não lançado] — Sincronização Documental dos ETLs de Produção em `etl/economia/` (2026-12-22)

### Alterado
- **Cabeçalhos e comentários técnicos (`etl/economia/`):** atualizados os comentários de camada prata (`.parquet` em `DIR_RAW_AURORA/economia/`, sem referência a `.rds` ou às antigas pastas `agricultura/` e `industrias/`) em `etl_pam.R`, `etl_ppm.R`, `etl_aquicultura.R` (incluindo códigos SIDRA reais `v/215,4146` e `c654/all`) e `etl_pim.R`. Nenhuma lógica de extração, filtro ou schema foi alterada.
- **`ref/inventario_etls_aurora.csv`:** atualizadas as colunas `Origem` e `Destino` das 5 linhas correspondentes para refletir os Parquets ouro efetivamente gerados (`pam_agricultura.parquet`, `ppm_pecuaria.parquet`, `ppm_aquicultura.parquet`, `credito_rural_sicor.parquet` e `pim_producao_industrial.parquet`).
- **Documentação:** criado [`.antigravity/knowledge/aurora-etl_contexto_economia.md`](file:///c:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_economia.md) registrando fontes, schemas, chaves, granularidades e pendências dos pipelines de produção (PAM, PPM, Aquicultura, Crédito Rural SICOR v2 e PIM-PF).
- **Orquestração e robustez (*fail-fast*):**
  - `etl/ETL_AUTO.R`: ativado `'economia/etl_credito_rural.R'` na fila `mensal`.
  - `etl/economia/etl_pam.R`, `etl_ppm.R` e `etl_aquicultura.R`: adicionados `req_retry(max_tries = 3)`, `req_timeout(60)` e travas `stop()` para resposta vazia e `nrow == 0` na camada ouro; removido `source("R/paths.R")` duplicado.
  - `etl/economia/etl_credito_rural.R`: ajustada validação de virada de ano (permite prosseguir com anos fechados via `warning()` caso `ano_corrente` ainda não tenha publicação/cache, mantendo *fail-fast* para anos fechados); removido `source("R/paths.R")` duplicado.
  - `etl/economia/etl_pim.R`: trocado `warning()` por `stop()` em retorno vazio, adicionada trava `nrow == 0` na camada ouro, corrigido `!is.null(col_atividade_*)` para `!is.na(col_atividade_*)` e removido `source("R/paths.R")` duplicado.

### Validação
- Conferência somente leitura do código-fonte dos 5 scripts (nenhum grava `.rds`), de `etl/ETL_AUTO.R` e de `ref/inventario_etls_aurora.csv`. Contagem de linhas/cobertura em disco em `C:\dados\aurora\parquet\` pendente de execução em terminal fora desta sessão (erro de sandbox `CreateProcessSecurityEnvironment`).

## [Não lançado] — Extrator Consolidado de Cadernos e Notas de Estiagem (2026-11-15; destilado em 2026-12-22)

### Adicionado
- **`etl/rpa/extrator_cadernos.py`**: novo extrator Python consolidado para 4 PDFs da frente de Estiagem/Recursos Hídricos (COMPESA, APAC, IPA Recursos Hídricos e IPA/SEPLAG Carro-Pipa), incorporando as 6 correções aprendidas com o Ground Truth v2 (`compesa_caderno_tecnico_abastecimento_pe_v2.xlsx`).
- **Saída (`C:\dados\dados brutos\aurora\estiagem\prata\consolidado_cadernos_estiagem_pe.xlsx`)**: 6 abas (`COMPESA - Abastecimento`: 185×38; `APAC - Reservatórios`: 87×18; `IPA - Ações Recursos Hídricos`: 87×8; `IPA - Carro Pipa Planejamento`: 3×4; `IPA - Kits Irrigação Detalhe`: 31×3; `IPA - Cronograma Carro Pipa`: 5×3).
- **Documentação:** criado [`.antigravity/knowledge/aurora-etl_contexto_extrator_cadernos_estiagem.md`](file:///c:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_extrator_cadernos_estiagem.md) com regras de Ground Truth v2, diferenças de layout dos PDFs 2–4, divergências de reconciliação (barreiros 474 vs. 475, poços 635 vs. 619, kits 90 vs. 109) e pendências de migração para `garage_s3.py`.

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
- **Correções de orquestração e caminhos (`ETL_AUTO.R` / `main`):**
  - `rpa/fiscal/rpa_emendas.py`: leitura de `credentials.yml` e gravação em `efisco/` migradas de `PROJECT_ROOT/data` para `AURORA_RAW_DIR`.
  - `etl/municipios/etl_vulnerabilidade_social.R`: corrigida leitura da pasta `cadunico/` de `DIR_OUT_AURORA` para `DIR_RAW_AURORA`.
  - `etl/etl_05_iniciativas_join.R`: `pe_sf` normalizado com `janitor::clean_names()` e `any_of("pop_2026")` para compatibilidade com `df_demografia_pe.geojson`.

## [Não lançado] — Branch `feat/migracao-garage-s3` (2026-12-12 a 2026-12-14)

### Adicionado (Desenvolvimento Regional, Governança, Skills e Handoff)
- **`etl/economia/etl_economia_regional_rd.R`**: novo pipeline aditivo de economia regional por Região de Desenvolvimento (12 RDs de PE, RAIS 2015–2025 via BigQuery, CNAE 2.0 2 dígitos, IPCA base 2026, referências PE e BR), gerando `df_base_rd_setor.parquet` (26.895 linhas), `df_ql_rd.parquet` (17.930 linhas), `df_hhi_rd.parquet` (132 linhas) e `df_shift_share_rd.parquet` (50.624 linhas, janelas móveis `2a`–`5a` com identidade contábil validada).
- **`.agents/skills/` (`auditoria-dados` e `mapeamento-dados-nt`)**: criadas as skills de auditoria técnica somente leitura (`docs/audit/audit_<tematica>_YYYYMMDD_HHMM.md`) e de mapeamento de dados para redação das Notas Técnicas (`docs/refs/Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx`).
- **`AGENTS.md` e `README.md`**: guia operacional consolidando regras de stack (R para ETLs, Python para RPAs), caminhos dinâmicos (`R/paths.R`), integração obrigatória com Garage S3 (`R/garage_s3.R` / `Python/garage_s3.py`), aditividade, skills do projeto e padrão de auditorias em `docs/audit/`.
- **Auditorias em `docs/audit/`**:
  - `docs/audit/audit_desenvolvimento_regional_20261213_1142.md`: cobertura e lacunas para o diagnóstico dinâmico de Desenvolvimento Regional (Blocos A e B).
  - `docs/audit/audit_nts_ppa_20261214_0735.md`: inventário das 19 peças HTML existentes em `aurora_apresentacoes_nts/htmls` e cobertura de dados das 42 NTs da matriz do Seminário/PPA.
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
