# Handover para Aplicações (Backend Go + Frontend JS) — Correções da Camada Gold & Novas Camadas Georreferenciadas

**Data:** 2026-12-16  
**Origem:** Repositório `aurora-etl` (`DIR_OUT_AURORA/parquet/` e `DIR_OUT_AURORA/geojson/`, sincronizados com o Garage S3 bucket `dados`)  
**Ação inicial obrigatória no repositório da aplicação:** ressincronizar os diretórios locais `data/parquet/` e `data/geojson/` a partir do Garage S3 e remover eventuais *workarounds* de contorno aplicados no backend/frontend.

---

## Resumo Executivo

| # | Demanda | Status | Artefatos Atualizados / Criados | Impacto Direto na Aplicação |
| :-: | :--- | :--- | :--- | :--- |
| 1 | Saúde CONDEPE/FIDEM (`100% NULL`) | **Corrigido** | `parquet/saude_sih_condepe_ref_pe.parquet`, `parquet/painel_redes_municipios_pe.parquet`, `parquet/painel_redes_imediata_pe.parquet` | 184/185 municípios preenchidos com tempos e retenção de média/alta complexidade (apenas Noronha `NULL`). |
| 2 | `pct_agua_rede` e `pct_esgoto_rede` com datas seriais (`46031`–`46383`) e `ano = NULL` | **Corrigido + Fonte explícita** | `parquet/df_indicadores.parquet`, `parquet/infraestrutura_mun_redes_pe.parquet`, `parquet/infraestrutura_redes_pe.parquet`, `parquet/painel_redes_municipios_pe.parquet`, `parquet/painel_redes_imediata_pe.parquet` | Valores válidos (`[1.02%, 96.0%]`), `ano = 2026`, `mes_referencia = "08/2026"`, e coluna aditiva `fonte_saneamento` explícita (**CadÚnico/MDS**). |
| 3 | `regic_pe_main.parquet` zerado / `NaN` | **Corrigido (mantido ativo)** | `parquet/regic_pe_main.parquet` | 166/168 nós com `pib` e `acessibilidade_from > 0`; `0` valores `NaN`. |
| 4 | Aderência municipal das 27 divisões (Comparador A × B) | **Novo Parquet** | `parquet/regic_divisoes_municipios_pe.parquet` | Tabela wide `185 × 30` com as 27 classificações por município (`ibge7`) para mapa **Coincide vs. Diverge** e recorte por unidade. |
| 5 | Equipamentos georreferenciados de Educação | **Novos GeoJSONs + Parquet** | `geojson/escolas_pe.geojson`, `geojson/ies_campus_pe.geojson`, `parquet/educacao_ies_campus_pe.parquet` | `1.098` escolas ativas (estaduais e federais, com flags `is_ete` e `is_erem`) + `157` sedes/campi presenciais de IES em `EPSG:4326`. |

---

## Detalhamento Técnico e Contratos de Dados

### 1. Saúde CONDEPE/FIDEM (`saude_sih_condepe_ref_pe.parquet` e `painel_redes_municipios_pe.parquet`)

* **O que foi corrigido:** `etl/saude/etl_sih_fluxos_pe.R` foi ajustado para ler corretamente a hierarquia de `condepe_fidem/data.json` (`s$tMed$m`, `s$refNome$imed$m`, `s$of$leitos`, etc.).
* **Cobertura validada:**
  * `saude_sih_condepe_ref_pe.parquet` (**368 linhas** = 184 municípios continentais × `media` e `alta`):
    * `tempo_medio_min`, `pct_local`, `pct_na_regiao`, `centro_ref_nome`, `internacoes_condepe`, `leitos_sus_mun`: **368/368** preenchidos.
    * `tempo_fora_min`: **359/368** preenchidos (`NA` quando não há deslocamento externo).
    * `pct_no_centro_ref`: **312/368** preenchidos (`NA` legítimo quando o próprio município é o polo ou não possui fluxo para o centro imediato).
  * `painel_redes_municipios_pe.parquet` (**185 linhas × 91 colunas**):
    * `saude_m_tempo_med_min`, `saude_m_pct_local`, `saude_m_centro_ref`, `saude_a_tempo_med_min`, `saude_a_pct_local`, `saude_a_centro_ref`: **184/185** preenchidos.
    * **Atenção no frontend:** Fernando de Noronha (`ibge7 = "2605459"`) não consta na base CONDEPE (`d$saude$mun`), portanto seu `NULL` nessas 6 colunas é esperado e deve ser exibido como `"Sem dado"` / `"Não se aplica"` na UI.

---

### 2. Saneamento (`pct_agua_rede` e `pct_esgoto_rede`) — Atenção à Rotulagem da Fonte

