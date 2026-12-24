#!/usr/bin/env bash
# ssh-keys-sync: GitHub 키 + personal 키로 맞추고, 빠진 키는 지우고, 못 받거나 0개면 건드리지 않는다
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export SSH_KEYS_OWNER=me SSH_KEYS_TARGET="$T/ak" DOTFILES_PERSONAL="$T/p"
mkdir -p "$T/p/ssh"
k() { echo "ssh-ed25519 AAAA$1"; }
{ k gh1; k gh2; } > "$T/gh.keys"
{ echo "# extra"; k extra1 | sed 's/$/ me@box/'; } > "$T/p/ssh/authorized_keys"
{ k gh1; k stale | sed 's/$/ old@gone/'; } > "$T/ak"
fail=0; no() { echo "FAIL $1"; fail=1; }
run() { SSH_KEYS_URL="$1" "$REPO/bin/ssh-keys-sync" "${@:2}" >/dev/null 2>&1; }

before=$(cat "$T/ak")
(unset SSH_KEYS_OWNER; HOME="$T/vanilla" DOTFILES="$REPO" DOTFILES_PERSONAL="$T/none" run "file://$T/gh.keys") && no "vanilla clone took the repo owner's keys"
run "file://$T/gh.keys" --help || no "help failed"
run "file://$T/gh.keys" --nope && no "unknown option accepted"
[ "$before" = "$(cat "$T/ak")" ] || no "help or a typo changed the file"
run "file://$T/gh.keys" --check && no "check should report a difference"
run "file://$T/gh.keys" || no "sync failed"
if ! { grep -q AAAAgh2 "$T/ak" && grep -q AAAAextra1 "$T/ak"; }; then no "missing keys after sync"; fi
grep -q AAAAstale "$T/ak" && no "stale key kept"
if ! { [ -f "$T/ak.bak-dotfiles" ] && grep -q AAAAstale "$T/ak.bak-dotfiles"; }; then no "no backup"; fi
before=$(cat "$T/ak"); run "file://$T/gh.keys"; [ "$before" = "$(cat "$T/ak")" ] || no "not idempotent"
run "file://$T/gh.keys" --check || no "check should pass after sync"

: > "$T/empty.keys"; run "file://$T/empty.keys" && no "zero keys should fail"
[ "$before" = "$(cat "$T/ak")" ] || no "zero keys changed the file"
run "file://$T/missing.keys" && no "unreachable should fail"
[ "$before" = "$(cat "$T/ak")" ] || no "unreachable changed the file"

# 옵션이 앞에 붙은 personal 키도 남기고, 같은 키는 한 번만
{ echo; echo 'from="*.lan,box",no-pty ssh-ed25519 AAAAopt me@vpn'; k gh1; } > "$T/p/ssh/authorized_keys"
run "file://$T/gh.keys" || no "sync with key options failed"
grep -qxF 'from="*.lan,box",no-pty ssh-ed25519 AAAAopt me@vpn' "$T/ak" || no "key with options dropped"
[ "$(grep -c AAAAgh1 "$T/ak")" = 1 ] || no "duplicate key kept"

# personal 키 파일이 없어도 GitHub 키로 맞춘다 (전엔 메시지 없이 1 로 끝났다)
rm "$T/p/ssh/authorized_keys"
run "file://$T/gh.keys" || no "sync without personal keys failed"
[ "$(grep -vc '^#' "$T/ak")" = 2 ] || no "wrong keys without personal file"

# 내 PC 인데 personal 레포가 통째로 없으면 건드리지 않는다
before=$(cat "$T/ak"); k gh3 >> "$T/gh.keys"; mkdir -p "$T/home/.config/dotfiles"; echo personal > "$T/home/.config/dotfiles/profile"
HOME="$T/home" DOTFILES_PERSONAL="$T/none" run "file://$T/gh.keys" && no "missing personal repo should fail"
[ "$before" = "$(cat "$T/ak")" ] || no "missing personal repo changed the file"

[ $fail -eq 0 ] && echo "test_ssh_keys_sync: 20/20 pass"
exit $fail
