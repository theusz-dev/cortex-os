# Cortex OS — especificação da v1 (protótipo macOS)

> Documento de projeto que o agente de IA seguiu para construir a v1. Ele registra as decisões de arquitetura e as regras de escrita; o código é a referência final.
>
> **Mudou depois desta versão:** o editor ganhou prévia ao vivo (a sintaxe aparece só na linha do cursor), tabelas e código formatados e temas de cores. Isso substitui a decisão 5 e as menções a "sem prévia ao vivo" abaixo. O restante segue válido.
>
> **É um protótipo.** Ele roda sobre uma **cópia do vault** até passar pelo checklist da seção 🚦.

## 🎯 Objetivo
- App macOS que melhora **ler, escrever, buscar e organizar** o vault, sem substituir o Obsidian.
- **O Obsidian continua sendo a fonte da verdade** e o cliente de todos os outros aparelhos (iPad, celular, Linux, Android). Tudo que o app grava precisa continuar abrindo normalmente no Obsidian.
- Instalado pelo Xcode no Mac do usuário, sem App Store e sem conta paga da Apple.

## 🧱 Decisões de arquitetura
| # | Decisão | Motivo |
|---|---|---|
| 1 | **Só macOS**, SwiftUI com AppKit onde for preciso. Alvo: só a versão de macOS instalada (27.x) | Uso principal no MacBook; sem conta paga, só o Mac aceita o app sem expirar |
| 2 | **Sem App Store e sem sandbox.** Assinatura local pelo Xcode | O app lê a pasta do vault direto |
| 3 | **Fonte da verdade = arquivos do vault** (`.md` + YAML, `.base`). Nenhum formato próprio dentro do vault | O vault precisa funcionar só com o Obsidian |
| 4 | **Índice** SQLite com busca de texto completo (FTS5) em `~/Library/Application Support/CortexOS/`, descartável e recriável a qualquer momento. Guarda o texto de todas as notas, inclusive o Diário, e só existe neste Mac | Busca rápida sem duplicar a verdade |
| 5 | **Editor nativo**, em Markdown estilizado (estilo iA Writer / Bear): símbolos visíveis e esmaecidos, títulos maiores, negrito em negrito. **Sem prévia ao vivo** | Comportamento de texto 100% Mac; a prévia ao vivo fica fora da v1 |
| 6 | O editor fica isolado atrás de uma interface pequena (carregar texto, avisar mudança, salvar) | Permite trocar de editor numa versão futura |
| 7 | **O `type:` do frontmatter decide a tela.** Nenhuma extensão nova de arquivo. Nota sem `type` abre na tela genérica | Cerca de 2/3 das notas ativas ainda não têm `type` |
| 8 | **As visões vêm dos `.base` do vault**: o app interpreta o subconjunto que o vault usa | Uma definição só: mudar a Base no Obsidian muda o app junto |
| 9 | **O app só grava quando o usuário age.** Nada de migração, correção ou preenchimento automático em segundo plano | Protótipo escrito por agente; previsibilidade acima de tudo |

## 🧪 Modo protótipo: cópia do vault
O app abre **qualquer pasta de vault**, escolhida nas configurações. Durante o protótipo, essa pasta é uma cópia fora do iCloud.

```text
~/Documents/dev/cortex-os/          # repositório git local do código (criado no M0)
├── CortexOS/                   # projeto Xcode
├── vault-copia/                # cópia do Cortex (git local próprio, nunca enviado)
├── scripts/atualizar-copia.sh  # recria a cópia a partir do vault real
└── AGENTS.md                   # instruções para agentes (aponta para este documento)
```

