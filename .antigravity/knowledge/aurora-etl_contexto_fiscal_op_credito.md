# Contexto Técnico — Operações de Crédito e Execução Orçamentária (`etl/fiscal/`)

Memória persistente da frente de Operações de Crédito e Execução BDPE (destilada em 2026-12-22).

## 1. Fontes e Espelhamento (Google Drive → Garage S3)

- **Nova fonte prioritária (Drive `1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L`):**
  - Espelhada por `R/sync_gdrive_fiscal.R` e `R/sync_gdrive_all.R` para `gdrive/fiscal/op_cred_acompanhamento/`.
  - Sincronizada no Garage S3 em `raw/gdrive/fiscal/op_cred_acompanhamento/`.
  - `acompanhamento_operacoes.parquet` (13 linhas, 18 colunas): posição consolidada por operação (`gerado_em = 2026-12-21`).
  - `acompanhamento_secretarias.parquet` (2.245 linhas, 11 colunas): detalhamento por `secretaria`, `acao`, `subacao` e `exercicio` (`2023`–`2026`).
- **Fonte legada substituída:**
  - `op_cred.xlsx` (Drive `1Kd6oY6spOymnr7F7F72D4EQLe8kBFGtQODN5zAwJQAs`, aba `"Execução por Operação"`, 14 linhas).
  - O script `etl/fiscal/etl_op_cred.R` foi movido para `_legado/fiscal/etl_op_cred.R`.

## 2. Pipeline `etl/fiscal/etl_op_cred_acompanhamento.R`

Registrado em `etl/ETL_AUTO.R` (`diario`). Lê os dois Parquets do espelho local/S3 com `mmap = FALSE`, valida chaves (`!is.na(fonte_detalhada)`, `!is.na(operacao)`) e contagem não nula (*fail-fast*), gravando 3 saídas na Camada Gold (`DIR_OUT_AURORA/parquet/`):

- **`acompanhamento_operacoes.parquet` (13 linhas, tipos nativos):**
  - Chaves/datas: `fonte_detalhada` (10 dígitos com zero à esquerda, ex.: `0754005271`), `operacao`, `numero_contrato`, `exercicio_referencia` (`integer`), `gerado_em` (`POSIXct`), `data_contratacao` (`Date`), `data_desembolso` (`Date`).
  - Valores (`numeric`): `contratado`, `desembolsado`, `valor_desembolso`, `prestado_contas`, `a_desembolsar`, `liquidado`, `a_liquidar`, `saldo_executar`, `detalhado`.
  - Rastreabilidade: `origem_desembolsado`, `origem_liquidado` (`"razao"` ou `"contratado"`).
- **`acompanhamento_secretarias.parquet` (2.245 linhas, tipos nativos):**
  - Chaves: `fonte_detalhada`, `operacao`, `exercicio` (`2023`: 59; `2024`: 289; `2025`: 695; `2026`: 1.202).
  - Classificação: `secretaria`, `acao`, `subacao`, `acao_nome`, `subacao_nome`.
  - Valores (`numeric`) e metadado: `credito_detalhado`, `liquidado`, `gerado_em` (`POSIXct`).
- **`dados_op_cred.parquet` (13 linhas, 20 colunas em `character`):**
  - Camada de compatibilidade gravada em `DIR_OUT_AURORA/parquet/` e `DIR_RAW_AURORA/efisco/parquet/`.
  - Deriva `liquidado_23_a_25_c` e `liquidado_2026_d` a partir de `acompanhamento_secretarias.parquet`.
  - Lacunas conhecidas:
    - `detalhado_qlik_2026_e` permanece `NA` (inexistente na fonte nova).
    - `chave` replica `operacao` (sem apelidos manuais do Excel antigo).
    - `Caixa 149mi (PEF)` (linha sem `cod_operacao` nem `no_contrato` no Excel antigo, R\$ 149,68 mi contratados e R\$ 0 liquidado) não consta nos novos Parquets.
    - `saldo_a_distribuir_considerando_operacoes_vigentes_sob_responsabilidade_da_ggcr_k_x_h` replica `saldo_a_distribuir_k_x_h`.

## 3. Cobertura e Armadilhas (`execucao_bdpe.parquet` × Prioritário)

- **Escopo completo vs. prioritário:**
  - `execucao_bdpe.parquet` contém **35 fontes `0754*`** (R\$ 8,03 bi em `liquidado_compet` e R\$ 10,13 bi em `liquidado`).
  - O portfólio prioritário (13 fontes) cobre **94,3%** do `liquidado_compet` (R\$ 7,48 bi antes da atualização de 21/12/2026; R\$ 7,58 bi após).
  - Ficam fora do prioritário **22 fontes `0754*`** (R\$ 449,07 mi em `liquidado_compet`), lideradas por: `0754005200` (R\$ 108,20 mi), `0754004757` (R\$ 94,21 mi), `0754005226` (R\$ 64,95 mi), `0754005127` (R\$ 48,73 mi), `0754002853` (R\$ 47,24 mi) e `0754005161` (R\$ 29,13 mi).
- **Consistência interna (`acompanhamento_operacoes` × `acompanhamento_secretarias`):**
  - `detalhado` fecha exatamente (`diff = 0`) com `sum(credito_detalhado[exercicio == 2026])` nas 13 operações.
  - `liquidado` fecha em 11/13 operações; diverge apenas em `0754005271` (`BB 900`: R\$ 900,00 mi vs. R\$ 904,16 mi) e `0754005321` (`BB 197`: R\$ 197,66 mi vs. R\$ 198,11 mi), pois `acompanhamento_operacoes` usa `origem_liquidado = "contratado"`.
