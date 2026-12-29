# Contexto Técnico — Obras, Habitação, Censo 2022 e Painel H3 (`etl/obras/`)

Memória persistente da frente de obras civis, política habitacional, regularização fundiária, infraestrutura federal e qualidade habitacional (Pernambuco).

## 1. Pacotes e Fontes Externas
- **`realestatebr` (`1.3.0`)**: 16 datasets (`abecip`, `abrainc`, `bcb_realestate`, `bcb_series`, `cement`, `cno`, `fgv_ibre`, `mcmv`, `paic`, `pim_pf_construction`, `pnad_housing`, `rppi`, `rppi_bis`, `secovi`, `siconfi_taxes`, `sinapi`).
  - `siconfi_taxes`: IPTU/ITBI anual, 2013–2025, 184 munis PE (sem Fernando de Noronha), quebra contábil em 2018 (`account_scope`: `legacy_line` → `tax_family`).
  - `cno` e `mcmv` são baixados como Parquet direto dos *releases* do GitHub (cache em `DIR_RAW_AURORA/realestatebr/<dataset>/<versao>/`).
- **`obrasgovr` (`0.1.1`)**: API oficial `api-publica.obrasgov.gestao.gov.br` (`projeto-investimento`, `geometria`, `execucao-fisica`, `empenho`, `contrato`, `historico-situacao-cancelada-paralisada`, `estudo-viabilidade`, `data-atualizacao`). Cache `.rds` em `DIR_RAW_AURORA/obrasgov/`.
- **`ipea/brverse`**: `geocodebr` (`0.6.2`), `enderecobr` (`0.5.0`), `censobr` (Censo 2022 `Basico` e `Domicilio`), `geobr` (malha de setores 2022) e `h3jsr` (grade H3 res 8 e res 9).
- **Fontes locais estaduais**: `df_obras.parquet` (CEHAB, 1.549 linhas; versão em `df_iniciativas.parquet` tem 1.416), `df_habitacao.parquet` (SEDUH/SEHAB, 263), `gdrive/iniciativas/perpart.xlsx` (`BASE ANA_NT`, 2.952), `renda_h3_res8_pe.parquet` (114.211 hex), `raw/periferias/` (`fcu_poligonos` 849 PE + `fcu_nao_setorizadas` 37 PE + `malha_precariedade_PE.parquet` 802.824 vias OSM), `geojson/escolas_pe.geojson` (1.098), `geojson/hospitais_sus_pe.geojson` (344), `compesa_mapa_sistemas_pontos.parquet` (7).

## 2. Pipelines e Saídas Gold (`C:/dados/aurora/parquet/`)
Todos os scripts estão em `etl/obras/` (UTF-8 sem BOM, `R/paths.R` + `R/garage_s3.R`, `mmap = FALSE`, tabulares puros sem `sf` nem `list-columns`):
- `_geo_helpers.R`: decodificador OLC (Plus Code completo e curto), `geocode_enderecos_brverse()`, `geocode_ceps_brverse()`, `fetch_realestatebr_parquet()`, `load_pe_municipios_ref()`, `haversine_km()`, `in_pe_bbox()`.
- `etl_cno_pe.R`:
  - `df_cno_pe.parquet` (**53.935 × 50**, 5,22 MB, PK `cno`, **185/185** munis, **100%** `lat`/`lng`, **98,4%** sub-mun.: `geocodebr_endereco` 31.615, `plus_code_completo` 19.364, `plus_code_curto` 2.003, `geocodebr_cep` 67, `centroide_municipio` 886).
  - `df_cno_areas_pe.parquet` (**58.908 × 7**, 0,67 MB, FK `cno`).
  - `df_cno_cnaes_pe.parquet` (**63.969 × 3**, 0,53 MB, FK `cno`).
