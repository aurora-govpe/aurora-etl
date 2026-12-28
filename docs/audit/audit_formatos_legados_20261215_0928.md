# Auditoria de Formatos Legados (`.rds`, `.qs`, `.csv`, `.xlsx`, `.gpkg`) — `aurora-etl`

**Data:** 2026-12-15 09:28  
**Escopo:** Varredura completa somente leitura dos **197 scripts** do repositório (`172` ativos + `25` em `_legado/`) e dos diretórios locais de dados (`C:\dados\aurora`, `C:\dados\mulungu`, `C:\dados\dados brutos\aurora`).  
**Objetivo:** Padronizar as camadas **Prata e Ouro** em `.parquet` (mantendo `.json` e `.geojson` como aceitos) e eliminar formatos fechados (`.rds`, `.qs`, etc.) também na camada **Bronze** (onde `.csv` e `.xlsx` permanecem aceitos).

---

## 1. Panorama Geral em Disco

| Camada / Diretório | Formatos fechados em disco | Outros não-Parquet/JSON/GeoJSON |
|---|---|---|
| **Ouro Aurora** (`C:\dados\aurora`) | **37 `.rds`** (324,84 MB) — destaque: `df_indicadores_final.rds` (123,07 MB) e `df_indicadores_empilhados.rds` (118,63 MB) | **8 `.xlsx`** (0,44 MB), **1 `.csv`** (1,31 MB), 6 `.sqlite` (bancos de app), `.yml`/`.txt`/`.jar` |
| **Ouro Mulungu** (`C:\dados\mulungu`) | **13 `.rds`** (27,70 MB) + **3 `.qs`** (0,35 MB) | 1 `.yml` |
| **Bronze / Prata** (`C:\dados\dados brutos\aurora`) | **270 `.rds`** (297,90 MB — sendo ~185 caches em `cnefe_h3_cache/res_8/`) | `.csv` (574) e `.xlsx` (151) — aceitos na Bronze |

---

## 2. Camada Ouro / Prata — Scripts gerando `.rds` ou `.qs`

### 2.1 Já fazem dupla escrita (`.parquet`/`.json`/`.geojson` + `.rds`/`.qs`)

