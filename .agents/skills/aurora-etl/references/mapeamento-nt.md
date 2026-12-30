# Mapeamento de Dados para Notas Técnicas — `aurora-etl`

Modo **somente leitura** (sem alterar dados/scripts, sem BigQuery). Cite **apenas** caminhos, colunas e períodos verificados — nunca invente números ou arquivos.

## 1. Fontes de Consulta
1. **Matriz de NTs:** `docs/refs/Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx` (aba `Plano_Operacional_NTs`: Coluna F = *Escopo*, Coluna G = *Pergunta Direcionadora*, Coluna H = *Código da NT*).
2. **Auditorias e catálogo:** `docs/audit/audit_nts_ppa_*.md` (42 NTs e `aurora_apresentacoes_nts/htmls`), `docs/audit/audit_desenvolvimento_regional_*.md` e `out_path("json/catalogo_dados_des_reg.json")`.
3. **Bases:** `DIR_OUT_AURORA/parquet/` (Gold + `.rds`/`.geojson`/`.json`) e `DIR_RAW_AURORA/`.

## 2. Roteiro e Catálogo Rápido
Extraia todos os pontos da NT alvo na matriz (Col. H → Cols. F e G) e verifique aderência:
- **Indicadores municipais / UFs:** `df_indicadores.parquet` (chave `cod_municipio` de **6 dígitos**, sem `ibge7`; `agua_rede` e `pct_esgoto_rede` já possuem 185 linhas válidas na Gold) e `df_indicadores_ufs.parquet` (`sg_uf` em `"PE"`, `"BA"`, `"CE"`). Atenção a ruídos conhecidos em `df_indicadores.parquet`: 1 registro de 2 dígitos, 80 `NA`s e 155 duplicatas em `(cod_municipio, sigla_indicador, ano)`.
- **Economia regional (RD/setor):** `df_base_rd_setor.parquet`, `df_ql_rd.parquet`, `df_hhi_rd.parquet`, `df_shift_share_rd.parquet` (CNAE 2.0, 2d).
- **Trabalho, empresas e social:** `df_caged_municipios_cnae_pe.parquet` (`cod_mun_ibge` **6d**), `df_empresas_cnae_setor.parquet`, `df_cadunico_familias_renda_pe.parquet` (`cod_mun_ibge` **6d**), `df_bolsa_familia_beneficios_tipo_pe.parquet`, `df_pnadc_mercado_trabalho_pe.parquet` (UF/BR).
- **Fiscal, investimentos e incentivos:** `orcamento_bdpe.parquet`, `execucao_bdpe.parquet`, `dados_fiscais.parquet`, `receitas_municipais_pe.parquet`, `dados_op_cred.parquet`, `df_obras.parquet`, `Alepe_PRODEPE_Condicoes_Detalhadas.parquet`, `incentivos_sudene_pe.parquet`.
- **Restrições típicas:** valores correntes (PIB/VAB) e lacunas externas (sigilo fiscal SEFAZ, CNES, FUNAPE, Suape fundiário etc.).

## 3. Formato da Resposta
1. **Blocos temáticos disponíveis:** links clicáveis (`file:///...`), filtro exato (`sigla_indicador`, CNAE 2d, `ibge6`/`ibge7`, códigos de municípios-polo) e período.
2. **O que NÃO existe no `aurora-etl`:** lista objetiva dos pontos das Colunas F/G que dependem de fonte externa.