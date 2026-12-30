---
name: criar-etl-aurora
description: >-
  Padrão completo para criar ou atualizar scripts de ETL em R (etl/) ou RPA em Python (rpa/)
  no repositório aurora-etl: boilerplate Garage S3, caminhos dinâmicos (R/paths.R),
  encoding UTF-8 sem BOM, mmap = FALSE, chaves municipais (ibge6/ibge7), modelagem Gold
  enxuta (fato x metadados), CNAE 2.0, IPCA e registro em etl/ETL_AUTO.R.
  Use sempre que for criar ou modificar um pipeline de dados no aurora-etl.
---

# Skill: Criar ou Atualizar ETL (`aurora-etl`)

Padroniza a construção de pipelines R (`etl/`) e RPAs Python (`rpa/`) em conformidade com `AGENTS.md` e a arquitetura **Local-First + Garage S3**.

---

## 1. Fluxo Obrigatório (Antes de Codificar / Executar)

1. **Verificar existência prévia:** confira se a base já existe em `DIR_RAW_AURORA`, `DIR_OUT_AURORA` ou no Garage S3.
2. **Diagnóstico / plano curto:** para novos ETLs, mudanças de schema ou consultas em nuvem, apresente fontes, cobertura esperada, *dry run* (se BigQuery) e impacto, e **aguarde aprovação** antes de rodar.
3. **Aditividade estrita:** grave novos indicadores/tabelas como novos arquivos em `DIR_OUT_AURORA/parquet/`. Nunca remova indicadores existentes nem altere schemas consumidos pelos apps Go (`df_demografia_pe.parquet`, `df_indicadores.parquet`, `metadados_indicadores_mun.parquet`) sem mapear o impacto.

---

## 2. Padrão em Scripts R (`etl/`)

### 2.1 Encoding e Leitura Segura no Windows
- Salvar todo `.R` em **UTF-8 sem BOM** (bytes BOM quebram `source()`/`parse()` no Windows).
- Ler Parquets locais com `arrow::read_parquet(..., mmap = FALSE)` para evitar `Windows error 1224` ao sobrescrever/sincronizar arquivos no mesmo processo.
- **Fail-fast:** usar `cli::cli_abort()` ou `stop()` quando arquivos, abas ou colunas obrigatórias faltarem. Nunca gravar tabelas/indicadores com **0 linhas**.

### 2.2 Bloco Obrigatório no Topo (`paths.R` + Garage S3 Setup)
```r
# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}
```
- Use exclusivamente `DIR_RAW_AURORA` / `raw_path(...)`, `DIR_OUT_AURORA` / `out_path(...)` (ou `DIR_MULUNGU` / `DIR_OUT_ARGOS` quando aplicável). Nunca hardcode caminhos absolutos.
- Antes de ler qualquer insumo local (`DIR_RAW_AURORA`, `DIR_OUT_AURORA`, `gdrive/`):
```r
if (exists("s3_ensure_path")) s3_ensure_path(caminho_insumo)
```

### 2.3 Bloco Obrigatório no Final (`Garage S3 Sync`)
```r
# --- Garage S3 Sync ---
if (exists("s3_sync_recent")) {
  s3_sync_recent(
    c(
      if (exists("DIR_OUT_AURORA")) DIR_OUT_AURORA else NA_character_,
      if (exists("DIR_RAW_AURORA")) DIR_RAW_AURORA else NA_character_,
      if (exists("DIR_MULUNGU"))    DIR_MULUNGU    else NA_character_
    ),
    since = .garage_t0
  )
}
```

---

## 3. Padrão em Scripts Python (`etl/` e `rpa/`)

- Use Python para RPAs (Playwright/Selenium/APIs específicas) em `rpa/` e resolva credenciais (`credentials.yml`) e pastas de trabalho via `AURORA_RAW_DIR` / `AURORA_DATA_DIR` (nunca `PROJECT_ROOT / "data"`).
- Habilite o auto-sync no topo do script:
```python
import pathlib as _p, sys as _s
for _parent in _p.Path(__file__).resolve().parents:
    if (_parent / "Python" / "garage_s3.py").is_file():
        _s.path.insert(0, str(_parent / "Python"))
        from garage_s3 import enable_auto_sync as _enable_auto_sync
        _enable_auto_sync()
        break
```

---

## 4. Modelagem Gold e Chaves Territoriais

- **Tabela mestra de regionalização:** `out_path("parquet/df_demografia_pe.parquet")` (`etl/municipios/etl_demografia_pe.R`) para obter `regiao_de_desenvolvimento` (12 RDs), `regiao_de_saude` (GERES), `gerencia_regional_de_educacao` (GRE), `regiao_fiscal`, `Macrorregião`, `Mesorregião`, `Microrregião`, `bioma`, `aridez` e `hierarquia_regic`. Ao ler `df_demografia_pe.geojson` (`pe_sf`), normalize sempre com `janitor::clean_names()` e `rename(populacao = any_of("pop_2026"))`, renomeando colunas de join explicitamente em vez de depender de sufixos `_2`.
- **Chaves municipais (`ibge7` vs. `ibge6`):** armazenar sempre como **caractere** preservando zeros à esquerda (`ibge7` 7 dígitos; `ibge6` 6 dígitos, padrão de `df_indicadores.parquet` e `.geojson`). Verificar cobertura dos **185 municípios** (184 + Fernando de Noronha). Na REGIC, cruzar via `arranjos_populacionais_pe.parquet`.
- **Camada Gold enxuta (Fato × Metadados):**
  - Em `df_indicadores.parquet`, manter estrutura longa enxuta `(cod_municipio/ibge6, sigla_indicador, ano)` sem repetir colunas textuais descritivas.
  - Registrar metadados descritivos (`grupo`, `nm_fantasia`, etc.) em `metadados_indicadores_mun.parquet` / `.json`.
  - Saídas tabulares devem ser **100% livres de geometrias** (`geojson_feature` fica apenas nos `.geojson` estáticos).
- **Setores e deflacionamento:**
  - CNAE 2.0 (2 dígitos): incorporar `nm_setor` via `raw_path("indicadores/dicionario_cnae_divisoes.xlsx")`.
  - Valores monetários: explicitar **nominais vs. reais** (`fatores_ipca.json`) e **nunca sobrescrever** `fatores_ipca.json` sem aprovação prévia.

---

## 5. Orquestração e Ambiente Windows

- Terminal padrão: **Prompt de Comando (`cmd`)** (não PowerShell).
- Atenção a versões específicas de R exigidas por pacotes (ex.: scripts com `tidygraph`, como `etl/regic/regic_main.R`, usam `R-4.3.2`).
- Após validar e aprovar um pipeline estável, avalie o registro em `etl/ETL_AUTO.R` (`testes`, `diario`, `semanal`, `mensal`, `bimestral`, `anual`, `servidor`), mantendo política *fail-fast* (`stop()`).
- Execute a skill `qa-pos-etl` ao finalizar.