| Script | `ETL_AUTO.R` | Formatos fora do padrão gravados |
|---|---|---|
| `etl/etl_05_iniciativas_join.R` | `diario` | `.rds` (`iniciativas.rds`, `shared_iniciativas.rds`, `secretarias_unidades.rds`, `geometrias_obras.rds`) + `.xlsx` (`iniciativas_resumo.xlsx`) + `.rds` na Bronze (`maes_raw.rds`) |
| `etl/fiscal/etl_emendas.R` | `diario` | `.rds` (`dados_emendas.rds`, `dados_emendas_atual.rds`) |
| `etl/fiscal/etl_op_cred.R` | `diario` | `.rds` (`rds/dados_op_cred.rds` + backup `.rds`) |
| `etl/etl_cozinhas.R` | `semanal` | `.rds` (`df_cozinhas.rds`) |
| `etl/municipios/etl_vulnerabilidade_social.R` | `semanal` | `.rds` + `.csv` em `DIR_OUT_AURORA` (`indicador_cad_pessoas_pe`, `indicador_agua_pe`, `indicador_esgoto_pe`) |
| `etl/etl_pac.R` | `mensal` | `.rds` (`dados_pac.rds`) |
| `etl/municipios/etl_caracter_mun.R` | `mensal` | `.rds` (`df_indicadores_empilhados.rds`, `df_indicadores_final.rds`) |
| `etl/municipios/etl_ficha_municipal.R` | `mensal` | `.rds` (`ficha_municipal.rds` em Ouro e Bronze) |
| `etl/municipios/etl_indicadores_ufs.R` | `mensal` | `.rds` (`df_indicadores_ufs.rds`) |
| `etl/municipios/etl_indicadores_regioes_pe.R` | `mensal` | `.rds` (`df_indicadores_rd_empilhados.rds`, `df_indicadores_rd_final.rds`) |
| `etl/municipios/etl_mvi_cvp_muni.R` | `mensal` | `.rds` + `.xlsx` (`df_mvi_cvp_municipios`, `df_mvi_cvp_pe` em Ouro e Bronze) |
| `etl/etl_PCP.R` | `bimestral` | `.rds` (`df_pcp.rds` em Ouro e cache) + `.xlsx` |
| `etl/fiscal/etl_rreo_mun_pe.R` | `bimestral` | `.rds` + `.csv` (`base_painel_mun`, `populacao_mun`) + cache `raw_siconfi_cache_mun.rds` |
| `etl/fiscal/etl_rreo_ufs.R` | `bimestral` | `.rds` + `.csv` (`base_painel`) + cache `raw_siconfi_cache.rds` |
| `etl/municipios/etl_demografia_pe.R` | `anual` | `.rds` + `.xlsx` (`dados_populacao_mun_pe`, `dados_area_mun_pe`, `df_demografia_pe` em Ouro e Bronze) |
| `etl/municipios/etl_urbanizacao.R` | `anual` | `.rds` + `.xlsx` (`dados_urbanizacao_mun_pe` em Ouro) |
| `etl/regic/etl_mapa_rede_regic.R` | `anual` | `.rds` (`rede_regic_municipios.rds`) |
| `etl/licitacoes/etl_licitacoes.R` | fora | `.rds` (`dados_licitacoes.rds`, `dados_lotes_itens.rds`, `dados_pncp.rds`, `dados_item_pncp.rds`, `dados_carga.rds` + cache) |
| `etl/fiscal/etl_execucao_IGPE.R` e `etl_execucao_bdpe_IGPE.R` | comentados | `.rds` (`execucao_bdpe*.rds`, `orcamento_bdpe*.rds`) |
| `etl/fiscal/etl_efisco_bdpe.R` | fora | 9 `.qs` (`app_contratos/data/`) + 6 `.rds` + `.csv` |
| `etl/municipios/etl_etes_municipios.R` | fora | `.rds` + `.xlsx` (`df_indicadores_caracterizacao_wide.rds`, `indicadores_municipais_caracterizacao.xlsx`) |
| `etl/mulungu/1_notion.R`, `2_diario.R`, `5_enriquecimento.R` | comentado | 13 `.rds` em `DIR_MULUNGU`, 3 `.rds` em `DIR_OUT_AURORA`, 1 `.qs`, vários `.rds` em `DIR_RAW_MULUNGU` |

### 2.2 Geram somente `.rds` / `.qs` (sem `.parquet`/`.json`)

- `etl/fiscal/etl_predicoes_ufs_coleta.R` (`bimestral`) — `raw_predicoes_ufs.rds`
- `etl/fiscal/etl_predicoes_ufs_modelos.R` (`bimestral`) — `predicoes_modelos_ufs.rds`
- `etl/fiscal/etl_convenios_receita.R` — `df_convenios_receita.rds`
- `etl/fiscal/etl_liquidacao.R` — `.rds` + `.qs`
- `etl/mulungu/3_plug.R`, `4_efisco.R` — `.rds` em `DIR_RAW_MULUNGU` e `DIR_MULUNGU`
- `etl/etl_ANATEL.R`, `etl/etl_ANP.R`, `etl/etl_educacao_escolas.R`, `etl/etl_mapa_periferias.R`
- `etl/municipios/etl_estiagem_agricola_lspa.R` (duplicado de `economia/`)

---

## 3. Camada Ouro / Prata — Outros formatos (`.csv`, `.xlsx`, `.gpkg`)

- `Python/etl_reforma_tributaria_pptx.py` — Prata (`efisco/prata/`): apenas `.xlsx` + 6 `.csv`
- `etl/demografia/etl_setores.R` — 3 `.gpkg`
- `etl/licitacoes/etl_atas.R` — 2 `.csv` em `DIR_OUT_AURORA` (sem Parquet)
- `etl/educacao/etl_etes_municipios.R` (`anual`) — apenas `.xlsx` em `DIR_OUT_AURORA/educacao/`
- `etl/economia/etl_agricultura_sidra.R` (`anual`) e `etl_pam_ibge.R` — apenas `.xlsx`
- `etl/municipios/etl_resultados_agua_residuos.R` — apenas `.csv` temporário
- `etl/regic/regic_main.R` (`anual`) — `.csv` em `pasta_destino` (já grava `.parquet` na Ouro)
- `etl/obras/etl_obras_obraspe.R`, `etl_obraspe_efisco_linkage.R` — `.xlsx` de revisão além do `.parquet`
- `etl/fiscal/etl_cota_icms.R`, `etl/municipios/etl_indicadores_ibge_sidra.R`, `etl_movimentacoes_passageiros.R`, `atualizar_gestores_brasilapi.R`, `gerar_excecoes_gestores_pe.R` — saídas `.xlsx`

