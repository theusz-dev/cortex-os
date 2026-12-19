# Estrutura do vault

O app foi feito para um vault no método PARA e **espera estes caminhos**. Fora deles, ele ainda lê e edita qualquer nota, mas alguns recursos ficam de fora.

| Caminho | Para quê |
|---|---|
| `.obsidian/` | Obrigatório: é o que marca a pasta como vault |
| `0. Inbox/Inbox.md` | Destino da captura rápida |
| `1. Projetos/Tasks/` e `*.base` | Tarefas e quadros kanban |
| `3. Recursos/Ferramentas/Prompts/` | Notas `type: prompt` da galeria |
| `3. Recursos/Templates/` | Templates de nova nota (**somente leitura**) |
| `4. Arquivo/` | Notas arquivadas (**somente leitura**, escondidas por padrão) |

## Tipos de nota
O `type:` do frontmatter decide a tela e os campos do painel de propriedades: `task`, `idea`, `prompt`, `study`, `project`, `inbox`, `diary`. Nota sem `type` abre numa tela genérica.

## Nunca gravadas
`.obsidian/`, `.trash/`, `3. Recursos/Templates/`, `4. Arquivo/` e os arquivos `.base`.

> O app ainda não permite configurar essas pastas. Se o seu vault usa outros nomes, abra uma issue: é uma melhoria prevista.
