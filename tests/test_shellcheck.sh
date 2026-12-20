#!/usr/bin/env bash
# 정적 검사: shellcheck (style 이상, source 따라감) — 추적되는 sh/bash 스크립트 전부. zsh 파일은 shellcheck 가 지원하지 않아 뺀다.
set -euo pipefail
cd "$(dirname "$0")/.."
files=()
while IFS= read -r f; do
  [ -f "$f" ] || continue
  case $f in *.sh) files+=("$f"); continue ;; esac
  head -1 "$f" | grep -qE '^#!.*[/ ](ba)?sh( |$)' && files+=("$f")
done < <(git ls-files)
for lib in git/hooks/_*.sh; do [ -f "$lib" ] && files+=("$lib"); done
mapfile -t files < <(printf '%s\n' "${files[@]}" | sort -u)
# 버전을 고정한다 — 시스템 shellcheck 와 uvx 최신판은 규칙 집합이 달라
# 로컬 pre-push 만 새 경고(SC2336·SC2337, 0.11)로 막혔다(2026-12-20). 올릴 땐 경고를 먼저 고친다.
SC_PIN=shellcheck-py==0.11.0.1
if command -v uvx >/dev/null; then
  sc=(uvx -q --from "$SC_PIN" shellcheck)
else  # CI 러너엔 uvx 가 없다 — 같은 버전을 임시 venv 에 받는다
  venv=$(mktemp -d); trap 'rm -rf "$venv"' EXIT
  python3 -m venv "$venv"
  "$venv/bin/pip" install -q "$SC_PIN"
  sc=("$venv/bin/shellcheck")
fi
"${sc[@]}" --version | sed -n 2p
"${sc[@]}" -x -S style "${files[@]}"
echo "shellcheck: ${#files[@]} files clean"
