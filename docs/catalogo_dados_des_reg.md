# Catálogo de Dados — Desenvolvimento Regional (Contrato v1.0.0)

Contrato de handoff entre o repositório `aurora-etl`, o agente `planejamento-regional` e a aplicação.  
Arquivo JSON estruturado: `C:\dados\aurora\json\catalogo_dados_des_reg.json`.

---

## 1. Referência Territorial e Dicionário Setorial
- **De-para oficial (185 municípios -> 12 RDs):** `C:\dados\aurora\parquet\df_demografia_pe.parquet` (`ibge7`, `ibge6`, `regiao_de_desenvolvimento`).
- **CNAE 2.0 (2 dígitos):** `C:\dados\dados brutos\aurora\indicadores\dicionario_cnae_divisoes.xlsx` (`87` divisões) — descrição já incorporada em `nm_setor` nos Parquets de economia regional.

---

## 2. Indicadores Disponíveis (Onda 1 — Prontos e Parciais Utilizáveis)

| Bloco | ID | Status | Escala | Arquivo | Chave Territorial | Agregação RD | Série | Cobertura PE |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| A | `rais_base_rd_setor` | Pronto | `rd` | `df_base_rd_setor.parquet` | `cod_rd` / `rd` | Já em RD | 2015–2025 | 185/185 |
| A | `rais_ql_rd` | Pronto | `rd` | `df_ql_rd.parquet` | `cod_rd` / `rd` + `referencia` (`PE`, `BR`) | Já em RD | 2015–2025 | 185/185 |
| A | `rais_hhi_rd` | Pronto | `rd` | `df_hhi_rd.parquet` | `cod_rd` / `rd` | Já em RD | 2015–2025 | 185/185 |
| A | `rais_shift_share_rd` | Pronto | `rd` | `df_shift_share_rd.parquet` | `cod_rd` / `rd` + `referencia` + `janela` | Já em RD | 2015–2025 | 185/185 |
| A | `regic_hierarquia_centralidade` | Pronto | `cidade_regic` | `regic_pe_main.parquet` | `name` (7d) + join `arranjos_populacionais_pe.parquet` | Não agregável | 2018 | 168 nós (+22 arranjos) |
| A | `regic_fluxos` | Pronto | `cidade_regic` | `regic_pe_fluxos.parquet` | `origem` / `destino` (7d) | Não agregável | 2018 | 951 ligações |
| A | `rais_qualificacao_e_estabelecimentos_macro` | Parcial | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `soma` / `media_ponderada_vinculos` | 2022–2025 | 185/185 |
| A | `ibge_pib_vab_municipal` | Pronto | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `soma` / `razao_somas` | 2010–2023 | 185/185 |
| A | `novo_caged_saldo_cnae` | Pronto | `mun_pe` | `df_caged_municipios_cnae_pe.parquet` | `cod_mun_ibge` (**6 dígitos**) | `soma` | 2024–2026 | 185/185 |
| A | `seplag_empresas_ativas_mei` | Pronto | `mun_pe` | `df_empresas_resumo_municipal.parquet` | `cod_ibge` (7d) / `regiao_desenvolvimento` | `soma` / `razao_somas` | 2026 | 185/185 |
| A | `comex_stat_municipal` | Pronto | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `soma` | 2022–2026 | 111/185 |
| A | `pnadc_mercado_trabalho_uf` | Pronto | `uf` | `df_pnadc_mercado_trabalho_pe.parquet` | `localidade` (`Pernambuco`, `Brasil`) | Não agregável | 2019–2026 | UF |
| A | `inep_see_ept_ideb` | Parcial | `mun_pe` | `df_indicadores_caracterizacao_wide.parquet` | `cod_ibge` (7d) | `soma` / `media_ponderada_pop` | 2015–2025 | 184–185/185 |
| A | `anatel_conectividade_digital` | Pronto | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `media_ponderada_pop` | 2021–2025 | 185/185 |
| A | `malha_viaria_pe` | Parcial | `mun_pe` | `rodovias_extensoes_sf.rds` | `municipio` | `soma` | 2025 | 185/185 |
| A | `energia_e_suape_uf` | Parcial | `uf` | `df_indicadores_ufs.parquet` | `sg_uf` | Não agregável | 2020–2026 | UF |
| B | `ibge_populacao_municipal` | Parcial | `mun_pe` | `dados_populacao_mun_pe.parquet` | `locality_id` (7d) | `soma` | 2019–2026 | 185/185 |
| B | `ibge_estrutura_etaria_urbanizacao` | Pronto | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `media_ponderada_pop` | 2022–2026 | 185/185 |
| B | `mds_cadunico_bolsa_familia` | Parcial | `mun_pe` | `df_cadunico_familias_renda_pe.parquet` | `cod_mun_ibge` (**6 dígitos**) | `soma` | 2019–2026 | 185/185 |
| B | `clima_bioma_aridez_e_uf` | Parcial | `mun_pe` | `df_demografia_pe.parquet` | `ibge7` (7d) / `regiao_de_desenvolvimento` | Não agregável | 2023–2025 | 185/185 |
| B | `siconfi_financas_e_capag` | Pronto | `mun_pe` | `dados_fiscais.parquet` | `cod_ibge` (7d) | `soma` / `razao_somas` | 2019–2026 | 180/185 |
| B | `sds_mvi_cvp` | Parcial | `mun_pe` | `df_indicadores.parquet` | `cod_ibge` (7d) / `rd` | `soma` / `razao_somas` | 2015–2026 | 184–185/185 |

---

## 3. Lacunas Conhecidas (NÃO prontas para v1)
- **Saneamento municipal:** `agua_rede`, `pct_agua_rede`, `esgoto_rede`, `pct_esgoto_rede` em `df_indicadores.parquet` possuem **0 linhas válidas** (apenas UF em `df_indicadores_ufs.parquet`).
- **PIB/VAB:** em valores correntes (VAB setorial apenas até 2021).
- **População:** ausência de 2010 e 2022–2023 em `dados_populacao_mun_pe.parquet`.
- **Segurança:** ausência de `mvci` para parear com `mvi`.
- **PNAD:** apenas escala UF, sem taxa de informalidade explícita.
- **Finanças:** 180/185 municípios em `dados_fiscais.parquet` (faltam 5 municípios sem DCA/RREO ou Noronha).

---

## 4. Backlog da v2 (Não executar na Onda 1)
1. **RAIS Complementar (BigQuery):** escolaridade (% médio/% superior), porte do estabelecimento e CNAE 4 dígitos.
2. **Saneamento Municipal (SINISA / SNIS):** água, esgoto e perdas para 185 municípios.
3. **Saúde (CNES / DataSUS):** leitos hospitalares e alta complexidade.
4. **MapBiomas Municipal (Col. 11) + S2iD / Monitor de Secas.**
5. **Educação Superior + EPT Total (Censo Superior / Censo Escolar INEP).**
6. **População Censos 2010 e 2022 (taxa de crescimento geométrico 2010–2022).**
