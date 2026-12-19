# Contribuindo

Obrigado pelo interesse! O projeto é um protótipo, então **abra uma issue antes de uma mudança grande**.

## Regras que não mudam
1. **O vault é a fonte da verdade.** Nenhum formato próprio dentro do vault; tudo precisa continuar abrindo normalmente no Obsidian.
2. **O app só grava quando o usuário age.** Nada de migração ou correção automática em segundo plano.
3. **A trava do iCloud não é afrouxada** sem discussão aberta (veja [docs/seguranca.md](docs/seguranca.md)).
4. **Nunca coloque conteúdo pessoal** (notas, diário, caminhos) em código, testes, logs ou issues. Para exemplos, use o [vault de demonstração](examples/demo-vault).

## Ambiente
macOS 27 e Xcode 27.
```bash
xcodebuild test -project CortexOS/CortexOS.xcodeproj -scheme CortexOS -destination 'platform=macOS'
```
Os testes que gravam arquivos usam pastas temporárias. Os que leem uma cópia real do vault procuram `vault-copia/` na raiz do repositório e **se desligam sozinhos** se ela não existir; ela nunca é versionada.

## Pull requests
- Um assunto por PR, com testes quando houver lógica.
- Rode a suíte inteira antes de abrir.
- Atualize o [CHANGELOG.md](CHANGELOG.md) em "Não lançado".
