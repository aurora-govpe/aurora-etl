---
name: destilar-knowledge
description: >-
  Roteiro de manutenção da memória técnica persistente (.antigravity/knowledge/aurora-etl_contexto_<frente>.md)
  e do CHANGELOG.md no aurora-etl ao concluir uma frente ou alteração estrutural.
  Garante teto de 80 a 120 linhas por arquivo de knowledge sem duplicar regras do AGENTS.md.
  Use ao finalizar uma entrega estrutural ou quando solicitado a destilar a sessão.
---

# Skill: Destilar Knowledge e CHANGELOG (`aurora-etl`)

Mantém a memória técnica do repositório enxuta, factual e livre de duplicação.

---

## 1. Quando Executar

- Ao concluir uma nova frente de ETL, mudança estrutural de schema ou refatoração de infraestrutura.

---

## 2. O que Atualizar e Onde

1. **`CHANGELOG.md` (raiz):**
   - Adicione uma entrada datada no topo resumindo **o que mudou**, **scripts/tabelas afetados** (com contagem de linhas e cobertura quando aplicável) e **validações executadas**.
2. **`.antigravity/knowledge/aurora-etl_contexto_<frente>.md`:**
   - Mantenha entre **80 e 120 linhas** por frente.
   - Registre apenas **fatos específicos do domínio**: fontes, schemas/colunas críticas, armadilhas de junção/código IBGE/deflacionamento, decisões tomadas e pendências abertas.
   - **Não duplique** regras gerais que já pertencem ao `AGENTS.md` ou às skills em `.agents/skills/`.
   - **Não armazene** planos de implementação antigos já concluídos em `.antigravity/knowledge/` (mova planos históricos para `docs/planos/`).
