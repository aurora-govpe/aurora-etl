# Criar ou Atualizar ETL / RPA — `aurora-etl`

## 1. Fluxo Pré-Execução
1. Verifique se a base já existe em `DIR_RAW_AURORA`, `DIR_OUT_AURORA` ou no Garage S3 (`s3_list` / `s3_ensure_path`).
2. Para novos ETLs, mudanças de schema ou BigQuery, apresente plano curto (fontes, cobertura esperada, *dry run* e impacto) e aguarde aprovação antes de rodar.
3. Grave novos indicadores/tabelas em novos arquivos de `DIR_OUT_AURORA/parquet/` (aditividade estrita).

## 2. Padrão R (`etl/`)
- **UTF-8 sem BOM** e `arrow::read_parquet(..., mmap = FALSE)` (evita `Windows error 1224`).
- **Fail-fast:** `cli::cli_abort()` ou `stop()` se faltar arquivo/aba/coluna; nunca gravar 0 linhas.
- **Topo obrigatório (`paths.R` + Garage S3 Setup):**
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
- Antes de ler insumo local (`DIR_RAW_AURORA`, `DIR_OUT_AURORA`, espelho do Drive):
```r
if (exists("s3_ensure_path")) s3_ensure_path(caminho_insumo)
```
- **Final obrigatório (`Garage S3 Sync`):**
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

## 3. Padrão Python (`etl/` e `rpa/`)
- Playwright/Selenium/APIs em `rpa/`; resolva `credentials.yml` e pastas via `AURORA_RAW_DIR` / `AURORA_DATA_DIR` (nunca `PROJECT_ROOT / "data"`).
```python
import pathlib as _p, sys as _s
for _parent in _p.Path(__file__).resolve().parents:
    if (_parent / "Python" / "garage_s3.py").is_file():
        _s.path.insert(0, str(_parent / "Python"))
        from garage_s3 import enable_auto_sync as _enable_auto_sync
        _enable_auto_sync()
        break
```

## 4. BigQuery / Base dos Dados
1. Confira cache local/S3 (`s3_list` / `s3_ensure_path`) antes de montar query nova.
2. Filtre (`WHERE`: UF `PE`/comparação, anos) e agregue (`GROUP BY`: município, CNAE 2d, ano) no SQL; não baixe microdados brutos quando a saída for agregada.
3. Rode *dry run*, reporte bytes/GB e apresente tabelas, filtros e granularidade — **aguarde aprovação humana** antes da execução real.
4. Salve via `R/paths.R` e sincronize com `s3_sync_recent`.

## 5. Modelagem Gold, Chaves e `ETL_AUTO.R`
- **Regionalização:** `out_path("parquet/df_demografia_pe.parquet")` (`etl/municipios/etl_demografia_pe.R`) traz `regiao_de_desenvolvimento`, `regiao_de_saude`, `gerencia_regional_de_educacao`, `regiao_fiscal`, `Macrorregião`, `Mesorregião`, `Microrregião`, `bioma`, `aridez` e `hierarquia_regic`. Ao ler `df_demografia_pe.geojson` (`pe_sf`), normalize com `janitor::clean_names()` + `rename(populacao = any_of("pop_2026"))` e renomeie colunas de join explicitamente (sem depender de sufixos `_2`).
- **Chaves:** `ibge7`/`ibge6` como **caractere** (zeros à esquerda), cobrindo os **185 municípios** (184 + Fernando de Noronha). REGIC cruza via `arranjos_populacionais_pe.parquet`.
- **Gold enxuta (Fato × Metadados):** `df_indicadores.parquet` em formato longo enxuto `(cod_municipio [6d, sem ibge7], sigla_indicador, ano)`; metadados (`grupo`, `nm_fantasia` etc.) em `metadados_indicadores_mun.parquet`/`.json`. Zero geometrias em tabelas (`.geojson` fica separado).
- **Setores e moeda:** CNAE 2.0 (2d) recebe `nm_setor` via `raw_path("indicadores/dicionario_cnae_divisoes.xlsx")`. Explicite **nominal vs. real** (`fatores_ipca.json`; nunca sobrescrever sem aprovação).
- **Orquestração:** após validação e aprovação de pipeline estável, avalie registro em `etl/ETL_AUTO.R` (`testes`, `diario`, `semanal`, `mensal`, `bimestral`, `anual`, `servidor`). Ao finalizar, siga [qa-pos-etl.md](./qa-pos-etl.md).