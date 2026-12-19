# 🧠 Cortex OS

Um app nativo de macOS para **ler, escrever, buscar e organizar um vault do Obsidian**, com galeria de prompts, quadros kanban e captura rápida. O Obsidian continua sendo a fonte da verdade: tudo o que o app grava são arquivos Markdown e YAML normais, que abrem no Obsidian em qualquer aparelho.

> **Em inglês, em uma linha:** a native macOS companion for Obsidian vaults: live-preview Markdown editor, properties panel, Bases (table + kanban), prompt gallery with fill-in variables, and a global quick-capture shortcut. Your notes stay plain Markdown.

> [!WARNING]
> **Protótipo v0.x.** Foi escrito por um agente de IA para uma estrutura de vault específica e **ainda não foi aprovado para o uso no vault de ninguém**. Use sempre numa **cópia** do vault. Leia [Segurança dos seus dados](docs/seguranca.md) antes de abrir qualquer coisa.

## ✨ O que faz

- **Editor nativo** com prévia ao vivo (a sintaxe só aparece na linha do cursor), tabelas e código formatados, temas de cores, salvamento automático, conferência de conflito e histórico local de 30 dias.
- **Painel de propriedades**: o YAML vira formulário e só a linha alterada muda no arquivo.
- **Bases**: tabela e kanban lidos dos seus arquivos `.base` (formato do Obsidian e do plugin Base Board).
- **Galeria de prompts**: copia o prompt de uma nota preenchendo as `{{VARIÁVEIS}}`. Veja o [formato](docs/prompts.md).
- **Captura rápida**: atalho global que acrescenta uma ideia ao `Inbox.md`, mesmo com a janela fechada.
- **Busca ⌘K** em texto completo, links `[[wikilinks]]` e backlinks.

## 📋 Requisitos

- Mac com Apple Silicon e **macOS 27**.
- Para compilar: **Xcode 27** (o projeto usa Swift 6).
- Um vault do Obsidian **fora do iCloud** (veja [Segurança](docs/seguranca.md)). Sem um vault à mão, use o [vault de demonstração](examples/demo-vault).

## 🚀 Instalação rápida

```bash
git clone https://github.com/<seu-usuario>/cortex-os.git
cd cortex-os
xcodebuild -project CortexOS/CortexOS.xcodeproj -scheme CortexOS -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- build
defaults write local.cortexos.CortexOS vaultPath "$PWD/examples/demo-vault"
open build/Build/Products/Release/CortexOS.app
```

Também há um `.zip` pronto em [Releases](../../releases), mas o app **não é assinado nem notarizado**. Todos os caminhos, o aviso do Gatekeeper e como apontar para o seu vault estão em [docs/instalacao.md](docs/instalacao.md).

## 📚 Guias

| Guia | Conteúdo |
|---|---|
| [Instalação](docs/instalacao.md) | Compilar, baixar a release, Gatekeeper, escolher o vault |
| [Estrutura do vault](docs/estrutura-do-vault.md) | Pastas e campos que o app espera |
| [Prompts](docs/prompts.md) | Como escrever uma nota que a galeria entende |
| [Bases](docs/bases.md) | O que do formato `.base` é suportado |
| [Especificação](docs/especificacao.md) | Decisões de arquitetura e regras de escrita da v1 |
| [Segurança dos seus dados](docs/seguranca.md) | Trava do iCloud, histórico, como desfazer |
| [Releases](docs/releases.md) | Como publicar uma versão nova |

## 🤝 Contribuindo

Veja [CONTRIBUTING.md](CONTRIBUTING.md). Os testes que usam um vault real se desligam sozinhos quando a pasta `vault-copia/` não existe, então `xcodebuild test` funciona em qualquer máquina.

## 📄 Licença

[MIT](LICENSE). O formato do kanban é compatível com o plugin **Base Board** do Obsidian; o cálculo da ordem dos cards segue a biblioteca `fractional-indexing`, usada por ele. O Cortex OS não é afiliado ao Obsidian.
