#!/usr/bin/env bash
# statusline.sh: 못 읽은 값(top·free 없음 = macOS)은 지어내지 않고 비우며, bash 3.2 에 없는 문법을 쓰지 않는다
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; SL="$REPO/claude/hud/statusline.sh"
if ! command -v node >/dev/null || ! command -v jq >/dev/null; then echo "test_statusline: node/jq 없음 — 건너뜀"; exit 0; fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.claude" "$T/bin"
for c in curl claude nvidia-smi top free; do printf '#!/bin/sh\nexit 1\n' > "$T/bin/$c"; chmod +x "$T/bin/$c"; done
export PATH="$T/bin:$PATH"
fail=0; no() { echo "FAIL $1"; fail=1; }
in='{"model":{"display_name":"TestModel"},"workspace":{"current_dir":"/tmp/some-dir"},"context_window":{"used_percentage":42.7},"session_id":"abcdef123456"}'
out=$(bash "$SL" <<<"$in" 2>"$T/err")
[ -s "$T/err" ] && { no "stderr"; head -3 "$T/err"; }
grep -q TestModel <<<"$out" || no "model missing"
grep -q some-dir <<<"$out" || no "dir missing"
grep -q ' 42%' <<<"$out" || no "context percent missing"
grep -qE 'CPU|MEM' <<<"$out" && no "made-up CPU/MEM without top/free"
printf '#!/bin/sh\necho "%%Cpu(s):  5.0 us,  2.0 sy,  0.0 ni, 93.0 id,  0.0 wa"\n' > "$T/bin/top"
printf '#!/bin/sh\necho "Mem: 2048 1024 0"\n' > "$T/bin/free"
out=$(bash "$SL" <<<"$in")
plain=$(perl -pe 's/\e\[[0-9;]*m//g' <<<"$out")
grep -q 'CPU.*  7%.*MEM.* 50% (1.0/2.0GB)' <<<"$plain" || no "cpu/mem values"
grep -nE '^[^#]*\b(mapfile|readarray|declare -A)\b' "$SL" && no "bash 4 only syntax"
[ $fail -eq 0 ] && echo "test_statusline: pass"
exit $fail
