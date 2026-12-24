#!/usr/bin/env bash
# typos — 코드·주석·문서의 영어 오타. 오탐 허용은 _typos.toml.
set -euo pipefail
cd "$(dirname "$0")/.."
# 버전 고정 — 새 판이 사전에 단어를 더하면 여기 변경 없이 CI 가 빨개진다.
PIN=typos==1.53.0
if command -v uvx >/dev/null; then t=(uvx -q --from "$PIN" typos); else t=(pipx run --spec "$PIN" typos); fi
"${t[@]}"
echo "typos: clean"
