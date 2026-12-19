# Como publicar uma versão

O projeto segue [versionamento semântico](https://semver.org/lang/pt-BR/). Em `0.x`, qualquer mudança pode quebrar a anterior.

1. Com a `main` verde no CI, atualize o [CHANGELOG](../CHANGELOG.md): mova o que está em "Não lançado" para a nova versão.
2. Suba a versão do app:
   ```bash
   scripts/bump-version.sh 0.2.0
   ```
3. Faça o commit e crie a tag. **O push da tag é o que publica.**
   ```bash
   git commit -am "Versão 0.2.0"
   git tag v0.2.0
   git push origin main v0.2.0
   ```
4. O workflow **Release** compila, roda os testes, gera `CortexOS-0.2.0.zip` com o `.sha256` e cria a release no GitHub com as notas geradas. Ele recusa a tag se ela não bater com a versão do projeto.
5. Edite as notas da release se quiser (o texto do CHANGELOG é um bom começo).

## Atualizar o site
O site (`site/`) é publicado pelo workflow **Pages** a cada push na `main` que mude a pasta `site/`. Antes, ative em **Settings › Pages › Source: GitHub Actions**.

## O que o CI faz
| Workflow | Quando | O que faz |
|---|---|---|
| `ci.yml` | push e PR | Compila e roda os testes num runner macOS 27 |
| `release.yml` | tag `v*` | Testa, compila, gera o `.zip` e publica a release |
| `pages.yml` | push em `site/` | Publica a landing page |

Os runners usam o rótulo `xcode-27` (macOS 27, Apple Silicon).
