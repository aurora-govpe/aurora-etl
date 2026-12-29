# aurora-etl

Repositório central de engenharia de dados e pipelines (ETL) para a plataforma **Aurora** (e preparado para novas plataformas como **Argos**).

## 1. Arquitetura de Pastas e Dados

Este repositório não armazena dados binários. Ele lê as fontes de entrada da **camada bruta (*Raw*)** e escreve os dados consolidados e otimizados na **camada de consumo (*Out*)** dos aplicativos.

| Ambiente | Entrada (Raw / Bronze) | Saída (Curated / Gold) |
| :--- | :--- | :--- |
| **Windows (Local)** | `C:\dados\dados brutos\aurora` | `C:\dados\aurora` |
| **Linux (Servidor)** | `/srv/dados_brutos/aurora` | `/srv/dados/aurora` |
| **Futuro: Argos** | `C:\dados\dados brutos\argos` | `C:\dados\argos` |

## 2. Variáveis de Ambiente

Os caminhos são resolvidos dinamicamente por [`R/paths.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/R/paths.R). Você pode sobrescrever os diretórios definindo no seu `.Renviron`:

```ini
AURORA_RAW_DIR="C:/dados/dados brutos/aurora"
AURORA_DATA_DIR="C:/dados/aurora"

# Para novas plataformas
ARGOS_RAW_DIR="C:/dados/dados brutos/argos"
ARGOS_DATA_DIR="C:/dados/argos"

# Garage (S3) via túnel SSH automático
AWS_AURORA_KEY_ID="sua_key_id"
AWS_AURORA_ACCESS_KEY="sua_secret_key"
GARAGE_SSH_HOST="usuario@servidor"

# Opcional (homologação): redireciona escritas para prefixo temporário no Garage
# GARAGE_SHADOW_PREFIX="tmp/homolog_fiscal"
```

Se as variáveis não forem informadas, o sistema detecta o SO e aplica os padrões padrão automaticamente.

## 3. Sincronização com Garage (S3) e Google Drive

Os ETLs (a partir da subpasta `etl/fiscal/`) operam em modo **Local-First + Garage S3** via [`R/garage_s3.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/R/garage_s3.R):
- **Leitura (`s3_ensure_local`):** lê direto do disco se atualizado; baixa do Garage apenas se ausente ou mais novo no remoto (com fallback offline com `warning()` caso já exista cópia local).
- **Escrita (`s3_sync_up`):** grava localmente e envia a atualização para o bucket `dados` no Garage via túnel SSH automático (`with_garage_tunnel`).
- **Setup em máquina nova:** siga o passo a passo em [`docs/guia_setup_garage_dev.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/docs/guia_setup_garage_dev.md).

### Fontes do Google Drive (`fiscal`)
Para desacoplar os scripts R da API do Google Drive/Sheets durante a execução, as planilhas do Drive são espelhadas para `C:\dados\dados brutos\gdrive\fiscal\` e para `raw/gdrive/fiscal/` no Garage usando `rclone` (`remote` `gdrive:` configurado com a conta de serviço).

Sempre que uma planilha for atualizada no Google Drive, execute o script automatizado na raiz do repositório (duplo clique ou terminal):
```bat
sync_gdrive_fiscal.bat
```
Para execução automatizada/agendada (sem `pause` ao final), use:
```bat
sync_gdrive_fiscal.bat --no-pause
```
> **Agendamento no Windows (opcional):** você pode agendar via Agendador de Tarefas (`schtasks`), por exemplo diariamente às 06:00, executando `sync_gdrive_fiscal.bat --no-pause` antes dos ETLs.

Arquivos espelhados por [`R/sync_gdrive_fiscal.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/R/sync_gdrive_fiscal.R):

