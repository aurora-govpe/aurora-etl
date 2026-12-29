# ==============================================================================
# GERADOR DE RELATÓRIOS PDF — ABA "MUNICÍPIOS" (PAINEL AURORA)
# ==============================================================================
# Instale se necessário:
#   install.packages(c("processx", "chromote", "fs", "jsonlite", "googledrive"))
#
# Variáveis de ambiente opcionais (mantém o comportamento padrão se omitidas):
#   AURORA_PDF_UPLOAD        = "true"  ("false" para gerar apenas localmente)
#   AURORA_PDF_SKIP_EXISTING = "false" ("true" para retomar sem sobrescrever)
#   AURORA_PDF_MUNICIPIOS    = ""      (lista separada por vírgula para subset)
#   AURORA_PDF_OUT_DIR       = "data/relatorios"
#   AURORA_PDF_PORT          = "8000"
#   AURORA_PDF_RECYCLE_EVERY = "25"    (recicla sessão do Chrome a cada N muns)
# ==============================================================================

suppressPackageStartupMessages({
  library(processx)
  library(chromote)
  library(fs)
  library(jsonlite)
  library(googledrive)
})

# ==============================================================================
# CONFIGURAÇÕES GLOBAIS DE MEMÓRIA E CHROME
# ==============================================================================
Sys.setenv(CHROMOTE_MAX_PAYLOAD_SIZE = "1048576000")
options(chromote.timeout = 180)

# Configura argumentos do Chrome (WebGL em software para MapLibre + estabilidade)
chrome_args_extra <- c(
  "--enable-webgl",
  "--use-gl=swiftshader",
  "--enable-unsafe-swiftshader",
  "--ignore-gpu-blocklist",
  "--disable-dev-shm-usage",
  "--window-size=1440,900"
)
if (exists("set_chrome_args", where = asNamespace("chromote"), mode = "function")) {
  chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), chrome_args_extra)))
}
Sys.setenv(CHROMOTE_CHROME_ARGS = paste(chrome_args_extra, collapse = " "))

