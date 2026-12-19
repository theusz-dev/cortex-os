# Bases

A seção **Bases** da barra lateral abre os arquivos `.base` do vault. As visões vêm do próprio arquivo: mudou a Base no Obsidian, mudou no app.

## Suportado
- `filters` com `and`, nos filtros globais e nos de cada visão (os dois se combinam).
- Comparações `==` e `!=` com texto e verdadeiro/falso.
- `file.inFolder("…")`, `file.name` e propriedades do YAML.
- `order` (colunas) e `sort` (`property` e `direction`).
- Visões `table` e `kanban` (formato do plugin **Base Board**: `groupBy`, `boardColumns`, `tagColors`, `collapsedColumns`, `kanban_order`).
- Nomes de exibição de `properties:`. Chaves só visuais (como largura de coluna) são ignoradas.

## Fora do suportado
Qualquer outro recurso (por exemplo `or`, fórmulas, visões `cards`) mostra **"recurso de Base não suportado: …"** e **nenhuma linha**. O app prefere não mostrar a mostrar dados errados.

## Comportamento
- **Tabela:** clicar numa linha abre a nota; ordenar pelo cabeçalho muda só a tela. As células não são editáveis.
- **Kanban:** arrastar um card grava a propriedade do `groupBy` (por exemplo `status`), o `kanban_order` e o `updated` **na nota**. Soltar em "(No value)" apaga a chave. **O app nunca grava no arquivo `.base`.**

Exemplo em [`examples/demo-vault/1. Projetos/Tasks.base`](../examples/demo-vault/1.%20Projetos/Tasks.base).
