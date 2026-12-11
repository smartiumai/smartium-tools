#!/usr/bin/env bash
#
# Escreve StBuildInfo.generated.swift do target indicado com a identidade da
# build atual: commit, assunto, branch, estado da árvore, data/hora, versão e
# configuração.
#
# Uso: scripts/generate-build-info.sh [SmartiumTools|SmartiumWatch]
#
# Roda como fase de build (antes de compilar) nos targets SmartiumTools e
# SmartiumWatch. O arquivo gerado é versionado de propósito: o histórico
# registra de qual commit cada build saiu.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${SRCROOT:-$(cd "$script_dir/.." && pwd)}"
target="${1:-SmartiumTools}"

case "$target" in
    SmartiumTools) out="$repo/SmartiumTools/StBuildInfo.generated.swift" ;;
    SmartiumWatch) out="$repo/SmartiumWatch/StBuildInfo.generated.swift" ;;
    *)
        echo "error: target desconhecido para build info: $target (use SmartiumTools ou SmartiumWatch)" >&2
        exit 1
        ;;
esac

git_at() { git -C "$repo" "$@" 2>/dev/null || true; }

commit_full="$(git_at rev-parse HEAD)"
commit_short="$(git_at rev-parse --short HEAD)"
subject="$(git_at log -1 --pretty=%s)"
branch="$(git_at rev-parse --abbrev-ref HEAD)"

if [[ -z "$commit_short" ]]; then
    commit_full="sem-git"
    commit_short="sem-git"
    subject="Repositório sem histórico git"
    branch="—"
fi

# O próprio arquivo gerado muda a cada build; ele não conta como sujeira.
dirty=false
if [[ -n "$(git -C "$repo" status --porcelain --untracked-files=no -- . \
    ':(exclude)SmartiumTools/StBuildInfo.generated.swift' \
    ':(exclude)SmartiumWatch/StBuildInfo.generated.swift' 2>/dev/null || true)" ]]; then
    dirty=true
fi

version="${MARKETING_VERSION:-1.0}"
build_number="${CURRENT_PROJECT_VERSION:-0}"
configuration="${CONFIGURATION:-Debug}"
stamp="$(date +%s)"

# Escapa o texto para caber literalmente entre aspas Swift.
esc() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\n'/ }"
    printf '%s' "$value"
}

tmp="$(mktemp "$out.XXXXXX")"
cat > "$tmp" <<SWIFT
//
//  StBuildInfo.generated.swift
//  $target
//
//  Gerado por scripts/generate-build-info.sh — não edite à mão.
//  Versionado de propósito: registra a build que o app/splash reporta.
//

import Foundation

nonisolated enum StBuildInfo {
    static let identity = StBuildIdentity(
        commit: "$(esc "$commit_short")",
        commitSubject: "$(esc "$subject")",
        branch: "$(esc "$branch")",
        isDirty: $dirty,
        buildDate: Date(timeIntervalSince1970: $stamp),
        version: "$(esc "$version")",
        buildNumber: "$(esc "$build_number")",
        configuration: "$(esc "$configuration")"
    )
}
SWIFT
chmod 644 "$tmp"
mv "$tmp" "$out"

echo "note: build info $target ${commit_short} ${version} (${build_number}) ${configuration} — $(date -r "$stamp" '+%d/%m/%Y %H:%M:%S')"