# ==============================================================================
# CSS DE IMPRESSÃO INJETADO (CORRIGE CORTES, SOBREPOSIÇÕES E QUEBRAS)
# ==============================================================================
CSS_IMPRESSAO_PDF <- "
@media print {
  @page {
    size: A4 landscape !important;
    margin: 6mm 8mm !important;
  }

  /* 1. Nunca imprimir spinners, overlays ou controles puramente interativos */
  #loading-overlay,
  #mapa_multi_spinner,
  .aurora-alert-erro,
  .ficha-abrir-painel,
  .ficha-touch-hint,
  .ficha-map-toggle,
  .kpi-actions-container,
  #ficha_map_camadas,
  #sec_mapa_multidimensional .btn-outline-secondary,
  #sec_mapa_multidimensional .btn-outline-primary,
  #sec_mapa_multidimensional .btn-primary,
  #sec_mapa_multidimensional .col-lg-4 > div:nth-child(2),
  #ficha_container_resumo_executivo button[data-bs-target='#modalDiagnosticoRegional'],
  #ficha_container_resumo_executivo .rd-card-details,
  #btn_toggle_lspa_total,
  #btn_toggle_lspa_cereais,
  #btn_toggle_emp_setor,
  #btn_toggle_emp_porte,
  .aurora-pdf-hide {
    display: none !important;
    opacity: 0 !important;
    visibility: hidden !important;
  }

  /* 2. Garantir que todos os painéis recolhíveis fiquem totalmente visíveis */
  .ficha-painel,
  .ficha-painel[inert] {
    display: block !important;
    height: auto !important;
    overflow: visible !important;
    visibility: visible !important;
  }

  /* 3. Corrigir Bootstrap .row + .col-lg-* / .col-md-* (causa raiz dos cortes à direita) */
  #aba_ficha .row {
    display: flex !important;
    flex-wrap: wrap !important;
    width: 100% !important;
    max-width: 100% !important;
    margin-left: 0 !important;
    margin-right: 0 !important;
    gap: 12px !important;
    --bs-gutter-x: 0 !important;
    --bs-gutter-y: 0 !important;
    break-inside: avoid !important;
    page-break-inside: avoid !important;
    margin-bottom: 14px !important;
  }

  #aba_ficha .row > * {
    padding-left: 0 !important;
    padding-right: 0 !important;
    min-width: 0 !important;
    box-sizing: border-box !important;
  }

  /* Regras .col-md-* primeiro; .col-lg-* depois para prevalecer em col-md-6 col-lg-5 */
  #aba_ficha .row > .col-md-12 { flex: 0 0 100% !important; max-width: 100% !important; width: 100% !important; }
  #aba_ficha .row > .col-md-8  { flex: 0 0 calc(66.666% - 6px) !important; max-width: calc(66.666% - 6px) !important; width: calc(66.666% - 6px) !important; }
  #aba_ficha .row > .col-md-7  { flex: 0 0 calc(58.333% - 6px) !important; max-width: calc(58.333% - 6px) !important; width: calc(58.333% - 6px) !important; }
  #aba_ficha .row > .col-md-6  { flex: 0 0 calc(50% - 6px) !important; max-width: calc(50% - 6px) !important; width: calc(50% - 6px) !important; }
  #aba_ficha .row > .col-md-5  { flex: 0 0 calc(41.666% - 6px) !important; max-width: calc(41.666% - 6px) !important; width: calc(41.666% - 6px) !important; }
  #aba_ficha .row > .col-md-4  { flex: 0 0 calc(33.333% - 8px) !important; max-width: calc(33.333% - 8px) !important; width: calc(33.333% - 8px) !important; }
  #aba_ficha .row > .col-md-3  { flex: 0 0 calc(25% - 9px) !important; max-width: calc(25% - 9px) !important; width: calc(25% - 9px) !important; }

  #aba_ficha .row > .col-lg-12 { flex: 0 0 100% !important; max-width: 100% !important; width: 100% !important; }
  #aba_ficha .row > .col-lg-8  { flex: 0 0 calc(66.666% - 6px) !important; max-width: calc(66.666% - 6px) !important; width: calc(66.666% - 6px) !important; }
  #aba_ficha .row > .col-lg-7  { flex: 0 0 calc(58.333% - 6px) !important; max-width: calc(58.333% - 6px) !important; width: calc(58.333% - 6px) !important; }
  #aba_ficha .row > .col-lg-6  { flex: 0 0 calc(50% - 6px) !important; max-width: calc(50% - 6px) !important; width: calc(50% - 6px) !important; }
  #aba_ficha .row > .col-lg-5  { flex: 0 0 calc(41.666% - 6px) !important; max-width: calc(41.666% - 6px) !important; width: calc(41.666% - 6px) !important; }
  #aba_ficha .row > .col-lg-4  { flex: 0 0 calc(33.333% - 6px) !important; max-width: calc(33.333% - 6px) !important; width: calc(33.333% - 6px) !important; }
  #aba_ficha .row > .col-lg-3  { flex: 0 0 calc(25% - 9px) !important; max-width: calc(25% - 9px) !important; width: calc(25% - 9px) !important; }

  /* Barra de 3 filtros do Mapa Multidimensional (ajuste proporcional para não cortar texto) */
  #sec_mapa_multidimensional .bg-slate-50 .row {
    gap: 8px !important;
    margin-bottom: 0 !important;
  }
  #sec_mapa_multidimensional .bg-slate-50 .row > .col-md-3 {
    flex: 0 0 calc(30% - 6px) !important;
    max-width: calc(30% - 6px) !important;
    width: calc(30% - 6px) !important;
  }
  #sec_mapa_multidimensional .bg-slate-50 .row > .col-md-4 {
    flex: 0 0 calc(33% - 6px) !important;
    max-width: calc(33% - 6px) !important;
    width: calc(33% - 6px) !important;
  }
  #sec_mapa_multidimensional .bg-slate-50 .row > .col-md-5 {
    flex: 0 0 calc(37% - 6px) !important;
    max-width: calc(37% - 6px) !important;
    width: calc(37% - 6px) !important;
  }
  #sec_mapa_multidimensional .form-select {
    font-size: 0.72rem !important;
    padding-right: 1.5rem !important;
  }

  /* Evitar truncamento (line-clamp-2 inline e CSS) de títulos e subtítulos nos cards de KPI */
  #aba_ficha .kpi-header-title,
  #aba_ficha .aurora-kpi-header > span,
  #aba_ficha .kpi-modern-header {
    -webkit-line-clamp: unset !important;
    -webkit-box-orient: initial !important;
    overflow: visible !important;
    white-space: normal !important;
    min-height: auto !important;
    max-height: none !important;
    line-height: 1.2 !important;
  }
  #aba_ficha .kpi-header-title,
  #aba_ficha .aurora-kpi-header > span {
    display: block !important;
    max-width: 100% !important;
    font-size: 0.68rem !important;
  }
  #aba_ficha .kpi-modern-header {
    display: flex !important;
    align-items: flex-start !important;
    margin-bottom: 4px !important;
    font-size: 0.68rem !important;
  }
  #aba_ficha .aurora-kpi-header {
    align-items: flex-start !important;
  }
  #aba_ficha .kpi-modern-card .text-truncate,
  #aba_ficha .kpi-modern-subtitle,
  #aba_ficha .aurora-kpi-subtitle {
    white-space: normal !important;
    overflow: visible !important;
    text-overflow: clip !important;
    line-height: 1.25 !important;
  }

  /* 4. Corrigir Tailwind .grid no print (lg:grid-cols-4, lg:grid-cols-3, lg:grid-cols-12) */
  #aba_ficha .grid {
    display: flex !important;
    flex-direction: row !important;
    flex-wrap: wrap !important;
    justify-content: flex-start !important;
    gap: 10px !important;
    width: 100% !important;
    box-sizing: border-box !important;
  }

  #aba_ficha .grid > div {
    min-width: 0 !important;
    box-sizing: border-box !important;
  }

  #aba_ficha .grid.grid-cols-2 > div {
    flex: 0 0 calc(50% - 5px) !important;
    max-width: calc(50% - 5px) !important;
  }

  #aba_ficha .grid.md\\:grid-cols-3 > div,
  #aba_ficha .grid.lg\\:grid-cols-3 > div {
    flex: 0 0 calc(33.333% - 7px) !important;
    max-width: calc(33.333% - 7px) !important;
  }

  #aba_ficha .grid.md\\:grid-cols-4 > div,
  #aba_ficha .grid.lg\\:grid-cols-4 > div {
    flex: 0 0 calc(25% - 8px) !important;
    max-width: calc(25% - 8px) !important;
  }

  #aba_ficha .grid.lg\\:grid-cols-12 > .lg\\:col-span-8 {
    flex: 0 0 calc(65% - 5px) !important;
    max-width: calc(65% - 5px) !important;
  }

  #aba_ficha .grid.lg\\:grid-cols-12 > .lg\\:col-span-4 {
    flex: 0 0 calc(35% - 5px) !important;
    max-width: calc(35% - 5px) !important;
  }

  /* Dinâmica das Empresas: 3 cards distribuídos em 3 colunas iguais */
  #sec_dinamica_empresas + .grid > div {
    flex: 0 0 calc(33.333% - 7px) !important;
    max-width: calc(33.333% - 7px) !important;
  }

  /* Resumo Executivo: espaçamento entre rótulo e valor nos 5 cards dimensionais */
  #ficha_container_resumo_executivo .aurora-info-card {
    padding: 14px 16px !important;
    height: auto !important;
  }
  #ficha_container_resumo_executivo .aurora-info-card .d-flex.justify-content-between {
    gap: 8px !important;
  }

  /* 5. Eliminar sobreposição entre gráficos e tabelas (h-100 + overflow no Chromium print) */
  #aba_ficha .h-100 {
    height: auto !important;
  }

  #aba_ficha .row:has(#ficha_container_ppm_detalhe) {
    break-inside: auto !important;
    page-break-inside: auto !important;
  }

  #aba_ficha .row:has(#ficha_container_ppm_detalhe) .bg-white {
    break-inside: auto !important;
    page-break-inside: auto !important;
  }

  #aba_ficha [id^='ficha_chart_'] {
    display: block !important;
    position: relative !important;
    width: 100% !important;
    overflow: hidden !important;
  }

  #ficha_chart_agri_lspa_mensal,
  #ficha_chart_agri_pam_historico,
  #ficha_chart_empresas_saldo_mensal,
  #ficha_chart_empresas_setor_porte {
    height: 300px !important;
    min-height: 300px !important;
  }

  #ficha_chart_empresas_recife_bairros {
    height: 260px !important;
    min-height: 260px !important;
  }

  /* 6. Mapas com dimensões consistentes e snapshot estático nítido */
  .ficha-map-wrapper {
    height: 360px !important;
    width: 100% !important;
    overflow: hidden !important;
  }
  .ficha-mapa-multi-wrapper {
    height: 360px !important;
    width: 100% !important;
    overflow: hidden !important;
  }
  .aurora-pdf-map-snapshot {
    position: absolute !important;
    inset: 0 !important;
    width: 100% !important;
    height: 100% !important;
    object-fit: cover !important;
    z-index: 5 !important;
    pointer-events: none !important;
    display: block !important;
  }

  /* 7. Quebras de página limpas (elimina cabeçalhos órfãos e páginas quase vazias) */
  #sec_mapa_geral,
  #sec_mapa_multidimensional,
  #sec_demografia,
  #sec_indicadores_sociais,
  #sec_vulnerabilidade_social,
  #sec_indicadores_economicos,
  #sec_servicos,
  #sec_agricultura_estiagem,
  #sec_industria,
  #sec_dinamica_empresas,
  #sec_fiscal,
  #sec_iniciativas_regionais,
  #sec_emendas_parlamentares {
    break-before: page !important;
    page-break-before: always !important;
    break-after: avoid !important;
    page-break-after: avoid !important;
    padding-top: 6px !important;
    margin-top: 0 !important;
  }

  #sec_caracterizacao {
    break-before: auto !important;
    page-break-before: auto !important;
  }

  /* Nunca quebrar página imediatamente após o cabeçalho de uma seção */
  [id^='sec_'] + .subsecao-print-break {
    break-before: auto !important;
    page-break-before: auto !important;
  }

  .subsecao-print-break {
    break-after: avoid !important;
    page-break-after: avoid !important;
  }

  /* Garante quebra limpa antes da linha de gráficos de agropecuária */
  #sec_agricultura_estiagem ~ .row {
    break-inside: avoid !important;
    page-break-inside: avoid !important;
  }
  #aba_ficha .row:has(#ficha_container_ppm_detalhe) {
    break-before: page !important;
    page-break-before: always !important;
  }

  /* Tabela PPM/SICOR compacta para caber em 1 página sem cortar */
  #ficha_container_ppm_detalhe table,
  #ficha_container_aqui_credito_detalhe table {
    width: 100% !important;
    font-size: 0.68rem !important;
  }
  #ficha_container_ppm_detalhe table td,
  #ficha_container_ppm_detalhe table th,
  #ficha_container_aqui_credito_detalhe table td,
  #ficha_container_aqui_credito_detalhe table th {
    padding: 2.5px 6px !important;
    line-height: 1.15 !important;
  }
}
"

