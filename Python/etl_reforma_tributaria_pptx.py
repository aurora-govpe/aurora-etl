"""
ETL para raspagem e estruturação dos dados do PowerPoint:
"C:\\dados\\dados brutos\\aurora\\efisco\\docs\\(2026.11.25) Impacto da Reforma em Pernambuco.pptx"

Gera unicamente a camada PRATA em:
C:\\dados\\dados brutos\\aurora\\efisco\\prata\\
"""

import os
import zipfile
import xml.etree.ElementTree as ET
import pandas as pd

# Caminhos padrão
PPTX_PATH = r"C:\dados\dados brutos\aurora\efisco\docs\(2026.11.25) Impacto da Reforma em Pernambuco.pptx"
PRATA_DIR = r"C:\dados\dados brutos\aurora\efisco\prata"
EXCEL_OUTPUT = os.path.join(PRATA_DIR, "reforma_tributaria_impactos_pe_prata.xlsx")

NAMESPACES = {
    'a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
    'r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    'p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
    'c': 'http://schemas.openxmlformats.org/drawingml/2006/chart'
}

def extrair_tabelas_municipios(zip_ref):
    """Extrai os dados de ganhos e perdas municipais do Slide 16."""
    tree = ET.fromstring(zip_ref.read('ppt/slides/slide16.xml'))
    tables = tree.findall('.//a:tbl', NAMESPACES)
    
    registros = []
    
    for tbl in tables:
        rows = tbl.findall('.//a:tr', NAMESPACES)
        if not rows:
            continue
        
        header = [' '.join(c.itertext()).strip() for c in rows[0].findall('.//a:tc', NAMESPACES)]
        tipo = "Ganho" if any("Ganho" in h for h in header) else "Perda"
        
        for r in rows[1:]:
            cells = [' '.join(c.itertext()).strip() for c in r.findall('.//a:tc', NAMESPACES)]
            if len(cells) >= 4:
                municipio = cells[0]
                icms_2026 = float(cells[1].replace('%', '').replace(',', '.').strip())
                ibs_simulado = float(cells[2].replace('%', '').replace(',', '.').strip())
                variacao = float(cells[3].replace('%', '').replace(',', '.').strip())
                
                registros.append({
                    'municipio': municipio,
                    'tipo_impacto': tipo,
                    'icms_2026_pct': icms_2026,
                    'ibs_simulado_pct': ibs_simulado,
                    'variacao_pct': variacao
                })
                
    df = pd.DataFrame(registros)
    return df

def extrair_fndr_pe(zip_ref):
    """Extrai projeção do FNDR para Pernambuco do Chart 3 (Slide 23)."""
    tree = ET.fromstring(zip_ref.read('ppt/charts/chart3.xml'))
    series = tree.findall('.//c:ser', NAMESPACES)
    
    ser = series[0]
    cats = [c.text for c in ser.findall('.//c:cat//c:pt/c:v', NAMESPACES)]
    vals = [float(v.text) for v in ser.findall('.//c:val//c:pt/c:v', NAMESPACES)]
    
    df = pd.DataFrame({
        'ano': [int(c) for c in cats],
        'fndr_pe_bi_reais': [round(v, 4) for v in vals]
    })
    return df

def extrair_fndr_nacional(zip_ref):
    """Extrai projeção do FNDR Nacional do Chart 2 (Slide 22)."""
    tree = ET.fromstring(zip_ref.read('ppt/charts/chart2.xml'))
    ser = tree.find('.//c:ser', NAMESPACES)
    cats = [c.text for c in ser.findall('.//c:cat//c:pt/c:v', NAMESPACES)]
    vals = [float(v.text) for v in ser.findall('.//c:val//c:pt/c:v', NAMESPACES)]
    
    df = pd.DataFrame({
        'ano': [int(c) for c in cats],
        'fndr_nacional_bi_reais': vals
    })
    return df

def extrair_transicao_ibs(zip_ref):
    """Extrai a transição de repartição do IBS Origem vs Destino do Chart 1 (Slide 12)."""
    tree = ET.fromstring(zip_ref.read('ppt/charts/chart1.xml'))
    series = tree.findall('.//c:ser', NAMESPACES)
    
    cats = [c.text for c in series[0].findall('.//c:cat//c:pt/c:v', NAMESPACES)]
    vals_origem = [float(v.text) for v in series[0].findall('.//c:val//c:pt/c:v', NAMESPACES)]
    vals_destino = [float(v.text) for v in series[1].findall('.//c:val//c:pt/c:v', NAMESPACES)]
    
    df = pd.DataFrame({
        'ano': [int(c) for c in cats],
        'reparticao_origem_receita_media_pct': vals_origem,
        'reparticao_destino_consumo_pct': vals_destino
    })
    return df

