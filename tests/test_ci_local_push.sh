#!/usr/bin/env bash
# pre-push → ci-local.py 전체 경로: 푸시할 커밋의 ci.yml 스텝이 실패하면 push 가 막히고, 통과하면 올라간다.
# uv·gh 는 가짜, yaml 은 json 으로 대신한다(JSON 은 YAML 이다) — 네트워크 없이 돈다.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 PUSH_SYNC_SKIP=1; unset GIT_CONFIG_GLOBAL SKIP_CI_LOCAL CI_LOCAL_FULL
mkdir -p "$HOME" "$T/bin" "$T/stub"
echo 'from json import loads as safe_load' > "$T/stub/yaml.py"
cat > "$T/bin/uv" <<SH
#!/usr/bin/env bash
case "\$1" in
  venv) d="\${*: -1}"; mkdir -p "\$d/bin"; ln -s "\$(command -v python3)" "\$d/bin/python" ;;
  run) shift 3; PYTHONPATH="$T/stub" exec python3 "\$@" ;;
esac
SH
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"; chmod +x "$T/bin/uv" "$T/bin/gh"
export PATH="$T/bin:$PATH"
git init -q --bare -b main "$T/o.git"; git init -q -b main "$T/r"; cd "$T/r" || exit 1
git config user.name t; git config user.email t@example.com; git remote add origin "$T/o.git"
git config core.hooksPath "$REPO/git/hooks"
fail=0
push() {  # push <이름> <ok|blocked> <ci.yml 잡(JSON)>
  mkdir -p .github/workflows; echo "{\"jobs\": $3}" > .github/workflows/ci.yml
  git add -A; git commit -qm "$1"; git push -q origin main > "$T/out" 2>&1; local rc=$? got=blocked
  [ "$(git ls-remote origin refs/heads/main | cut -f1)" = "$(git rev-parse HEAD)" ] && [ $rc = 0 ] && got=ok
  [ "$got" = "$2" ] || { echo "FAIL $1: expected $2, got $got"; tail -8 "$T/out"; fail=1; }
}
# 지난 실행이 강제로 죽어 잠금이 남은 워크트리: 새로 만들어 계속한다
echo x > f; git add f; git commit -qm base; mkdir -p .git/ci-local; git worktree add -q --detach .git/ci-local/worktree; touch .git/worktrees/worktree/index.lock
push stale_worktree_lock ok '{"t": {"steps": [{"run": "true"}]}}'
push failing_step blocked '{"t": {"steps": [{"run": "exit 1"}]}}'
push second_job_fails blocked '{"a": {"steps": [{"run": "true"}]}, "b": {"steps": [{"run": "true"}, {"run": "false"}]}}'
# shellcheck disable=SC2016  # 스텝 안에서 풀린다
push tests_the_commit ok '{"t": {"steps": [{"run": "test -f .github/workflows/ci.yml && test \"$CI\" = true"}]}}'
push skipped_and_tolerated ok '{"w": {"runs-on": "windows-latest", "steps": [{"run": "exit 1"}]}, "t": {"steps": [{"run": "exit 1", "continue-on-error": true}, {"run": "exit 1", "if": "failure()"}]}}'
[ -z "$(git worktree list | sed 1d)" ] || { echo "FAIL ci-local worktree left behind"; fail=1; }
[ $fail -eq 0 ] && echo "test_ci_local_push: 6/6 pass"
exit $fail
