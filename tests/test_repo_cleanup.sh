#!/usr/bin/env bash
# repo-cleanup: 병합이 증명된 것만 SAFE 이고, --apply 는 SAFE 만 지우는지 (가짜 gh, Orca 없음)
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO/claude/skills/repo-cleanup/scripts/cleanup.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home" XDG_STATE_HOME="$T/state" GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
unset ORCA_CLI_COMMAND
mkdir -p "$HOME" "$T/bin"
git config --global user.name t; git config --global user.email t@example.com; git config --global init.defaultBranch main
pass=0 fail=0
ok() { pass=$((pass + 1)); }
no() { fail=$((fail + 1)); echo "FAIL $1"; }
has() { if grep -qE -- "$2" <<<"$out"; then ok; else no "$1"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$out"; then no "$1"; else ok; fi; }

# 실제 PATH 의 orca-ide 가 끼어들지 않게, 필요한 도구만 있는 PATH 를 쓴다
for t in git python3 bash sh cat grep ps; do ln -s "$(command -v $t)" "$T/bin/$t"; done
cat > "$T/bin/gh" <<'GH'
#!/bin/sh
case "$1" in
  repo) echo '{"isFork":false}' ;;
  api) echo '[{"name":"guarded"}]' ;;
  pr) [ -f "$FAKE_PRS" ] && python3 -c 'import json,sys
print(json.dumps([p for p in json.load(open(sys.argv[1])) if sys.argv[2] in ("all", p["state"].lower())]))' "$FAKE_PRS" "$4" ;;
esac
GH
chmod +x "$T/bin/gh"
export FAKE_PRS="$T/prs.json"
scan() { out=$(cd "$T/r" && PATH="$T/bin" python3 "$S" -v "$@" 2>&1); rc=$?; }

git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/r" 2>/dev/null
cd "$T/r" || exit 1
c() { echo "$2" > "$1"; git add -A; git commit -qm "$1 $2"; }
printf '.env\nnode_modules/\n' > .gitignore; c base 0; git push -q origin main
br() { git switch -qc "$1" main; }
squash() { git switch -q main; git merge -q --squash "$1" >/dev/null; git commit -qm "squash $1"; }

br squashed; c s 1; c s 2; squashed=$(git rev-parse HEAD); git push -q origin squashed; squash squashed
br after; c a 1; after_pr=$(git rev-parse HEAD); squash after; git switch -q after; c a 2       # 병합 뒤 커밋 추가
br closed; c cl 1; closed=$(git rev-parse HEAD); git push -q origin closed
br open; c o 1; open=$(git rev-parse HEAD)
br content; c ct 1; squash content                                                             # PR 없이 squash
br nopr; c n 1
br truemerge; c tm 1; git switch -q main; git merge -q --no-ff truemerge -m merge
br stackbase; c sb 1; sb=$(git rev-parse HEAD); squash stackbase                               # 열린 PR 의 베이스
br oneX; c x 1; git push -q origin oneX; git switch -q main; git merge -q --no-ff oneX -m "forward oneX"  # PR 없는 장수 브랜치
br guarded; c g 1; guarded=$(git rev-parse HEAD); git push -q origin guarded; squash guarded
for w in wt-done wt-dirty wt-env wt-skip; do br $w; c $w 1; squash $w; done
git switch -q main; git push -q origin main 2>/dev/null
done_sha=$(git rev-parse wt-done) dirty_sha=$(git rev-parse wt-dirty) env_sha=$(git rev-parse wt-env) skip_sha=$(git rev-parse wt-skip)
for w in wt-done wt-dirty wt-env wt-skip; do git worktree add -q "$T/$w" $w; done
git worktree add -q "$T/wt-fresh" -b wt-fresh main
git config status.showUntrackedFiles no                          # 이 설정이 있어도 새 파일을 봐야 한다
git -C "$T/wt-skip" update-index --skip-worktree base; echo edited > "$T/wt-skip/base"
git branch origin/main nopr                                       # origin/main 을 가리는 로컬 브랜치
# 재사용된 이름: 옛 PR 의 head 는 main 의 조상이 아니고, 새 브랜치는 main 끝에서 막 시작했다
git switch -q --detach main; c reuse 1; reused=$(git rev-parse HEAD); git switch -q main
git worktree add -q "$T/wt-reused" -b wt-reused main
echo x > "$T/wt-dirty/new.txt"; echo K=1 > "$T/wt-env/.env"; mkdir "$T/wt-done/node_modules"; : > "$T/wt-done/node_modules/m"
mkdir -p "$T/wt-done/.ruff_cache/0.1"; echo '*' > "$T/wt-done/.ruff_cache/.gitignore"; : > "$T/wt-done/.ruff_cache/0.1/x"  # 스스로를 무시하는 폴더

