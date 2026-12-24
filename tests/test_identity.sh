#!/usr/bin/env bash
# git/hooks 의 신원 검사를 프로필별로 검사한다. 임시 HOME·레포·bare 원격에서 돈다.
set -uo pipefail
HOOKS="$(cd "$(dirname "$0")/../git/hooks" && pwd)"
export GIT_CONFIG_NOSYSTEM=1 SKIP_CI_LOCAL=1 PUSH_SYNC_SKIP=1
unset GIT_IDENTITY_ALLOWLIST
pass=0 fail=0 tmps=()
trap 'rm -rf "${tmps[@]}"' EXIT

setup() {  # 새 HOME + 레포 + 원격
  export HOME; HOME=$(mktemp -d); tmps+=("$HOME")
  mkdir -p "$HOME/.config/git" "$HOME/.config/dotfiles"
  git init -q --bare -b main "$HOME/remote.git"
  git init -q -b main "$HOME/r"
  git -C "$HOME/r" config core.hooksPath "$HOOKS"
  git -C "$HOME/r" remote add origin "$HOME/remote.git"
}
commit() {  # commit <email> [<message>]
  git -C "$HOME/r" -c user.name=t -c user.email="$1" commit -q --allow-empty -m "${2:-x}" 2>&1
}
push() { git -C "$HOME/r" push -q origin main 2>&1; }
check() {  # check <name> <expect ok|fail> <rc> <output> [<must contain>]
  local got=ok; [ "$3" -ne 0 ] && got=fail
  if [ "$got" = "$2" ] && { [ -z "${5:-}" ] || grep -q "$5" <<<"$4"; }; then pass=$((pass + 1))
  else fail=$((fail + 1)); echo "FAIL $1: expected $2, got $got"; head -8 <<<"$4" | while IFS= read -r l; do printf '    %s\n' "$l"; done; fi
}

t_vanilla_no_files() { setup
  out=$(commit a@b.c); check vanilla_no_files ok $? "$out"; }
t_personal_no_allowlist() { setup; echo personal > "$HOME/.config/dotfiles/profile"
  out=$(commit a@b.c); check personal_no_allowlist fail $? "$out" "no allowlist"; }
t_personal_disallowed() { setup; echo personal > "$HOME/.config/dotfiles/profile"; echo x@y.z > "$HOME/.config/git/allowed-emails"
  out=$(commit a@b.c); check personal_disallowed fail $? "$out"; }
t_personal_allowed() { setup; echo personal > "$HOME/.config/dotfiles/profile"; echo x@y.z > "$HOME/.config/git/allowed-emails"
  out=$(commit x@y.z); check personal_allowed ok $? "$out"; }
t_existing_link_no_profile() { setup; echo x@y.z > "$HOME/.config/git/allowed-emails"
  out=$(commit a@b.c); check existing_link_no_profile fail $? "$out"; }
t_blocked_domain_push() { setup; echo '@corp.example' > "$HOME/.config/git/blocked-domains"
  commit a@b.c "mail me@corp.example" >/dev/null; out=$(push); check blocked_domain_push fail $? "$out" "domain"; }
t_no_blocked_file_push() { setup
  commit a@b.c "mail me@corp.example" >/dev/null; out=$(push); check no_blocked_file_push ok $? "$out"; }

t_dangling_allowlist_link() { setup; ln -s "$HOME/moved-away" "$HOME/.config/git/allowed-emails"
  out=$(commit a@b.c); check dangling_allowlist_link fail $? "$out" "broken"; }
t_comment_only_blocked_file_push() { setup; printf '# only a comment\n\n' > "$HOME/.config/git/blocked-domains"
  commit a@b.c "x" >/dev/null; out=$(push); check comment_only_blocked_file_push ok $? "$out"; }

# stdin 을 읽는 레포 훅(git-lfs)이 있어도 검사가 돌고, 그 훅도 ref 목록을 받는다
t_local_hook_reads_stdin() { setup; commit a@b.c >/dev/null; echo x@y.z > "$HOME/.config/git/allowed-emails"
  printf '#!/bin/sh\ncat > "%s/refs"\n' "$HOME" > "$HOME/r/.git/hooks/pre-push"; chmod +x "$HOME/r/.git/hooks/pre-push"
  out=$(push); check local_hook_reads_stdin fail $? "$out" "not in the allowlist"
  check local_hook_gets_refs ok "$(grep -q refs/heads/main "$HOME/refs"; echo $?)" "$(cat "$HOME/refs")"; }
# 원격 끝을 fetch 하지 않은 채 강제 푸시해도 검사할 커밋을 0개로 읽지 않는다
t_force_push_unfetched() { setup; commit a@b.c >/dev/null; push >/dev/null
  git clone -q "$HOME/remote.git" "$HOME/other"; git -C "$HOME/other" -c user.name=t -c user.email=o@o.o commit -q --allow-empty -m other
  git -C "$HOME/other" push -q origin HEAD:main; commit bad@b.c >/dev/null; echo x@y.z > "$HOME/.config/git/allowed-emails"
  out=$(git -C "$HOME/r" push -q --force origin main 2>&1); check force_push_unfetched fail $? "$out" "bad@b.c"; }
# core.hooksPath 때문에 레포 자신의 훅이 조용히 멈추면 안 된다
t_other_local_hooks_run() { setup; for h in prepare-commit-msg post-rewrite pre-rebase; do
    printf '#!/bin/sh\necho %s >> "%s/ran"\n' "$h" "$HOME" > "$HOME/r/.git/hooks/$h"; chmod +x "$HOME/r/.git/hooks/$h"; done
  commit a@b.c >/dev/null; git -C "$HOME/r" -c user.name=t -c user.email=a@b.c commit -q --amend --allow-empty -m y; git -C "$HOME/r" rebase -q -f HEAD
  check other_local_hooks_run ok "$(sort -u "$HOME/ran" | wc -l | grep -qx ' *3'; echo $?)" "$(cat "$HOME/ran")"; }
# uvx 가 없는 PC 에서도 커밋된다(건너뛴 것은 알린다)
t_no_uvx() { setup; echo 'repos: []' > "$HOME/r/.pre-commit-config.yaml"; mkdir "$HOME/nouv"
  for b in bash git sed grep cat dirname python3 env; do ln -s "$(command -v $b)" "$HOME/nouv/$b"; done
  out=$(unset SKIP_CI_LOCAL; PATH="$HOME/nouv" commit a@b.c); check no_uvx ok $? "$out" "uvx not found"; }

for t in other_local_hooks_run local_hook_reads_stdin force_push_unfetched no_uvx dangling_allowlist_link comment_only_blocked_file_push vanilla_no_files personal_no_allowlist personal_disallowed personal_allowed existing_link_no_profile blocked_domain_push no_blocked_file_push; do
  "t_$t"
done
echo "test_identity: $pass/$((pass + fail)) pass"
[ $fail -eq 0 ]