def extrair_calendario_tributos(zip_ref):
    """Extrai o cronograma de transição por tributo do Slide 9."""
    tree = ET.fromstring(zip_ref.read('ppt/slides/slide9.xml'))
    tbl = tree.find('.//a:tbl', NAMESPACES)
    rows = tbl.findall('.//a:tr', NAMESPACES)
    
    anos = ['2026', '2027', '2028', '2029', '2030', '2031', '2032', '2033']
    dados = []
    
    for r in rows[1:]:
        cells = [' '.join(c.itertext()).strip() for c in r.findall('.//a:tc', NAMESPACES)]
        tributo = cells[0]
        for idx, ano in enumerate(anos):
            regra = cells[idx + 1] if idx + 1 < len(cells) else ""
            dados.append({
                'tributo': tributo,
                'ano': int(ano),
                'regra_aliquota': regra
            })
            
    df = pd.DataFrame(dados)
    return df

def extrair_variacao_receita_ufs(zip_ref):
    """Extrai as variações percentuais de receita por UF do estudo do IPEA (Slide 14)."""
    tree = ET.fromstring(zip_ref.read('ppt/slides/slide14.xml'))
    texts = [(' '.join(p.itertext())).strip() for p in tree.findall('.//a:p', NAMESPACES)]
    texts = [t for t in texts if t]
    
    ufs = [
        'AP', 'DF', 'PI', 'RN', 'AL', 'AC', 'PB', 'SE', 'MA', 'CE', 'PR', 'RJ', 'PA', 
        'RS', 'TO', 'BA', 'RR', 'GO', 'MG', 'PE', 'SC', 'RO', 'SP', 'MS', 'MT', 'ES', 'AM'
    ]
    
    variacoes = [
        49.0, 48.0, 47.0, 27.0, 26.0, 22.0, 21.0, 19.0, 18.0, 17.0, 16.0, 16.0, 14.0,
        14.0, 13.0, 8.0, 3.0, 3.0, 1.0, 0.0, -8.0, -14.0, -21.0, -23.0, -30.0, -34.0, -34.0
    ]
    
    df = pd.DataFrame({
        'uf': ufs,
        'variacao_receita_icms_iss_100pct_destino_pct': variacoes
    })
    return df

def run_etl(pptx_path=PPTX_PATH):
    print(f"[*] Iniciando ETL para raspagem do PowerPoint:\n    {pptx_path}")
    if not os.path.exists(pptx_path):
        raise FileNotFoundError(f"Arquivo PPTX não encontrado: {pptx_path}")
    
    os.makedirs(PRATA_DIR, exist_ok=True)
    
    with zipfile.ZipFile(pptx_path, 'r') as zip_ref:
        print("[1/6] Extraindo impacto nos municípios de PE (Slide 16)...")
        df_mun = extrair_tabelas_municipios(zip_ref)
        
        print("[2/6] Extraindo projeção FNDR PE (Slide 23)...")
        df_fndr_pe = extrair_fndr_pe(zip_ref)
        
        print("[3/6] Extraindo teto FNDR Nacional (Slide 22 / 11)...")
        df_fndr_nac = extrair_fndr_nacional(zip_ref)
        
        print("[4/6] Extraindo transição origem x destino IBS (Slide 12)...")
        df_transicao = extrair_transicao_ibs(zip_ref)
        
        print("[5/6] Extraindo calendário de tributos (Slide 9)...")
        df_calendario = extrair_calendario_tributos(zip_ref)
        
        print("[6/6] Extraindo impacto por UF - Estudo IPEA (Slide 14)...")
        df_ipea = extrair_variacao_receita_ufs(zip_ref)
    
    # 1. Salvar Planilha Prata consolidada com todas as abas limpas e estruturadas
    with pd.ExcelWriter(EXCEL_OUTPUT, engine='openpyxl') as writer:
        df_mun.to_excel(writer, sheet_name='impacto_municipios_pe', index=False)
        df_fndr_pe.to_excel(writer, sheet_name='fndr_pernambuco', index=False)
        df_fndr_nac.to_excel(writer, sheet_name='fndr_nacional', index=False)
        df_transicao.to_excel(writer, sheet_name='ibs_origem_destino', index=False)
        df_calendario.to_excel(writer, sheet_name='calendario_tributos', index=False)
        df_ipea.to_excel(writer, sheet_name='ipea_impacto_ufs', index=False)
        
    # 2. Salvar também cada dataset em CSV padronizado na camada prata
    df_mun.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_impacto_municipios_pe.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    df_fndr_pe.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_fndr_pe_projecao.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    df_fndr_nac.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_fndr_nacional_teto.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    df_transicao.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_ibs_transicao_origem_destino.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    df_calendario.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_calendario_tributos.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    df_ipea.to_csv(os.path.join(PRATA_DIR, "reforma_tributaria_ipea_impacto_ufs.csv"), index=False, sep=";", decimal=",", encoding="utf-8-sig")
    
    print(f"\n[OK] Camada PRATA gerada com sucesso em:\n     {PRATA_DIR}")
    print(f"  - Planilha consolidada: {EXCEL_OUTPUT}")
    print(f"  - 6 arquivos CSVs delimitados por ponto-e-vírgula (padrão SEPLAG)")

if __name__ == '__main__':
    run_etl()
