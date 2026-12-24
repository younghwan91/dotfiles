#!/usr/bin/env bash
# pull-all: ~/git/<레포> 와 그 안에 clone 된 <레포>/personal 둘 다 fast-forward 하고, personal 은 이름을 붙여 보인다
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mk() {  # mk <bare> <clone>
  git init -q --bare -b main "$1"
  git clone -q "$1" "$2" 2>/dev/null
  git -C "$2" commit -q --allow-empty -m one && git -C "$2" push -q origin HEAD:main 2>/dev/null
  git -C "$2" branch -q --set-upstream-to=origin/main 2>/dev/null
}
mk "$T/o-dot.git" "$T/git/dotfiles"
mk "$T/o-per.git" "$T/git/dotfiles/personal"
for o in o-dot o-per; do  # 원격에 새 커밋 하나씩
  git clone -q "$T/$o.git" "$T/w-$o" 2>/dev/null
  git -C "$T/w-$o" commit -q --allow-empty -m two && git -C "$T/w-$o" push -q origin HEAD:main 2>/dev/null
done
out=$("$REPO/bin/pull-all" "$T/git" 2>&1)
fail=0
[ "$(git -C "$T/git/dotfiles" log --oneline | wc -l)" = 2 ] || { echo "FAIL dotfiles not fast-forwarded"; fail=1; }
[ "$(git -C "$T/git/dotfiles/personal" log --oneline | wc -l)" = 2 ] || { echo "FAIL personal not fast-forwarded"; fail=1; }
grep -q "dotfiles/personal" <<<"$out" || { echo "FAIL personal not labelled"; echo "$out" | tail -5; fail=1; }

# --ci-gate: 체크가 초록일 때만 받는다. origin 은 GitHub 주소로 보이게 하고(git 스텁) 체크 결과는 가짜 gh 가 준다
mk "$T/o-g.git" "$T/gate/g"; git clone -q "$T/o-g.git" "$T/w-g" 2>/dev/null
mkdir -p "$T/w-g/.github/workflows" "$T/bin"; echo 'on: push' > "$T/w-g/.github/workflows/ci.yml"
git -C "$T/w-g" add -A; git -C "$T/w-g" commit -q -m two; git -C "$T/w-g" push -q origin HEAD:main 2>/dev/null
cat > "$T/bin/git" <<SH
#!/usr/bin/env bash
case "\$*" in *"remote get-url origin") echo https://github.com/me/g.git ;; *) exec $(command -v git) "\$@" ;; esac
SH
# shellcheck disable=SC2016  # 가짜 gh 안에서 풀린다
printf '#!/bin/sh\n[ "$RUNS" != fail ] || exit 1\nprintf "%%b" "$RUNS"\n' > "$T/bin/gh"; chmod +x "$T/bin/git" "$T/bin/gh"
gate() {  # gate <체크 결과> <기대: 커밋 수>
  RUNS=$1 PATH="$T/bin:$PATH" "$REPO/bin/pull-all" --ci-gate "$T/gate" >"$T/out" 2>&1; local rc=$?
  n=$(git -C "$T/gate/g" log --oneline | wc -l)
  [ "$n" = "$2" ] && [ $rc = $((2 - $2)) ] || { echo "FAIL ci-gate '$1': commits=$n rc=$rc"; tail -3 "$T/out"; fail=1; }
}
gate 'completed|failure|test\n' 1
gate 'completed|success|lint\nin_progress||test\n' 1
gate '' 1       # 워크플로는 있는데 체크가 아직 없음
gate fail 1     # gh 실패
gate 'completed|success|test\ncompleted|skipped|x\n' 2
[ $fail -eq 0 ] && echo "test_pull_all: 8/8 pass"
exit $fail