* **O que foi corrigido:** `etl/municipios/etl_caracter_mun.R` agora consome os Parquets íntegros de `vulnerabilidade` com *parse* robusto de `referencia` (`"08/2026"`) e *guardrail* *fail-fast* (`0 <= valor <= 100`).
* **Cobertura e faixas validadas:**
  * `df_indicadores.parquet`:
    * `pct_agua_rede`: **185** linhas, `ano = 2026`, `mes_referencia = "08/2026"`, intervalo `1.61` a `87.0` (`0` registros > 100).
    * `pct_esgoto_rede`: **185** linhas, `ano = 2026`, `mes_referencia = "08/2026"`, intervalo `1.02` a `96.0` (`0` registros > 100).
  * `infraestrutura_mun_redes_pe.parquet` e `painel_redes_municipios_pe.parquet` (185 linhas): máximos `86.97%` (água) e `96%` (esgoto).
  * `infraestrutura_redes_pe.parquet` e `painel_redes_imediata_pe.parquet` (25 redes): médias ponderadas máximas `77.17%` (água) e `84.56%` (esgoto).
* **Regra obrigatória de exibição no Frontend / API:**
  * `pct_agua_rede` e `pct_esgoto_rede` **NÃO** são dados do Censo 2022 nem do SINISA. Eles medem a proporção entre **famílias cadastradas no CadÚnico (MDS, competência 08/2026)**.
  * Foi adicionada a coluna aditiva **`fonte_saneamento`** em `infraestrutura_mun_redes_pe.parquet`, `infraestrutura_redes_pe.parquet`, `painel_redes_municipios_pe.parquet` e `painel_redes_imediata_pe.parquet` contendo:
    ```text
    CadÚnico/MDS (08/2026 - Secretaria de Avaliação, Gestão da Informação e Cadastro Único)
    ```
  * Exibir essa fonte claramente nos rótulos, tooltips e notas metodológicas para não misturar o conceito com cobertura domiciliar universal (Censo 2022 / SINISA).

---

### 3. `regic_pe_main.parquet` (Legado Corrigido)

* **O que foi corrigido:** em `etl/regic/regic_main.R`, corrigido o cruzamento de `pib_1000` (`ibge6` → `ibge7`) antes do cálculo gravitacional.
* **Status:** **168 linhas**, `pib` preenchido em **166/168** nós, `acessibilidade_from > 0` em **166** nós e **0 valores `NaN`** em `indice_acessibilidade_from` e `indice_acessibilidade_to`.
* **Recomendação para o app:** o arquivo foi mantido ativo por ser dependência de outros ETLs internos, porém os novos módulos do painel de Redes Urbanas devem continuar usando **`regic_redes_particao_pe.parquet`** + **`painel_redes_municipios_pe.parquet`** (que cobrem todos os **185 municípios** e trazem os indicadores atualizados).

---

### 4. Comparador de Divisões 27×27 por Município (`parquet/regic_divisoes_municipios_pe.parquet`)

* **Arquivo novo:** `parquet/regic_divisoes_municipios_pe.parquet` (**185 linhas × 30 colunas**, chave primária única `ibge7`, `0` duplicidades).
* **Colunas exatas:**
  * Chaves: `ibge7`, `ibge6`, `municipio`
  * As 27 divisões (nomes idênticos a `divisao_origem_key` / `divisao_alvo_key` de `regic_aderencia_divisoes_pe.parquet`):
    * **Redes urbanas:** `r18i`, `r18r`, `r11`
    * **Regionalizações do Estado:** `rd`, `saude`, `macro`, `gre`, `fiscal`, `dro`
    * **Regionalizações IBGE:** `imediata`, `intermediaria`
    * **Redes temáticas (imediata `_i` e regional `_r`):** `t_comercio_i`, `t_comercio_r`, `t_saude_bm_i`, `t_saude_bm_r`, `t_saude_alta_i`, `t_saude_alta_r`, `t_ensino_i`, `t_ensino_r`, `t_cultura_i`, `t_cultura_r`, `t_aeroporto_i`, `t_aeroporto_r`, `t_jornais_i`, `t_jornais_r`, `t_transporte_i`, `t_transporte_r`
* **Cobertura:** **184** municípios continentais preenchidos; Fernando de Noronha (`2605459`) está presente na tabela com `NA` nas 27 divisões para manter a chave de 185 municípios.
* **Como implementar no backend o mapa binário Coincide vs. Diverge (Divisão A × Divisão B) e aderência por unidade:**
  1. Cruzar `regic_divisoes_municipios_pe.parquet` com `pop_2022` (de `regic_redes_particao_pe.parquet` ou `painel_redes_municipios_pe.parquet`) via `ibge7` (ignorando municípios onde A ou B for `NULL`).
  2. Para cada classe $a \in A$, somar `pop_2022` agrupada por classe $b \in B$ e definir a **classe modal $b^*(a)$** como a classe de $B$ com maior soma populacional dentro de $a$ (mesma regra usada em `etl/regic/etl_redes_urbanas_pe.R` para gerar `regic_aderencia_divisoes_pe.parquet`).
  3. Para cada município $m$:
     * `coincide = (B[m] == b*(A[m]))` → alimenta o mapa binário **Coincide vs. Diverge**.
     * A aderência específica da unidade $a$ é dada por $\frac{\sum_{m \in a,\, \text{coincide}} \text{pop}(m)}{\sum_{m \in a} \text{pop}(m)}$ (ou em número de municípios).

