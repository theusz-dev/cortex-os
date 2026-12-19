# Galeria de prompts

A galeria lista as notas com `type: prompt` em `3. Recursos/Ferramentas/Prompts/`. Cada nota é um arquivo Markdown comum; **nenhum formato novo**.

## Modelo de nota
````markdown
---
type: prompt
status: active
category: writing
use_case: "Revisar um texto mantendo o tom"
favorito: false
created: 2026-01-01
updated: 2026-01-01
tags: [prompt]
---
# ⚡ Revisar texto

## 📋 Prompt (Copiar e Colar)

```markdown
Revise o texto abaixo para o público {{PUBLICO}}.

{{TEXTO}}
```

## 🔧 Variáveis / Substituições
- `{{PUBLICO}}` — quem vai ler
- `{{TEXTO}}` — o texto a revisar
````

## As regras, uma a uma
1. **A seção** precisa ter um título que contenha `📋 Prompt`. É nela que o app procura.
2. **O prompt** é o **primeiro bloco de código** dessa seção. Copiar leva só o conteúdo, sem as cercas.
3. **Cercas dentro do prompt:** o bloco só termina numa cerca com pelo menos tantos acentos graves quanto a de abertura. Para incluir um bloco de código no prompt, abra o externo com **quatro** (` ```` `).
4. **Variáveis:** cada `{{NOME}}` vira um campo antes de copiar. Os campos podem ficar vazios; nesse caso o `{{NOME}}` continua no texto e o app avisa quantos faltaram.
5. **Descrições:** as linhas `` - `{{NOME}}` — descrição `` da seção `## 🔧 Variáveis / Substituições` aparecem junto do campo. É opcional.
6. **Sem variáveis:** o botão copia direto.
7. **Favorito:** a estrela grava `favorito: true/false` no YAML (e o `updated`, se a nota já tem).
8. **Avisos:** nota sem a seção, sem bloco de código ou com bloco sem fechamento mostra um aviso. Um bloco sem fechamento copia até o fim da nota, como o Obsidian o mostra.

Exemplos prontos em [`examples/demo-vault`](../examples/demo-vault/3.%20Recursos/Ferramentas/Prompts).
