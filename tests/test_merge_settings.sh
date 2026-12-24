#!/usr/bin/env bash
# merge_settings.py: 가드 항목만 넣고 바꾼다 — 사용자의 다른 훅·설정은 남기고, 깨진 파일은 건드리지 않고, 쓰기는 한 번에
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; no() { echo "FAIL $1"; fail=1; }
m() { python3 "$REPO/claude/merge_settings.py" "$T/$1" --statusline >/dev/null 2>&1; }
q() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(not eval(sys.argv[2]))' "$T/$1" "$2"; }

m new.json || no "new file failed"
q new.json '"guard.py" in str(d["hooks"]["PreToolUse"]) and d["statusLine"]' || no "new file"
q new.json '{"Bash", "PowerShell", "Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "Grep"} <= set(d["hooks"]["PreToolUse"][0]["matcher"].split("|"))' || no "guard not on every tool"
q new.json '{"Read(~/.claude/.credentials.json)", "Read(~/.ssh/id_*)", "Read(~/.zshenv.local)", "Read(~/.pgpass)"} <= set(d["permissions"]["deny"])' || no "deny rules missing"
cp "$T/new.json" "$T/before"; m new.json; cmp -s "$T/new.json" "$T/before" || no "not idempotent"
[ -e "$T/new.json.bak-dotfiles" ] && no "backup without a change"

cat > "$T/real.json" <<'J'
{"model": "x", "hooks": {"PreToolUse": [
  {"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 $HOME/.claude/hooks/guard.py"}, {"type": "command", "command": "my-audit.sh"}]},
  {"matcher": "Read", "hooks": [{"type": "command", "command": "my_guard.py"}]}]}}
J
chmod 600 "$T/real.json"; cp "$T/real.json" "$T/orig"; ln -s real.json "$T/s.json"
m s.json || no "merge failed"
q s.json '[h["command"] for g in d["hooks"]["PreToolUse"][:2] for h in g["hooks"]] == ["my-audit.sh", "my_guard.py"]' || no "user hooks lost"
q s.json 'sum(".claude/hooks/guard.py" in h["command"] for g in d["hooks"]["PreToolUse"] for h in g["hooks"]) == 1 and d["model"] == "x"' || no "guard entry not exactly once"
[ -L "$T/s.json" ] || no "symlink replaced"
cmp -s "$T/real.json.bak-dotfiles" "$T/orig" || no "no backup"
[ -z "$(find "$T/real.json" -perm /077)" ] || no "permissions widened"

echo '{"a": ' > "$T/bad.json"; m bad.json && no "broken JSON should fail"
[ "$(cat "$T/bad.json")" = '{"a": ' ] || no "broken JSON changed"
[ $fail -eq 0 ] && echo "test_merge_settings: pass"
exit $fail
