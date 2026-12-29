# Contexto — Frente Economia / Produção (`aurora-etl`)

Memória técnica persistente dos pipelines de produção agropecuária, aquícola, crédito rural e industrial em `etl/economia/`. Todos os pipelines desta frente operam **100% em `.parquet`** (camadas prata e ouro), sem gravação de `.rds`, e já possuem blocos `# --- Garage S3 Setup ---` e `# --- Garage S3 Sync ---`.

---

## 1. Inventário de Pipelines e Saídas

| Script | Orquestrador (`ETL_AUTO.R`) | Fonte | Camada Prata (`DIR_RAW_AURORA/economia/`) | Camada Ouro (`DIR_OUT_AURORA/parquet/`) | Granularidade |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `etl/economia/etl_pam.R` | `anual` (ativo) | IBGE/SIDRA `t/5457` | `pam_pe_bruto.parquet` | `pam_agricultura.parquet` | `n6` (município) + `n3` (PE) |
| `etl/economia/etl_ppm.R` | `anual` (ativo) | IBGE/SIDRA `t/3939` e `t/74` | `ppm_rebanhos_bruto.parquet`; `ppm_origem_animal_bruto.parquet` | `ppm_pecuaria.parquet` | `n6` (município) + `n3` (PE) |
| `etl/economia/etl_aquicultura.R` | `anual` (ativo) | IBGE/SIDRA `t/3940` | `aquicultura_pe_bruto.parquet` | `ppm_aquicultura.parquet` | `n6` (município) + `n3` (PE) |
| `etl/economia/etl_credito_rural.R` | `mensal` (ativo) | Bacen Olinda / SICOR v2 | `sicor_por_ano/sicor_pe_<ano>.parquet`; `credito_rural_sicor_bruto.parquet` | `credito_rural_sicor.parquet` | Município (`ibge7` / `ibge6`) |
| `etl/economia/etl_pim.R` | `mensal` (ativo) | IBGE/SIDRA `t/8888` | `pim_pf_bruto.parquet`; `textil/pim_pf_textil_confeccao_bruto.parquet` | `pim_producao_industrial.parquet` | `n3` (PE) + `n1` (BR) — **sem município** |
| `etl/economia/etl_economia_regional_rd.R` | sob demanda | BigQuery (`basedosdados.br_me_rais`) + IPCA | — (agregado no SQL) | `df_base_rd_setor.parquet`, `df_ql_rd.parquet`, `df_hhi_rd.parquet`, `df_shift_share_rd.parquet` | **12 RDs** (PE) + ref. `PE`/`BR`; CNAE 2.0 2d (`87` div.) |

---

## 2. Detalhes Técnicos por Base

### 2.1 PAM — Produção Agrícola Municipal (`etl_pam.R`)
- **Chamada SIDRA:** `/t/5457` com requisições separadas para `n6/in%20n3%2026` e `n3/26`, variáveis `214,215,216,1000216`, `p/last%205`, `c782/0` (total das lavouras).
- **Chaves:** `nivel_territorial_codigo` (`"6"` mun / `"3"` UF), `ibge6`, `ibge7`, `cod_uf`, `uf`, `ano`.
- **Métricas:** `quantidade_produzida`, `valor_producao_mil_reais`, `area_plantada_ha`, `area_colhida_ha`, `valor_producao_reais` (`mil_reais * 1000`), `rendimento_economico_ha` (`valor_producao_reais / area_colhida_ha`).
- **Armadilha:** se `area_plantada_ha` não vier na resposta SIDRA, o script copia `area_colhida_ha` como fallback. Valores `"-"`, `".."`, `"..."`, `"X"`, `"x"` viram `NA`.

### 2.2 PPM — Pecuária e Origem Animal (`etl_ppm.R`)
- **Chamadas SIDRA:** `t/3939` (`v/105`, `c79/all`) para rebanhos e `t/74` (`v/106,215`, `c80/all`) para origem animal, ambas `n6` e `n3` separados, `p/last%205`.
- **Formato:** tabela longa unificada por `categoria_agro` (`"Efetivo de Rebanho"` vs. `"Produto de Origem Animal"`).
- **Chaves:** `nivel_territorial_codigo`, `ibge6`, `ibge7`, `ano`, `categoria_agro`, `item`, `uf`.
- **Métricas:** `unidade_medida`, `quantidade`, `valor_reais` (`NA` para rebanho; `valor_producao_mil_reais * 1000` para origem animal).
- **Armadilha:** marcadores especiais do IBGE (`"-"`, `".."`, `"..."`, `"X"`, `"x"`) são convertidos para `0` (não `NA`), diferente da PAM e PIM.

### 2.3 Aquicultura (`etl_aquicultura.R`)
- **Chamada SIDRA:** `/t/3940`, `n6` e `n3` separados, **`v/215,4146`**, `p/last%205`, **`c654/all`**.
- **Chaves:** `nivel_territorial_codigo`, `ibge6`, `ibge7`, `ano`, `produto_aquicultura`, `uf`.
- **Métricas:** `quantidade_produzida`, `valor_producao_mil_reais`, `valor_producao_reais`, `preco_medio_kg` (`valor_producao_reais / quantidade_produzida` quando `> 0`).
- **Armadilha:** a unidade de `quantidade_produzida` varia por produto (quilos para peixes/camarão vs. milheiros para alevinos/larvas). Marcadores do IBGE são convertidos para `0`.

