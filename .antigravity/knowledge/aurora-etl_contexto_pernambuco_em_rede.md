# Contexto Técnico — Pernambuco em Rede & Qualificação Multissetorial (`aurora-etl`)

Memória técnica das bases Gold geradas nas Fases 1–4 para uso pelo **Agente de Planejamento** (diagnósticos territoriais, NTs, PPA) e pelo **Agente de Aplicações** (painéis Go/Web, APIs e mapas). Todas as saídas residem em `DIR_OUT_AURORA/parquet/` (e `geojson/`), sincronizadas no Garage S3 e registradas em `etl/ETL_AUTO.R` (`mensal` e `anual`).

---

## 1. Regras de Compatibilidade e Chaves

- **Chaves territoriais:** `ibge7` (7 dígitos, caractere) e `ibge6` (6 dígitos, caractere) em todas as tabelas municipais (`185` municípios, incluindo Fernando de Noronha com flag `noronha = TRUE` e `NA` em rotas rodoviárias).
- **Regionalizações oficiais:** `regic_redes_particao_pe.parquet` e `painel_redes_municipios_pe.parquet` trazem as colunas canônicas da tabela mestra `df_demografia_pe.parquet` (`regiao_de_desenvolvimento`, `regiao_de_saude`, `gerencia_regional_de_educacao`, `regiao_fiscal_aurora`, `macrorregiao_aurora`, `hierarquia_regic_aurora`), além de `dro`, `reg_imediata_ibge` e `reg_intermediaria_ibge`.
- **População (`pop_2022` vs. `pop_2026_aurora`):** as taxas do *Pernambuco em Rede* (leitos/mil, ICSAP/10k, matrículas/10k, PIB/hab.) usam **Censo 2022 (`pop_2022 = 9.058.931`)** para aderência à CONDEPE/FIDEM; `pop_2026_aurora` (`9.583.176`) é mantida em paralelo para compatibilidade com os apps Aurora.

---

## 2. Catálogo de Saídas Gold (`DIR_OUT_AURORA/`)

### A. Núcleo Territorial, Redes e Acessibilidade (`etl/regic/etl_redes_urbanas_pe.R` & `etl/demografia/etl_censo_genero_domicilios.R`)
| Arquivo | Grão / Linhas | Uso principal |
|---|---:|---|
| `parquet/regic_redes_particao_pe.parquet` | 185 × 47 | Partição REGIC 2018 (`rede_imediata`, `rede_regional`, `rede_2011`), hierarquia 2007/2018, `cgt`/`ia`, PIB 2010/2023, regionalizações e distância a centro 3+. |
| `parquet/regic_redes_tematicas_pe.parquet` | 1.480 × 9 | 8 redes temáticas (`comercio`, `saude_bm`, `saude_alta`, `ensino`, `cultura`, `aeroporto`, `jornais`, `transporte`) × 185 municípios com destino e `dist_destino_km`. |
| `parquet/regic_redes_resumo_pe.parquet` | 20 × 9 | Síntese das 20 redes imediatas de PE (membros 2018 vs. 2011, km médio). |
| `parquet/regic_aderencia_divisoes_pe.parquet` | 702 × 9 | Matriz par a par entre 27 divisões territoriais (`pct_municipios_match`, `pct_populacao_match`). |
| `parquet/regic_fluxos_gestao_territorio_pe.parquet` | 5.494 × 9 | Fluxos IBGE Gestão do Território 2024 (`gestao_empresarial` e `gestao_publica` em 9 órgãos). |
| `parquet/regic_alcance_polos_pe.parquet` | 28 × 4 | População alcançada em raios rodoviários de 50, 100 e 150 km. |
| `parquet/regic_redes_2011_composicao_pe.parquet` | 185 × 5 | Composição histórica das redes 2011 (CONDEPE/FIDEM). |
| `parquet/df_censo2022_genero_domicilios_pe.parquet` | 185 × 10 | Sexo (SIDRA 9514: 52,3% mulheres) e domicílios com responsável mulher (SIDRA 9880: 53,87%). |

### B. Saúde: Fluxos Reais SUS, ICSAP e Oferta Hospitalar (`etl/saude/etl_sih_fluxos_pe.R` & `etl_cnes_oferta_pe.R`)
| Arquivo | Grão / Linhas | Uso principal |
|---|---:|---|
| `parquet/saude_sih_fluxos_od_pe.parquet` | 8.771 × 9 | Matriz origem (`ibge6_res`) × destino (`ibge6_mov`) SIH/SUS 2025 (PE + 5 UFs limítrofes), por `complexidade` (`media`/`alta`), `is_parto`, `parto_alto_risco` e `valor_total_reais`. |
| `parquet/saude_icsap_mun_pe.parquet` | 185 × 22 | Total de internações (`661.512`), fora de PE (`8.081`), partos (`78.308`), alto risco (`22.830`), ICSAP (`118.609`, Portaria SAS/MS 221/2008), `% ICSAP` e `taxa_icsap_10k`. |
| `parquet/saude_sih_condepe_ref_pe.parquet` | 368 × 10 | Tempos médios de deslocamento (`tempo_medio_min`, `tempo_fora_min`) e retenção por município e complexidade (CONDEPE/FIDEM). |
| `parquet/saude_cnes_estabelecimentos_pe.parquet` | 344 × 17 | Hospitais com leitos SUS em PE (CNES 2026-09), UTI/UCI, equipamentos e `grupos_alta_complexidade` (10 linhas). |
| `parquet/saude_cnes_habilitacoes_pe.parquet` | 193 × 2 | Relação CNES × grupo de alta complexidade (`onco`, `cardio`, `neuro`, `trauma`, `nefro`, `utia/p/n`, `transp`, `queim`). |
| `parquet/saude_cnes_leitos_mun_pe.parquet` | 185 × 14 | Oferta municipal agregada (`17.922` leitos SUS, `1.619` UTI SUS, `leitos_sus_por_mil`). |
| `geojson/hospitais_sus_pe.geojson` | 344 pontos | Camada espacial georreferenciada dos hospitais SUS para mapas web. |