- **`atualizar-copia.sh`** copia o vault real para `vault-copia/` com `rsync --delete`. Ele deixa de fora `.trash/`, `.DS_Store`, o `.gitignore` do vault e o layout das janelas do Obsidian (`.obsidian/workspace.json` e `workspace-mobile.json`), preserva o `.git/` da cópia e termina com um commit "estado do vault em AAAA-MM-DD". **Ele só lê o vault real.**
- Sem o `.gitignore`, o git da cópia acompanha **tudo**, inclusive o Diário, exceto o layout das janelas, que muda sozinho quando a cópia está aberta no Obsidian. Assim, `git diff` mostra cada byte que o app mudou, e `git checkout .` desfaz tudo.
- **Teste de compatibilidade:** o usuário abre `vault-copia/` no Obsidian como um segundo vault ("Abrir pasta como cofre") e confere que as notas gravadas pelo app aparecem normais lá.
- O botão "Abrir no Obsidian" usa `obsidian://open?vault=<nome da pasta do vault>&file=<caminho>`, então funciona tanto com a cópia quanto com o vault real.

## 🖥️ Módulos da v1

### 1. Núcleo
- **Janela em três colunas:** barra lateral, editor, e um painel direito recolhível (propriedades e backlinks). Abas nativas do macOS.
- **Barra lateral:**
  - árvore das pastas PARA na ordem do vault, mais as seções **Bases** e **Prompts**;
  - **escondidos:** `.obsidian/`, `.trash/` e `Images/`;
  - **escondidos por padrão**, com a opção "Mostrar arquivo": `4. Arquivo/` e `3. Recursos/Templates/`;
  - arquivos `.excalidraw.md` e `.canvas` aparecem com ícone próprio. Ao selecionar, mostram uma tela com o botão "Abrir no Obsidian"; o app nunca abre o Obsidian sozinho. Os `.base` fazem o mesmo até o M3;
  - a árvore se expande sozinha até a nota aberta.
- **Busca ⌘K:** por nome do arquivo, `# H1` e texto completo. Os títulos aparecem primeiro e Enter abre. Arquivo e Templates ficam fora da busca por padrão; o mesmo interruptor "Mostrar arquivo" os inclui na barra lateral e na busca.
- **Editor:**
  - **O frontmatter não aparece no editor** (ele é editado no painel de propriedades). Ao salvar, o app junta o frontmatter intacto com o corpo editado.
  - **Estilos:**
    - títulos `#`–`######` maiores;
    - `**negrito**`, `*itálico*` e `==destaque==`;
    - `` `código` `` e blocos de código em fonte monoespaçada;
    - listas e checklists: clicar no quadradinho alterna `[ ]`/`[x]`, e Enter continua a lista ou checklist (Enter num item vazio encerra a lista; num item vazio recuado, volta um nível, como no Obsidian);
    - citações e callouts `> [!tipo]` com cor por tipo;
    - `#tags`.
  - `wikilinks` e `!embeds` viram links: ⌘-clique abre a nota, e uma imagem abre no Quick Look. **Imagens não aparecem dentro do texto na v1.**
  - **Resolução de links igual à do Obsidian:** `[[Nome]]` procura o arquivo pelo nome no vault inteiro, e `[[Nome|apelido]]`, `[[Nome#Título]]` e `[[Nome#^bloco]]` abrem a nota certa. Um link para nota inexistente aparece com outra cor e não cria nota.
    - Quando há vários arquivos com o mesmo nome (por exemplo, vários `AGENTS.md`), o app escolhe exatamente o mesmo que o Obsidian. Conferir com a cópia aberta no Obsidian.
  - O realce é recalculado só no parágrafo editado, nunca na nota inteira a cada tecla.
- **Backlinks:** lista das notas que apontam para a nota atual, com a linha de contexto. Links no frontmatter contam; links de uma nota para ela mesma não contam, como no Obsidian.
- **Painel de propriedades:**
  - o YAML vira um formulário: menus para os valores fechados do tipo (seção 🧾), seletor de data, tags como etiquetas, interruptor para verdadeiro/falso e texto para o resto;
  - chaves desconhecidas aparecem como texto e são preservadas;
  - **nota sem frontmatter:** botão "Adicionar propriedades". Ele sugere o `type` pela pasta (tabela abaixo) e usa o bloco de frontmatter do template desse tipo. Os campos obrigatórios aparecem vazios para o usuário escolher.

