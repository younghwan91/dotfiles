#!/usr/bin/env python3
"""~/.claude/settings.json 에 가드 훅·permissions.deny(와 선택하면 statusLine)만 병합한다. install.sh 와 windows/install.ps1 이 쓴다.

사용: merge_settings.py <settings.json> [--python <가드를 돌릴 파이썬>] [--statusline]
"""
import argparse
import json
import os
import sys

ap = argparse.ArgumentParser()
ap.add_argument("settings")
ap.add_argument("--python", default="python3")
ap.add_argument("--statusline", action="store_true")
a = ap.parse_args()
sys.stdout.reconfigure(errors="replace")
p = a.settings
d = {}
if os.path.exists(p):
    with open(p, encoding="utf-8-sig") as f:
        d = json.load(f)
changed = False
if a.statusline:
    status = {"type": "command", "command": "bash $HOME/.claude/hud/statusline.sh"}
    if d.get("statusLine") != status:
        d["statusLine"] = status
        changed = True
        print("  → ~/.claude/settings.json statusLine 설정")
# fail-open: guard.py 가 없으면(dotfiles 체크아웃을 옮겼을 때 등) exit 2 가 모든 도구를 막아 버린다.
py = a.python if a.python == "python3" else '"' + a.python.replace("\\", "/") + '"'
want_entry = {"matcher": "Bash|PowerShell|Read|Edit|Write|MultiEdit|NotebookEdit|Grep",
              "hooks": [{"type": "command", "timeout": 10,
                         "command": f'[ -f "$HOME/.claude/hooks/guard.py" ] && {py} "$HOME/.claude/hooks/guard.py"; exit 0'}]}
pre = d.setdefault("hooks", {}).setdefault("PreToolUse", [])
mine = [g for g in pre if any("guard.py" in h.get("command", "") for h in g.get("hooks", []))]
if mine != [want_entry]:
    pre[:] = [g for g in pre if g not in mine] + [want_entry]
    changed = True
deny = d.setdefault("permissions", {}).setdefault("deny", [])
# .env 규칙은 넣지 않는다: Read/Edit deny 는 cwd 기준이고 가드가 안내하는 안전한 대안
# (cut -d= -f1, grep -q)까지 막는다. .env 는 어디서든 guard.py 가 처리한다.
for r in [x for x in deny if x in ("Read(**/.env)", "Read(**/.env.local)", "Read(**/.env.production)", "Edit(**/.env)", "Write(**/.env)")]:
    deny.remove(r)
    changed = True
for r in ["Read(~/.claude/.credentials.json)", "Read(~/.ssh/id_*)", "Read(~/.zshenv.local)", "Read(~/.pgpass)"]:
    if r not in deny:
        deny.append(r)
        changed = True
if changed:
    os.makedirs(os.path.dirname(os.path.abspath(p)), exist_ok=True)
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print("  → ~/.claude/settings.json 갱신")
