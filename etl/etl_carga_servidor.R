# --- Garage S3 Setup ---
if (!exists(".garage_t0")) .garage_t0 <- Sys.time()
for (.p in c("R/paths.R", "paths.R", "../R/paths.R", "../../R/paths.R", "etl/paths.R")) {
  if (file.exists(.p)) { source(.p); break }
}
for (.g in c("R/garage_s3.R", "../R/garage_s3.R", "../../R/garage_s3.R")) {
  if (file.exists(.g)) { source(.g); break }
}

cat("🚀 Iniciando carga iniciativas dos scripts...\n")

# envio para servidor ----
library(ssh)

## setup ----

### ---------------------------------------------------------------------------
# AURORA GERAL 
### ---------------------------------------------------------------------------

# Caminhos Local (onde estão os arquivos no seu PC) + Caminho Remoto (onde eles vão ser salvos)
dir_local <- if (dir.exists("C:/dados/aurora")) "C:/dados/aurora" else if (dir.exists("data")) "data" else "."
dir_remoto <- "/srv/dados/aurora"
dir_remoto_parquet <- "/srv/dados/aurora/parquet"
dir_remoto_geojson <- "/srv/dados/aurora/geojson"

# Lista de arquivos gerais
arquivos <- c(
  # Pastas Gerais
  
  "json",

  # Aurora Sistema & Metadados
  "aurora_system.sqlite"

  # "capacidade_pagamento_capag.json", (NAO LOCALIZADO)

)

## GEOJSON ESPECÍFICOS --------------------------------------------------------
arquivos_geojson <- c(
  "geojson"
)

## PARQUET -------------------------------------------------------------------
# Tem arquivo parquet gerado direto do servidor, então é necessário subir apenas os atualizados localmente para não dar problema de desatualização ou conflito de dados
## ---------------------------------------------------------------------------
arquivos_parquet <- c(
  
  # Aurora Orcamento -----------------------------------------------------------
  "parquet/dados_op_cred.parquet",
  "parquet/execucao_bdpe.parquet",

  "parquet/fato_dashboard_agg.parquet",
  "parquet/fato_contratos.parquet",
  "parquet/dim_ugc.parquet",
  "parquet/dim_acao.parquet",
  "parquet/dim_tema.parquet",
  "parquet/dim_fornecedor.parquet",
  "parquet/dim_fonte.parquet",
  "parquet/dim_contrato.parquet",
  "parquet/dim_despesa_gerencial.parquet",

  # Aurora Iniciativas & Programas -------------------------------------------
  "parquet/df_iniciativas.parquet",
  "parquet/df_iluminacao.parquet",
  "parquet/df_obras.parquet",
  "parquet/df_habitacao.parquet",
  "parquet/df_regularizacoes.parquet",
  "parquet/ppcof_co_financiamento.parquet",
  "parquet/dados_emendas.parquet",
  "parquet/dados_emendas_atual.parquet",
  "parquet/df_convenios_receita.parquet",
  "parquet/df_cozinhas.parquet",
  "parquet/df_transporte.parquet",
  "parquet/dados_pac.parquet",
  "parquet/df_pcp.parquet",
  "parquet/ficha_municipal.parquet",

  ## Aurora Municípios - Base Municipal, UFs, Regiões & Matriz Territorial -----
  "parquet/df_demografia_pe.parquet",
  "parquet/metadados_indicadores_mun.parquet",
  "parquet/dados_fiscais.parquet",
  "parquet/df_rais_vocacoes.parquet",
  "parquet/df_indicadores_ufs.parquet",
  "parquet/df_indicadores.parquet",
  "parquet/df_indicadores_regioes.parquet",
  "parquet/matriz_desenvolvimento_regional.parquet",
  "parquet/regic_pe_main.parquet",
  "parquet/arranjos_populacionais_pe.parquet",
  "parquet/regic_pe_fluxos.parquet",
  "parquet/df_censo2022_genero_domicilios_pe.parquet",

  ## Aurora Municípios - Dinâmica das Empresas (SEPLAG) -----------------------
  "parquet/df_empresas_resumo_municipal.parquet",
  "parquet/df_empresas_saldo_mensal_muni.parquet",
  "parquet/df_empresas_saldo_mensal_textil_muni.parquet",
  "parquet/df_empresas_saldo_mensal_pe.parquet",
  "parquet/df_empresas_saldo_mensal_porte.parquet",
  "parquet/df_empresas_faixa_etaria.parquet",
  "parquet/df_empresas_cnae_setor.parquet",
  "parquet/df_empresas_bairros_recife.parquet",

  ## Aurora Municípios - Economia, Agropecuária, Emprego, Comércio e Finanças --
  "parquet/df_caged_municipios_pe.parquet",
  "parquet/df_caged_municipios_cnae_pe.parquet",
  "parquet/df_pix_municipios_pe.parquet",
  "parquet/df_estban_credito_municipios_pe.parquet",
  "parquet/df_comex_municipios_sh4_pe.parquet",
  "parquet/df_comex_estadual_ncm_pe.parquet",
  "parquet/pmc_comercio_varejista.parquet",
  "parquet/pim_producao_industrial.parquet",
  "parquet/pam_municipios_pe_historico.parquet",
  "parquet/lspa_pernambuco_serie_mensal.parquet",
  "parquet/pam_agricultura.parquet",
  "parquet/ppm_pecuaria.parquet",
  "parquet/ppm_aquicultura.parquet",
  "parquet/credito_rural_sicor.parquet",
  "parquet/df_base_rd_setor.parquet",
  "parquet/df_ql_rd.parquet",
  "parquet/df_hhi_rd.parquet",
  "parquet/df_shift_share_rd.parquet",
  "parquet/df_indicadores_complementares_rd.parquet",

  ## Aurora Municípios - Obras, Habitação & Painel H3 (res 8) ------------------
  "parquet/df_mcmv_projects_pe.parquet",
  "parquet/df_mcmv_financing_summary_pe.parquet",
  "parquet/df_cno_pe.parquet",
  "parquet/df_cno_areas_pe.parquet",
  "parquet/df_cno_cnaes_pe.parquet",
  "parquet/df_obrasgov_pe.parquet",
  "parquet/df_obrasgov_execucao_pe.parquet",
  "parquet/df_obrasgov_empenhos_pe.parquet",
  "parquet/df_perpart_pe.parquet",
  "parquet/df_censo2022_qualidade_hab_mun_pe.parquet",
  "parquet/df_painel_obras_h3_res8_pe.parquet",
  "parquet/habitacao_h3_pontos.parquet",

  ## Aurora Municípios - Pernambuco em Rede ------------------------------------
  "parquet/painel_redes_municipios_pe.parquet",
  "parquet/painel_redes_imediata_pe.parquet",
  "parquet/rede_regic_municipios.parquet",
  "parquet/regic_divisoes_municipios_pe.parquet",
  "parquet/regic_aderencia_divisoes_pe.parquet",
  "parquet/regic_alcance_polos_pe.parquet",
  "parquet/regic_fluxos_gestao_territorio_pe.parquet",
  "parquet/regic_redes_particao_pe.parquet",
  "parquet/regic_redes_resumo_pe.parquet",
  "parquet/regic_redes_tematicas_pe.parquet",
  "parquet/saude_sih_fluxos_od_pe.parquet",
  "parquet/saude_cnes_estabelecimentos_pe.parquet",
  "parquet/saude_cnes_habilitacoes_pe.parquet",
  "parquet/economia_rede_matriz_filial_pe.parquet",
  "parquet/educacao_ies_campus_pe.parquet",
  "parquet/educacao_superior_areas_redes_pe.parquet",

  ## Aurora Municípios - Gastos Estaduais (e-Fisco Regionalizado) --------------
  "parquet/efisco_liquidacao_convenios.parquet",
  "parquet/efisco_dim_credor_convenios.parquet",
  "parquet/efisco_bridge_convenio_credor.parquet",

  ## Aurora Municípios - COMPESA & Infraestrutura Hídrica ----------------------
  "parquet/compesa_iniciativas_srhs.parquet",
  "parquet/compesa_mapa_linhas_adutoras.parquet",
  "parquet/compesa_mapa_municipios_camadas.parquet",
  "parquet/compesa_mapa_sistemas_pontos.parquet",
  "parquet/compesa_municipios_deficit_bndes.parquet",
  "parquet/compesa_necessidade_recursos.parquet",
  "parquet/compesa_portfolio_projetos.parquet"
)