### 2.4 Crédito Rural — SICOR v2 (`etl_credito_rural.R`)
- **Endpoint:** OData CSV streaming `SICOR/versao/v2/odata/CusteioInvestimentoComercialIndustrialSemFiltros`, filtro `nomeUF eq 'PE' and AnoEmissao eq '<ano>'`.
- **Janela:** `2023:ano_corrente`. Anos fechados validados em cache (`>= 100` municípios e `12` meses) não chamam novamente a API; apenas o ano corrente é rebaixado.
- **Fail-fast:** aborta via `stop()` se algum ano **fechado** (`< ano_corrente`) estiver ausente ou incompleto (`< 100` municípios). Se o ano corrente ainda não tiver registros publicados na virada do ano e não houver cache local, emite `warning()` e prossegue com os anos fechados validados.
- **Chaves:** `ibge7`, `ibge6`, `ano` (mais `municipio`, `uf`).
- **Métricas:**
  - Totais: `vl_total`, `total_contratos`, `valor_total_financiado` (alias de `vl_total`), `qtd_operacoes` (alias de `total_contratos`).
  - Por finalidade: `valor_custeio`, `valor_investimento`, `valor_comercializacao`, `valor_industrializacao` e respectivos `qtd_*`.
- **Armadilha:** `parse_br_num()` trata separadores decimais BR (`1.234,56`) e US (`1234.56`). Valores são **nominais**.

### 2.5 PIM-PF — Produção Industrial Mensal (`etl_pim.R`)
- **Chamada SIDRA:** `/t/8888`, `n3/26` e `n1/1`, `v/11601,11602,11603,11604,12606,12607`, `p/last%2036`, **`c544/all`** (todas as seções e atividades industriais CNAE 2.0, não apenas Indústria Geral).
- **Recorte prioritário:** grava subconjunto de confecção/vestuário/têxtil em `economia/textil/pim_pf_textil_confeccao_bruto.parquet` e marca booleanos `flag_confeccao_vestuario` e `flag_textil` na base ouro.
- **Chaves:** `nivel_territorial_codigo`, `localidade_tipo` (`"Brasil"` / `"Pernambuco"`), `uf` (`"BR"` / `"PE"`), `data_referencia` (`Date`), `ano`, **`mes`** (inteiro — não `mes_num`), `mes_codigo`, `atividade_codigo`, `atividade_nome`.
- **Métricas:** `var_interanual_pct`, `var_acumulada_ano_pct`, `var_acumulada_12m_pct`, `var_margem_sazonal_pct`, `indice_sem_ajuste_2022`, `indice_com_ajuste_2022`.
- **Armadilha:** pesquisa amostral exclusiva de UF/BR — **não** agregar nem distribuir por município. Em caso de retorno vazio, aborta com `stop()` (*fail-fast*) para evitar execução silenciosa no `ETL_AUTO.R`.

### 2.6 Economia Regional por RD (`etl_economia_regional_rd.R`)
- **Fonte e série:** BigQuery `basedosdados.br_me_rais.microdados_vinculos` (`vinculo_ativo_3112 = '1'`), **2015–2025** (`11` anos, `185` municípios de PE agregados nas `12` RDs via `df_demografia_pe.parquet` + total `BR`). Descrição `nm_setor` via `dicionario_cnae_divisoes.xlsx` (`87` divisões CNAE 2.0).
- **Deflator:** `fatores_ipca.json` (2018–2026) estendido para **2015–2017** via SIDRA `1737/2266` (base 2026), gerando `vinculos_ativos`, `massa_salarial` e `massa_salarial_real` em `df_base_rd_setor.parquet` (`26.895` linhas).
- **Indicadores (`vinculos_ativos`):**
  - `df_ql_rd.parquet` (`17.930` linhas, refs `PE`/`BR`): `flag_massa_critica = (valor >= 100 & part_rd >= 0.005)`, sem filtrar linhas.
  - `df_hhi_rd.parquet` (`132` linhas): `n_setores`, `hhi`, `hhi_norm`.
  - `df_shift_share_rd.parquet` (`50.624` linhas, refs `PE`/`BR`): janelas móveis `2a`–`5a`; `val_ini == 0` (`flag_novo_setor`) recebe `ef_estadual = 0`, `ef_estrutural = 0`, `ef_competitivo = val_fim`; `flag_setor_extinto` quando `val_fim == 0`; identidade contábil validada (`max erro = 1.819e-12`).

---

## 3. Decisões e Convenções

- **Padrão de formato:** apenas `.parquet` (leitura com `arrow::read_parquet(..., mmap = FALSE)`). Nenhum dos scripts gera `.rds`.
- **Aditividade:** os nomes dos arquivos ouro são mantidos estáveis para consumo pelos apps e pelo contrato `C:\dados\aurora\json\catalogo_dados_des_reg.json` (`docs/catalogo_dados_des_reg.md`, v1.0.0).
- **Alinhamento de inventário:** `ref/inventario_etls_aurora.csv` foi atualizado em 2026-12-22 para refletir os nomes ouro de produção.

---

## 4. Pendências Abertas

1. **QA em disco (produção):** rodar verificação de linhas/cobertura sobre os 5 Parquets de produção em `C:\dados\aurora\parquet\` (bloqueado pelo sandbox na sessão de 2026-12-22).
2. **Backlog v2 (Desenvolvimento Regional):** inclusão das 5 bases de produção no `catalogo_dados_des_reg.json` e ingestão das lacunas v2 (RAIS escolaridade/porte/CNAE 4d, SINISA/SNIS municipal, CNES, MapBiomas municipal/S2iD, Ensino Superior/EPT e Censos 2010/2022).
3. **Política de `0` vs. `NA`:** documentar na camada visual que `etl_ppm.R` e `etl_aquicultura.R` convertem `"-"`/`".."`/`"..."`/`"X"` em `0`, enquanto `etl_pam.R` e `etl_pim.R` convertem em `NA`.