### C. Qualificação Multissetorial & Painel Consolidado (Fases 3 e 4)
| Arquivo | Grão / Linhas | Uso principal |
|---|---:|---|
| `parquet/economia_rede_matriz_filial_pe.parquet` | 2.615 × 11 | Rede corporativa real (`CNPJ raiz`: Matriz `0001` → Filiais), com nº de filiais, grupos econômicos e capital. |
| `parquet/economia_perfil_mun_redes_pe.parquet` | 185 × 27 | Empresas ativas/MEI (`df_empresas_resumo_municipal`), saldo CAGED, vínculos/massa salarial RAIS, PIB 2023 e crédito rural. |
| `parquet/economia_perfil_redes_pe.parquet` | 25 × 16 | Síntese econômica por rede imediata (`empresas_por_mil_hab`, `pib_per_capita_2023`, `rais_salario_medio`). |
| `parquet/educacao_basica_mun_redes_pe.parquet` | 185 × 11 | IDEB 5º e 9º anos por município, rede urbana e GRE. |
| `parquet/educacao_basica_redes_pe.parquet` | 25 × 8 | IDEB médio e ponderado por rede imediata + `n_gres_atendidas`. |
| `parquet/educacao_superior_mun_redes_pe.parquet` | 185 × 31 | Censo Superior 2024: cursos, vagas, ingressantes, matrículas (`371.775`), concluintes (presencial vs. EAD; pública vs. privada), IES e docentes. |
| `parquet/educacao_superior_redes_pe.parquet` | 25 × 16 | Agregado por rede imediata (`mat_pres_por_10k`, `pct_presencial`, `pct_publica`). |
| `parquet/educacao_superior_areas_redes_pe.parquet` | 337 × 6 | Áreas gerais Cine/OCDE (`NO_CINE_AREA_GERAL`) × modalidade por rede. |
| `parquet/infraestrutura_mun_redes_pe.parquet` | 185 × 14 | Flag `isolado_60km`, IBC Anatel, `% água` e `% esgoto` na rede. |
| `parquet/infraestrutura_redes_pe.parquet` | 25 × 9 | População isolada (>60 km), conectividade digital e saneamento ponderados por rede. |
| `parquet/painel_redes_municipios_pe.parquet` | 185 × 90 | **Tabela mestra municipal unificada** (Fases 1–3). |
| `parquet/painel_redes_imediata_pe.parquet` | 25 × 43 | **Tabela mestra por rede imediata** (Fases 1–3). |

---

## 3. Guia de Uso por Agente

### Para o Agente de Planejamento (Diagnósticos, NTs e PPA)
1. **Unidade de análise:** use `painel_redes_imediata_pe.parquet` para comparar as 20 redes de PE (e os 5 polos externos) em Saúde, Educação, Economia e Infraestrutura; use `painel_redes_municipios_pe.parquet` para recortes intramunicipais e cálculo de desvios em relação ao polo.
2. **Descompasso institucional vs. rede real:** consulte `regic_aderencia_divisoes_pe.parquet` para medir onde GERES, GREs ou RDs fragmentam redes funcionais (ex.: redes que cruzam múltiplas GREs em `educacao_basica_redes_pe.parquet`).
3. **Vazios assistenciais e gargalos:** cruze `saude_sih_fluxos_od_pe.parquet` com `saude_cnes_estabelecimentos_pe.parquet` e `saude_sih_condepe_ref_pe.parquet` para identificar polos com baixa retenção, alto tempo de deslocamento em partos de alto risco ou alta taxa de ICSAP (fragilidade da atenção básica).
4. **Dinâmica econômica e talento:** combine `economia_rede_matriz_filial_pe.parquet` (comando corporativo) com `educacao_superior_areas_redes_pe.parquet` (oferta presencial por área Cine) e `infraestrutura_redes_pe.parquet` (isolamento >60 km + déficit de banda larga/saneamento).

### Para o Agente de Aplicações (APIs Go, Painéis e Mapas)
1. **Visão Geral / Tabela de Redes:** leia `painel_redes_imediata_pe.parquet` (25 linhas, instantâneo em memória) e `regic_redes_resumo_pe.parquet` (evolução 2011→2018).
2. **Ficha Municipal & Comparador:** leia `painel_redes_municipios_pe.parquet` indexado por `ibge7`/`ibge6`, `regic_redes_tematicas_pe.parquet` (filtro por `ibge7`) e `regic_aderencia_divisoes_pe.parquet` (matriz 27×27 pré-calculada).
3. **Mapas de Fluxos (arcos OD) e Pontos:**
   - Arcos urbanos/corporativos/saúde: `regic_fluxos_gestao_territorio_pe.parquet`, `economia_rede_matriz_filial_pe.parquet` e `saude_sih_fluxos_od_pe.parquet` (cruzar `ibge6`/`ibge7` com os centroides de `rede_regic_municipios.parquet`).
   - Camada de equipamentos: `geojson/hospitais_sus_pe.geojson` (EPSG:4326, pronto para Leaflet/MapLibre).
4. **Cuidado operacional:** no Windows/R ler Parquets com `mmap = FALSE`; nunca alterar `df_demografia_pe.parquet` ou `df_indicadores.parquet` (estes arquivos são 100% aditivos).
