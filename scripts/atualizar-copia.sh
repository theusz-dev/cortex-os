#!/usr/bin/env bash
# Recria vault-copia/ a partir do vault real do Cortex e faz um commit do estado.
# O vault real é SÓ LIDO (origem do rsync). Nada é gravado nele.
#
# Uso: scripts/atualizar-copia.sh [-f]
#   -f  descarta mudanças não commitadas na cópia (as que o app fez) e recria
#
# Variável opcional: CORTEX_VAULT_REAL (caminho do vault real).
set -euo pipefail

ORIGEM="${CORTEX_VAULT_REAL:-$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/Cortex}"
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
DESTINO="$RAIZ/vault-copia"
FORCAR=0
[[ "${1:-}" == "-f" ]] && FORCAR=1

ORIGEM="${ORIGEM%/}"
[[ -d "$ORIGEM/.obsidian" ]] || { echo "Vault real não encontrado em: $ORIGEM" >&2; exit 1; }
case "$DESTINO/" in
  "$ORIGEM/"*) echo "O destino está dentro do vault real; abortando." >&2; exit 1 ;;
esac

mkdir -p "$DESTINO"

if [[ ! -d "$DESTINO/.git" ]]; then
  git -C "$DESTINO" init -q -b main
  git -C "$DESTINO" config user.name "Cortex OS (cópia local)"
  git -C "$DESTINO" config user.email "cortex-os@localhost"
  # A cópia tem o Diário pessoal: nunca deve sair do Mac.
  printf '#!/bin/sh\necho "vault-copia é só local: push bloqueado." >&2\nexit 1\n' > "$DESTINO/.git/hooks/pre-push"
  chmod +x "$DESTINO/.git/hooks/pre-push"
elif [[ -n "$(git -C "$DESTINO" status --porcelain)" && $FORCAR -eq 0 ]]; then
  echo "A cópia tem mudanças não commitadas (feitas pelo app):" >&2
  git -C "$DESTINO" status --short | head -20 >&2
  echo "Revise com:  git -C \"$DESTINO\" diff" >&2
  echo "Para descartar e recriar:  $0 -f" >&2
  exit 1
fi

# O layout das janelas do Obsidian muda sozinho quando a cópia é aberta nele.
# Fica fora do git da cópia (para não poluir o diff do app) e fora do rsync
# (para a cópia manter o próprio layout em vez de herdar o do vault real).
cat > "$DESTINO/.git/info/exclude" <<'EOF'
# Layout das janelas do Obsidian: muda sozinho ao abrir a cópia nele.
/.obsidian/workspace.json
/.obsidian/workspace-mobile.json
EOF
git -C "$DESTINO" rm -q --cached --ignore-unmatch \
  .obsidian/workspace.json .obsidian/workspace-mobile.json

# --delete remove da cópia o que não existe no vault real; .git/ fica protegido pelo --exclude.
# O .gitignore do vault fica de fora para o git da cópia acompanhar tudo (inclusive o Diário).
rsync -a --delete \
  --exclude '.git/' \
  --exclude '.trash/' \
  --exclude '.DS_Store' \
  --exclude '.gitignore' \
  --exclude '/.obsidian/workspace.json' \
  --exclude '/.obsidian/workspace-mobile.json' \
  "$ORIGEM/" "$DESTINO/"

git -C "$DESTINO" add -A
if git -C "$DESTINO" diff --cached --quiet; then
  echo "A cópia já estava igual ao vault real."
else
  git -C "$DESTINO" commit -q -m "estado do vault em $(date '+%Y-%m-%d %H:%M')"
  echo "Cópia atualizada: $(git -C "$DESTINO" log -1 --format=%s) · $(git -C "$DESTINO" ls-files | wc -l | tr -d ' ') arquivos"
fi