| Pasta | `type` sugerido |
|---|---|
| `0. Inbox/` | `inbox` |
| `1. Projetos/Tasks/` | `task` |
| `1. Projetos/_Ideias/` | `idea` |
| `3. Recursos/Ferramentas/Prompts/` | `prompt` |
| `3. Recursos/` (demais) | `study` (com `origem` e `dominio_pessoal`) |
| `2. Areas/Diary/` | `diary` |
| outras | nenhuma sugestão: o usuário escolhe |

### 2. Bases
- A seção **Bases** lista os `.base` do vault; cada um abre com as suas visões em abas.
- **Suportar exatamente o que o vault usa hoje:**
  - `filters` com `and`, nos filtros globais e nos de cada visão (os dois se combinam);
  - comparações `==` e `!=` com texto e verdadeiro/falso;
  - a função `file.inFolder("…")`;
  - a propriedade `file.name` e as propriedades do YAML;
  - `order` (colunas) e `sort` (`property` + `direction`).
- **Visões:**
  - `table` (nativa do Obsidian);
  - `kanban` no formato do plugin Base Board: `groupBy.property`, `boardColumns`, `tagColors` e `collapsedColumns`.
- Qualquer recurso fora dessa lista mostra o aviso "recurso de Base não suportado: …", **nunca dados errados**. Chaves só visuais (como a largura de coluna) são ignoradas; só bloqueiam a visão as chaves que mudam quais notas aparecem ou em que ordem.
- **Tabela:** os cabeçalhos usam o nome de exibição definido em `properties:` do `.base`, quando existir. Clicar numa linha abre a nota. Ordenar pelo cabeçalho muda só a tela, não o `.base`. Na v1 as células não são editáveis.
- **Kanban:** arrastar um card para outra coluna grava a propriedade do `groupBy` (por exemplo `status`), o `kanban_order` e o `updated` na nota, como o Base Board faz. Soltar na coluna "(No value)" apaga a chave, também como o Base Board.
- **O app nunca grava nos `.base`** na v1.

### 3. Prompts
- **Fonte:** notas `type: prompt` em `3. Recursos/Ferramentas/Prompts/` (o mesmo filtro do `Prompts.base`).
- **Galeria:** cards com o título, `category` e `use_case`; favoritos primeiro; filtro por categoria e busca.
- **O prompt** é o primeiro bloco de código dentro da seção cujo título contém `📋 Prompt`.
  - Copiar leva só o conteúdo do bloco, sem as cercas.
  - O bloco termina numa cerca com pelo menos tantos acentos graves quanto a de abertura (regra CommonMark), então blocos internos não cortam o prompt. Sem cerca de fechamento, o bloco vai até o fim da nota (como o Obsidian mostra), e o app avisa que ele não foi fechado.
- **Variáveis:** cada `{{NOME}}` dentro do bloco vira um campo de formulário antes de copiar.
  - A descrição do campo vem da seção `## 🔧 Variáveis / Substituições`, das linhas `` - `{{NOME}}` — descrição ``, quando existir.
  - Prompt sem variáveis copia direto.
  - Campos podem ficar vazios: o `{{NOME}}` continua no texto copiado, e um aviso diz quantos ficaram vazios.
- **Ações:** Copiar, Abrir nota e marcar/desmarcar `favorito` (grava no YAML).
- **Barra lateral:** a seção Prompts tem a galeria e, embaixo dela, os prompts favoritos.

### 4. Captura rápida
- Ícone na barra de menus e atalho global configurável (padrão ⌃⌥⌘Espaço, porque ⌃⌥Espaço já é do macOS). Funciona com a janela principal fechada. Se o atalho já for de outro app, o app avisa e deixa trocar; os Ajustes explicam que apps que leem o teclado inteiro não são detectados.
- Abre uma janelinha flutuante com um campo de texto:
  - **Enter:** acrescenta `- texto` logo depois do último item de `0. Inbox/Inbox.md` (antes de linhas em branco do fim), tira um `- ` que o usuário já tenha digitado e mostra uma confirmação breve;
  - **⇧Enter:** quebra a linha, e as linhas extras entram recuadas no mesmo item;
  - **Esc** ou clicar fora: fecha e guarda o rascunho para a próxima abertura.

