# Auditoria de Dados — Desenvolvimento Regional (12 RDs e 185 Municípios de Pernambuco)

**Data/Hora:** 2026-12-13 11:42 (-03:00)  
**Repositório:** `aurora-etl`  
**Objetivo:** Mapear bases, Parquets e scripts já disponíveis por município / 12 RDs de PE e identificar lacunas para o diagnóstico dinâmico do agente `planejamento-regional` e do aplicativo.

---

## 1. Bases já validadas (Etapa anterior)
Geradas por `etl/economia/etl_economia_regional_rd.R` (RAIS 2015–2025, 185 municípios / 12 RDs, CNAE 2.0 2 dígitos, PE e BR, IPCA base 2026):
- `df_base_rd_setor.parquet` (`vinculos_ativos`, `massa_salarial`, `massa_salarial_real`)
- `df_ql_rd.parquet` (com `flag_massa_critica`)
- `df_hhi_rd.parquet` (`n_setores`, `hhi`, `hhi_norm`)
- `df_shift_share_rd.parquet` (janelas móveis `2a`, `3a`, `4a`, `5a`, `flag_novo_setor`, `flag_setor_extinto`)

**Confirmação CNAE 2.0 (2 dígitos):** existe tabela oficial pronta em `C:\dados\dados brutos\aurora\indicadores\dicionario_cnae_divisoes.xlsx` (`87` divisões: `cnae_divisao`, `nm_cnae_divisao`), já incorporada na coluna `nm_setor` de `df_base_rd_setor.parquet`, `df_ql_rd.parquet` e `df_shift_share_rd.parquet`.

---

## 2. Matriz de Cobertura e Lacunas

### Bloco A — Capacidades Existentes
| Bloco | Eixo/Tema | Indicador | Status | Arquivo e coluna (ou script) | Granularidade e série | Observação |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **A** | **Rede Urbana (REGIC 2018)** | Hierarquia urbana, `CGT`, `IA`, centralidade, Arranjos Populacionais e fluxos | **Pronto** | `regic_pe_main.parquet` (`hierarquia`, `cgt`, `ia`), `arranjos_populacionais_pe.parquet`, `regic_pe_fluxos.parquet`, `rede_regic_municipios.parquet` | 168 cidades-nó em PE (+ 22 mun. em arranjos); 951 fluxos; 2018 | Cruzável com os 185 mun. via `arranjos_populacionais_pe.parquet` |
| **A** | **RAIS — Qualidade do Emprego** | Escolaridade (% médio e % superior dos vínculos) | **Parcial** | `df_indicadores.parquet` (`emp_me_do`, `pct_emp_me_do`, `sal_avg_sup`) / `etl/rais/etl_rais_tecnologia.R` | 185 mun.; 2022–2025 | Só traz mestres/doutores e salário médio superior; falta % ensino médio e % ensino superior |
| **A** | **RAIS — Qualidade do Emprego** | Porte do estabelecimento (`tamanho_estabelecimento`) | **Faltando** | — | — | Não extraído no BigQuery ainda (disponível em `basedosdados.br_me_rais.microdados_estabelecimentos`) |
| **A** | **RAIS — Qualidade do Emprego** | Contagem de estabelecimentos (`n_estabelecimentos`) | **Parcial** | `df_indicadores.parquet` (`estab_agro`, `estab_ind`, `estab_serv`, `estab_alta_tec`); `df_rais_vocacoes.parquet` (`estab_cnae`) | 185 mun.; 2022–2025 (macrosetores) / só 2025 top-3 (CNAE 2d) | Falta contagem completa por CNAE 2d em série histórica (2015–2025) |
| **A** | **RAIS — Qualidade do Emprego** | CNAE 4 dígitos (para *Relatedness*) | **Faltando** | — | — | Não extraído localmente (disponível em `cnae_2_subclasse` no BigQuery) |
| **A** | **Economia Complementar** | PIB Municipal e VAB Setorial (Agro, Ind, Serv, Adm) | **Pronto** | `df_indicadores.parquet` (`vab_agro`, `vab_ind`, `vab_serv`, `vab_adm`, `pib_1000`, `pibpc`) | 185 mun.; VAB **2010–2021**, PIB 2022–2023 | **Valores correntes** (não deflacionados); VAB para em 2021 |
| **A** | **Economia Complementar** | Novo Caged (saldo conjuntural) | **Pronto** | `df_caged_municipios_cnae_pe.parquet`, `df_caged_municipios_pe.parquet` | 185 mun. × 86 CNAEs 2d; `202410`–`202609` | Mede fluxo mensal (`cod_mun_ibge` 6 dígitos) |
| **A** | **Economia Complementar** | CNPJ / Empresas ativas e MEIs | **Pronto** | `df_empresas_resumo_municipal.parquet` (`total_ativas`, `total_mei`, `taxa_meizacao`), `df_empresas_cnae_setor.parquet` | 185 mun. × 87 CNAEs 2d; snapshot atual (+ saldo mensal 2018–2026) | Sem estoque histórico anual por CNAE |
| **A** | **Economia Complementar** | Comex Stat (exportações/importações) | **Pronto** | `df_indicadores.parquet` (`exp_total`, `imp_total`, `exp_alta_tec`) e `df_comex_long.parquet` | 111 mun. exportadores/importadores; 2022–2026 | Sem desagregação por capítulo SH4 no Parquet ouro |
| **A** | **Economia Complementar** | PNAD Contínua (desocupação, ocupação, participação, rendimento) | **Pronto** | `df_pnadc_mercado_trabalho_pe.parquet`, `df_pnadc_rendimento_atividades_pe.parquet` | `Brasil` e `Pernambuco` (UF); `2019T4`–`2026T3` | Não traz RMR/Capital nem taxa de informalidade explícita |
| **A** | **Capacidade Instalada — Saúde** | Leitos hospitalares e estabelecimentos/alta complexidade (CNES) | **Faltando** | `df_indicadores.parquet` tem apenas `icsap`, `pre_natal`, `tx_infantil`, `razao_mm` (SES/PE) | 185 mun.; 2015–2026 | Não há dados de CNES (leitos, equipamentos, alta complexidade) |
| **A** | **Capacidade Instalada — Educação** | EPT, IDEB e Ensino Superior (IES/campi/matrículas) | **Parcial** | `df_indicadores_caracterizacao_wide.parquet` (`qtd_etes_total`, `vagas_estaduais_ensino_tecnico_integrado_ano`, `ideb_ensino_medio_2023`); `df_indicadores.parquet` (`ideb_5ano`, `ideb_9ano`) | 184–185 mun.; IDEB 2015–2025; ETEs snapshot | **Pronto** para ETEs estaduais e IDEB; **faltam** matrículas EPT totais (federal/privada) e Ensino Superior (Censo Superior/IES) |
| **A** | **Capacidade Instalada — Conectividade** | Banda larga fixa, cobertura 4G/5G, fibra e IBC (Anatel) | **Pronto** | `df_indicadores.parquet` (`dens_scm`, `cob_pop_4g5g`, `cob_fibra`, `adens_estacoes`, `ibc_anatel`) | 185 mun.; **2021–2025** | Cobertura completa e pronta |
| **A** | **Capacidade Instalada — Energia & Logística** | Energia (ANEEL), Malha Viária (DNIT/CNT) e Portos/Aeroportos (ANTAQ/ANAC) | **Parcial** | `rodovias_extensoes_sf.rds` e `rodovias_pernambuco.geojson`; `df_indicadores_ufs.parquet` (`qtd_energia_solar`, `qtd_energia_eolica`, `carga_bruta_suape`); `etl/municipios/etl_movimentacoes_passageiros.R` | Malha viária PE (185 mun.); Energia/Suape só UF (2026 / 2020–2026) | Falta ANEEL municipalizado (potência MW), condição viária CNT/DNIT e Parquet consolidado da ANAC |

