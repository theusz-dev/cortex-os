# Cortex OS — instruções para agentes

Este é um app macOS em SwiftUI construído sobre o vault Obsidian "Cortex". Ele é um **protótipo**.

**Leia a especificação antes de qualquer trabalho:**
[`docs/especificacao.md`](docs/especificacao.md)

A especificação define as decisões de arquitetura, os módulos da v1, as regras de escrita no vault e os marcos M0–M6.
- Não decida de novo o que ela já decidiu.
- Dúvida de produto vai para o usuário.
- Detalhe de implementação é com você.

## 🔴 Regras invioláveis
- **O app e os testes usam só `vault-copia/`.** O código recusa qualquer caminho em `Library/Mobile Documents/` (`VaultLocation.isBlocked`). Não remova essa trava: ela só sai depois do checklist 🚦 da especificação e com aprovação explícita do usuário.
- **O vault real é só leitura para você.** O `scripts/atualizar-copia.sh` só lê dele. Não edite nada no vault real, a não ser que o usuário peça.
- **`vault-copia/` contém o Diário pessoal do usuário e tem git próprio, só local.**
  - Nunca adicione um remote nem faça push nesse git (um hook de pre-push bloqueia).
  - Não copie conteúdo do Diário para código, testes, logs, mensagens de commit ou respostas.
- **Nada sai do Mac:** sem push de nenhum repositório sem pedido do usuário, sem serviços externos e sem telemetria.

## 🗂️ Estrutura
- `CortexOS/CortexOS.xcodeproj`: o projeto usa pastas sincronizadas. Arquivos novos em `CortexOS/CortexOS/` entram no target sozinhos.
- `scripts/atualizar-copia.sh`: recria `vault-copia/` a partir do vault real e faz um commit do estado. Se a cópia tiver mudanças não commitadas, ele para; `-f` as descarta.
- `vault-copia/` e `build/`: ignorados por este repositório.

## ⚙️ Comandos
```bash
# compilar
xcodebuild -project CortexOS/CortexOS.xcodeproj -scheme CortexOS -configuration Debug -derivedDataPath build build
# abrir o app
open build/Build/Products/Debug/CortexOS.app
# ver exatamente o que o app mudou na cópia
git -C vault-copia diff
# desfazer tudo que o app mudou na cópia
git -C vault-copia checkout . && git -C vault-copia clean -fd
# o clean também apaga as pastas vazias que vieram do vault real (o git não guarda pastas vazias);
# o script de atualização as recria (e traz o que mudou no vault real desde a última cópia)
scripts/atualizar-copia.sh
```

## 🔄 Fluxo de trabalho
- Um marco por vez, na ordem da especificação, com um commit pequeno neste repositório ao fim de cada marco.
- O "Pronto quando" de cada marco é o critério de aceite. Verifique rodando o app, não só compilando.
- Depois de qualquer recurso que grava, rode o app na cópia e confira o `git -C vault-copia diff`: ele deve mostrar só o que a ação pediu.
