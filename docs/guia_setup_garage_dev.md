# Guia de Setup para Desenvolvedores — Garage (S3) + `Local-First` + Google Drive

Este guia explica tudo o que um(a) novo(a) desenvolvedor(a) precisa configurar na própria máquina (Windows) para executar os ETLs do repositório `aurora-etl` já integrados ao **Garage (S3)** e ao espelhamento do **Google Drive**.

---

## 1. Pré-requisitos

- **R** (4.3+ recomendado) e **RStudio** (opcional)
- **OpenSSH Client** habilitado no Windows (`ssh` disponível no terminal)
- **Acesso de rede/VPN** ao servidor onde o Garage está hospedado
- **rclone** (necessário apenas se você for executar o espelhamento do Google Drive ou sincronizações em lote)

### Instalar pacotes R obrigatórios

No console do R, instale os pacotes usados pelo módulo `R/garage_s3.R` e pelos ETLs:

```r
install.packages(c("paws.storage", "processx", "arrow", "readxl", "dplyr", "purrr", "cli"))
```

---

## 2. Configurar SSH sem senha (`BatchMode=yes`)

O helper [`R/garage_s3.R`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/R/garage_s3.R) abre um túnel SSH automático na porta `3900` usando `BatchMode=yes` (sem prompt interativo de senha).

1. Se ainda não tiver uma chave SSH na sua máquina, gere uma no PowerShell:
   ```powershell
   ssh-keygen -t ed25519 -C "seu_nome@aurora"
   ```
2. Envie sua chave pública (`~/.ssh/id_ed25519.pub`) para o `~/.ssh/authorized_keys` do usuário no servidor do Garage (peça ao administrador do servidor, se necessário).
3. Crie ou edite `C:\Users\<SEU_USUARIO>\.ssh\config` adicionando um alias:
   ```sshconfig
   Host aurora-garage
       HostName <IP_DO_SERVIDOR>
       User <SEU_USUARIO_SSH>
       IdentityFile ~/.ssh/id_ed25519
       ServerAliveInterval 30
       ServerAliveCountMax 3
   ```
4. Teste no PowerShell (não pode pedir senha):
   ```powershell
   ssh -o BatchMode=yes aurora-garage "echo OK"
   ```

---

## 3. Configurar o `.Renviron`

No R, abra seu arquivo `.Renviron` de usuário (`usethis::edit_r_environ()` ou crie `C:\Users\<SEU_USUARIO>\Documents\.Renviron`) e adicione:

```ini
# Credenciais S3 do Garage (solicite ao responsável pela infra)
AWS_AURORA_KEY_ID="GK..."
AWS_AURORA_ACCESS_KEY="..."

# Alias configurado no ~/.ssh/config
GARAGE_SSH_HOST="aurora-garage"

# Opcional: caminhos locais padrão (já são os defaults no Windows)
AURORA_RAW_DIR="C:/dados/dados brutos/aurora"
AURORA_DATA_DIR="C:/dados/aurora"
```

> **Importante:** reinicie a sessão do R após editar o `.Renviron` para que as variáveis sejam carregadas. Nunca coloque `.Renviron` dentro de commits do Git.

### Modo Homologação (*Shadow*)

Para testar alterações em ETLs sem sobrescrever os objetos definitivos no Garage, defina temporariamente na sessão ou no terminal antes de rodar o script:

```powershell
$env:GARAGE_SHADOW_PREFIX = "tmp/homolog_seu_nome"
```

Com isso, as leituras (`s3_ensure_local`) continuam lendo da produção, mas todas as escritas (`s3_sync_up`) vão para `tmp/homolog_seu_nome/...`.

---

## 4. Credencial Google e `rclone` (para espelhar Google Drive)

Se você for rodar [`sync_gdrive_fiscal.bat`](file:///C:/Users/hugo.vasconcelos/Documents/projetos/aurora/aurora-etl/sync_gdrive_fiscal.bat) para atualizar as planilhas vindas do Google Drive:

1. **Conta de serviço Google:** obtenha com a equipe o arquivo `r-sheets-hugo-5cbf046d3e22.json` e salve em:
   ```text
   C:\dados\dados brutos\aurora\r-sheets-hugo-5cbf046d3e22.json
   ```
2. **Instalar `rclone` via WinGet:**
   ```powershell
   winget install Rclone.Rclone
   ```
3. **Configurar os *remotes* `gdrive:` e `garage:`:**
   - Para o Google Drive (usando a conta de serviço):
     ```powershell
     rclone config create gdrive drive scope drive.readonly service_account_file "C:/dados/dados brutos/aurora/r-sheets-hugo-5cbf046d3e22.json" --non-interactive
     ```
   - Para o Garage S3 (com um túnel SSH aberto na porta `3900`, ex.: `ssh -N -L 3900:127.0.0.1:3900 aurora-garage`):
     ```powershell
     rclone config create garage s3 provider Other access_key_id "<AWS_AURORA_KEY_ID>" secret_access_key "<AWS_AURORA_ACCESS_KEY>" region garage endpoint "http://127.0.0.1:3900" force_path_style true --non-interactive
     ```
   - Confirme com:
     ```powershell
     rclone listremotes
     ```

---

## 5. Pastas locais e primeira execução

- Os diretórios `C:\dados\aurora` e `C:\dados\dados brutos\aurora` são criados/preenchidos automaticamente conforme os ETLs rodam.
- **Modo sob demanda (*Local-First*):** ao rodar um ETL migrado, `s3_ensure_local()` baixa do Garage apenas os arquivos que o script precisa e mantém o `mtime` alinhado para não rebaixar nas execuções seguintes.
- **Carga inicial em lote (opcional):** se preferir espelhar tudo de uma vez para o disco local (com o túnel SSH na porta `3900` aberto):
  ```powershell
  rclone copy garage:dados/aurora "C:\dados\aurora" --transfers 8 --progress
  rclone copy garage:dados/raw/aurora "C:\dados\dados brutos\aurora" --transfers 8 --progress
  rclone copy garage:dados/raw/gdrive "C:\dados\dados brutos\gdrive" --transfers 8 --progress
  ```

---

## 6. Checklist rápido de validação

Na raiz do repositório `aurora-etl`, execute os 3 testes abaixo:

1. **Testar túnel automático + listagem no Garage:**
   ```r
   source("R/garage_s3.R")
   with_garage_tunnel({
     print(head(s3_list("aurora/")))
   })
   ```
2. **Testar sincronização Drive → Disco → Garage (`fiscal`):**
   ```bat
   sync_gdrive_fiscal.bat --no-pause
   ```
3. **Executar um ETL leve ponta a ponta:**
   ```powershell
   Rscript etl/fiscal/etl_op_cred.R
   ```

---

## 7. Regras de segurança

- **Nunca commite no Git:** `.Renviron`, `*.json` (chaves de serviço/OAuth), `rclone.conf`, `config.yml`, `credentials.yml`, `tokens.yml` ou arquivos de dados (`.parquet`, `.rds`, `.xlsx`, `.csv`).
- Em caso de dúvida antes de commitar, rode `git status` e `git diff --cached` para conferir que apenas código e documentação estão staged.