- `etl_mcmv_pe.R`:
  - `df_mcmv_projects_pe.parquet` (**1.005 × 40**, 0,11 MB, 192 códigos\* / 98,2% `lat`/`lng`, 50,8% sub-mun.: `geocodebr_endereco` 491, `geocodebr_cep` 20, `centroide_municipio` 476, `sem_coord` 18\*).
  - `df_mcmv_financing_summary_pe.parquet` (**2.148 × 28**, 0,06 MB, 179 munis, 2008–2026, centroide).
  - `df_mcmv_financing_pe.parquet` (**260.263 × 40**, 5,59 MB, 179 munis, 2005–2026, centroide).
- `etl_obrasgov_pe.R`:
  - `df_obrasgov_pe.parquet` (**6.689 × 66**, 2,34 MB, PK `id_projeto_investimento`, **185/185** munis, 99,9% `lat`/`lng`: `obrasgov_pin` 6.276, `geocodebr_endereco` 35, `geocodebr_cep` 4, `centroide_municipio` 370, `sem_coord` 4).
  - `df_obrasgov_execucao_pe.parquet` (**3.883 × 10**, 0,16 MB, FK `id_projeto_investimento`).
  - `df_obrasgov_empenhos_pe.parquet` (**4.427 × 28**, 0,26 MB, FK `id_projeto_investimento`).
- `etl_perpart_pe.R`:
  - `df_perpart_pe.parquet` (**2.952 × 30**, 0,04 MB; apenas 267 com município preenchido: 47 `perpart_informada`, 1 `geocodebr_nc`, 219 `centroide_municipio`, 2.685 `sem_coord`).
- `etl_censo2022_qualidade_habitacao_pe.R`:
  - `df_censo2022_qualidade_hab_setor_pe.parquet` (**19.578 × 48**, 0,99 MB, PK `code_tract`, 185 munis).
  - `df_censo2022_qualidade_hab_mun_pe.parquet` (**185 × 29**, 0,03 MB, PK `ibge7`).
- `etl_painel_h3_res8_pe.R`:
  - `df_painel_obras_h3_res8_pe.parquet` (**114.336 × 72**, 2,88 MB, PK `id_hex`, 185 munis). Traz os 3 quintis populacionais (`quintil_pe`, `quintil_rd`, `quintil_mun`), `flag_fcu`, `flag_rural`, `flag_descompasso_rd_q12`, `n_fontes_obras_ativas`, vias OSM (`via_prop_*`), Censo 2022 (`indice_precariedade_hab` e componentes), infra (`n_escolas`, `n_hospitais_sus`, `n_sistemas_compesa`) e colunas independentes por fonte.

## 3. Regras de Negócio e Separação Habitação × Infraestrutura
- **Habitação Social / Popular**: 100% de `MCMV` (`modality`), 100% de `SEHAB` (`financiamento`), `CNO` com `destination` em `Casa popular` (6.147) / `Conjunto habitacional popular` (2.289), `CEHAB` via regex `habita|residencial|moradia|casa|apartamento|uh` (238/1.549) e `ObrasGov` via regex `habita|moradia|minha casa|residencial|mcmv` (200/6.689).
- **Habitação de Mercado**: `CNO` com `destination` em `Residencial unifamiliar` (22.404) e `Residencial multifamiliar` (10.775).
- **Regularização Fundiária**: 100% de `PERPART` (titulação/REURB, não é obra nova).
- **Infraestrutura & Não Residencial**: 97% de `ObrasGov` (6.489), `CEHAB` não-hab (1.311) e `CNO` (`Comercial salas e lojas` 11.651, `Galpão industrial` 4.764, `Edifício de Garagens` 878).
- **Proibição de soma entre fontes**: `CNO` já captura em H3 res 9 ~88,5% de `MCMV_sub`, 86,5% de `SEHAB`, 79,2% de `CEHAB` e 64,9% de `ObrasGov`. `SEHAB × MCMV` tem 19 matches textuais exatos no mesmo município. Use colunas independentes por fonte ou `n_fontes_obras_ativas`.

