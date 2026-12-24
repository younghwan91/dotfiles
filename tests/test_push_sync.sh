#!/usr/bin/env bash
# push 뒤 cron-install 이 실패하면 로그에만 남기지 않고 알림을 부른다(이 PC 와 상대 PC 모두)
# shellcheck disable=SC2016  # 가짜 스크립트에 적는 $ 는 거기서 풀린다
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1; unset GIT_CONFIG_GLOBAL PUSH_SYNC_SKIP
mkdir -p "$HOME/git/dotfiles/bin" "$HOME/git/dotfiles/git/hooks" "$T/bin"
cp "$REPO"/git/hooks/_*.sh "$HOME/git/dotfiles/git/hooks/"   # 자기가 든 레포의 cron-install 을 부른다
printf '#!/bin/sh\nexit 0\n' > "$HOME/git/dotfiles/bin/pull-all"
printf '#!/bin/sh\nbash -c "$(for a; do :; done; printf %%s "$a")"\n' > "$T/bin/ssh"   # 상대 PC = 같은 임시 HOME
printf '#!/bin/sh\ncat >/dev/null; echo "$2" >> "%s/alerts"\n' "$T" > "$T/alert"
git config --global sync.peers box; git config --global sync.alert "$T/alert"
git init -q --bare "$T/o.git"; git init -q -b main "$T/r"; cd "$T/r" || exit 1
git -c user.name=t -c user.email=t@t.t commit -q --allow-empty -m x; git push -q "$T/o.git" main
export PATH="$T/bin:$PATH"
run() {  # run <cron-install 종료코드>
  printf '#!/bin/sh\necho cron-says-%s; exit %s\n' "$1" "$1" > "$HOME/git/dotfiles/bin/cron-install"
  chmod +x "$HOME"/git/dotfiles/bin/* "$T/bin/ssh" "$T/alert"; : > "$T/alerts"
  # shellcheck source=git/hooks/_push-sync-lib.sh
  ( . "$HOME/git/dotfiles/git/hooks/_push-sync-lib.sh"; disown() { :; }  # 끝까지 기다리려고 작업 목록에 남긴다
    push_sync_after "$T/o.git" refs/heads/main "$(git rev-parse HEAD)"; wait )
}
fail=0
run 0; [ ! -s "$T/alerts" ] || { echo "FAIL alert on success"; cat "$T/alerts"; fail=1; }
run 3; [ "$(grep -c 'rc=3' "$T/alerts")" = 2 ] || { echo "FAIL expected 2 alerts"; cat "$T/alerts" "$HOME/.cache/push-sync.log"; fail=1; }
[ $fail -eq 0 ] && echo "test_push_sync: pass"
exit $fail