## ✍️ Regras de escrita
| # | Regra | Protótipo (cópia) | Antes do vault real |
|---|---|---|---|
| 1 | **Salvamento automático:** cerca de 1 s depois de parar de digitar, ao trocar de nota e ao fechar a janela | ✅ | ✅ |
| 2 | **Gravação atômica:** escreve num arquivo temporário e troca pelo original de uma vez | ✅ | ✅ |
| 3 | **Conferir antes de salvar** (data de modificação + hash do que foi carregado). Se não houve edição local, recarrega. Se os dois lados mudaram, pergunta: manter a minha, manter a do disco ou salvar como `Nome (conflito AAAA-MM-DD).md`. Se o usuário sair da nota sem decidir, a versão local vira essa cópia e um aviso mostra o nome dela | ✅ | ✅ |
| 4 | **YAML cirúrgico:** mudar uma propriedade troca só as linhas daquela chave. O resto do frontmatter fica byte a byte igual (ordem, aspas, `[a, b]`, comentários) | ✅ | ✅ |
| 5 | **`updated:` automático:** ao salvar uma mudança numa nota que já tem `updated`, ele vira a data de hoje. Nota sem `updated` não ganha o campo | ✅ | ✅ |
| 6 | **Nova nota:** escolher o tipo → template de `3. Recursos/Templates/` → substituir só `{{title}}`, `{{date}}` e `{{date:FORMATO}}`. Outras chaves, como `{{VARIAVEL}}`, ficam intactas. A nota é criada na pasta selecionada | ✅ | ✅ |
| 7 | **Nomes de arquivo** (regras de nomes do vault): Unicode NFC, sem `? : * " < > \|` e sem emoji no nome | ✅ | ✅ |
| 8 | **Apagar** (com confirmação) move a nota para a `.trash/` do vault | ✅ | ✅ |
| 9 | **Renomear e mover não existem na v1:** o botão "Abrir no Obsidian" resolve. Ficam para a v1.1, atualizando os links como o `alwaysUpdateLinks` faz | — | — |
| 10 | **Áreas protegidas:** nunca gravar em `.obsidian/`, `3. Recursos/Templates/`, `4. Arquivo/` (abre só para leitura) nem nos `.base` | ✅ | ✅ |
| 11 | **Avisos de contrato:** o painel mostra campo faltando ou valor fora da lista do tipo, e **nunca bloqueia** o salvamento | ✅ | ✅ |
| 12 | **Histórico local:** antes de cada gravação, a versão anterior vai para `~/Library/Application Support/CortexOS/historico/` por 30 dias. Durante a digitação, no máximo uma versão a cada 2 min por nota; as demais ações sempre guardam. Se não der para guardar, a nota não é gravada | opcional (o git cobre) | ✅ |
| 13 | **iCloud:** ler e gravar avisando o iCloud (coordenação de arquivos), baixar notas que estão só na nuvem e avisar sobre cópias de conflito do iCloud. A versão em conflito sempre vira uma cópia antes de o conflito ser resolvido; não existe "ignorar" na v1 | — | ✅ |

## 🧾 Contrato do vault (valores por tipo)
Fonte: `scripts/validate_cortex.py`. Se mudar lá, mude aqui e no app.

| Tipo | Campo | Valores |
|---|---|---|
| `project` | `status` | `active`, `paused`, `planned`, `done`, `archived` |
| `project`, `task` | `priority` | `p1`, `p2`, `p3` |
| `idea` | `status` | `seed`, `shaping`, `validated`, `promoted`, `dropped` |
| `idea` | `category` | `product`, `lab`, `tool`, `portfolio` |
| `task` | `status` | `To Do`, `In Progress`, `To review`, `Done` |
| `study` (`3. Recursos/`) | `origem` | `proprio`, `ipad`, `livro`, `video`, `referencia_ia` |
| `study` (`3. Recursos/`) | `dominio_pessoal` | `referencia`, `em_estudo`, `praticado`, `validado` |
| demais | `status` | `seed`, `active`, `paused`, `done`, `archived` (Prompts também usam `promoted`) |