pr() { printf '{"number":%s,"state":"%s","headRefName":"%s","headRefOid":"%s","baseRefName":"%s","isCrossRepository":false}' "$@"; }
echo "[$(pr 1 MERGED squashed "$squashed" main),$(pr 2 MERGED after "$after_pr" main),$(pr 3 CLOSED closed "$closed" main),$(pr 4 OPEN open "$open" stackbase),$(pr 5 MERGED stackbase "$sb" main),$(pr 6 MERGED wt-done "$done_sha" main),$(pr 7 MERGED wt-dirty "$dirty_sha" main),$(pr 8 MERGED wt-env "$env_sha" main),$(pr 9 MERGED wt-skip "$skip_sha" main),$(pr 10 MERGED wt-reused "$reused" main),$(pr 11 MERGED guarded "$guarded" main)]" > "$T/prs.json"

scan
has squash_pr_safe 'SAFE +local +squashed +\[merged in PR #1\]'
has remote_squash_safe 'SAFE +remote +squashed '
has commits_after_merge_review 'REVIEW local +after +\[commits beyond merged PR #2'
has closed_pr_review 'REVIEW local +closed +\[PR #3 closed'
has remote_closed_review 'REVIEW remote +closed '
has open_pr_kept 'KEEP +local +open +\[head of open PR'
has stacked_base_kept 'KEEP +local +stackbase +\[base of open PR'
has content_in_base_is_only_evidence 'REVIEW local +content +\[no merged PR, but'
has no_pr_review 'REVIEW local +nopr '
has true_merge_safe 'SAFE +local +truemerge '
has main_kept 'KEEP +local +main '
has done_worktree_safe 'SAFE +worktree wt-done '
has dirty_worktree_review 'REVIEW worktree wt-dirty +\[1 uncommitted'
has env_worktree_review 'REVIEW worktree wt-env +\[ignored files only here: \.env'
has fresh_worktree_review 'REVIEW worktree wt-fresh .*fresh'
has skip_worktree_review 'REVIEW worktree wt-skip +\[files hidden'
has reused_name_is_fresh 'REVIEW worktree wt-reused .*fresh'
has shadowed_base_ref 'REVIEW local +nopr '
has long_lived_remote_review 'REVIEW remote +oneX .*long-lived'
has github_protected_kept 'KEEP +remote +guarded +\[protected on GitHub'
has branch_of_kept_worktree 'KEEP +local +wt-dirty '
if [ -d "$T/wt-done" ] && git rev-parse -q --verify squashed >/dev/null; then ok; else no scan_deletes_nothing; fi

# 이 워크트리에서 도는 프로세스가 있으면 남긴다 (/proc 이 있는 곳만)
if [ -d /proc/self ]; then
  ( cd "$T/wt-done" && exec sleep 60 ) & p=$!; sleep 0.3
  scan; has busy_worktree_kept 'KEEP +worktree wt-done +\[running here: sleep'
  kill $p; wait $p 2>/dev/null
  echo 'sleep 60; :' > "$T/loop.sh"
  ( cd "$T/wt-done" && exec bash "$T/loop.sh" ) & p=$!; sleep 0.3
  scan; has running_script_kept 'KEEP +worktree wt-done +\[running here: '
  pkill -P $p; kill $p 2>/dev/null; wait $p 2>/dev/null
fi

# PR 을 모르면 아무것도 SAFE 가 아니다
FAKE_PRS="$T/none" scan; hasnt no_gh_no_safe '^ +SAFE '
scan --remote; if [ $rc -ne 0 ]; then ok; else no remote_needs_apply; fi

echo '[{"nu' > "$T/bad.json"; FAKE_PRS="$T/bad.json" scan; hasnt bad_gh_json_no_safe '^ +SAFE '; if [ $rc -eq 0 ]; then ok; else no bad_gh_json_no_crash; fi