## 4. Códigos Oficiais Censo 2022 (`2022_dictionary_tracts.xlsx`)
- `domicilio01`: `V00001` (permanentes ocupados = 3.183.807 PE), `V00002` (improvisados = 1.278), `V00050` (cortiço/cômodos = 4.422), `V00052` (degradada/inacabada = 633).
- `domicilio02`: água (`V00111` rede, `V00115` pipa, `V00199` encanada casa, `V00201` não encanada = 8,8%); banheiro (`V00236` comum, `V00237` buraco, `V00238` sem = 0,9%); esgoto (`V00309` rede, `V00310`/`V00311` fossa séptica, `V00312` rudimentar, `V00313` vala, `V00314` rio/mar — inadequado = 30,6%); lixo (`V00397` direta, `V00398` caçamba, `V00399` queimado, `V00400` enterrado, `V00401` terreno baldio — não coletado = 13,8%).

## 5. Armadilhas Técnicas Conhecidas e Resolvidas
- **DuckDB em `realestatebr::query_dataset()`**: exige `>= 1.5.5`, mas o binário CRAN para R-4.4 é `1.5.2`. Contornado via `fetch_realestatebr_parquet()` usando `attr(mf, "manifest_location")` (tag datada real) + `arrow::open_dataset()`.
- **`geocodebr 0.6.2` + `enderecobr 0.5.0`**: (1) rejeita nomes de coluna com ponto (`.addr_key` → `addr_key`); (2) exige **todas as 6 colunas `*_padr`** (`estado_padr`, `municipio_padr`, `logradouro_padr`, `numero_padr`, `cep_padr`, `bairro_padr`) mesmo quando `numero`/`bairro` forem `NA`. Já resolvido em `geocode_enderecos_brverse()`.
- **API `obrasgovr`**: `page_size` máximo é `200L`; `empenhos` (~520 páginas sem filtro UF) pode dar `HTTP 502` — usar retry página a página. `geometries$geometria_wkt` veio `NA` para `Par de Lat/Long`; coordenadas reais vêm de `projects$pins`.
- **Qualidade de dados**:
  - `ObrasGov` em Recife: 1.698 linhas empilhadas no ponto genérico `-8.05389, -34.88111` (já filtradas no painel H3).
  - `CNO` área: outlier `cno = 900182606671` com 187.573.278 m² (usar contagem ou `cno_area_m2_wins` limitada a 100k m²/obra).
  - `MCMV` projetos: 18 linhas `sem_coord` de 7 códigos marcados como `PE` fora dos 185 municípios; deduplicar por `operation_code`.
  - `PERPART`: 2.685/2.952 linhas sem município na planilha `BASE ANA_NT` (0 pontos sub-municipais caíram dentro de `flag_fcu = TRUE`).
  - `fcu_poligonos`: colunas em minúsculo (`sigla_uf`, `cd_uf`).

## 6. Ferramenta Externa e Consumo
- **Explorador Streamlit** (somente leitura): `C:\Users\hugo.vasconcelos\Documents\projetos\ferramentas\exploradores\explorador_obras_hab\` (`app.py`, `run_explorador.bat`, `README.md`) — 5 abas incluindo **Perfil de Coluna** (5 números de Tukey + histograma com recorte/log10; moda e proporções categóricas).
- **Consumidor Go**: os 13 Parquets já estão espelhados em `aurora_municipios/data/parquet/` (`handlers/obras_habitacao.go`).

## 7. Pendências Abertas
- Sincronizar os 13 novos Parquets com o **Garage S3** quando o túnel SSH (porta `3900`) estiver disponível.
- Avaliar registro de `etl/obras/etl_*.R` em `etl/ETL_AUTO.R` e adição de `df_censo2022_qualidade_hab_mun_pe.parquet` em `aurora_municipios/handlers/obras_habitacao.go` (atualizar comentário de 59 → 72 colunas).
- **Backlog GTFS** (documentado no `README.md`): integrar feed estático do Grande Recife Consórcio (CTM) ao painel H3 res 8.
- Melhorar completude municipal/geográfica de `perpart.xlsx` (abas alternativas / origem) e filtrar as 18 linhas anômalas fora de PE no `df_mcmv_projects_pe.parquet`.
