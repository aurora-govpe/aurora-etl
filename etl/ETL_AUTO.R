# ==============================================================================
# PIPELINE ETL - ORQUESTRADOR CENTRAL
# ==============================================================================

# 1. Resolução central de caminhos ---------------------------------------------
caminhos_paths <- c("R/paths.R", "paths.R", "../R/paths.R", "etl/paths.R")
for (p in caminhos_paths) {
  if (file.exists(p)) {
    source(p)
    break
  }
}

pasta_scripts <- if (dir.exists("etl")) "etl" else "."

# 2. Definição do escopo de execução -------------------------------------------
# Opções: "diario", "semanal", "mensal", "bimestral", "anual", "legado", "servidor"
periodicidade <- "diario"  # Altere conforme necessário

# 3. Dicionário de rotinas por periodicidade -----------------------------------
# DICA: Use caminhos relativos à pasta_scripts (ou à raiz do projeto, se fora de etl/)
rotinas <- list(
  
  testes = c(
    # 'mapas/etl_territorios_regioes.R',
    # 'mapas/etl_vias.R'
  ),
  
  # ROTINA PADRÃO (DIA A DIA)
  diario = c(
    'etl_00_iniciativas_global.R',
    'etl_01_iniciativas_compesa.R',
    'etl_02_iniciativas_secult_see.R',
    'etl_03_iniciativas_ipa_sepe.R',
    'etl_04_seduh.R',
    'etl_05_iniciativas_join.R',
    'generate_estradas_json.py',
    'fiscal/etl_emendas.R',
    'fiscal/etl_convenios_receita.R',
    # 'fiscal/etl_op_cred.R', # [MOVIDO PARA _legado/fiscal/etl_op_cred.R]
    'fiscal/etl_op_cred_acompanhamento.R',
    'fiscal/etl_execucao_bdpe.R', 
    'fiscal/etl_liquidacao_bdpe_atual.R',
    'fiscal/etl_liquidacao_bdpe_geral.R'
    # 'fiscal/etl_execucao_IGPE.R',
    # 'fiscal/etl_execucao_bdpe_IGPE.R'
    
    # 'etl_carga_servidor.R'
  ),
  
  # ROTINAS SEMANAIS
  semanal = c(
    'rpa/fiscal/rpa_emendas.py',
    'rpa/social/rpa_cadunico.py',
    'rpa/fiscal/rpa_ppcof.py',
    'municipios/etl_vulnerabilidade_social.R',
    'etl_cozinhas.R',
    'R/gerador_pdfs.R'
    #'mulungu/ETL_AUTO_MULUNGU.R'
  ),
  
  # ROTINAS MENSAIS
  mensal = c(
    'saude/etl_saude.R',
    'rpa/agua/rpa_compesa.py',
    'rpa/transporte/rpa_anac_dados_estatisticos.py',
    'rpa/agua/rpa_apac_reservatorios.py',
    'etl_apac.py',
    'mapas/etl_equipamentos_recursos.R',
    'etl_pac.R',
    'rais/etl_rais_tecnologia.R',
    # Economia, Emprego, Comércio e Finanças
    'economia/etl_caged.R',
    'economia/etl_pix.R',
    'economia/etl_estban_credito.R',
    'economia/etl_comex_ncm.R',
    'economia/etl_pmc.R',
    'economia/etl_pim.R',
    'economia/etl_empresas.R',
    'economia/etl_credito_rural.R',
    'economia/etl_turismo_iatur.R',
    'economia/etl_estiagem_agricola_lspa.R',
    'municipios/etl_mvi_cvp_muni.R',
    'municipios/atualizar_gestores_brasilapi.R',
    'municipios/etl_caracterizacao_ibge_tse.R', 
    'municipios/etl_caracter_mun.R',
    'municipios/etl_ficha_municipal.R',
    'municipios/etl_indicadores_ufs.R',
    'agua/etl_adutoras.R',
    # 'agua/etl_mananciais.R', # [AUSENTE NO REPO]
    'municipios/etl_consorcios_pernambuco.R',
    'municipios/etl_indicadores_regioes_pe.R',
    'economia/etl_indicadores_complementares_rd.R',
    # Pernambuco em Rede (Saúde, Empresas e Consolidador)
    'saude/etl_sih_fluxos_pe.R',
    'saude/etl_cnes_oferta_pe.R',
    'economia/etl_rede_empresas_trabalho_pe.R',
    'regic/etl_painel_redes_consolidado.R',
    # Gastos Estaduais (e-Fisco Regionalizado)
    'fiscal/etl_execucao_regionalizada.R',
    # Obras, Habitação & Painel H3 (res 8)
    'obras/etl_cno_pe.R',
    'obras/etl_mcmv_pe.R',
    'obras/etl_obrasgov_pe.R',
    'obras/etl_perpart_pe.R',
    'obras/etl_painel_h3_res8_pe.R',
    'obras/etl_censo2022_qualidade_habitacao_pe.R'
    #'municipios/etl_converter_rds_para_parquet.R'
  ),
  
  # ROTINAS BIMESTRAIS
  bimestral = c(
    'fiscal/etl_rreo_mun_pe.R',
    'fiscal/etl_rreo_ufs.R',
    'fiscal/etl_predicoes_ufs_coleta.R',
    'fiscal/etl_predicoes_ufs_modelos.R',
    'fiscal/etl_prescricoes_ufs_governanca.R',
    'etl_PCP.R'
  ),
  
  # ROTINAS ANUAIS / SOB DEMANDA
  anual = c(
    'economia/etl_pam.R',
    'economia/etl_ppm.R',
    'economia/etl_aquicultura.R',
    'economia/etl_agricultura_sidra.R',
    'municipios/etl_indicadores_regioes_br.R',
    'municipios/etl_urbanizacao.R',
    'municipios/etl_demografia_pe.R',
    'municipios/etl_indicadores_ibge_sidra.R',
    # 'municipios/etl_deficit_hab_fjp.R', # [AUSENTE NO REPO]
    'demografia/etl_indicadores_demograficos.R',
    'demografia/etl_indicadores_demograficos_rd.R',
    'regic/regic_main.R',
    'regic/etl_mapa_rede_regic.R',
    'regic/etl_redes_urbanas_pe.R',
    'demografia/etl_censo_genero_domicilios.R',
    'municipios/etl_matriz_desenvolvimento_regional.R',
    'economia/etl_infocom_servicos.R',
    'mapas/etl_territorios_regioes.R',
    'mapas/etl_vias.R', 
    'educacao/etl_etes_municipios.R',
    'educacao/etl_rede_educacao_basica_pe.R',
    'educacao/etl_censo_superior_redes_pe.R',
    'regic/etl_infraestrutura_redes_pe.R',
    'economia/etl_economia_regional_rd.R'
  ),
  
  # ROTINAS DE SERVIDOR / ESPECIAIS
  servidor = c(
    'fiscal/etl_transferencias_voluntarias.R'
  )
)

