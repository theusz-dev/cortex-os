#!/usr/bin/env bash
# Gera a branch `publicar` com UM commit, a partir do estado atual de HEAD, sem histórico anterior
# e com uma identidade pública (noreply). Não mexe na main nem no checkout, e não envia nada.
#
# Uso: scripts/historico-limpo.sh [usuario-do-github]
set -euo pipefail
USUARIO="${1:-theusz-dev}"
cd "$(git rev-parse --show-toplevel)"

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "Há mudanças não commitadas. Commite ou descarte antes (elas não iriam para a branch)." >&2
  exit 1
fi

export GIT_AUTHOR_NAME="$USUARIO" GIT_COMMITTER_NAME="$USUARIO"
export GIT_AUTHOR_EMAIL="$USUARIO@users.noreply.github.com" GIT_COMMITTER_EMAIL="$USUARIO@users.noreply.github.com"

TREE="$(git rev-parse 'HEAD^{tree}')"
COMMIT="$(git commit-tree "$TREE" -m "Cortex OS 0.1.0: primeira versão pública (protótipo)")"
git branch -f publicar "$COMMIT"
echo "Branch 'publicar' atualizada: $(git rev-parse --short publicar) (a main continua com o histórico completo)"
echo "Publicar só ela:  git push <remoto> publicar:main   (nunca use --all nem --mirror)"