### Bloco B — Novas Capacidades
| Bloco | Eixo/Tema | Indicador | Status | Arquivo e coluna (ou script) | Granularidade e série | Observação |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **B** | **Demografia (IBGE)** | População total e taxa de crescimento geométrico (2010–2022 e série anual) | **Parcial** | `dados_populacao_mun_pe.parquet`, `df_demografia_pe.parquet` (`pop_2026`), `painel_demografico_pe.parquet` | 185 mun.; `2019–2021`, `2024–2026` | Falta Censo 2010 e taxa de crescimento geométrico 2010–2022 pré-calculada |
| **B** | **Demografia (IBGE)** | Índice de Envelhecimento, Razão de Dependência, % jovens e % idosos | **Pronto** | `df_indicadores.parquet` (`ind_envelhecimento`, `rd_jovem`, `rd_idosa`, `rd_pop`, `pct_jovem`, `pct_longevidade`, `pct_pia`) | 185 mun.; **2022–2026** | Série contínua e completa |
| **B** | **Demografia (IBGE)** | Grau de urbanização e saldo migratório | **Parcial** | `df_indicadores.parquet` (`perc_pop_urb`, `perc_pop_rur`) | 185 mun. (`urb`) / 182 (`rur`); **2022** | Urbanização pronta; **falta** saldo migratório |
| **B** | **Vulnerabilidade Social** | CadÚnico (pobreza/extrema pobreza), Bolsa Família e BPC | **Parcial** | `df_cadunico_familias_renda_pe.parquet` (`qtd_fam_pobreza`, `qtd_fam_baixa_renda`), `df_bolsa_familia_beneficios_tipo_pe.parquet`, `df_indicadores.parquet` (`ivcad`, `cad_pessoas`) | 185 mun.; CadÚnico `201901–202611`; PBF `202306–202611` | CadÚnico e Bolsa Família prontos; **falta BPC** municipal |
| **B** | **Saneamento (SNIS / SINISA)** | Água tratada, coleta/tratamento de esgoto e perdas | **Parcial** | `df_indicadores_ufs.parquet` (`abastecimento_pop_agua_pct`, `esgoto_tratado_coletado`, etc.); `df_indicadores.parquet` (`agua_rede`, `pct_esgoto_rede` estão **com 0 linhas**) | Só **27 UFs** (2024); municipal **vazio** em `df_indicadores.parquet` | `compesa_municipios_deficit_bndes.parquet` cobre só 40 mun. Falta SINISA/SNIS para os 185 mun. |
| **B** | **Clima & Uso do Solo** | MapBiomas (cobertura da terra e desmatamento Caatinga/Mata Atlântica) | **Parcial** | `df_indicadores_ufs.parquet` (`desmatamento_ha`, `recuperacao_ha`, `area_uc_total`) / `etl/meio ambiente/etl_mapbiomas.R` | Só **27 UFs** (1986–2025) | Falta MapBiomas municipal (185 mun.) |
| **B** | **Risco Hídrico / Climático** | S2iD (decretos), Monitor de Secas (ANA/APAC) e desertificação | **Parcial** | `chirps_precipitacao_diaria_pe.parquet` (chuva diária 2023–2024); `df_demografia_pe.parquet` (`bioma`, `aridez`) | Grid PE (2023–2024) e estático (`aridez`) | Faltam **S2iD**, **Monitor de Secas** e áreas de desertificação |
| **B** | **Finanças Públicas (SICONFI/STN)** | Receita própria/RCL, investimento per capita, despesa com pessoal e **CAPAG** | **Pronto** | `dados_fiscais.parquet` (`Receita Corrente Líquida`, `Receitas de Impostos`, `DTP/RCL`, `Investimentos - Liq.`, `Despesas de Pessoal - Liq.`), `receitas_municipais_pe.parquet`, `df_indicadores.parquet` (`capag`, `capag_nota_1..3`) | `dados_fiscais`: 180 mun. (2019–2026); `receitas`: 184 mun. (2017–2026); `capag`: 184 mun. (2026) | Faltam ~1–5 municípios pequenos sem DCA/RREO ou Noronha (distrito estadual) |
| **B** | **Ambiente de Negócios** | Tempo médio de abertura de empresas / adesão à Redesim | **Faltando** | — | — | Não há base do Mapa das Empresas / Redesim no projeto |
| **B** | **Segurança Pública** | Taxa de **CVLI** por 100 mil hab. e **MVCI** | **Parcial** | `df_indicadores.parquet` (`mvi`, `tx_mvi`, `cvp`, `tx_cvp`, `feminicidio`) | 184–185 mun.; **2015–2026** (SDS/PE) | **MVI** (equivalente estadual ao CVLI) está pronto; **falta MVCI** |

