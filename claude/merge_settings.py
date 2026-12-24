#!/usr/bin/env python3
"""~/.claude/settings.json 에 가드 훅·permissions.deny(와 선택하면 statusLine)만 병합한다. install.sh 와 windows/install.ps1 이 쓴다.

사용: merge_settings.py <settings.json> [--python <가드를 돌릴 파이썬>] [--statusline]
"""
import argparse
import json
import os
import shutil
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
        try:
            d = json.load(f)
        except ValueError as e:
            sys.exit(f"  ⛔ {p} 가 올바른 JSON 이 아니다 — 고치지 않고 둔다: {e}")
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
# 우리 가드 항목만 바꾼다 — 사용자가 같은 묶음에 둔 다른 훅까지 지우지 않는다
new = []
for g in pre:
    if g == want_entry and want_entry not in new:
        new.append(g)
        continue
    rest = [h for h in g.get("hooks", []) if ".claude/hooks/guard.py" not in h.get("command", "")]
    if len(rest) == len(g.get("hooks", [])):
        new.append(g)
    elif rest:
        new.append({**g, "hooks": rest})
if want_entry not in new:
    new.append(want_entry)
if new != pre:
    pre[:] = new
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
    # 임시 파일에 다 쓴 뒤 바꿔 끼운다 — 쓰다가 멈추면(디스크 가득) 설정이 잘린 채 남았다. 링크면 실물을 바꾼다.
    p = os.path.realpath(p)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    tmp = p + ".new"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
        f.write("\n")
    if os.path.exists(p):
        shutil.copymode(p, tmp)
        shutil.copy2(p, p + ".bak-dotfiles")
    os.replace(tmp, p)
    print("  → ~/.claude/settings.json 갱신")
