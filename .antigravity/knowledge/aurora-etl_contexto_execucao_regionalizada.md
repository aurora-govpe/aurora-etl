# Contexto — Execução Orçamentária Regionalizada (`etl_execucao_regionalizada.R`)

Memória técnica do pipeline [`etl/fiscal/etl_execucao_regionalizada.R`](file:///c:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/etl/fiscal/etl_execucao_regionalizada.R), responsável por gerar a base regionalizada de liquidações do e-Fisco para os aplicativos Aurora.

---

## 1. Fontes e Saídas

- **Entradas:**
  - `raw_path("efisco", "liquidacao_bdpe.parquet")` (liquidações e-Fisco / BigDataPE)
  - `raw_path("efisco", "cache_cnpj_rfb.parquet")` (cache incremental via BrasilAPI `/api/cnpj/v1/{cnpj}`, 3 req/s, 17.222 CNPJs em cache)
  - `raw_path("efisco", "de_para_tricentenario_acoes.xlsx")` (de-para incremental por `chave_convenio` para raiz CNPJ `10583920`)
  - `raw_path("maes_raw.parquet")` (Mães de Pernambuco via BDPE `maespe_beneficiarias_municipio`)
  - `raw_path("mobilidade", "od_municipios.parquet")` (matriz Origem–Destino VEM, 9.940 linhas, 15 municípios, sem nulos)
  - `out_path("parquet/df_pcp.parquet")` (Chapéu de Palha 2026: 107 linhas, 82 municípios únicos, IBGE7, sem nulos)
  - `out_path("parquet/df_demografia_pe.parquet")` (nomes oficiais e códigos IBGE7)
- **Saídas (`DIR_OUT_AURORA/parquet/` + Garage S3 — execução validada em 2026-12-18):**
  - `efisco_liquidacao_convenios.parquet` (**1.366.107** linhas)
  - `efisco_dim_credor_convenios.parquet` (**71.014** linhas) e `raw_path("efisco", "lista_credor_convenios.xlsx")`
  - `efisco_bridge_convenio_credor.parquet` (**322.827** linhas; `0` `NA`/`Inf` em `valor_liquido_le_2`; PK validada: `(chave_convenio, id_credor, ano, gpoacao_cd, gposubacao_cd, modalidade_despesa_cod, cod_ibge_municipio_repasse, criterio_regionalizacao)`)

---

## 2. Filtros de Escopo e Limpeza

- **Grupos de despesa:** exclui `grdesp_cd %in% c("1", "2", "6")` (pessoal/encargos, juros e amortização).
- **Modalidades:** mantém `40`, `41`, `50`, `70`–`76` (normalizadas para `"70"`) e `90`. *(Nota: modalidade `67` — PPP BRTs no CTM, ação `3929` — fica fora do escopo atual.)*
- **UGs removidas (`ugs_nao_executivo`):** `ALEPE`, `DPPE`, `ENCARGOS-SAD`, `ENCARGOS-SARE`, `ENCARGOS-SEFAZ`, `FUNAFIN`, `MPPE`, `TJPE`, `TCE`, `TCE-PE`, `TCPE` (preservando `sg_ugc` nulo).
- **Credores removidos (`credores_removidos`):** `DIARIAS DE SERVIDOR`, `DIÁRIAS DE SERVIDOR`, `PESSOAL RELACIONADO EM FOLHA DE PAGAMENTO`.
- **Modalidade `90` municipal:** remove `modalidade_despesa_cod == "90"` quando `is_credor_municipal == TRUE` (naturezas jurídicas `1031`, `1066`, `1120`, `1155`, `1201`, `1244`), pois corresponde em geral a pagamento de tributos municipais (ISS/IPTU).

---

## 3. Estratégias de Regionalização na Bridge (`efisco_bridge_convenio_credor.parquet`)

Cada linha traz duas óticas complementares e duas colunas de controle:

1. **Ótica de Execução / Destino (`cod_ibge_municipio_repasse`, `municipio_repasse`):**
   - **UGs Hospitalares (Mod. `90`):** mapeamento direto `hospitais_ug_mun` (`HAM`, `HBL`, `HGV`, `HOF`, `HR` → Recife `2611606`; `HRA` → Caruaru `2604106`; 9.053 linhas).
   - **De-Para Ação/Credor (`de_para_tricentenario_acoes.xlsx`):** para a raiz CNPJ `10583920` (Hospital do Tricentenário, 11 CNPJs matriz/filiais), ações com `municipio_real` preenchido (19 de 48 catalogadas) sobrescrevem o município da OSS (Olinda) pelo hospital real (98 linhas). Novas subações são adicionadas automaticamente à planilha; linhas vazias ou com `"-"` (ex.: `4611-B145`) seguem a regra geral.
   - **Transferências (`40`, `41`, `50`, `70`):** município do CNPJ do credor/entidade (29.531 linhas).
   - **Ação `4731-2335` (Mães de Pernambuco, Mod. `90`):** rateio proporcional anual por `valor_pago` (`periodicidade == "a"`, fallback `"p"`) em `maes_raw.parquet` (370 linhas). Não atinge `4731-0000` (2024, `OUTRAS MEDIDAS`).
   - **UG `CTM` (Mod. `90`):** rateio proporcional pela matriz O-D VEM (`od_municipios.parquet`), **Critério A (demanda pura)** — ponderação `util × 21`, `sabado × 4`, `domingo_feriado × 5`, alocação 50% Origem / 50% Destino nos **15 municípios** (14 da RMR + **Paudalho `2610608`**; 27.795 linhas), com validação *fail-fast* (`1.0 ± 1e-6` e conservação do total `± 0,01`).
   - **Ação `4094-0348` (Chapéu de Palha, Mod. `90`):** rateio proporcional para todos os anos (`2020–2026`, 574 linhas) usando os pesos de `valor_pago_no_municipio` de `df_pcp.parquet` (82 municípios, edição 2026 como proxy proporcional), com validação *fail-fast* (`1.0 ± 1e-6` e `± 0,01`).
   - **Demais linhas da Mod. `90`:** mantêm a sede do CNPJ em `cod_ibge_municipio_repasse`, marcadas como não regionalizadas (255.406 linhas).

2. **Controle de Regionalização (`is_regionalizado`, `criterio_regionalizacao`):**
   - `is_regionalizado = 1L`: todas as regras acima exceto o restante da Mod. `90` — **únicas linhas que devem entrar em mapas e totais municipais**.
   - `is_regionalizado = 0L`: restante da modalidade `90` (evita distorção de contratos centralizados na sede do fornecedor).
   - `criterio_regionalizacao`: `"Transferência"`, `"UG Hospitalar"`, `"De-Para Ação/Credor"`, `"Rateio Mães PE"`, `"Rateio O-D CTM"`, `"Rateio Chapéu de Palha"`, `"Sede CNPJ (não regionalizado)"`.

3. **Ótica Econômica / Sede do Estabelecimento (`cod_ibge_credor`, `municipio_credor`, `uf_credor`, `origem_estabelecimento`):**
   - Preserva sempre o endereço do CNPJ da BrasilAPI (mesmo após sobrescrita territorial).
   - `origem_estabelecimento`: `"PE"` (138.952), `"Fora de PE"` (31.767) ou `"Não identificado"` (151.541 — CPF ou CNPJ sem retorno 200).
   - Limitação conhecida: CNPJ na liquidação reflete o estabelecimento faturador (matriz vs. filial).

---

## 4. Pendências e Expansão Futura

- Reconciliar diferença de **567 linhas** em `origem_estabelecimento` (`138.952 + 31.767 + 151.541 = 322.260` vs. `322.827` linhas totais da bridge).
- Avaliar inclusão da modalidade `67` (PPP BRTs no CTM, ação `3929`), generalização do de-para de ações para outras OSSs multi-unidade (IMIP, FGH, HCP) via coluna `raiz_cnpj`, e regionalização de outras UGs descentralizadas (GERES, GREs, demais hospitais regionais).