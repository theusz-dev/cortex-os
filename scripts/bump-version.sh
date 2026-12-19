#!/usr/bin/env bash
# Uso: scripts/bump-version.sh 0.2.0
# Troca MARKETING_VERSION no projeto Xcode. Não faz commit nem tag.
set -euo pipefail
[[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Uso: $0 X.Y.Z" >&2; exit 1; }
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
PBX="$RAIZ/CortexOS/CortexOS.xcodeproj/project.pbxproj"
sed -i '' -E "s/(MARKETING_VERSION = )[^;]+;/\1$1;/" "$PBX"
echo "MARKETING_VERSION agora é:"; grep -n 'MARKETING_VERSION' "$PBX" | sort -u
echo "Próximo: atualize o CHANGELOG, faça o commit e crie a tag v$1 (veja docs/releases.md)."