| Arquivo Local (`C:\dados\dados brutos\gdrive\fiscal\`) | Prefixo no Garage | Script Consumidor |
| :--- | :--- | :--- |
| `op_cred.xlsx` | `raw/gdrive/fiscal/op_cred.xlsx` | `etl/fiscal/etl_op_cred.R` |
| `convenios_receita.xlsx` | `raw/gdrive/fiscal/convenios_receita.xlsx` | `etl/fiscal/etl_convenios_receita.R` |
| `cota_icms_distribuicao.xlsx` | `raw/gdrive/fiscal/cota_icms_distribuicao.xlsx` | `etl/fiscal/etl_cota_icms.R` |
| `cota_icms_simulacao.xlsx` | `raw/gdrive/fiscal/cota_icms_simulacao.xlsx` | `etl/fiscal/etl_cota_icms.R` |
| `emendas_bd_geral.xlsx` | `raw/gdrive/fiscal/emendas_bd_geral.xlsx` | `etl/fiscal/etl_emendas.R` |
| `liquidacao_gastos.xlsx` | `raw/gdrive/fiscal/liquidacao_gastos.xlsx` | `etl/fiscal/etl_liquidacao_bdpe_geral.R` |

### Pendências da Migração (O que ainda falta)
Todos os **123 scripts R executáveis** em `etl/`, os **4 scripts Python** em `etl/` e os **19 scripts Python** em `rpa/` já estão integrados ao Garage S3 (`R/garage_s3.R` e `Python/garage_s3.py`). As entradas do Google Drive de `fiscal`, `iniciativas`, `municipios`, `saude`, `conectividade`, `regic` e `seguranca` já estão espelhadas no Garage e automatizadas via [`sync_gdrive_all.bat`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/sync_gdrive_all.bat) (ou [`sync_gdrive_fiscal.bat`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/sync_gdrive_fiscal.bat) para `fiscal` isolado).

Permanece pendente apenas (por opção, aguardando compartilhamento com `r-sheets-hugo-5cbf046d3e22.json`):
- **2 planilhas da raiz com OAuth pessoal:**
  - `educacao_obras` em `etl/etl_educacao_escolas.R`
  - `seduh_sehab_areas` em `etl/etl_iniciativas_areas.R`

> Histórico completo de alterações em [`CHANGELOG.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/CHANGELOG.md).

## 4. Como Executar

### Execução Completa (Pipeline Central)
Abra o R/RStudio na raiz do projeto e execute:
```r
source("run_pipeline.R")
```
Ou diretamente o orquestrador:
```r
source("etl/ETL_AUTO.R")
```
> **Dica:** a variável `periodicidade` na linha 18 de [`etl/ETL_AUTO.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/etl/ETL_AUTO.R) define qual(is) bloco(s) rodam (`"diario"`, `"semanal"`, `"mensal"`, etc.). Credenciais (`credentials.yml`) e insumos brutos de RPAs/ETLs devem ficar em `AURORA_RAW_DIR` (`C:\dados\dados brutos\aurora`), nunca em `data/` do repositório.

### Execução de um Módulo Específico
Cada script pode ser executado individualmente. Eles carregam automaticamente o `paths.R`:
```r
source("etl/etl_00_iniciativas_global.R")
source("etl/fiscal/etl_emendas.R")
```

## 5. Estrutura do Repositório

```text
aurora-etl/
├── .agents/skills/          # Skills operacionais (auditoria-dados, mapeamento-dados-nt, criar-etl-aurora, qa-pos-etl, etc.)
├── .gitignore               # Protege dados, tokens e temporários
├── AGENTS.md                # Guardrails e padrão operacional para agentes
├── CHANGELOG.md             # Registro contínuo de alterações
├── README.md                # Documentação técnica
├── run_pipeline.R           # Ponto de entrada principal
├── sync_gdrive_fiscal.bat   # Sincronização automática Drive -> Disco -> Garage (fiscal)
│
├── docs/audit/              # Relatórios de auditoria do agente e dos scripts (audit_<tematica>_YYYYMMDD_HHMM.md)
│
├── R/                       # Utilitários compartilhados e scripts de auditoria
│   ├── audit/               # Scripts R de auditoria sob demanda (saídas em docs/audit/)
│   ├── paths.R              # Resolução dinâmica de caminhos (Win/Linux)
│   ├── garage_s3.R          # Cliente Local-First e sync com Garage (S3)
│   ├── sync_gdrive_fiscal.R # Espelhamento automatizado das fontes Drive de fiscal
│   ├── utils.R              # Funções utilitárias auxiliares
│   └── esquemas_de_dados.R  # Esquemas e dicionários estruturados
│
└── etl/                     # Scripts do Pipeline de Dados
    ├── etl_00_iniciativas_global.R
    ├── etl_01_iniciativas_compesa.R
    ├── ...
    ├── etl_05_iniciativas_join.R
    ├── ETL_AUTO.R           # Orquestrador sequencial
    ├── fiscal/              # Pipelines do domínio orçamentário e fiscal
    ├── municipios/          # Pipelines demográficos, IBGE e territoriais
    └── ...                  # Demais domínios setoriais
```

## 6. Execução Orçamentária Regionalizada (`etl/fiscal/etl_execucao_regionalizada.R`)

O pipeline [`etl/fiscal/etl_execucao_regionalizada.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/etl/fiscal/etl_execucao_regionalizada.R) gera `efisco_liquidacao_convenios.parquet`, `efisco_dim_credor_convenios.parquet` e `efisco_bridge_convenio_credor.parquet` combinando **local da execução/repasse** e **sede do estabelecimento (CNPJ)**:

- **Escopo e limpeza:** exclui grupos `1`, `2` e `6`; mantém modalidades `40`, `41`, `50`, `70`–`76` (normalizadas para `70`) e `90`; remove UGs fora do Executivo Estadual/encargos (`ALEPE`, `DPPE`, `ENCARGOS-*`, `FUNAFIN`, `MPPE`, `TJPE`, `TCE`, `TCE-PE`, `TCPE`), credores de diárias/folha e modalidade `90` com credor municipal (tributos).
- **Regionalização territorial (`is_regionalizado = 1`):**
  - **Transferências (`40`, `41`, `50`, `70`):** atribuídas ao município do CNPJ do credor (`criterio_regionalizacao = "Transferência"`).
  - **De-Para Ação/Credor (`de_para_tricentenario_acoes.xlsx`):** subações do Hospital do Tricentenário (raiz CNPJ `10583920`) com município preenchido são atribuídas à unidade hospitalar real (`"De-Para Ação/Credor"`); novas subações são catalogadas automaticamente e linhas em branco/`"-"` seguem a regra geral.
  - **UGs Hospitalares (Mod. `90`):** `HAM`, `HBL`, `HGV`, `HOF`, `HR` → Recife (`2611606`); `HRA` → Caruaru (`2604106`) (`"UG Hospitalar"`).
  - **Mães de Pernambuco (`4731-2335`, Mod. `90`):** rateio proporcional anual por município usando `maes_raw.parquet` (`"Rateio Mães PE"`).
  - **UG `CTM` (Mod. `90`):** rateio proporcional pela matriz O-D VEM (`od_municipios.parquet`, Critério A — demanda ponderada por `tipo_dia` `21/4/5` e alocação 50/50 Origem–Destino nos 15 municípios da RMR + Paudalho) (`"Rateio O-D CTM"`).
  - **Chapéu de Palha (`4094-0348`, Mod. `90`):** rateio proporcional para `2020–2026` usando `df_pcp.parquet` (82 municípios) (`"Rateio Chapéu de Palha"`).
- **Não regionalizado (`is_regionalizado = 0`):** restante da modalidade `90` (`"Sede CNPJ (não regionalizado)"`), mantido fora dos mapas municipais, mas disponível para totais gerais e KPIs econômicos.
- **Ótica econômica (sede do CNPJ):** `cod_ibge_credor`, `municipio_credor`, `uf_credor` e `origem_estabelecimento` (`"PE"`, `"Fora de PE"`, `"Não identificado"`) preservam sempre o estabelecimento liquidado.

> Detalhes técnicos e pendências em [`.antigravity/knowledge/aurora-etl_contexto_execucao_regionalizada.md`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/.antigravity/knowledge/aurora-etl_contexto_execucao_regionalizada.md).

## 7. Backlog

- **Transporte público urbano (GTFS):** integrar o feed GTFS estático do **Grande Recife Consórcio de Transporte (CTM)** (Condepe/Fidem / Mobility Database) ao painel espacial `H3 res 8` para medir acessibilidade real a paradas, terminais integrados, BRT/metrô e frequência de viagens/hora no pico (e avaliar cobertura complementar via OpenStreetMap/`osmdata` para polos do interior).
