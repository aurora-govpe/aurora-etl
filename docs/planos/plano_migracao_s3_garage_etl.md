# Plano de Integração e Sincronização — ETLs em R, Disco Local, Google Drive e Garage (S3)

> **Escopo deste documento:** Guia técnico de handoff para implementação no repositório de ETLs em R, começando pela subpasta `fiscal`. A infraestrutura do Garage no servidor e a carga inicial de `C:\dados` já estão concluídas e validadas.

---

## 1. Estado Atual da Infraestrutura (Já Provisionado)

| Item | Configuração Validada |
|---|---|
| **Serviço S3** | Garage `dxflrs/garage:v2.6.0` (single-node, `replication_factor = 1`, `db_engine = "sqlite"`), isolado via `docker-compose.yml` no servidor |
| **Exposição** | Portas `3900` (S3 API) e `3903` (Admin API) presas em `127.0.0.1` no servidor |
| **Acesso local** | Túnel SSH automático (`ssh -N -L 3900:127.0.0.1:3900 <GARAGE_SSH_HOST>`), `endpoint = "http://127.0.0.1:3900"`, região `"garage"`, `s3_force_path_style = TRUE` |
| **Variáveis de ambiente (`.Renviron`)** | `AWS_AURORA_KEY_ID`, `AWS_AURORA_ACCESS_KEY`, `GARAGE_SSH_HOST` (alias do `~/.ssh/config`) |
| **Bucket e carga inicial** | Bucket `dados` — **2.303 objetos / 7,505 GiB** já enviados via `rclone` |

### Mapeamento atual de prefixos (Disco ↔ Garage)

| Pasta Local (`C:\dados`) | Prefixo no Bucket `dados` |
|---|---|
| `C:\dados\aurora\` | `aurora/` |
| `C:\dados\mulungu\` | `mulungu/` |
| `C:\dados\dados brutos\aurora\` | `raw/aurora/` |
| *(Novo)* Espelho Google Drive | `raw/gdrive/<projeto>/` *(sugerido)* |

---

## 2. Arquitetura Alvo

### 2.1. Fluxo de Leitura: *Local-First* com verificação de atualização no Garage

```mermaid
flowchart TD
    A["ETL solicita arquivo (local_path, s3_key)"] --> B{"Existe no disco local?"}
    B -- "Não" --> C["Baixa do Garage -> salva em local_path"]
    C --> D["Alinha mtime local = LastModified (UTC)"]
    B -- "Sim" --> E["HEAD no Garage (LastModified + Size)"]
    E --> F{"Garage mais novo que disco?"}
    F -- "Sim" --> C
    F -- "Não" --> G["Lê direto do disco local (zero download)"]
    D --> H["ETL prossegue normalmente"]
    G --> H
