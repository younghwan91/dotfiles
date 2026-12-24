#!/usr/bin/env bash
# 정적 검사: ruff — 추적되는 .py 와 python shebang 스크립트(bin/*, git/hooks/*) 전부. 설정은 ruff.toml.
set -euo pipefail
cd "$(dirname "$0")/.."
files=()
while IFS= read -r f; do
  [ -f "$f" ] || continue
  case $f in *.py) files+=("$f"); continue ;; esac
  head -1 "$f" | grep -q '^#!.*python' && files+=("$f")
done < <(git ls-files)
# 버전 고정 — 이유는 test_shellcheck.sh. 올릴 땐 새 경고를 먼저 고친다.
PIN=ruff==0.17.8
if command -v uvx >/dev/null; then r=(uvx -q --from "$PIN" ruff); else r=(pipx run --spec "$PIN" ruff); fi
"${r[@]}" check "${files[@]}"
echo "ruff: ${#files[@]} files clean"
