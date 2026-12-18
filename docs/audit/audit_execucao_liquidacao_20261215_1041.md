# Auditoria: Execucao x Liquidacao (2026)

- **Data/Hora:** 2026-12-15 10:41:26
- **Escopo:** Objetos R em memoria para o exercicio de `2026`

## 1. Status de Execucao dos ETLs

- `etl_liquidacao_bdpe_atual.R`: **OK**
- `etl_liquidacao_bdpe_geral.R`: **OK**
- `etl_execucao_regionalizada.R`: **OK**
- `etl_execucao_bdpe.R`: **OK**

## 2. Validacao de Conversao Texto -> Numero (`liquidacao_2026_bdpe$valor_liquido_le`)

- **Soma via `str_replace(',', '.')`:** R$ 19.216.444.467,97
- **Soma via `readr::parse_number()`:** R$ 19.216.444.467,97
- **NAs gerados na conversao:** 0

## 3. Global 2026 (R$)

| ETL | Objeto R | Linhas (2026) | Total 2026 (R$) |
| :--- | :--- | ---: | ---: |
| `etl_execucao_bdpe.R` (`liquidado`) | `execucao_bdpe_vf` | 215092 | 53.442.604.739,46 |
| `etl_execucao_bdpe.R` (`liquidado_compet`) | `execucao_bdpe_vf` | 215092 | 41.613.932.362,13 |
| `etl_liquidacao_bdpe_atual.R` | `liquidacao_2026_bdpe` | 532685 | 19.216.444.467,97 |
| `etl_execucao_regionalizada.R` | `liquidacao_convenios` | 185409 | 18.418.092.722,38 |

## 4. Por Grupo de Despesa (`GD`, 2026)

| gd | exec_bdpe_liq | exec_bdpe_comp | liq_atual | exec_reg |
| --- | --- | --- | --- | --- |
| 1 | 25.348.728.426,22 | 22.108.313.195,32 | — | — |
| 2 | 1.203.537.584,58 | 0,00 | — | — |
| 3 | 18.789.468.496,75 | 14.799.083.625,77 | 15.032.381.478,85 | 14.249.006.841,72 |
| 4 | 5.175.779.654,55 | 4.359.886.426,09 | 3.867.535.146,40 | 3.855.205.049,07 |
| 5 | 365.331.533,90 | 346.649.114,95 | 316.527.842,72 | 313.880.831,59 |
| 6 | 2.559.759.043,46 | 0,00 | — | — |
| 9 | 0,00 | 0,00 | — | — |

## 5. Por Modalidade (`2 digitos`, 2026)

| mod | exec_bdpe_liq | exec_bdpe_comp | liq_atual | exec_reg |
| --- | --- | --- | --- | --- |
| 20 | 138.273.526,76 | 109.634.975,68 | 114.315.603,78 | — |
| 30 | 0,00 | 0,00 | — | — |
| 40 | 879.485.341,00 | 731.150.651,18 | 759.664.623,53 | 759.664.623,53 |
| 41 | 292.788.307,98 | 247.052.018,53 | 220.291.478,84 | 220.291.478,84 |
| 50 | 3.028.642.660,90 | 2.600.022.202,66 | 2.423.652.308,29 | 2.423.652.308,29 |
| 60 | 13.175.889,00 | 9.475.939,00 | 7.841.438,00 | — |
| 67 | 90.019.468,92 | 73.701.861,73 | 72.127.895,12 | — |
| 71 | 1.439.113,00 | 0,00 | — | — |
| 80 | 12.101.210,99 | 12.101.210,99 | 12.101.210,99 | — |
| 90 | 46.351.251.906,65 | 35.616.202.647,75 | 15.014.484.311,72 | 15.014.484.311,72 |
| 91 | 2.635.427.314,26 | 2.214.590.854,61 | 591.965.597,70 | — |
| 92 | 0,00 | 0,00 | — | — |
| 93 | 0,00 | 0,00 | — | — |
| 99 | 0,00 | 0,00 | — | — |

## 6. Caso de Auditoria (`2026 / Acao 4529 / Subacao A140 / Fonte 0540000000 / GD 3`)

| mod | exec_bdpe_liq | exec_bdpe_pago | liq_atual | exec_reg |
| --- | --- | --- | --- | --- |
| 40 | 54.527.988,68 | 47.870.237,75 | 47.870.237,75 | 47.870.237,75 |
| 90 | 33.189.825,56 | 29.784.365,93 | 25.857.671,88 | 25.857.671,88 |