```

**Regras críticas para evitar bugs de sincronização:**
1. **Um único túnel por execução do ETL:** envolver o pipeline inteiro em `with_garage_tunnel({ ... })` para evitar abrir/fechar um processo `ssh.exe` a cada `head_object`. Se já existir um túnel aberto na porta `3900`, reutilizar sem encerrá-lo no `on.exit()`.
2. **Normalização de fuso horário:** `LastModified` do S3 vem em **UTC**, enquanto `file.info(path)$mtime` no Windows usa fuso local. Converter ambos para UTC (`as.POSIXct(..., tz = "UTC")`) e usar margem de tolerância (ex.: `> 2` segundos) antes de considerar o remoto mais novo.
3. **Alinhamento de `mtime` após download/upload:** ao baixar ou subir um arquivo, ajustar o timestamp local com `Sys.setFileTime(local_path, remote_last_modified_utc)` (ou consultar o `head_object` logo após o upload) para impedir re-downloads desnecessários na próxima execução.
4. **Modo *fallback* offline (decisão definida):** se o túnel SSH ou a verificação remota falharem, mas o arquivo **já existir no disco local**, o `s3_ensure_local()` deve emitir um `warning()` informando que está usando o cache local sem validar atualização e prosseguir normalmente. Se o arquivo **não** existir no disco local e não houver conexão com o Garage, aí sim deve lançar `stop()`.

### 2.2. Fluxo de Escrita: Disco + Garage sempre em sincronia

1. O ETL grava o arquivo normalmente no disco local (`C:\dados\...`).
2. Logo em seguida, chama `s3_sync_up(local_path, s3_key)` (ou `s3_write_and_sync()`), que faz upload para o Garage usando *multipart upload* automático para arquivos > 50 MB.
3. Atualiza o `mtime` local com o `LastModified` retornado pelo Garage para manter paridade exata entre disco e S3.

### 2.3. Fluxo do Google Drive → Garage + Disco (via `rclone`)

Para arquivos atualmente consumidos do Google Drive pelos scripts R:
1. **Padronização de destino:** definir um par fixo `(pasta local, prefixo S3)`, por exemplo:
   - Local: `C:\dados\dados brutos\gdrive\<dominio>\`
   - Garage: `dados/raw/gdrive/<dominio>/`
2. **Ingestão e atualização via `rclone` (decisão definida):**
   - Configurar um remote `gdrive:` no `rclone` (`rclone config`).
   - Copiar do Drive para o Garage (com túnel SSH aberto) e para o disco local:
     - `rclone copy gdrive:<pasta> garage:dados/raw/gdrive/<dominio> --drive-export-formats xlsx --transfers 8 --progress`
     - `rclone copy garage:dados/raw/gdrive/<dominio> "C:\dados\dados brutos\gdrive\<dominio>" --transfers 8 --progress`
   - Para Google Sheets nativos, o `rclone` exporta automaticamente em `.xlsx` (`--drive-export-formats xlsx`).
3. **Desacoplamento dos ETLs:** após o espelhamento via `rclone`, os ETLs passam a consumir esses arquivos exclusivamente via `s3_ensure_local()` (disco + Garage), eliminando chamadas diretas ao Google Drive durante a execução dos scripts R.

---

## 3. Especificação da Biblioteca Helper em R (`R/garage_s3.R`)

O agente implementador deve criar (ou modularizar) um arquivo utilitário único reutilizável por todos os ETLs com as seguintes funções:

| Função | Responsabilidade |
|---|---|
| `with_garage_tunnel(expr, local_port = 3900L)` | Abre `ssh -N -o ExitOnForwardFailure=yes -o BatchMode=yes -L 3900:127.0.0.1:3900 <GARAGE_SSH_HOST>` via `processx` se a porta não estiver aberta; aguarda TCP pronto; encerra no `on.exit()` apenas se abriu o túnel. |
| `garage_s3(local_port = 3900L)` | Instancia cliente `paws.storage::s3` usando `AWS_AURORA_KEY_ID` e `AWS_AURORA_ACCESS_KEY`, `endpoint = "http://127.0.0.1:3900"`, `region = "garage"`, `s3_force_path_style = TRUE`. |
| `local_to_s3_key(local_path)` | Converte caminho em `C:\dados\...` para a chave S3 correspondente (`aurora/...`, `mulungu/...`, `raw/aurora/...`, `raw/gdrive/...`), normalizando separadores `\` → `/`. |
| `s3_head(key, bucket = "dados")` | Wrapper seguro de `head_object`: retorna `list(exists, last_modified_utc, size, etag)` sem lançar erro em 404. |
| `s3_ensure_local(local_path, key = local_to_s3_key(local_path))` | Implementa a regra **Local-First**: baixa do Garage se não existir localmente ou se `remote$last_modified_utc > local_mtime_utc + 2s` e alinha `mtime`. Se o Garage estiver inacessível (sem VPN/SSH) e o arquivo existir localmente, emite `warning()` e retorna `local_path`. |
| `s3_put_file(local_path, key = local_to_s3_key(local_path), part_mb = 32L)` | Faz upload ao Garage (`put_object` até 50 MB; `create_multipart_upload` / `upload_part` / `complete_multipart_upload` acima de 50 MB, com `abort_multipart_upload` em erro). |
| `s3_sync_up(local_path, key = local_to_s3_key(local_path))` | Envia `local_path` ao Garage (apenas se não existir no remoto ou se local for mais novo/diferente em tamanho) e alinha o `mtime` local ao `LastModified` remoto. |

---

## 4. Plano de Execução — Começando pela Subpasta `fiscal`

> **Dados já identificados em `raw/aurora/efisco/`:** 89 arquivos (~1,72 GB), incluindo 54 `.parquet` (1,20 GB), 13 `.csv` (274 MB), 17 `.xlsx`/`.xls` (234 MB) e 3 `.rds` (2,5 MB).

### Fase 0 — Inventário dos ETLs em `fiscal`
1. Listar todos os scripts da subpasta `fiscal` e mapear, para cada um:
   - Entradas lidas do disco local (`C:\dados\...`);
   - Entradas lidas do Google Drive (`googledrive::drive_download`, `googlesheets4::read_sheet`, URLs/IDs);
   - Saídas gravadas (arquivos `.parquet`, `.rds`, `.csv`, `.xlsx`, etc.).
2. Identificar se algum arquivo local usado por `fiscal` ficou fora da carga inicial (ex.: arquivos soltos ou em outras pastas fora de `aurora/`, `mulungu/`, `dados brutos/aurora/`).

### Fase 1 — Implementar `R/garage_s3.R` + *Smoke Test*
1. Implementar as funções da Seção 3 usando `AWS_AURORA_KEY_ID`, `AWS_AURORA_ACCESS_KEY` e `GARAGE_SSH_HOST`.
2. Fechar túneis SSH manuais e validar:
   - Abertura/fechamento automático do túnel;
   - `s3_head()` em objeto existente e inexistente (404 limpo);
   - *Roundtrip* em prefixo isolado `tmp/teste_fiscal/` (upload → download → delete).

### Fase 2 — Espelhar Fontes do Google Drive da Subpasta `fiscal` (via `rclone`)
1. Configurar o remote `gdrive:` no `rclone` e mapear as pastas/arquivos do Google Drive identificados na Fase 0.
2. Definir o caminho local canônico (`C:\dados\dados brutos\gdrive\fiscal\...`) e a chave S3 (`raw/gdrive/fiscal/...`).
3. Executar a cópia via `rclone copy` (`gdrive:` → `garage:dados/raw/gdrive/fiscal/` e para o disco local), usando `--drive-export-formats xlsx` para Google Sheets nativos.
4. Validar que os `.xlsx` exportados preservam tipos de colunas, separadores decimais e datas esperados pelos scripts de `fiscal`.

### Fase 3 — Adaptar os ETLs de `fiscal` em Modo *Shadow* (Homologação)
1. Envolver a execução de cada script `fiscal` em `with_garage_tunnel({ ... })`.
2. Substituir leituras diretas de disco/Drive por `s3_ensure_local(caminho_local)` (mantendo o código de leitura `read_parquet()`, `read_excel()`, `readRDS()` praticamente intacto).
3. Nas gravações de saída, durante a homologação, enviar as cópias remotas para `tmp/homolog_fiscal/...` (sem sobrescrever ainda os objetos definitivos em `aurora/`).

### Fase 4 — Bateria de Testes (Paridade, Sincronização e Resiliência)
Validar explicitamente os cenários abaixo antes de virar para produção:

| Cenário | Como testar | Resultado esperado |
|---|---|---|
| **1. Arquivo ausente no disco** | Renomear/mover 1 entrada local temporariamente e rodar `s3_ensure_local()` | Baixa automaticamente do Garage para o disco e o ETL roda sem erro |
| **2. Garage mais novo que o disco** | Alterar `mtime` do arquivo local para 1 dia atrás (`Sys.setFileTime`) e rodar `s3_ensure_local()` | Detecta remoto mais novo via `HEAD`, atualiza o arquivo no disco e alinha `mtime` |
| **3. Disco já atualizado** | Rodar `s3_ensure_local()` novamente em seguida | Faz apenas `HEAD`, **não** baixa o arquivo e lê direto do disco |
| **4. Escrita sincronizada** | Rodar ETL completo e conferir `s3_head()` na saída em `tmp/homolog_fiscal/` | Arquivo existe no disco e no Garage com mesmo tamanho e timestamp alinhado |
| **5. Upload *multipart* (> 50 MB)** | Subir uma saída > 50 MB com `s3_put_file()` e baixar de volta | Upload completa sem erro e hash/conteúdo bate 100% |
| **6. Paridade de dados** | Comparar output do ETL antigo (local/Drive) vs novo (sync Garage) | Mesmo `nrow`, `ncol`, tipos, encoding e somas de controle financeiro |
| **7. Resiliência a erro** | Forçar `stop("erro teste")` dentro de `with_garage_tunnel()` | Nenhum processo `ssh.exe` fica órfão no Windows |
| **8. Fallback offline** | Rodar `s3_ensure_local()` com `GARAGE_SSH_HOST` inválido/sem túnel para um arquivo existente no disco | Emite `warning()` e prossegue lendo o arquivo local sem abortar |

### Fase 5 — Virada para Produção (`fiscal`) e Manutenção do Sync
1. Trocar o prefixo de saída de `tmp/homolog_fiscal/` para o prefixo definitivo (`aurora/...`).
2. Limpar objetos de teste em `tmp/`.
3. **Sincronização global periódica (opcional):** para cobrir alterações manuais fora dos scripts R (ex.: alguém colar um `.xlsx` novo direto em `C:\dados`), documentar um comando seguro de reconciliação com `rclone copy --update` (Disco → Garage e Garage → Disco, sempre com `--dry-run` antes), evitando `rclone sync` destrutivo sem revisão.

---

## 5. Pontos de Atenção para o Agente Implementador

- **Segredos fora do Git:** nunca commitar `AWS_AURORA_KEY_ID`, `AWS_AURORA_ACCESS_KEY`, tokens OAuth do Google Drive ou `rclone.conf`.
- **SQLite e Shapefiles:** se algum ETL futuro ler `.sqlite`, não sincronizar `-wal`/`-shm` abertos; se ler Shapefile (`.shp`), garantir `s3_ensure_local()` para todo o conjunto (`.shp`, `.dbf`, `.shx`, `.prj`, `.cpg`).
- **Performance em `.parquet` grandes:** nos arquivos de 120–148 MB (ex.: `liquidacao_2025_bdpe.parquet`), como o padrão é *Local-First*, o download só ocorre quando há versão nova no Garage — nas execuções seguintes a leitura é 100% local em disco.