# 보고한 적 없는 것은 지우지 않는다
rm -rf "$T/state"; scan --apply
if git rev-parse -q --verify refs/heads/squashed >/dev/null; then ok; else no apply_needs_a_scan; fi
scan; scan --apply
gone() { ! git rev-parse -q --verify "refs/heads/$1" >/dev/null; }
if [ $rc -eq 0 ] && gone squashed && gone truemerge && gone wt-done && [ ! -e "$T/wt-done" ]; then ok; else no "apply_deletes_safe: $out"; fi
kept=1; for b in after closed open stackbase nopr content main wt-dirty wt-env wt-fresh wt-skip wt-reused origin/main; do gone $b && kept=0; done
if [ $kept = 1 ] && [ -f "$T/wt-dirty/new.txt" ] && [ -f "$T/wt-env/.env" ]; then ok; else no apply_keeps_rest; fi
if git ls-remote --exit-code origin squashed >/dev/null; then ok; else no remote_untouched_without_flag; fi
if grep -q "squashed.$squashed" "$T/state/repo-cleanup/deleted.tsv"; then ok; else no sha_logged; fi
if [ "$(git rev-parse "refs/repo-cleanup/$(date +%F)/$squashed")" = "$squashed" ]; then ok; else no backup_ref; fi
git update-ref "refs/repo-cleanup/2020-01-01/$squashed" "$squashed"
scan; scan --apply --remote
if ! git rev-parse -q --verify "refs/repo-cleanup/2020-01-01/$squashed" >/dev/null; then ok; else no old_backup_expires; fi
if ! git ls-remote --exit-code origin squashed >/dev/null && git ls-remote --exit-code origin closed >/dev/null; then ok; else no "remote_deletes_only_safe: $out"; fi

# Orca 가 있으면 에이전트가 열린 워크트리는 남기고, 삭제는 Orca 를 거친다
git worktree add -q "$T/wt-orca" -b wt-orca "$squashed"
cat > "$T/bin/fake-orca" <<ORCA
#!/bin/sh
case "\$2" in
  ps) printf '{"result":{"worktrees":[{"path":"$T/wt-orca","worktreeId":"r::w","status":"active","agents":[%s]}]}}' "\$FAKE_AGENTS" ;;
  rm) echo "\$@" >> "$T/orca.log"; cd "$T/r" && git worktree remove "$T/wt-orca" ;;
esac
ORCA
chmod +x "$T/bin/fake-orca"; export ORCA_CLI_COMMAND="$T/bin/fake-orca"
sed -i.bak 's/"headRefName":"squashed"/"headRefName":"wt-orca"/' "$T/prs.json"
FAKE_AGENTS='{}' scan; has agent_worktree_kept 'KEEP +worktree wt-orca +\[an agent session'
# 스캔 뒤에 에이전트가 열리면(ps 가 두 번째부터 다르게 답한다) 지우지 않는다
FAKE_AGENTS='' scan
sed -i.bak "s#  ps) #  ps) [ -n \"\$FAKE_LATE\" ] \&\& { [ -f $T/seen ] \&\& FAKE_AGENTS='{}'; : > $T/seen; }; #" "$T/bin/fake-orca"
FAKE_AGENTS='' FAKE_LATE=1 scan --apply
if [ -e "$T/wt-orca" ] && [ ! -e "$T/orca.log" ] && [ $rc -ne 0 ] && ! gone wt-orca; then ok; else no "rechecks_before_delete: $out"; fi
FAKE_AGENTS='' scan --apply
if [ ! -e "$T/wt-orca" ] && grep -q 'rm --worktree id:r::w' "$T/orca.log" && gone wt-orca; then ok; else no "orca_removes: $out"; fi

# 로컬 삭제가 거절되면(리베이스 중) 원격도 남긴다
git switch -q main; git worktree add -q "$T/wt-rb" -b rb main; ( cd "$T/wt-rb" && c rb 1 && c rb 2 ); rb=$(git rev-parse rb)
git push -q origin rb; ( cd "$T/wt-rb" && GIT_SEQUENCE_EDITOR='sed -i.bak 1s/pick/edit/' git rebase -q -i HEAD~1 2>/dev/null )
echo "[$(pr 20 MERGED rb "$rb" main)]" > "$T/prs.json"
scan; scan --apply --remote
if git ls-remote --exit-code origin rb >/dev/null && ! gone rb; then ok; else no "rebase_keeps_remote: $out"; fi