# ==============================================================================
# FUNÇÕES AUXILIARES DE ORQUESTRAÇÃO (API, CHROME, ESPERA DETERMINÍSTICA)
# ==============================================================================

aguardar_api_pronta <- function(api_process, url_health, log_stderr, timeout_seg = 90) {
  inicio <- Sys.time()
  repeat {
    if (!api_process$is_alive()) {
      cat("❌ Erro ao subir a API Go:\n")
      if (file_exists(log_stderr)) {
        linhas <- readLines(log_stderr, warn = FALSE)
        cat(tail(linhas, 40), sep = "\n")
      }
      stop("A API Go encerrou inesperadamente durante a inicialização.")
    }

    ok <- tryCatch({
      con <- url(url_health, open = "rb")
      on.exit(close(con), add = TRUE)
      txt <- paste(readLines(con, warn = FALSE), collapse = "")
      grepl('"status"\\s*:\\s*"ok"', txt)
    }, error = function(e) FALSE)

    if (ok) return(invisible(TRUE))

    if (as.numeric(difftime(Sys.time(), inicio, units = "secs")) > timeout_seg) {
      stop(sprintf("Timeout (%ds) aguardando a API Go responder em %s", timeout_seg, url_health))
    }
    Sys.sleep(1)
  }
}

eval_js <- function(b, expr, await_promise = FALSE) {
  res <- b$Runtime$evaluate(
    expression = expr,
    returnByValue = TRUE,
    awaitPromise = await_promise
  )
  if (!is.null(res$exceptionDetails)) {
    msg <- res$exceptionDetails$exception$description
    if (is.null(msg)) msg <- res$exceptionDetails$text
    stop(paste("Erro JS no navegador:", msg))
  }
  res$result$value
}