# Prepara os caminhos completos locais (enviando apenas os que existem)
arquivos_completos <- unique(file.path(dir_local, arquivos))
arquivos_completos <- arquivos_completos[file.exists(arquivos_completos)]

arquivos_completos_parquet <- unique(file.path(dir_local, arquivos_parquet))
arquivos_completos_parquet <- arquivos_completos_parquet[file.exists(arquivos_completos_parquet)]

arquivos_completos_geojson <- unique(file.path(dir_local, arquivos_geojson))
arquivos_completos_geojson <- arquivos_completos_geojson[file.exists(arquivos_completos_geojson)]

# --- 3. Envio (Upload) ---

message("Iniciando upload dos arquivos para o AURORA...")

# session <- ssh::ssh_connect(
#   host = "julia.barreto@10.238.113.49:7654",
#   passwd = Sys.getenv("PASS_RESULTADOS")
# )

host_str <- sprintf("%s@%s:%s", 
                   Sys.getenv("AURORA_SSH_USER"),
                   Sys.getenv("AURORA_SSH_HOST"), 
                   Sys.getenv("AURORA_SSH_PORT"))

session <- ssh::ssh_connect(host = host_str, passwd = Sys.getenv("PASS_RESULTADOS"))

# O scp_upload envia a lista toda de uma vez
## CARGA AURORA UNIFICADO ----
if (length(arquivos_completos) > 0) {
  scp_upload(session, files = arquivos_completos, to = dir_remoto)
}
if (length(arquivos_completos_parquet) > 0) {
  scp_upload(session, files = arquivos_completos_parquet, to = dir_remoto_parquet)
}
if (length(arquivos_completos_geojson) > 0) {
  scp_upload(session, files = arquivos_completos_geojson, to = dir_remoto_geojson)
}

message("Upload 'aurora' finalizado com sucesso!")

# --- 4. Desconectar ---
ssh_disconnect(session)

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