# 4. Consolidação da fila de execução ------------------------------------------
fila_execucao <- unlist(rotinas[periodicidade], use.names = FALSE)

if (length(fila_execucao) == 0) {
  stop("Nenhum script configurado para a(s) periodicidade(s) selecionada(s).")
}

cat("🚀 Iniciando pipeline ETL...\n")
cat(glue::glue("📁 Diretório base de scripts: {pasta_scripts}\n"))
cat(glue::glue("📅 Periodicidade(s) selecionada(s): {paste(periodicidade, collapse = ', ')}\n"))
cat(glue::glue("📋 Total de scripts na fila: {length(fila_execucao)}\n\n"))

tictoc::tic('Tempo ETL total')

# ==============================================================================
# 5. Execução em lote com interrupção em caso de erro --------------------------
# ==============================================================================

# ⚠️ DEFINA AQUI O SEU INTERPRETADOR PYTHON CORRETO:
# Se usar ambiente virtual (venv), aponte para ele. Exemplos:
# Windows: "C:/Users/juliabarreto/Desktop/1. seplag/aurora-etl/venv/Scripts/python.exe"
# Ou se estiver no PATH global mas precisar do python certo: "python"
python_exec <- "python" # Altere para o caminho do seu venv se necessário

for (script in fila_execucao) {
  # Resolução do caminho (prioriza pasta_scripts, raiz e diretório pai)
  candidatos <- c(
    if (pasta_scripts == ".") script else file.path(pasta_scripts, script),
    script,
    file.path("..", script)
  )
  candidatos_existentes <- candidatos[file.exists(candidatos)]
  caminho <- if (length(candidatos_existentes) > 0) candidatos_existentes[1] else candidatos[1]
  
  if (!file.exists(caminho)) {
    stop(glue::glue("❌ Arquivo não localizado: {script} (testados: {paste(candidatos, collapse = ', ')}). Abortando pipeline."))
  }
  
  cat(glue::glue("\n🔧 Executando: {caminho}...\n"))
  
  # 1. Tratamento para scripts R
  if (grepl("\\.R$", caminho, ignore.case = TRUE)) {
    # source local captura o erro e para se houver stop() dentro do script R
    resultado_R <- tryCatch({
      source(caminho, local = TRUE)
      TRUE
    }, error = function(e) {
      cat(glue::glue("\n❌ ERRO CRÍTICO no script R: {caminho}\n"))
      cat(paste("Detalhes:", conditionMessage(e), "\n"))
      FALSE
    })
    
    if (!resultado_R) {
      stop(glue::glue("Pipeline interrompido devido a falha em: {caminho}"))
    }
    
    # 2. Tratamento para scripts Python (.py)
  } else if (grepl("\\.py$", caminho, ignore.case = TRUE)) {
    # Executa o python capturando o código de saída (status)
    # stderr = "" faz com que os erros do Python apareçam direto no console do R
    status_code <- system2(python_exec, args = shQuote(caminho), stderr = "")
    
    # Se o status for diferente de 0, o Python encontrou um erro (ex: ModuleNotFoundError)
    if (!is.null(status_code) && status_code != 0) {
      stop(glue::glue("❌ Pipeline interrompido! O script Python '{caminho}' falhou com código de saída {status_code}."))
    }
    
  } else {
    warning(glue::glue("Formato não suportado para o arquivo: {caminho}"))
  }
}

tictoc::toc()
cat("\n✅ Todos os scripts selecionados foram executados com sucesso!\n")
