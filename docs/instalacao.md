# Instalação

O Cortex OS **não é assinado nem notarizado** (não há conta paga da Apple por trás). Há dois caminhos.

## Requisitos
Mac com Apple Silicon, macOS 27. Para compilar, Xcode 27.

## Caminho A: compilar (recomendado)
```bash
git clone https://github.com/<seu-usuario>/cortex-os.git
cd cortex-os
xcodebuild -project CortexOS/CortexOS.xcodeproj -scheme CortexOS -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- build
open build/Build/Products/Release/CortexOS.app
```
Compilado por você, o app abre sem aviso do Gatekeeper.

## Caminho B: baixar a release
1. Baixe o `CortexOS-<versão>.zip` e o `.sha256` em [Releases](../../../releases).
2. Confira: `shasum -a 256 -c CortexOS-<versão>.zip.sha256`.
3. Descompacte e mova o app para `/Applications`.
4. O macOS vai bloquear a primeira abertura. Libere de um destes jeitos:
   - Ajustes do Sistema › Privacidade e Segurança › **Abrir mesmo assim**; ou
   - `xattr -dr com.apple.quarantine /Applications/CortexOS.app`

Só rode o `xattr` num app que você baixou da página oficial de Releases do projeto e cujo `.sha256` conferiu.

## Escolher o vault
Ainda **não há seletor de pasta**. Por padrão o app abre `~/Documents/dev/cortex-os/vault-copia`. Para outra pasta, com o app fechado:
```bash
defaults write local.cortexos.CortexOS vaultPath "/caminho/do/seu/vault"
```
Para voltar ao padrão: `defaults delete local.cortexos.CortexOS vaultPath`.

A pasta precisa ter uma subpasta `.obsidian`. Para experimentar sem arriscar nada, use `examples/demo-vault`.

> [!IMPORTANT]
> O app **recusa** qualquer pasta dentro de `~/Library/Mobile Documents/`, onde o Obsidian guarda os vaults do iCloud. Para usar um vault assim, trabalhe numa **cópia** fora do iCloud. Veja [segurança](seguranca.md).

## Permissões
O app não pede nenhuma permissão do macOS. O atalho de captura rápida usa uma API que dispensa Acessibilidade e Monitoramento de entrada.

## Desinstalar
Apague o app, `~/Library/Application Support/CortexOS/` (índice e histórico) e rode `defaults delete local.cortexos.CortexOS`. Suas notas não são tocadas.