---

## 3. Resumo Executivo de Cobertura
- **Bloco A (Capacidades Existentes):** **~55% pronto** para consumo imediato (~**70%** considerando bases parciais).
- **Bloco B (Novas Capacidades):** **~50% pronto** para consumo imediato (~**65%** considerando bases parciais).

---

## 4. Top 5 Lacunas Prioritárias
1. **RAIS Complementar no BigQuery (`grau_instrucao_apos_2005`, `tamanho_estabelecimento`, `cnae_2_subclasse`):** fecha 100% do item 2 na mesma base já consultada.
2. **Saneamento Municipal (SINISA / SNIS):** preencher o vazio de água/esgoto municipal (`df_indicadores.parquet` está com 0 linhas para `agua_rede`/`pct_esgoto_rede`).
3. **Saúde — Leitos e Alta Complexidade (CNES via DataSUS / Base dos Dados):** resolve a principal lacuna de capacidade instalada de serviços regionais.
4. **MapBiomas Municipal + S2iD (Clima e Risco Hídrico):** trocar a planilha estadual do `etl_mapbiomas.R` pela municipal (Coleção 11) e ingerir decretos de seca/estiagem do S2iD.
5. **Educação Superior + EPT Total (Censo Superior / Censo Escolar INEP):** completar `qtd_etes_total` com matrículas EPT totais e nº de IES/campi/matrículas de Ensino Superior.

---

## 5. Proposta de Contrato de Handoff
Gerar `C:\dados\aurora\json\catalogo_dados_des_reg.json` (e `docs/catalogo_dados_des_reg.md`) listando, para cada indicador pronto: `bloco`, `eixo`, `indicador_id`, `arquivo_parquet`, `chave_territorial`, `agregavel_rd` (soma vs. média ponderada), `colunas_chave`, `variavel`, `unidade`, `serie_min`, `serie_max`, `cobertura_mun_pe` e `limitacoes_metodologicas`.
