# Habitação, renda e população em Pernambuco

## Leitura para o painel

Na execução local, 6 dos 119 locais com registros concluídos ou em execução estão no quinto de menor renda (5,04% dos locais para 20,06% da população classificada). A composição por programa explica boa parte do resultado. Os 87 locais de Cheque Esperança / Prédio Caixão estão em Q4 ou Q5. Nos demais programas, 6 de 32 locais estão em Q1 (18,75%). A renda caracteriza o entorno, sem identificar a renda dos beneficiários.

| Quintil estadual | Renda média dos responsáveis até (R$) | População (%) | Locais concluídos ou em execução | Locais da carteira |
|---|---:|---:|---:|---:|
| Q1 | 1.136,06 | 20,06 | 6 | 22 |
| Q2 | 1.370,21 | 19,99 | 12 | 17 |
| Q3 | 1.637,98 | 19,97 | 5 | 9 |
| Q4 | 2.155,88 | 20,05 | 37 | 46 |
| Q5 | Sem limite | 19,93 | 59 | 72 |

O índice de concentração em Q1 é 0,25 para concluídas ou em execução e 0,66 para a carteira completa. Restringindo o denominador aos municípios com local em cada cenário, os índices passam a 0,57 e 1,14. Esses recortes têm universos distintos (28 e 48 municípios). A associação estadual reflete também a distribuição geográfica das fontes.

### Onde investigar

Em Q1, cerca de 1.734.035 dos 1.807.923 moradores estimados (95,91%) estão em 42.199 células sem local concluído ou em execução na própria célula ou nas adjacentes. Com toda a carteira, são 1.692.160 (93,60%) em 42.117 células. A proximidade é topológica e não mede atendimento, raio em metros ou tempo de viagem.

| Município | Moradores estimados de Q1 sem local concluído ou em execução próximo | Locais concluídos ou em execução no município |
|---|---:|---:|
| Araripina | 44.348 | 0 |
| Caruaru | 34.493 | 0 |
| Águas Belas | 34.264 | 0 |
| Ouricuri | 32.836 | 0 |
| Buíque | 32.474 | 0 |
| Jaboatão dos Guararapes | 18.499 | 16 |
| Caetés | 18.048 | 2 |
| Serra Talhada | 17.937 | 1 |

As primeiras cinco linhas indicam onde conferir a disponibilidade de coordenadas. As últimas três destacam as maiores lacunas dentro dos municípios já representados. Para investigar células específicas, filtre `lacuna_q1_carteira` e ordene por `pop_ph` decrescente. As primeiras são Goiana (`88818315bdfffff`), Condado (`8881831499fffff`) e Águas Belas (`8881aa803bfffff`).

**Aviso a exibir no mapa** — Ausência de ponto georreferenciado próximo pode refletir cadastro incompleto. A camada contém 202 de 263 linhas da SEHAB e 47 de 2.952 da PERPART. Há linhas agregadas e sem localização. Um local pode reunir vários registros. A contagem não mede famílias, unidades ou investimento.

## Contrato de dados

O script [etl_habitacao_h3.R](../etl/mapas/etl_habitacao_h3.R) lê apenas `df_habitacao_pontos.parquet` e `renda_h3_res8_pe.parquet`. Executar na raiz com `Rscript etl/mapas/etl_habitacao_h3.R --local` após atualizar as entradas. Requer arrow e h3r. Sem a opção local, usa o Garage. Os quatro Parquets ficam em `DIR_OUT_AURORA/parquet`. Nenhum contém geometria.

| Arquivo | Chave | Uso |
|---|---|---|
| habitacao_h3_hexagonos.parquet | id_hex | 114.211 células H3 res. 8. Associar ao GeoJSON existente geojson/renda_h3_res8_pe.geojson por id_hex como texto. |
| habitacao_h3_pontos.parquet | id_registro | 249 linhas. Plotar longitude, latitude em WGS84. Agrupar por id_local após filtros. |
| habitacao_h3_quintis.parquet | cenario, recorte, quintil | 20 linhas para o gráfico e indicadores de concentração. |
| habitacao_h3_municipios.parquet | ibge7 | 185 municípios. Ordenar por pop_lacuna_ativo ou pop_lacuna_carteira. |

- **Cenários** — `ativo` inclui Concluída e Em execução (190 registros). `carteira` inclui todos os status, inclusive ausentes. Exibir o nome completo do cenário. Recortes disponíveis em quintis são `PE` e `municipios_com_local`.
- **Identificação** — `id_registro` vale para a versão da fonte. `id_local` combina latitude e longitude com sete casas decimais. Não deslocar pontos coincidentes. Em pontos, `ibge7` é o município da fonte e `ibge7_hex` o dominante do H3. Um ponto do Recife cai em célula atribuída a Olinda. Nos agregados prevalece o município da célula. Manter códigos IBGE e H3 como texto.
- **Renda** — `avg_inc_resp` é a média dos responsáveis do Censo 2022 distribuída na malha com CNEFE. Ordenar as células elegíveis pela renda e acumular `pop_ph`. Cortes em 20%, 40%, 60% e 80%, incluindo empates na faixa inferior. Manter os cortes estaduais ao filtrar. Há 60.389 células elegíveis. Quintil nulo em 53.813 células sem população e em 9 com população sem renda (65,43 moradores estimados). Renderizar nulos separadamente. Todos os pontos tiveram quintil.
- **Mapa** — `registros_*` conta linhas e `locais_*` conta coordenadas distintas na célula. `proximo_*` indica presença no disco H3 de raio 1, inclusive entre municípios. `lacuna_q1_*` exige Q1 e ausência nesse disco. Para distinguir uma célula sem ponto com vizinho atendendo ao critério, use `locais_* = 0` e `proximo_* = true`. Não interpretar falso em lacuna como atendimento.
- **Indicadores** — `indice = fracao_locais / fracao_pop`. Um valor 1 representa proporcionalidade. As frações estão entre 0 e 1. Para o percentual municipal, dividir `pop_lacuna_*` por `pop_q1` e exibir indisponível quando o denominador for zero. Arredondar só na exibição. Não somar população após juntar com registros individuais.
- **Filtros** — Os agregados são válidos para os dois cenários completos. Ao filtrar iniciativa ou fonte, recalcular distintos, discos e indicadores a partir dos pontos filtrados ou manter os agregados claramente rotulados como totais. Aplicar recorte municipal depois do cálculo da vizinhança. Sem dimensão temporal comum às intervenções.

### Sensibilidade nas divisas

A entrega mantém os valores publicados da malha local. Em [etl_renda_h3_cnefe.R](../etl/mapas/etl_renda_h3_cnefe.R#L162), a soma de n_resp substitui os pesos individuais antes do cálculo da média. Nos 185 caches municipais, 2.475 células compartilhadas diferiram da média ponderada por mais de R$ 0,011. Em teste separado, com pesos originais e novos quintis, o limite de Q1 passou a R$ 1.140,58. Permaneceram 6 locais concluídos ou em execução em Q1 e a carteira passou de 22 para 21. A população de Q1 sem local concluído ou em execução próximo passou a cerca de 1.739.592. Os cinco primeiros municípios permaneceram na mesma ordem. Revalidar os números após eventual correção da malha de origem.
