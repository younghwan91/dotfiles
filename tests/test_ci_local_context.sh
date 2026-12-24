#!/usr/bin/env bash
# ci-local.py 가 GitHub 러너 문맥을 흉내 내는가 — `${{ github.base_ref }}` 같은 식, 러너 환경변수
# (RUNNER_TEMP·GITHUB_OUTPUT), 스텝 `if: steps.<id>.outputs.<k> == '...'` 판정.
# 이게 없으면 "바뀐 파일만 ruff" 같은 RUNNER_TEMP 를 쓰는 스텝이 RUNNER_TEMP unbound 로 죽어 푸시가 막혔다(2026-12-08).
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import importlib.util, sys, tempfile, types
from pathlib import Path
sys.modules.setdefault("yaml", types.ModuleType("yaml"))   # 판정 함수만 본다 — yaml 은 안 쓴다
spec = importlib.util.spec_from_file_location("ci_local", "git/hooks/ci-local.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

ctx = {"github.base_ref": "main", "github.event_name": "pull_request"}
# github 문맥 식이 풀린다
assert m.substitute('git diff "origin/${{ github.base_ref }}...HEAD"', ctx) == 'git diff "origin/main...HEAD"'
assert m.substitute("${{ secrets.TOKEN }}", ctx) is None

# 스텝 env 값도 같은 규칙으로 푼다(전엔 원문 그대로 넘겨 'origin/${{ github.base_ref }}' 가 git 에 갔다)
assert m.resolve_env({"BASE_REF": "${{ github.base_ref }}", "SKIP": "ruff"}, ctx) == {"BASE_REF": "main", "SKIP": "ruff"}
assert m.resolve_env({"T": "${{ secrets.TOKEN }}"}, ctx) is None

# if: 판정 — 아는 식은 평가하고, 모르는 식은 None(지금처럼 돈다)
outputs = {"changed": {"any": "false"}}
assert m.eval_if("steps.changed.outputs.any == 'true'", ctx, outputs) is False
assert m.eval_if("${{ steps.changed.outputs.any != 'true' }}", ctx, outputs) is True
assert m.eval_if("github.event_name == 'pull_request'", ctx, outputs) is True
assert m.eval_if("github.event_name == 'push'", ctx, outputs) is False
assert m.eval_if("steps.missing.outputs.any == 'true'", ctx, outputs) is False
assert m.eval_if("always()", ctx, outputs) is None
# 매트릭스 조건은 판정하지 않는다 — 로컬은 한 다리만 돌므로 다른 다리 전용 스텝이 사라지면 안 된다
assert m.eval_if("matrix.python-version == '3.11'", {**ctx, "matrix.python-version": "3.12"}, outputs) is None
assert m.eval_if(None, ctx, outputs) is True

# GITHUB_OUTPUT 파일에서 k=v 를 읽는다
with tempfile.TemporaryDirectory() as d:
    f = Path(d) / "out"
    f.write_text("any=true\ncount=3\n")
    assert m.read_outputs(f) == {"any": "true", "count": "3"}
    assert m.read_outputs(Path(d) / "none") == {}

# 러너 환경변수: RUNNER_TEMP 는 있는 디렉터리, GITHUB_OUTPUT 은 스텝마다 새 파일
with tempfile.TemporaryDirectory() as d:
    env = m.runner_env(Path(d), Path(d) / "wt", step=3)
    assert Path(env["RUNNER_TEMP"]).is_dir()
    assert env["GITHUB_WORKSPACE"] == str(Path(d) / "wt")
    assert env["GITHUB_OUTPUT"] != m.runner_env(Path(d), Path(d) / "wt", step=4)["GITHUB_OUTPUT"]
print("ci-local context: ok")
PY

# 잡 env 의 매트릭스 식도 푼다 — 못 풀면 UV_PYTHON='${{ matrix.python-version }}' 가 uv 에 가 죽었다(2026-12-20)
python3 - <<'PY'
import importlib.util, sys, types
sys.modules.setdefault("yaml", types.ModuleType("yaml"))
spec = importlib.util.spec_from_file_location("ci_local", "git/hooks/ci-local.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
gh = {"github.base_ref": "main"}
env, ctx = m.job_context({"UV_PYTHON": "${{ matrix.python-version }}", "X": "1"}, gh, "3.12")
assert env == {"UV_PYTHON": "3.12", "X": "1"}, env
assert ctx["env.UV_PYTHON"] == "3.12" and ctx["matrix.python-version"] == "3.12"
# 끝내 못 푸는 값은 원문을 넘기지 않고 뺀다
env, _ = m.job_context({"T": "${{ secrets.TOKEN }}", "X": "1"}, gh, "3.12")
assert env == {"X": "1"}, env
# uv build 를 빼는 스텝을 알아본다(그 잡의 뒤 스텝은 main 루프가 모두 뺀다)
assert m.drops_build("uv build") and m.drops_build("set -e\nuv build --wheel") and not m.drops_build("uv sync")

# 판정 못 하는 if: 가 원격 문맥을 보면 돌리지 않는다 — 배포 스텝이 아무 브랜치 푸시에서나 로컬로 실행됐다
deploy = "github.ref == 'refs/heads/main' && github.event_name == 'push'"
assert m.eval_if(deploy, gh, {}) is None and m.remote_only(deploy)
assert m.remote_only("${{ secrets.TOKEN != '' }}") and not m.remote_only("always()") and not m.remote_only("matrix.os == 'x'")
assert m.eval_if("failure()", gh, {}) is False and m.eval_if("${{ failure() && steps.a.outputs.b }}", gh, {}) is False
assert m.eval_if("!cancelled()", gh, {}) is None and m.eval_if("success() || failure()", gh, {}) is None

# 이 머신에서 흉내 못 내는 잡
assert m.job_skip_reason({"runs-on": "windows-latest"}) and m.job_skip_reason({"runs-on": ["self-hosted", "macOS"]})
assert m.job_skip_reason({"services": {"db": {}}}) and m.job_skip_reason({"runs-on": "ubuntu-latest"}) is None
assert m.job_skip_reason({"runs-on": "${{ matrix.os }}"}) is None

# defaults.run: 스텝 → 잡 → 워크플로
wf, job = {"defaults": {"run": {"shell": "pwsh", "working-directory": "w"}}}, {"defaults": {"run": {"working-directory": "j"}}}
assert m.run_setting("working-directory", {"working-directory": "s"}, job, wf) == "s"
assert m.run_setting("working-directory", {}, job, wf) == "j" and m.run_setting("shell", {}, job, wf) == "pwsh"
assert m.run_setting("shell", {}, {}, {}) is None

# 설치 줄 바꾸기: 이미 uv 인 줄을 'uv uv pip' 로, 'python3 -m' 을 남겨 깨뜨리지 않는다. pip 자기 갱신만 있는 줄만 뺀다
for src, want in {"pip install x": "uv pip install --upgrade x", "uv pip install x": "uv pip install --upgrade x",
                  "python3 -m pip install x": "uv pip install --upgrade x", "python -m pip install -U pip": None,
                  "pip install -U pip && make": "uv pip install --upgrade pip && make",
                  "pip install -q --upgrade x": "uv pip install --upgrade -q x"}.items():
    assert m.translate(src) == want, (src, m.translate(src))

# 앞 스텝이 $GITHUB_ENV·$GITHUB_PATH 에 쓴 것이 다음 스텝에 간다
import tempfile
from pathlib import Path
with tempfile.TemporaryDirectory() as d:
    env = m.runner_env(Path(d), Path(d), step=1)
    assert m.carried_env(Path(d), "/bin") == {}
    Path(env["GITHUB_ENV"]).write_text("X=1\n"); Path(env["GITHUB_PATH"]).write_text("/a\n/b\n")
    assert m.carried_env(Path(d), "/bin") == {"X": "1", "PATH": "/b:/a:/bin"}
print("ci-local job env + build-skip: ok")
PY