---

### 5. Equipamentos Georreferenciados de Educação (Padrão `EPSG:4326`)

Ambas as camadas seguem o mesmo padrão espacial de `geojson/hospitais_sus_pe.geojson` (`EPSG:4326`, coordenadas `longitude` e `latitude` explícitas também nos atributos).

#### 5.1 `geojson/escolas_pe.geojson` (**1.098 feições**, 0 geometrias vazias)
* **Escopo:** escolas **ativas** das redes **Estadual (`1.072`)** e **Federal (`26`)** em Pernambuco (INEP Censo Escolar `2025` via `geobr`).
* **Destaques:** `58` escolas identificadas com `is_ete = true` e `608` com `is_erem = true`.
* **Propriedades exatas:**
  `co_entidade`, `no_entidade`, `rede` (`"Estadual"` / `"Federal"`), `localizacao` (`"Urbana"` / `"Rural"`), `is_ete` (boolean), `is_erem` (boolean), `ibge7`, `ibge6`, `municipio`, `regiao_de_desenvolvimento`, `gerencia_regional_de_educacao`, `endereco`, `bairro`, `cep`, `precisao_geo`, `ano_censo` (`2025`), `longitude`, `latitude`.

#### 5.2 `geojson/ies_campus_pe.geojson` e `parquet/educacao_ies_campus_pe.parquet` (**157 unidades**, 0 geometrias vazias)
* **Escopo:** sedes de IES sediadas em PE + campi presenciais em PE (cobrindo **35 municípios**, fonte INEP Censo da Educação Superior `2024`).
* **Geocodificação:** **114 sedes** geocodificadas no endereço via `geocodebr`/CNEFE (`numero`: 36, `numero_aproximado`: 35, `logradouro`: 17, `cep`: 23, `localidade`: 3) e **43 unidades** (4 sedes sem CEP no INEP + campi presenciais fora do município sede) posicionadas no ponto da sede municipal (`precisao_geo = "sede_municipal"`).
* **Propriedades exatas:**
  `co_ies`, `no_ies`, `sg_ies`, `rede` (`"Pública"` / `"Privada"`), `categoria_adm`, `tipo_unidade` (`"sede_ies"` / `"campus_presencial_fora_sede"`), `ibge7`, `ibge6`, `municipio`, `regiao_de_desenvolvimento`, `gerencia_regional_de_educacao`, `cursos_presenciais`, `matriculas_presenciais`, `endereco_sede`, `bairro_sede`, `cep_sede`, `precisao_geo`, `ano_censo` (`2024`), `longitude`, `latitude`.
* **Recomendação de UI no mapa:** quando `precisao_geo == "sede_municipal"` (ou `tipo_unidade == "campus_presencial_fora_sede"`), exibir aviso sutil no tooltip indicando coordenada aproximada na sede do município (e aplicar leve *jitter* / *cluster* no mapa caso haja mais de um campus no mesmo município).

---

## Checklist Rápido para o Agente de Aplicações

1. [ ] Sincronizar `data/parquet/` e `data/geojson/` a partir do Garage S3 (verificando `saude_sih_condepe_ref_pe.parquet`, `df_indicadores.parquet`, `infraestrutura_*`, `painel_redes_*`, `regic_pe_main.parquet`, `regic_divisoes_municipios_pe.parquet`, `escolas_pe.geojson`, `ies_campus_pe.geojson`, `educacao_ies_campus_pe.parquet`).
2. [ ] Remover eventuais *fallbacks*/trativas temporárias para valores > 100 em `pct_agua_rede` / `pct_esgoto_rede` e atualizar o texto/tooltip da UI para usar `fonte_saneamento` (**CadÚnico/MDS `08/2026`**).
3. [ ] Validar na UI de Redes Urbanas que as 6 métricas de saúde média/alta complexidade exibem os 184 municípios continentais (e tratam Fernando de Noronha como `Sem dado`).
4. [ ] Ligar o comparador municipal **Coincide vs. Diverge** e a fragmentação por unidade ao novo `regic_divisoes_municipios_pe.parquet`.
5. [ ] Adicionar toggle/camadas no mapa para `geojson/escolas_pe.geojson` (filtro `rede`, `is_ete`, `is_erem`) e `geojson/ies_campus_pe.geojson` (filtro `rede`, `tipo_unidade`, tooltip com `cursos_presenciais`, `matriculas_presenciais` e `precisao_geo`).
6. [ ] *(Pendência já mapeada no frontend JS)* Confirmar o alinhamento de `pib_1000` (2023) / `pib_2023_mil` (R\$ 270,47 Bi) e `pop_2022` vs. `pop_2026`.
