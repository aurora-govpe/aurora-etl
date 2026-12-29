# Contexto — Extração de Cadernos e Notas Técnicas de Estiagem (`extrator_cadernos.py`)

Memória técnica do pipeline Python de extração não estruturada em PDF para a frente de Estiagem/Recursos Hídricos (`etl/rpa/extrator_cadernos.py`, derivado de `rpa_compesa_caderno_tecnico.py`).

---

## 1. Fontes e Saídas

- **Pasta de entrada (`estiagem/`):**
  - `Caderno Técnico Abastecimento PE.pdf` (PDF 1 — COMPESA/SRHS, 185 municípios; atenção ao acento em NFD no nome do arquivo).
  - `caderno_tecnico_reservatorios_APAC.pdf` (PDF 2 — APAC, 89 páginas; 87 reservatórios monitorados nas págs. 3–89).
  - `Nota técnica ações de recursos hídricos.pdf` (PDF 3 — IPA, 8 páginas: barreiros, barragens, poços e kits de irrigação).
  - `Nota técnica para Carro Pipa - Seplag.pdf` (PDF 4 — IPA/SEPLAG, 5 páginas: cenários, alternativas de monitoramento e cronograma).
  - Referências de Ground Truth (PDF 1): `compesa_caderno_tecnico_abastecimento_pe.xlsx` (v1) e `compesa_caderno_tecnico_abastecimento_pe_v2.xlsx` (v2 corrigido manualmente).
  - Bases auxiliares: `municipios_pernambuco_populacao.xlsx` e `indicadores/matriz_desenvolvimento_regional.csv`.
- **Saída consolidada (`estiagem/prata/consolidado_cadernos_estiagem_pe.xlsx`):**
  - `COMPESA - Abastecimento` (**185** linhas × **38** colunas)
  - `APAC - Reservatórios` (**87** linhas × **18** colunas)
  - `IPA - Ações Recursos Hídricos` (**87** linhas × **8** colunas — união municipal de barreiros, barragens e poços)
  - `IPA - Carro Pipa Planejamento` (**3** linhas × **4** colunas)
  - `IPA - Kits Irrigação Detalhe` (**31** linhas × **3** colunas)
  - `IPA - Cronograma Carro Pipa` (**5** linhas × **3** colunas)
- **Ambiente Python:** `C:\Python314\python.exe` com `pypdf`, `openpyxl` e `pandas` disponíveis (`pdfplumber`, `fitz`/`pymupdf`, `tabula` e `camelot` não instalados).

---

## 2. Regras Aprendidas com o Ground Truth v2 (PDF 1 — COMPESA)

A comparação linha a linha entre v1 e v2 (`Municípios - Diagnóstico`: 185×38; `Mananciais Detalhados`: 359×4, 0 diffs; `Obras e Ações`: 556×3, 0 diffs) revelou 6 correções obrigatórias:

1. **Booleano localizado (`atendido_compesa`):** 185/185 linhas convertidas de `True`/`False` para `"VERDADEIRO"`/`"FALSO"`.
2. **Vazão decimal e milhar (`vazao_atual_ls`):** 30 municípios vinham vazios na v1 (ex.: Brejão `5,7`, Brejinho `7,7`, Cabo de Santo Agostinho `1.475`) porque a regex `^\d+$` descartava vírgula e ponto. Corrigido para `^[\d\.,]+$`.
3. **Isolamento de não atendidos (`compesa_*`):** nos **12** municípios com `atendido_compesa == "FALSO"` (`Água Preta`, `Amaraji`, `Carnaubeira da Penha`, `Catende`, `Cortês`, `Gameleira`, `Iati`, `Inajá`, `Itambé`, `Jaqueira`, `Palmares`, `Xexéu`), o parser invadia o bloco `CONCESSIONÁRIA`. Regra: preencher `compesa_investimento_total`, `compesa_realizados` e `compesa_a_executar` com `"—"` e limitar a busca até antes de `CONCESSIONÁRIA` (e `CONCESSIONÁRIA` até antes de `ANTES E AGORA`).
4. **Quebras de linha em `principais_acoes`:** 52 municípios afetados (e `total_acoes_obras` de Alagoinha corrigido de `5` para `4`). O critério anterior (`act[0].islower()`) falhava em nomes próprios/topônimos após preposição (`"Pesqueira e\nAlagoinha"`, `"Sistema Adutor do\nPajeú"`, `"Agreste e\nMata"`). Corrigido juntando linhas quando o bloco anterior termina em termo aberto (`e`, `de`, `da`, `do`, `dos`, `das`, `em`, `no`, `na`, `para`, `com`, `-`, `/`) ou quando o próximo bloco é curto (≤ 3 palavras) e não inicia com verbo/prefixo de ação (`Adutora`, `Implantação`, `Requalificação`, `Expansão`, `Ampliação`, `Recuperação`, `Poços`, `Substituição`, `Construção`, `Usinas`, `Barragem`).
5. **Quebras de linha em `mananciais_resumo`:** 16 municípios afetados (ex.: `Açude Lagoa do Barro`, `BARRAGEM - Riacho do Pau`, `Severino Guerra - Bitury`). Corrigido acumulando fragmentos até encontrar o status operacional (`Normal`, `Colapso`, `Pré-colapso`, `Alerta`, `Atenção`).
6. **Múltiplos sistemas (`sistemas_abastecimento`):** no PDF, vários municípios têm lista de blocos entre `SISTEMAS QUE ABASTECEM` e `02`. Na v2, apenas **Águas Belas** foi concatenado (`"Lamarão e Cumunati"`); os demais (ex.: Afogados da Ingazeira, Arcoverde, Carnaíba, Sertânia) mantiveram o primeiro sistema.