# 추적되는 build/ 안의 무시된 파일, 무시된 파일만 있는 dist/
git switch -q main; br wt-build; mkdir build; c build/Dockerfile 1; b=$(git rev-parse HEAD); squash wt-build; git push -q origin main
git worktree add -q "$T/wt-build" wt-build; echo K=1 > "$T/wt-build/build/.env"
br wt-dist; c d 1; d=$(git rev-parse HEAD); squash wt-dist; git push -q origin main
git worktree add -q "$T/wt-dist" wt-dist; mkdir "$T/wt-dist/dist"; echo K=1 > "$T/wt-dist/dist/.env"
# 병합된 통합 브랜치 next, 병합된 부모에서 막 시작한 워크트리, 서버에서 사라진 브랜치
br next; c nx 1; nx=$(git rev-parse HEAD); git push -q origin next; squash next; git push -q origin main
br parent; c pa 1; git worktree add -q "$T/wt-child" -b wt-child parent; git switch -q main; git merge -q --no-ff parent -m m; git push -q origin main
br lost; c l 1; lost=$(git rev-parse HEAD); git push -q origin lost; git switch -q main; git branch -qD lost
git --git-dir="$T/origin.git" update-ref -d refs/heads/lost
echo "[$(pr 30 MERGED wt-build "$b" main),$(pr 31 MERGED wt-dist "$d" main),$(pr 32 MERGED next "$nx" main),$(pr 33 MERGED sub "$nx" next)]" > "$T/prs.json"
unset ORCA_CLI_COMMAND; scan
has env_in_tracked_build 'REVIEW worktree wt-build +\[ignored files only here: build/\.env'
has env_in_dist 'REVIEW worktree wt-dist +\[ignored files only here: dist/\.env'
has integration_local 'REVIEW local +next .*long-lived'
has integration_remote 'REVIEW remote +next .*long-lived'
has child_of_merged_is_fresh 'REVIEW worktree wt-child .*fresh'
if git rev-parse -q --verify "refs/repo-cleanup/$(date +%F)/$lost" >/dev/null; then ok; else no pruned_tip_backed_up; fi

# /proc 이 없고 lsof 가 실패하면 조용히 "아무도 안 씀" 이 되면 안 된다
printf '#!/bin/sh\nexit 1\n' > "$T/bin/lsof"; chmod +x "$T/bin/lsof"
if PATH="$T/bin" python3 - "$S" <<'PY2'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("cleanup", sys.argv[1])
m = importlib.util.module_from_spec(spec); sys.modules["cleanup"] = m; spec.loader.exec_module(m)
m.Path = lambda *a: type("P", (), {"exists": lambda self: False})()
try:
    list(m.processes())
except RuntimeError:
    sys.exit(0)
sys.exit(1)
PY2
then ok; else no lsof_failure_is_not_idle; fi

# fetch 가 prune 만 하고 실패해도, 서버에서 지워진 브랜치의 마지막 사본은 백업으로 남는다
git init -q --bare "$T/o2.git"; git clone -q "$T/o2.git" "$T/r2" 2>/dev/null; cd "$T/r2" || exit 1
c a 1; git push -q origin HEAD:main; git switch -qc gone; c g 1; lost=$(git rev-parse HEAD); git push -q origin gone
git switch -q main 2>/dev/null || git switch -qc main HEAD~1; git branch -qD gone
git -C "$T/o2.git" update-ref -d refs/heads/gone; git -C "$T/o2.git" update-ref refs/heads/other main
touch .git/refs/remotes/origin/other.lock
out=$(PATH="$T/bin" python3 "$S" 2>&1); has failed_fetch_reported "skipped: "
if git rev-parse -q --verify refs/remotes/origin/gone >/dev/null; then no failed_fetch_did_not_prune
elif [ -n "$(git for-each-ref --contains "$lost")" ]; then ok; else no failed_fetch_keeps_backup; fi

echo "test_repo_cleanup: $pass/$((pass + fail)) pass"
[ "$fail" -eq 0 ]