---

## 4. Camada Bronze / Intermediária — `.rds` a eliminar

- **Economia (12 scripts):** `etl_caged.R`, `etl_comex_ncm.R` (grava `list()`), `etl_estban_credito.R`, `etl_pix.R`, `etl_pim.R`, `etl_pmc.R`, `etl_estiagem_agricola_lspa.R`, `etl_aquicultura.R`, `etl_pam.R`, `etl_ppm.R`, `etl_credito_rural.R`, `etl_bolsa_familia.R`, `etl_pnad_continua.R` (grava `list()`).
- **Cidadania (2 scripts):** `etl_bolsa_familia_beneficios.R`, `etl_cadunico_familias_renda.R`.
- **Mapas / Municípios (2 scripts):** `etl_renda_h3_cnefe.R` (~185 caches `.rds`), `atualizar_gestores_brasilapi.R`.

---

## 5. Dependências de Leitura (31 scripts ativos lendo `.rds`/`.qs`)

- **Objetos `sf` em `.rds`:** `etl_00_iniciativas_global.R`, `etl_05_iniciativas_join.R`, `etl_PCP.R`, `etl_cozinhas.R`, `etl_reverso_mapa.R`, `etl_demografia_pe.R`, `etl_matriz_desenvolvimento_regional.R`, `etl_indicadores_complementares_rd.R`, `etl/mulungu/5_enriquecimento.R`.
- **Tabelas intermediárias:** `df_demografia_pe.rds` (`etl_05_iniciativas_join.R`, `etl_emendas.R`), `base_mulungu_aurora.rds` (`etl_05_iniciativas_join.R`), `iniciativas.rds` (`etl_convenios_despesa.R`), `dados_op_cred.rds` (`etl_execucao_IGPE.R`, `etl_execucao_bdpe_IGPE.R`), `raw_predicoes_ufs.rds` / `predicoes_modelos_ufs.rds`, `lista_muni_pe.rds`, `ed_PE_censo_2024.qs`, `liquidacao_23_24.qs`.
- **Conversores legados:** `etl/fiscal/etl_converter_rds_para_json.R`, `etl/licitacoes/etl_converter_rds_para_json.R`, `etl/municipios/etl_converter_rds_para_parquet.R`.

---

## 6. Plano de Ondas de Migração

1. **Onda 1 (Ganho rápido — dupla escrita sem risco):** remover `write_rds`/`saveRDS` redundantes nos scripts de `etl/economia/*`, `etl/cidadania/*`, `etl_caracter_mun.R`, `etl_indicadores_ufs.R`, `etl_indicadores_regioes_pe.R`, `etl_ficha_municipal.R`, `etl_demografia_pe.R`, `etl_mvi_cvp_muni.R`, `etl_urbanizacao.R`, `etl_vulnerabilidade_social.R`, `etl_pac.R`, `etl_cozinhas.R` (atualizando antes os `readRDS` que apontam para `.rds` já existentes em `.parquet`).
2. **Onda 2 (Fiscal & Licitações):** migrar `etl_rreo_*`, `etl_emendas.R`, `etl_op_cred.R`, `etl_predicoes_ufs_*`, `etl_licitacoes.R`, `etl_atas.R` e `etl_efisco_bdpe.R`.
3. **Onda 3 (Mulungu & Espaciais `sf`):** migrar `etl/mulungu/1..5` (`.rds`/`.qs` → `.parquet`/`.geojson`) e padronizar `*_sf.rds` e `.gpkg` para `.geojson`/GeoParquet.