- **Regime contábil do Liquidado:**
  - `acompanhamento_operacoes.parquet` consolida via razão contábil/contratado (**R\$ 8,16 bi**).
  - Em `execucao_bdpe.parquet`, `liquidado_compet` soma **R\$ 8,03 bi** (exclui RAP/exercícios anteriores) e `liquidado` soma **R\$ 10,13 bi** (diferença de R\$ 2,10 bi, sendo R\$ 1,95 bi concentrados em 2026).

## 4. Correções em `etl/fiscal/etl_execucao_bdpe.R`

1. **Marcador `is_op_cred`:** alterado de `%in% codigos_op_credito` (limitado às 13 prioritárias) para `str_detect(str_remove(coalesce(fonte_detalhada_cod, ""), "^0+"), "^754")`, capturando todas as 35 fontes `0754*`.
2. **Preservação de `dotacao_autorizada` e `empenhado` (2015–2025):**
   - Nos arquivos anuais históricos (`execucao_2015.parquet`–`execucao_2025.parquet`), `dotacao_autorizada` e `empenhado` ficam exclusivamente nas linhas `mes == 99`, enquanto `liquidado` e `pago` ficam em `mes != 99`.
   - O antigo `filter(mes != 99)` em `execucao_base_filtrada` descartava `dotacao_autorizada` e `empenhado` de 2015–2025 (deixando `Empenhado` só de 2026, menor que `Liquidado` 2017–2026).
   - Substituído por `mutate(mes = ifelse(mes == 99, 1, mes))`, mantendo `orcamento_bdpe.parquet` intacto e fechando a cadeia orçamentária sem quebrar filtros mensais (`1`–`12`).
3. **Série validada (`is_op_cred == TRUE`, 35 fontes):**
   - `2017–2022`: `liquidado_compet` = R\$ 10,1 mi (demais zerados).
   - `2023`: Dotação R\$ 3,62 bi | Empenhado R\$ 700,2 mi | `liquidado` R\$ 700,2 mi | `liquidado_compet` R\$ 712,2 mi | Pago R\$ 697,4 mi.
   - `2024`: Dotação R\$ 2,37 bi | Empenhado R\$ 1,34 bi | `liquidado` R\$ 1,34 bi | `liquidado_compet` R\$ 1,31 bi | Pago R\$ 1,26 bi.
   - `2025`: Dotação R\$ 3,62 bi | Empenhado R\$ 2,87 bi | `liquidado` R\$ 2,87 bi | `liquidado_compet` R\$ 2,73 bi | Pago R\$ 2,67 bi.
   - `2026`: Dotação R\$ 6,95 bi | Empenhado R\$ 6,34 bi | `liquidado` R\$ 5,22 bi | `liquidado_compet` R\$ 3,27 bi | Pago R\$ 5,10 bi.
   - **Total geral:** Dotação Aut. **R\$ 16,57 bi** ≥ Empenhado **R\$ 11,26 bi** ≥ `liquidado` **R\$ 10,13 bi** ≥ Pago **R\$ 9,74 bi** (`liquidado_compet` = **R\$ 8,03 bi**).

## 5. Aplicações Consumidoras e Cuidados Operacionais

- **Apps ativos:**
  - `aurora_fiscal`: `main.go`, `handlers/op_credito.go`, `ui_modules/ui_op_credito.R`, `www/js/op_credito.js`.
  - `aurora_orcamento`: `main.go`, `handlers/op_credito.go`, `api.R`, `routers/op_credito.R`, `ui_modules/ui_op_credito.R`, `www/js/op_credito.js`.
  - Notas Técnicas estáticas (`NT-01-2026` e `NT-11-2026` em `aurora_municipios`, `aurora_convenios_despesa`, `aurora_licitacoes` e `aurora_programas`): apenas citação documental em HTML.
- **Prioridade de caminho no `aurora_fiscal/main.go` (`resolveParquetPath`):**
  - Busca `data/parquet/<arquivo>` antes de `C:/dados/aurora/parquet/<arquivo>`.
  - Ao atualizar `execucao_bdpe.parquet` ou `dados_op_cred.parquet`, manter `aurora_fiscal/data/parquet/` sincronizado (ou remover as cópias locais) antes de reiniciar o servidor.
- **Saídas completas de `etl/fiscal/etl_execucao_bdpe.R`:**
  - `DIR_OUT_AURORA/parquet/execucao_bdpe.parquet` (aplicação);
  - `DIR_OUT_AURORA/parquet/orcamento_bdpe.parquet` (aplicação, gerado antes de `execucao_base_filtrada`);
  - `DIR_RAW_AURORA/efisco/execucao/parquet/execucao_bdpe.parquet` (intermediário, também com `mes = ifelse(mes == 99, 1, mes)`).
- **Chave de junção e tipagem:**
  - Normalizar `LTRIM(CAST(fonte_detalhada AS VARCHAR), '0') = LTRIM(CAST(fonte_detalhada_cod AS VARCHAR), '0')`.
  - Em `dados_op_cred.parquet`, os valores são gravados como `character` com ponto decimal (padrão `format(..., digits = 15)`).
  - Nos handlers Go legados, `TRY_CAST(REPLACE(REPLACE(CAST(contratado_x AS VARCHAR), '.', ''), ',', '.') AS DOUBLE)` remove pontos decimais de strings; por isso, novos painéis devem consumir diretamente os campos `DOUBLE`/`numeric` de `acompanhamento_operacoes.parquet` e `acompanhamento_secretarias.parquet`.
- **Observação sobre a pasta do Drive (`1dcOINn1oYKJx1CSTGB1_3xoqmDw8cZ2L`):**
  - Além dos dois Parquets de operações de crédito, a pasta também contém `dados_convenios_despesa.xlsx` (espelhado automaticamente pelo `rclone`).
