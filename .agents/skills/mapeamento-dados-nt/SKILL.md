---
name: mapeamento-dados-nt
description: >-
  Mapeia e lista exatamente os arquivos, Parquets, colunas, filtros (sigla_indicador,
  CNAE 2d, ibge6/ibge7, sg_uf) e lacunas externas disponíveis no repositório aurora-etl
  para subsidiar a redação de uma Nota Técnica específica (ex.: NT-04, NT-08.1, NT-10.1),
  com base na matriz docs/refs/Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx e
  nas auditorias em docs/audit/.
---

# Skill: Mapeamento de Dados para Agente de NTs (`aurora-etl`)

Fornece ao agente redator de Notas Técnicas (ex.: `gerador-nt` / `aurora_apresentacoes_nts`) o mapa exato de **onde estão os dados**, **como filtrá-los** e **o que não existe no repositório** para responder às perguntas da **Coluna G** e descrever as dimensões da **Coluna F** da matriz de NTs.

---

## 1. Guardrails (Somente Leitura)

- **Não alterar dados, Parquets nem scripts de ETL.**
- **Não executar consultas no BigQuery** nem comandos de `git`/`docker`.
- **Nunca inventar caminhos, colunas ou séries:** citar apenas arquivos, colunas e períodos verificados na camada Gold (`C:\dados\aurora\`), Raw (`C:\dados\dados brutos\aurora\`) ou nos catálogos/auditorias do projeto.

---

## 2. Fontes de Referência Rápida

1. **Escopo e perguntas da NT alvo:**
   - `docs/refs/Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx` (aba `Plano_Operacional_NTs`, Coluna F = *Detalhamento / Escopo do Ponto*, Coluna G = *Pergunta Direcionadora Correlata*).
2. **Auditorias e catálogos já gerados:**
   - `docs/audit/audit_nts_ppa_*.md` (visão geral das 42 NTs e NTs já criadas em `aurora_apresentacoes_nts/htmls`).
   - `docs/audit/audit_desenvolvimento_regional_*.md` e `C:\dados\aurora\json\catalogo_dados_des_reg.json` (inventário detalhado por indicador).
3. **Camadas de dados:**
   - Gold/Consumo: `C:\dados\aurora\parquet\`, `C:\dados\aurora\` (`.rds`, `.geojson`, `.json`).
   - Raw/Bronze: `C:\dados\dados brutos\aurora\`.

---

## 3. Roteiro de Execução para uma NT Alvo

Ao receber o pedido para mapear dados de uma NT (ex.: `NT-04`, `NT-06`, `NT-10.1`):

1. **Ler a NT na Matriz (`Matriz_SeminárioPE_Encaminhamentos_Consolidada.xlsx`):**
   - Extrair todos os pontos vinculados ao `Código da NT` (Coluna H), com suas respectivas Colunas F e G.
2. **Identificar os Parquets/arquivos aderentes em `C:\dados\aurora\`:**
   - Para indicadores municipais gerais: verificar `sigla_indicador` em `df_indicadores.parquet` (chave `cod_ibge` 7d / `ibge6` / `rd`).
   - Para indicadores estaduais/comparativos UF: verificar `sigla_indicador` em `df_indicadores_ufs.parquet` (`sg_uf == "PE"`, `"BA"`, `"CE"`).
   - Para economia regional por RD/setor: usar `df_base_rd_setor.parquet`, `df_ql_rd.parquet`, `df_hhi_rd.parquet` e `df_shift_share_rd.parquet`, indicando as divisões CNAE 2.0 (2 dígitos) relevantes ao tema.
   - Para mercado de trabalho conjuntural, empresas e social: `df_caged_municipios_cnae_pe.parquet` (chave `cod_mun_ibge` **6 dígitos**), `df_empresas_cnae_setor.parquet`, `df_cadunico_familias_renda_pe.parquet` (`cod_mun_ibge` **6 dígitos**), `df_bolsa_familia_beneficios_tipo_pe.parquet`, `df_pnadc_mercado_trabalho_pe.parquet` (UF/BR).
   - Para fiscal, investimentos, incentivos e obras: `orcamento_bdpe.parquet`, `execucao_bdpe.parquet`, `dados_fiscais.parquet`, `receitas_municipais_pe.parquet`, `dados_op_cred.parquet`, `df_obras.parquet`, `Alepe_PRODEPE_Condicoes_Detalhadas.parquet`, `incentivos_sudene_pe.parquet`.
3. **Verificar lacunas e restrições:**
   - Checar se alguma coluna citada está vazia (ex.: `agua_rede`, `pct_esgoto_rede` em `df_indicadores.parquet`), se está em valores correntes (PIB/VAB) ou se depende de fonte externa (sigilo fiscal SEFAZ, CNES, FUNAPE, Suape fundiário, etc.).

---

## 4. Formato da Entrega ao Usuário / Agente de NTs

Estruturar a resposta de forma objetiva e pronta para uso:

1. **Blocos temáticos de arquivos disponíveis** (ex.: *Movimentação/Logística*, *Emprego/Setores*, *Incentivos/Fiscal*), sempre com:
   - Link clicável (`file:///...`) para cada arquivo.
   - Filtro exato a aplicar (ex.: `sigla_indicador == "..."`, divisões CNAE 2d, códigos IBGE de municípios-polo, atenção a `6` vs. `7` dígitos) e período disponível.
2. **O que NÃO existe no `aurora-etl`:** lista clara dos itens da Coluna F/G que exigem fonte externa (evitando que o agente redator perca tempo procurando ou invente números).
