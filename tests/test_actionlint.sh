#!/usr/bin/env bash
# actionlint — .github/workflows 의 문법·표현식·run 스크립트(shellcheck 포함)를 본다.
set -euo pipefail
cd "$(dirname "$0")/.."
PIN=actionlint-py==1.7.12.25  # 버전 고정 — 이유는 test_shellcheck.sh
if command -v uvx >/dev/null; then a=(uvx -q --from "$PIN" actionlint); else a=(pipx run --spec "$PIN" actionlint); fi
"${a[@]}" .github/workflows/*.yml
echo "actionlint: workflows clean"