- `type` válidos: `diary`, `study`, `study_week`, `book`, `project`, `task`, `idea`, `prompt`, `moc`, `area`, `tool`, `inbox`, `guide`. O vault também tem `instruction` e `reference`: o app mostra só um aviso.
- **Diário:** schema próprio (`2. Areas/Diary/AGENTS.md` + `VOCAB.yaml`). Na v1 ele abre como nota comum, sem validação.

## 🛠️ Orientações técnicas para o agente
- **Editor:** text view do AppKit (TextKit 1: dá a posição exata de cada linha e abre e colore uma nota em ~2 ms). **Menu bar:** `NSStatusItem`. **Vigiar a pasta:** FSEvents.
- **YAML:** leitura com uma biblioteca (por exemplo Yams). Gravação por edição de linhas, nunca reserializando o bloco inteiro.
- **SQLite + FTS5** (por exemplo GRDB).
- **Testes automáticos com a `vault-copia/` como material:**
  - **ida e volta:** abrir e salvar todas as notas sem mudar nada → `git diff` vazio;
  - parser de wikilinks;
  - filtros das Bases;
  - extração dos prompts.
- Commits pequenos, um por marco, no git local do projeto. Nada é enviado a servidor nenhum sem pedido do usuário.

## 🗺️ Marcos
| Marco | Entrega | Pronto quando |
|---|---|---|
| M0 ✅ 2026-12-17 | Pasta `cortex-os/`, projeto Xcode, `vault-copia/` com git, script de atualização | O app abre uma janela vazia apontando para a cópia (e recusa o vault real) |
| M1 ✅ 2026-12-17 | Leitura: índice, barra lateral, busca ⌘K, abrir nota, links e backlinks | Qualquer nota da cópia abre em até 1 s e os links levam à nota certa |
| M2 ✅ 2026-12-18 | Escrita: editor estilizado, regras 1–8, 10 e 11, painel de propriedades, nova nota, apagar | Teste de ida e volta passa e o `git diff` mostra só o que o usuário editou |
| M3 ✅ 2026-12-18 | Bases (tabela + kanban) | As 19 visões dos 6 `.base` mostram as mesmas notas que o Obsidian |
| M4 ✅ 2026-12-18 | Prompts | Copiar com variáveis preenchidas funciona nos prompts existentes |
| M5 ✅ 2026-12-18 | Captura rápida | O atalho global grava no `Inbox.md` com a janela principal fechada (o app continua na barra de menus) |
| M6 | Checklist 🚦 | Usuário aprova a troca para o vault real |

## 🚦 Checklist para usar no vault real
- [x] Teste de ida e volta passando em todas as notas da cópia (2026-12-18, 175 testes)
- [x] Regras 12 (histórico local) e 13 (iCloud) implementadas (2026-12-18, 197 testes; o iCloud foi simulado nos testes)
- [ ] Regra 13 testada com iCloud de verdade, num vault de teste no iCloud Drive (download de nota só na nuvem e conflito entre aparelhos)
- [ ] Duas semanas de uso diário na cópia, revisando o `git diff`, sem nenhuma nota corrompida
- [ ] Aprovação explícita do usuário

## 🧭 Fora da v1
- **v1.1:** painel "Hoje" (bloco de estudo do `progress.yaml` + tarefas em andamento), renomear e mover com atualização de links, e talvez um modo leitura renderizado (imagens, tabelas e callouts).
- **Depois:** análises do Diário (após 2–3 meses de dados), grafo, módulo de notícias, Canvas e Excalidraw, IA, widgets, Spotlight, compartilhar do Safari, edição de `.base` e iPad.
- **Ideia de estrutura:** extrair os valores da seção 🧾 para um `schema.yaml` no vault, lido pelo validador e pelo app.