injetar_infra_pdf <- function(b) {
  css_json <- jsonlite::toJSON(CSS_IMPRESSAO_PDF, auto_unbox = TRUE)
  js_infra <- sprintf("
    (function() {
      // 1. Injeta (ou atualiza) folha de estilo corretiva para impressão PDF
      let styleEl = document.getElementById('aurora-pdf-fix-style');
      if (!styleEl) {
        styleEl = document.createElement('style');
        styleEl.id = 'aurora-pdf-fix-style';
        document.head.appendChild(styleEl);
      }
      styleEl.textContent = %s;

      // 2. Rastreia requisições fetch em andamento para espera determinística
      if (!window.__auroraPdfFetchHooked) {
        window.__auroraPdfFetchHooked = true;
        window.__auroraPdfPendingFetches = 0;
        const origFetch = window.fetch.bind(window);
        window.fetch = function(...args) {
          window.__auroraPdfPendingFetches++;
          return origFetch(...args).finally(() => {
            window.__auroraPdfPendingFetches = Math.max(0, window.__auroraPdfPendingFetches - 1);
          });
        };
      }

      // 3. Oculta a duplicata vazia de #sec_resumo_executivo / #ficha_container_resumo_executivo
      const secResumos = document.querySelectorAll('#sec_resumo_executivo');
      if (secResumos.length > 1) {
        for (let i = 1; i < secResumos.length; i++) {
          secResumos[i].classList.add('aurora-pdf-hide');
        }
      }
      const contResumos = document.querySelectorAll('#ficha_container_resumo_executivo');
      if (contResumos.length > 1) {
        for (let i = 1; i < contResumos.length; i++) {
          contResumos[i].classList.add('aurora-pdf-hide');
        }
      }

      // 4. Expande todos os painéis recolhíveis da ficha municipal
      document.querySelectorAll('#subaba_ficha_municipal .ficha-painel').forEach(p => {
        p.inert = false;
        if (p.previousElementSibling && p.previousElementSibling.hasAttribute('aria-expanded')) {
          p.previousElementSibling.setAttribute('aria-expanded', 'true');
        }
      });

      return true;
    })();
  ", css_json)
  eval_js(b, js_infra)
}

abrir_sessao_municipios <- function(url_app) {
  b <- ChromoteSession$new()
  b$Emulation$setDeviceMetricsOverride(
    width = 1440L,
    height = 900L,
    deviceScaleFactor = 2,
    mobile = FALSE
  )

  # Instala o rastreador de fetch antes mesmo dos scripts da página rodarem
  b$Page$addScriptToEvaluateOnNewDocument(source = "
    window.__auroraPdfFetchHooked = true;
    window.__auroraPdfPendingFetches = 0;
    const __origFetch = window.fetch.bind(window);
    window.fetch = function(...args) {
      window.__auroraPdfPendingFetches++;
      return __origFetch(...args).finally(() => {
        window.__auroraPdfPendingFetches = Math.max(0, window.__auroraPdfPendingFetches - 1);
      });
    };
  ")

  p_load <- b$Page$loadEventFired(wait_ = FALSE)
  b$Page$navigate(url_app)
  b$wait_for(p_load)

  # Aguarda funções globais e muda para a aba 'Municípios'
  inicio <- Sys.time()
  repeat {
    pronto_aba <- eval_js(b, "
      (function() {
        const btn = Array.from(document.querySelectorAll('button, a')).find(el =>
          (el.textContent || '').trim() === 'Municípios' ||
          (el.getAttribute('onclick') || '').includes(\"mudarAbaAurora('Municípios'\")
        );
        if (typeof window.mudarAbaAurora === 'function') {
          window.mudarAbaAurora('Municípios', btn || null);
          return true;
        }
        if (btn) { btn.click(); return true; }
        return false;
      })();
    ")
    if (isTRUE(pronto_aba)) break
    if (as.numeric(difftime(Sys.time(), inicio, units = "secs")) > 30) {
      stop("Timeout aguardando inicialização da interface para abrir a aba Municípios.")
    }
    Sys.sleep(0.5)
  }

  # Aguarda os filtros de municípios carregarem e o carregamento inicial terminar
  inicio <- Sys.time()
  repeat {
    estado <- eval_js(b, "
      (function() {
        const opts = Array.from(document.querySelectorAll('#ficha_f_municipio option'))
          .map(o => o.value).filter(v => v && v.trim() !== '');
        const overlay = document.getElementById('loading-overlay');
        const loading = overlay ? overlay.classList.contains('show') : false;
        const pending = window.__auroraPdfPendingFetches || 0;
        return { nOpts: opts.length, loading: loading, pending: pending };
      })();
    ")
    if (estado$nOpts > 0 && !isTRUE(estado$loading) && estado$pending == 0) break
    if (as.numeric(difftime(Sys.time(), inicio, units = "secs")) > 60) {
      stop("Timeout aguardando carregamento da lista de municípios na aba Municípios.")
    }
    Sys.sleep(0.5)
  }

  injetar_infra_pdf(b)
  b
}

carregar_e_preparar_municipio <- function(b, mun, timeout_seg = 45) {
  mun_json <- jsonlite::toJSON(mun, auto_unbox = TRUE)

  # Volta para modo screen antes de carregar o município
  b$Emulation$setEmulatedMedia(media = "")
  b$Emulation$setDeviceMetricsOverride(
    width = 1440L,
    height = 900L,
    deviceScaleFactor = 2,
    mobile = FALSE
  )

  # Remove snapshots antigos de mapas e dispara carregamento direto via API do app
  js_load <- sprintf("
    (async function() {
      const munAlvo = %s;

      // Remove snapshots anteriores dos mapas
      document.querySelectorAll('.aurora-pdf-map-snapshot').forEach(el => el.remove());

      // Garante aba Municípios + subaba Ficha Municipal ativas
      if (typeof window.trocarSubabaMunicipios === 'function') {
        try { window.trocarSubabaMunicipios('ficha'); } catch(e) {}
      }
      document.body.classList.remove('print-resumo-executivo', 'print-ficha-atual');

      // Expande todos os painéis recolhíveis antes da renderização
      document.querySelectorAll('#subaba_ficha_municipal .ficha-painel').forEach(p => {
        p.inert = false;
      });

      // Chama diretamente a função assíncrona oficial de carga da ficha
      if (typeof window.carregarDadosFicha === 'function') {
        await window.carregarDadosFicha(munAlvo);
      } else {
        throw new Error('window.carregarDadosFicha não encontrada');
      }

      // Garante carga do bloco contextual Economia Regional da RD (normalmente lazy via scroll)
      const rdTexto = (document.getElementById('ficha_rd_subtitle')?.textContent || '').trim();
      if (typeof window.carregarBlocoEconomiaRDFicha === 'function' && rdTexto && rdTexto !== '-' && rdTexto !== 'RD') {
        try { await window.carregarBlocoEconomiaRDFicha(rdTexto); } catch(e) {}
      }

      // Atualiza subtítulo da capa (padrão Relatório Executivo Completo)
      const capaTipo = document.getElementById('capa_tipo_relatorio');
      if (capaTipo) capaTipo.textContent = 'RELATÓRIO EXECUTIVO COMPLETO';

      // Oculta duplicata vazia de #sec_resumo_executivo caso tenha sido recriada
      const secResumos = document.querySelectorAll('#sec_resumo_executivo');
      for (let i = 1; i < secResumos.length; i++) secResumos[i].classList.add('aurora-pdf-hide');
      const contResumos = document.querySelectorAll('#ficha_container_resumo_executivo');
      for (let i = 1; i < contResumos.length; i++) contResumos[i].classList.add('aurora-pdf-hide');

      return {
        munAtual: window.municipioAtualFicha || '',
        tituloDom: (document.getElementById('ficha_nome_municipio')?.textContent || '').trim(),
        capaDom: (document.getElementById('capa_nome_municipio')?.textContent || '').trim(),
        temAlertaErro: document.querySelectorAll('#subaba_ficha_municipal .aurora-alert-erro').length > 0
      };
    })();
  ", mun_json)

  res_load <- eval_js(b, js_load, await_promise = TRUE)

  if (isTRUE(res_load$temAlertaErro)) {
    stop(sprintf("A aplicação exibiu alerta de erro ao carregar '%s'.", mun))
  }

  # Aguarda todas as requisições secundárias (programas, PIM, mapa multidimensional, etc.) e o overlay sumir
  inicio <- Sys.time()
  repeat {
    st <- eval_js(b, "
      (function() {
        const overlay = document.getElementById('loading-overlay');
        const loading = overlay ? overlay.classList.contains('show') : false;
        const mapSpin = document.getElementById('mapa_multi_spinner');
        const mapLoading = mapSpin ? !mapSpin.classList.contains('d-none') : false;
        const ecoCard = document.getElementById('ficha_eco_rd_card');
        const ecoSpin = !!(ecoCard && !ecoCard.classList.contains('d-none') && ecoCard.querySelector('.spinner-border'));
        const pending = window.__auroraPdfPendingFetches || 0;
        const imgs = Array.from(document.querySelectorAll('#aba_ficha img:not(.d-none)'))
          .filter(img => img.offsetParent !== null && img.getAttribute('src') && img.getAttribute('src').trim() !== '');
        const imgsOk = imgs.every(img => img.complete);
        return {
          loading: loading,
          mapLoading: mapLoading,
          ecoSpin: ecoSpin,
          pending: pending,
          imgsOk: imgsOk
        };
      })();
    ")

    if (!isTRUE(st$loading) && !isTRUE(st$mapLoading) && !isTRUE(st$ecoSpin) &&
        st$pending == 0 && isTRUE(st$imgsOk)) {
      break
    }

    if (as.numeric(difftime(Sys.time(), inicio, units = "secs")) > timeout_seg) {
      warning(sprintf(
        "Timeout parcial aguardando recursos secundários de '%s' (loading=%s, mapLoading=%s, ecoSpin=%s, pending=%d, imgsOk=%s).",
        mun, st$loading, st$mapLoading, st$ecoSpin, st$pending, st$imgsOk
      ))
      break
    }
    Sys.sleep(0.3)
  }

  # Valida que o município renderizado no DOM corresponde ao solicitado
  norm_str <- function(x) tolower(trimws(iconv(x, from = "UTF-8", to = "ASCII//TRANSLIT")))
  if (norm_str(res_load$tituloDom) != norm_str(mun)) {
    stop(sprintf(
      "Divergência de município no DOM: esperado '%s', obtido '%s'.",
      mun, res_load$tituloDom
    ))
  }

  # Entra em modo @media print com largura exata útil de A4 paisagem (297mm - 16mm ≈ 1062px)
  b$Emulation$setEmulatedMedia(media = "print")
  b$Emulation$setDeviceMetricsOverride(
    width = 1062L,
    height = 750L,
    deviceScaleFactor = 2,
    mobile = FALSE
  )

  # Redimensiona todos os gráficos ECharts e gera snapshots de alta definição dos mapas MapLibre
  js_prepare_print <- "
    (async function() {
      const waitFrames = (n = 2) => new Promise(resolve => {
        const step = (k) => k <= 0 ? resolve() : requestAnimationFrame(() => step(k - 1));
        step(n);
      });

      // Força ocultação de qualquer overlay antes da captura
      if (typeof window.ocultarCarregamento === 'function') window.ocultarCarregamento();
      const overlay = document.getElementById('loading-overlay');
      if (overlay) overlay.classList.remove('show');

      // Expande todos os painéis e garante que nada esteja recolhido
      document.querySelectorAll('#subaba_ficha_municipal .ficha-painel').forEach(p => { p.inert = false; });

      await waitFrames(3);

      // 1. Redimensiona todos os gráficos ECharts (sem animação e sem colisão de rótulos)
      if (typeof echarts !== 'undefined' && typeof echarts.getInstanceByDom === 'function') {
        const chartNodes = document.querySelectorAll('#aba_ficha [id^=\"ficha_chart_\"], #aba_ficha .echarts-container');
        chartNodes.forEach(dom => {
          const inst = echarts.getInstanceByDom(dom);
          if (inst) {
            try {
              const patch = { animation: false };
              if (dom.id === 'ficha_chart_agri_lspa_mensal') {
                patch.legend = { top: 0, textStyle: { fontSize: 10 } };
                patch.grid = { top: 68 };
              } else if (dom.id === 'ficha_chart_agri_pam_historico') {
                patch.legend = { top: 0, textStyle: { fontSize: 10 } };
                patch.grid = { top: 56 };
              } else if (dom.id === 'ficha_chart_empresas_setor_porte') {
                const curOpt = inst.getOption();
                if (curOpt && Array.isArray(curOpt.xAxis) && curOpt.xAxis.length > 0) {
                  patch.xAxis = { axisLabel: { fontSize: 10, hideOverlap: true } };
                }
              }
              inst.setOption(patch, false);
              inst.resize();
            } catch (e) {}
          }
        });
      }

      // 2. Helper para aguardar um mapa MapLibre redesenhar e tirar snapshot 2x em PNG
      const prepararMapaParaPrint = async (mapInst, containerId, reajustarFn) => {
        if (!mapInst || typeof mapInst.resize !== 'function') return;
        const container = document.getElementById(containerId);
        if (!container) return;

        try {
          mapInst.resize();
          if (typeof reajustarFn === 'function') reajustarFn(mapInst);
          mapInst.triggerRepaint();
        } catch (e) {}

        // Aguarda evento 'idle' do MapLibre (com timeout de segurança de 4s)
        await new Promise(resolve => {
          let done = false;
          const finish = () => {
            if (!done) { done = true; resolve(); }
          };
          const timer = setTimeout(finish, 4000);
          try {
            mapInst.once('idle', () => { clearTimeout(timer); finish(); });
            if (typeof mapInst.loaded === 'function' && mapInst.loaded() &&
                typeof mapInst.areTilesLoaded === 'function' && mapInst.areTilesLoaded()) {
              setTimeout(() => { clearTimeout(timer); finish(); }, 350);
            }
          } catch (e) {
            clearTimeout(timer);
            finish();
          }
        });

        await waitFrames(2);

        // Snapshot do canvas WebGL em <img> estático (evita bug de canvas cortado/branco no printToPDF)
        try {
          const canvas = mapInst.getCanvas();
          if (canvas && canvas.width > 0 && canvas.height > 0) {
            const dataUrl = canvas.toDataURL('image/png');
            if (dataUrl && dataUrl.length > 1000) {
              container.querySelectorAll('.aurora-pdf-map-snapshot').forEach(el => el.remove());
              const img = document.createElement('img');
              img.className = 'aurora-pdf-map-snapshot';
              img.src = dataUrl;
              img.alt = 'Mapa renderizado';
              await new Promise(res => {
                img.onload = res;
                img.onerror = res;
              });
              container.style.position = 'relative';
              container.appendChild(img);
            }
          }
        } catch (e) {
          console.warn('[PDF] Falha ao capturar snapshot do mapa:', containerId, e);
        }
      };

      // Mapa Geral (enquadra na RD/Município sem animação)
      if (typeof mapFicha !== 'undefined' && mapFicha) {
        await prepararMapaParaPrint(mapFicha, 'ficha_map_container', (m) => {
          if (typeof mapFichaLastBounds !== 'undefined' && mapFichaLastBounds && !mapFichaLastBounds.isEmpty()) {
            m.fitBounds(mapFichaLastBounds, { padding: 36, duration: 0, animate: false });
          }
        });
      }

      // Mapa Multidimensional de Pernambuco (força sincronia do destaque municipal/RD e enquadra todo o Estado)
      if (typeof mapaMultiInstance !== 'undefined' && mapaMultiInstance) {
        await prepararMapaParaPrint(mapaMultiInstance, 'ficha_mapa_multidimensional_container', (m) => {
          if (typeof geoJSONEstadualPE !== 'undefined' && geoJSONEstadualPE) {
            const src = m.getSource && m.getSource('pe_muns_source');
            if (src && typeof src.setData === 'function') {
              src.setData(geoJSONEstadualPE);
            }
          }
          m.fitBounds([[-41.45, -9.55], [-34.75, -7.10]], { padding: 18, duration: 0, animate: false });
        });
      }

      // 3. Mais um resize final nos gráficos ECharts e espera de renderização
      if (typeof echarts !== 'undefined' && typeof echarts.getInstanceByDom === 'function') {
        document.querySelectorAll('#aba_ficha [id^=\"ficha_chart_\"], #aba_ficha .echarts-container').forEach(dom => {
          const inst = echarts.getInstanceByDom(dom);
          if (inst) { try { inst.resize(); } catch (e) {} }
        });
      }

      await waitFrames(3);
      return true;
    })();
  "

  eval_js(b, js_prepare_print, await_promise = TRUE)
  invisible(TRUE)
}

exportar_pdf_atual <- function(b, caminho_arquivo) {
  pdf_data <- b$Page$printToPDF(
    landscape = TRUE,
    printBackground = TRUE,
    preferCSSPageSize = TRUE,
    paperWidth = 8.27,
    paperHeight = 11.69,
    marginTop = 0,
    marginBottom = 0,
    marginLeft = 0,
    marginRight = 0,
    timeout_ = 180
  )
  writeBin(jsonlite::base64_dec(pdf_data$data), caminho_arquivo)

  # Remove snapshots temporários para a próxima iteração
  try(eval_js(b, "document.querySelectorAll('.aurora-pdf-map-snapshot').forEach(el => el.remove()); true;"), silent = TRUE)
  invisible(caminho_arquivo)
}

# ==============================================================================
# PIPELINE PRINCIPAL
# ==============================================================================
gerar_pdfs_aurora <- function() {
  fazer_upload <- tolower(Sys.getenv("AURORA_PDF_UPLOAD", "true")) %in% c("true", "1", "yes", "sim")
  pular_existentes <- tolower(Sys.getenv("AURORA_PDF_SKIP_EXISTING", "false")) %in% c("true", "1", "yes", "sim")
  muns_filtro_env <- trimws(Sys.getenv("AURORA_PDF_MUNICIPIOS", ""))
  pasta_destino <- Sys.getenv("AURORA_PDF_OUT_DIR", "data/relatorios")
  porta_api <- Sys.getenv("AURORA_PDF_PORT", "8000")
  reciclar_a_cada <- suppressWarnings(as.integer(Sys.getenv("AURORA_PDF_RECYCLE_EVERY", "25")))
  if (is.na(reciclar_a_cada) || reciclar_a_cada < 1L) reciclar_a_cada <- 25L

  dir_create(pasta_destino)
  pasta_logs <- path(pasta_destino, "_logs")
  dir_create(pasta_logs)
  log_stdout <- path(pasta_logs, "api_stdout.log")
  log_stderr <- path(pasta_logs, "api_stderr.log")

  caminho_api <- file.path("..", "aurora_municipios")
  url_base <- sprintf("http://127.0.0.1:%s", porta_api)
  url_app <- paste0(url_base, "/")
  url_health <- paste0(url_base, "/health")

  api_process <- NULL
  b <- NULL

  on.exit({
    if (!is.null(b)) {
      try(b$close(), silent = TRUE)
    }
    if (!is.null(api_process) && api_process$is_alive()) {
      cat("\n🛑 Encerrando a API Go...\n")
      try(api_process$kill_tree(), silent = TRUE)
      try(api_process$kill(), silent = TRUE)
    }
  }, add = TRUE)

  # 1. Iniciar API Go com logs em arquivo (evita deadlock do buffer de 4 KB no Windows!)
  cat("🚀 Iniciando a API Go em background...\n")
  api_process <- processx::process$new(
    command = "go",
    args = c("run", "main.go"),
    wd = caminho_api,
    env = c("current", PORT = porta_api),
    stdout = as.character(log_stdout),
    stderr = as.character(log_stderr)
  )

  cat(sprintf("⏳ Aguardando a API responder em %s...\n", url_health))
  aguardar_api_pronta(api_process, url_health, log_stderr, timeout_seg = 90)
  cat("✅ API Go rodando com sucesso!\n")

  # 2. Autenticação no Google Drive (somente quando upload estiver ativo)
  id_pasta_destino <- as_id("1FJkcgK1iomEZCJ_HnKHzewZZzChCvxe1")
  if (fazer_upload) {
    cat("🔐 Autenticando no Google Drive...\n")
    drive_auth(path = "data/r-sheets-hugo-5cbf046d3e22.json")
  } else {
    cat("ℹ️ Upload para o Google Drive desativado (AURORA_PDF_UPLOAD=false).\n")
  }

  # 3. Iniciar Chrome Headless e abrir a aba 'Municípios'
  cat("🤖 Iniciando o navegador Headless e abrindo a aba 'Municípios'...\n")
  b <- abrir_sessao_municipios(url_app)

  # Extrai a lista oficial de municípios do select
  municipios <- unlist(eval_js(
    b,
    "Array.from(document.querySelectorAll('#ficha_f_municipio option')).map(opt => opt.value).filter(v => v && v.trim() !== '');"
  ))

  if (length(municipios) == 0) {
    stop("Nenhum município encontrado. Verifique se o app conectou à API ou se a aba Municípios carregou corretamente.")
  }

  if (nzchar(muns_filtro_env)) {
    alvos <- trimws(unlist(strsplit(muns_filtro_env, ",")))
    municipios <- municipios[municipios %in% alvos]
    if (length(municipios) == 0) {
      stop(sprintf("Nenhum dos municípios informados em AURORA_PDF_MUNICIPIOS foi encontrado: %s", muns_filtro_env))
    }
  }

  cat(sprintf("✅ %d município(s) selecionado(s) para geração de PDF!\n", length(municipios)))

  # 4. Loop unificado (todos os municípios, incluindo Recife) com retry e reciclagem periódica
  falhas <- character(0)
  processados_na_sessao <- 0L

  for (idx in seq_along(municipios)) {
    mun <- municipios[[idx]]
    nome_arquivo <- paste0(mun, ".pdf")
    caminho_arquivo <- path(pasta_destino, nome_arquivo)

    if (pular_existentes && file_exists(caminho_arquivo) && file_size(caminho_arquivo) > 50000) {
      cat(sprintf("[%d/%d] ⏭️ Pulando %s (PDF já existente).\n", idx, length(municipios), mun))
      next
    }

    # Recicla a sessão do Chrome periodicamente para evitar acúmulo de memória/WebGL
    if (processados_na_sessao >= reciclar_a_cada) {
      cat(sprintf("\n♻️ Reciclando sessão do navegador após %d municípios...\n", processados_na_sessao))
      try(b$close(), silent = TRUE)
      b <- abrir_sessao_municipios(url_app)
      processados_na_sessao <- 0L
    }

    cat(sprintf("\n[%d/%d] ➡️ Processando: %s...\n", idx, length(municipios), mun))

    sucesso <- FALSE
    for (tentativa in 1:2) {
      res_try <- tryCatch({
        if (!api_process$is_alive()) {
          stop("A API Go parou de responder durante a execução.")
        }
        carregar_e_preparar_municipio(b, mun, timeout_seg = 45)
        exportar_pdf_atual(b, caminho_arquivo)
        TRUE
      }, error = function(e) {
        cat(sprintf("   ⚠️ Tentativa %d falhou para %s: %s\n", tentativa, mun, e$message))
        if (tentativa == 1) {
          cat("   🔄 Reiniciando sessão do navegador para nova tentativa...\n")
          try(b$close(), silent = TRUE)
          b <<- abrir_sessao_municipios(url_app)
          processados_na_sessao <<- 0L
        }
        FALSE
      })

      if (isTRUE(res_try)) {
        sucesso <- TRUE
        break
      }
    }

    if (!sucesso) {
      cat(sprintf("   ❌ Falha definitiva ao gerar PDF de %s.\n", mun))
      falhas <- c(falhas, mun)
      next
    }

    processados_na_sessao <- processados_na_sessao + 1L
    tam_kb <- round(as.numeric(file_size(caminho_arquivo)) / 1024, 1)
    cat(sprintf("   📄 PDF salvo: %s (%.1f KB)\n", caminho_arquivo, tam_kb))

    if (fazer_upload) {
      cat(sprintf("   ☁️ Fazendo upload de %s para o Drive...\n", nome_arquivo))
      tryCatch({
        drive_upload(
          media = caminho_arquivo,
          path = id_pasta_destino,
          name = nome_arquivo,
          overwrite = TRUE
        )
        cat("   ✅ Upload concluído!\n")
      }, error = function(e) {
        cat("   ❌ Erro ao fazer upload:", e$message, "\n")
      })
    }
  }

  cat("\n======================================================\n")
  if (length(falhas) == 0) {
    cat(sprintf("🏁 Concluído com sucesso! %d/%d PDFs gerados.\n", length(municipios), length(municipios)))
  } else {
    cat(sprintf(
      "⚠️ Concluído com %d falha(s) em %d municípios: %s\n",
      length(falhas), length(municipios), paste(falhas, collapse = ", ")
    ))
  }
  cat("======================================================\n")
}

gerar_pdfs_aurora()