---

## 3. Padrões dos PDFs 2, 3 e 4

- **PDF 2 (`caderno_tecnico_reservatorios_APAC.pdf`):** mesma identidade visual do PDF 1, mas a **unidade de análise é o reservatório** (não o município), portanto exige parser próprio via `pypdf`. Cada ficha (págs. 3–89) traz cabeçalho com `·` separando *Município · Bacia · Região · Capacidade · Cód. ANA · Coordenadas*, seguido de volume atual (`%`), status (`COLAPSO`/`NORMAL`), cota atual, volume em `hm³`, cota de volume nulo, maior volume em 10 anos, previsão para `31/03/2027`, esgotamento e risco frente ao El Niño (`ALTO`/`MODERADO`/`BAIXO` e pontuação `X de 5 pontos`).
- **PDFs 3 e 4 (Notas Técnicas IPA/SEPLAG):** documentos formais em texto corrido com **tabelas sem bordas**, multi-página e alinhadas por espaços — exigem regex/buffer de linha em vez de extração por blocos `BT/ET` do `PdfTextEngine`.
  - **PDF 3 — Armadilhas reais:**
    - Nomes de municípios/entidades quebram em múltiplas linhas (ex.: `Afogados da / Ingazeira`, `Santa Maria da / Boa vista`, `São Benedito do / Sul`).
    - Células vazias intermediárias na tabela de poços (ex.: `Jurema 5 4   1` → 0 em *teste de vazão* e 1 em *instalação*), exigindo cuidado ao mapear colunas pelo espaço.
    - Município duplicado no PDF: `Itapetim` aparece duas vezes na tabela de poços (pág. 4).
    - Erro de grafia no PDF: `"Micro aspesão"` (normalizar para `"Micro aspersão"`).
    - Texto corrido misturado na seção de poços (lista do Lote IV, pág. 5).
    - Grafia divergente do IBGE em alguns registros (ex.: `Exú`, `Tacaimbo`, `Palmerina`, `Santa Maria da Boa vista`).
  - **PDF 4 — Estrutura:** tabelas curtas e estáveis (cenários operacionais na pág. 2, alternativas de monitoramento nas págs. 2–3 e cronograma de 5 etapas na pág. 4), atualmente extraídas de forma declarativa no script.

---

## 4. Divergências Conhecidas e Pendências Abertas

- **PDF 1 (`COMPESA`):**
  - Na última execução, `extract_compesa_pdf()` registrou **339** mananciais e **476** ações (vs. **359** mananciais e **556** ações na planilha v2) — auditar se houve perda de registros na nova junção ou apenas fusão legítima de linhas quebradas, além de reintegrar as abas `Mananciais Detalhados` e `Obras e Ações` se consumidas a jusante.
  - Em `sistemas_abastecimento`, o caso `"Águas Belas"` está tratado por exceção nominal; decidir se todos os municípios com múltiplos sistemas devem ser concatenados ou manter apenas o principal.
- **PDF 2 (`APAC`):**
  - `cod_ana` sai vazio em alguns reservatórios (ex.: `Várzea do Una`) e a regex `maior_volume_10_anos` pode truncar se não houver parêntese fechado na mesma linha. Validar cobertura das 87 linhas contra o Sumário (pág. 2).
- **PDF 3 (`IPA`) — reconciliação com totais declarados no PDF:**
  - *Barreiros:* **46** linhas / **474** unids (total do PDF: **475**; diferença de 1 unidade).
  - *Barragens:* **5** linhas / **5** unids (conferir soma por município: Ipubi 1, Serra Talhada 2, Sertânia 1, Pesqueira 1).
  - *Poços:* **71** linhas / **635** locados (total do PDF: **619** locados, **505** perfurados, **219** teste de vazão, **128** instalados) — provável captura de números da lista numerada do Lote IV na pág. 5 (linhas `1. Águas Belas` … `18. São Benedito do Sul`) e necessidade de generalizar o parse por espaçamento em vez do caso especial de `Jurema`.
  - *Kits de irrigação:* **31** linhas / **90** unids (total do PDF: **109**; diferença de 19 kits, provável captura parcial em quebras de página/linha).
- **PDF 4 (`Carro Pipa`):** substituir as listas fixas por parsing direto das tabelas em texto/PDF e incluir a aba de `alternativas` de monitoramento (atualmente retornada pela função, mas não gravada no Excel).
- **Higiene de produção:** migrar `extrator_cadernos.py` de caminhos absolutos (`C:\dados\...`) para `AURORA_RAW_DIR`/`AURORA_DATA_DIR`, integrar `Python/garage_s3.py` (`enable_auto_sync()`) e revisar a pasta do script (`etl/rpa/` vs. `rpa/`).
- **Permissão no sandbox:** gravação direta em `C:\dados\dados brutos\aurora\estiagem\prata\` falhou com `PermissionError` dentro do sandbox e exigiu execução fora do sandbox; manter atenção ao fallback local em `extrator_cadernos.py`.
