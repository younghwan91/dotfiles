#!/usr/bin/env bash
# check_no_personal.py 자체: 패턴·바이너리·사설 IP 를 잡고, LICENSE·루프백은 넘긴다
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null DOTFILES_PERSONAL="$T/p"
mkdir -p "$T/r/tests" "$T/p"; cp "$REPO/tests/check_no_personal.py" "$T/r/tests/"
printf '%s\n' '\bsecretname\b' > "$T/p/leak-patterns.txt"
cd "$T/r" && git init -q && git remote add origin https://github.com/secretname/r.git
check() {  # check <파일> <내용(printf)> <hit 기대 0|1>
  rm -f ./*.txt ./*.dat LICENSE
  # shellcheck disable=SC2059  # 내용이 곧 printf 포맷이다(\0, %d 를 쓴다)
  printf -- "$2" > "$1"
  git add -A
  python3 tests/check_no_personal.py >/dev/null 2>&1; rc=$?
  [ "$rc" = "$3" ] || { echo "FAIL $1: rc=$rc, expected $3"; fail=1; }
}
fail=0
check clean.txt 'nothing here\n' 0
check note.txt 'hello secretname\n' 1
check blob.dat 'a\0b secretname \0c' 1          # 바이너리 안도 본다
check LICENSE 'Copyright (c) secretname\n' 0    # 저작권자 이름은 일부러 공개
check ip.txt 'host 192.168.1.%d\n' 1         # 조립한다 — 이 파일 자체가 검사에 걸리지 않게
check ver.txt 'PIN=tool==1.7.12.%d\n' 0       # 네 자리 버전은 IP 가 아니다
check lo.txt 'host 127.0.0.1\n' 0
# 주인의 GitHub 링크는 공개 정보 — 링크째 지우고 남은 글자만 본다
check link.txt '- [tool](https://github.com/secretname/tool): a thing\n' 0
check clone.txt 'git clone --depth 1 https://github.com/secretname/r /tmp/r\n' 0
check mixed.txt 'see https://github.com/secretname/r by secretname\n' 1
check other.txt 'https://github.com/someone/secretname\n' 1   # 남의 레포 경로에 든 이름은 그대로 잡는다
# 링크된 워크트리에는 personal/ 이 없다 — 메인 체크아웃의 패턴을 쓴다
rm -f ./*.txt; echo personal/ > .gitignore; git add -A; git -c user.name=t -c user.email=t@t.t commit -qm x
git worktree add -q "$T/wt" 2>/dev/null; echo secretname > "$T/wt/leak.txt"; git -C "$T/wt" add -A
mv "$T/p" personal
(cd "$T/wt" && unset DOTFILES_PERSONAL && HOME="$T/h" python3 tests/check_no_personal.py >/dev/null 2>&1) && { echo "FAIL worktree uses the main checkout's patterns"; fail=1; }
# 패턴이 없을 때: 내 PC(personal 프로필)면 실패, 아니면(CI·남의 PC) IP 만 보고 통과
mv personal "$T/p"; mkdir -p "$T/h/.config/dotfiles"; rm -f leak.txt
(unset DOTFILES_PERSONAL; HOME="$T/h" python3 tests/check_no_personal.py >/dev/null 2>&1) || { echo "FAIL no patterns, no profile should pass"; fail=1; }
echo personal > "$T/h/.config/dotfiles/profile"
(unset DOTFILES_PERSONAL; HOME="$T/h" python3 tests/check_no_personal.py >/dev/null 2>&1) && { echo "FAIL no patterns on a personal PC should fail"; fail=1; }

[ $fail -eq 0 ] && echo "test_check_no_personal: 14/14 pass"
exit $fail
