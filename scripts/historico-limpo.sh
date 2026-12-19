#!/usr/bin/env bash
# Gera a branch `publicar` com UM commit, a partir do estado atual de HEAD, sem histórico anterior
# e com uma identidade pública (noreply). Não mexe na main nem no checkout, e não envia nada.
#
# Uso: scripts/historico-limpo.sh [usuario-do-github] [mensagem do commit]
# Antes da primeira publicação gera 1 commit raiz; depois, 1 commit novo sobre github/main.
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
MSG="${2:-Cortex OS 0.1.0: primeira versão pública (protótipo)}"
# Depois da primeira publicação, empilha em cima do que já está no GitHub (sem force push).
if git rev-parse --verify -q github/main >/dev/null; then
  git fetch -q github main
  # Se algo entrou direto no GitHub (um PR aceito, um commit pelo site), traga para a main local antes;
  # senão o novo commit desfaria essa mudança.
  if [[ "$(git rev-parse github/main)" != "$(git rev-parse -q --verify publicar || true)" ]]; then
    echo "A main do GitHub tem commits que a branch 'publicar' não tem:" >&2
    git log --oneline publicar..github/main >&2 || true
    echo "Traga-os para a main local e rode de novo:" >&2
    echo "  git cherry-pick publicar..github/main && git branch -f publicar github/main" >&2
    exit 1
  fi
  if [[ "$(git rev-parse 'github/main^{tree}')" == "$TREE" ]]; then
    echo "Nada novo para publicar: o GitHub já tem exatamente estes arquivos." >&2
    exit 1
  fi
  COMMIT="$(git commit-tree "$TREE" -p github/main -m "$MSG")"
else
  COMMIT="$(git commit-tree "$TREE" -m "$MSG")"
fi
git branch -f publicar "$COMMIT"
echo "Branch 'publicar' atualizada: $(git rev-parse --short publicar) (a main continua com o histórico completo)"
echo "Publicar só ela:  git push <remoto> publicar:main   (nunca use --all nem --mirror)"
