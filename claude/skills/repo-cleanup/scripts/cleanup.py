#!/usr/bin/env python3
"""끝난 워크트리·브랜치를 찾고(기본), --apply 일 때만 지운다.

  cleanup.py                       # 지금 레포 점검
  cleanup.py --all                 # ~/git/* (또는 $PULL_ALL_ROOT/*) 전부
  cleanup.py ~/git/a ~/git/b
  cleanup.py --all --apply         # SAFE 인 워크트리 + 로컬 브랜치 삭제
  cleanup.py --all --apply --remote   # origin 의 SAFE 브랜치도 삭제
  --skip GLOB                      # 이 이름의 브랜치는 건드리지 않는다 (여러 번 가능)

squash merge 는 `git branch --merged` 에 안 잡히고, PR 이 MERGED 라도 그 뒤에 커밋이 더 쌓였을 수 있다.
그래서 이름이 아니라 커밋으로 판정한다: 베이스에 들어 있거나 병합된 PR 의 head 이하일 때만 SAFE.
나머지는 REVIEW 로 보고만 한다. --apply 는 직전 스캔이 SAFE 로 보여 준 것 중 지금도 SAFE 인 것만 지운다.
지우기 전에 이름·SHA 를 로그에 남기고 refs/repo-cleanup/<날짜>/<SHA> 로 커밋을 30일 붙잡아 둔다
(git gc 의 유예는 지운 때가 아니라 객체 나이로 센다) → `git branch <이름> <SHA>` 로 되살린다.
"""
from __future__ import annotations

import argparse
import filecmp
import fnmatch
import json
import os
import shutil
import subprocess
import sys
import time
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

PROTECTED = {"main", "master", "develop", "dev", "staging", "production", "gh-pages"}
# 무시된 파일 중 다시 만들 수 있는 것 — 나머지(.env, 데이터)는 워크트리와 함께 사라지면 안 된다
# TOOL_DIRS 는 도구만 쓰는 폴더라 그 안의 무엇이든, REGENERABLE 은 소스가 섞일 수 있는 이름이라 그 항목 자체일 때만
TOOL_DIRS = ["node_modules", ".venv", "venv", "__pycache__", "*.egg-info", ".*_cache", ".next", ".turbo", "htmlcov",
             "graphify-out"]
REGENERABLE = [*TOOL_DIRS, "*.pyc", ".cache", "dist", "build", "target", "coverage", ".coverage", "*.tsbuildinfo",
               "next-env.d.ts", "test-results", "playwright-report", ".DS_Store"]
SHELLS = {"zsh", "bash", "sh", "fish", "dash", "tmux", "login"}
PR_LIMIT = 1000
BACKUP, BACKUP_DAYS = "refs/repo-cleanup", 30
STATUS = ("status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none")
SAFE, REVIEW, KEEP = "SAFE", "REVIEW", "KEEP"


@dataclass
class Item:
    kind: str  # worktree | local | remote
    name: str
    sha: str
    verdict: str
    why: str
    path: str = ""
    orca_id: str = ""


@dataclass
class Repo:
    path: Path
    items: list[Item] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)


def run(cmd: list[str], cwd: Path | str | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace")


def git(repo: Path | str, *args: str) -> str:
    r = run(["git", *args], repo)
    if r.returncode:
        raise RuntimeError(f"git {' '.join(args[:3])}: {r.stderr.strip()[:200]}")
    return r.stdout.rstrip("\n")


def git_ok(repo: Path | str, *args: str) -> bool:
    return run(["git", *args], repo).returncode == 0


def orca_cli() -> str | None:
    """Linux 의 맨 `orca` 는 화면 낭독기일 수 있어 부르지 않는다."""
    if os.environ.get("ORCA_CLI_COMMAND"):
        return os.environ["ORCA_CLI_COMMAND"]
    return shutil.which("orca-ide") or (shutil.which("orca") if sys.platform == "darwin" else None)


def orca_worktrees(cli: str) -> dict[str, dict]:
    r = run([cli, "worktree", "ps", "--limit", "10000", "--json"])
    try:
        return {w["path"]: w for w in json.loads(r.stdout)["result"]["worktrees"]}
    except (ValueError, KeyError, TypeError):
        raise RuntimeError(f"Orca did not answer: {(r.stderr or r.stdout).strip()[:200]}") from None


def processes() -> Iterator[tuple[str, str]]:
    """(pid, 작업 폴더). /proc 이 없으면(macOS) lsof 로."""
    if Path("/proc/self/cwd").exists():
        for p in Path("/proc").glob("[0-9]*"):
            try:
                yield p.name, os.readlink(p / "cwd")
            except OSError:
                continue
        return
    if not shutil.which("lsof"):
        raise RuntimeError("cannot list processes (no /proc, no lsof)")
    pid, seen = "", set()
    for line in run(["lsof", "-a", "-d", "cwd", "-Fpn"]).stdout.splitlines():
        if line.startswith("p"):
            pid = line[1:]
            seen.add(pid)
        elif line.startswith("n"):
            yield pid, line[1:]
    if str(os.getpid()) not in seen:  # 나 자신도 안 보이면 목록을 믿을 수 없다
        raise RuntimeError("lsof did not list processes")


def busy_processes(path: str) -> list[str]:
    """이 폴더에서 도는 프로세스. 인자 없는 대화형 셸만 유휴로 친다 (`bash loop.sh` 는 작업 중)."""
    found = set()
    for pid, cwd in processes():
        if cwd != path and not cwd.startswith(path + "/"):
            continue
        argv = run(["ps", "-o", "args=", "-p", pid]).stdout.split()
        if not argv:
            continue
        name = os.path.basename(argv[0]).lstrip("-")
        if name not in SHELLS or any(not x.startswith("-") or (x[1:2] != "-" and "c" in x) for x in argv[1:]):
            found.add(name)
    return sorted(found)


def hidden_edits(wt: str) -> list[str]:
    """skip-worktree·assume-unchanged 라서 status 에 안 나오는, 디스크에 있는 파일."""
    return [e[2:] for e in git(wt, "ls-files", "-v", "-z").split("\0")
            if e and (e[0] == "S" or e[0].islower()) and Path(wt, e[2:]).exists()]


def precious_ignored(wt: str, main: Path) -> list[str]:
    """git 이 무시하는 파일 중 다시 만들 수 없는 것. 원본 체크아웃과 내용이 같은 복사본은 뺀다."""
    out = []
    for entry in git(wt, "status", "--porcelain", "--untracked-files=all", "--ignored=matching", "-z").split("\0"):
        if not entry.startswith("!! "):
            continue
        rel = entry[3:].rstrip("/")
        # 통째로 무시된 폴더는 한 줄로 나온다. .ruff_cache 처럼 안에 .gitignore 를 둔 폴더와 추적되는 build/ 는 안쪽이 나온다
        *dirs, last = rel.split("/")
        if any(fnmatch.fnmatch(last, g) for g in REGENERABLE) or any(fnmatch.fnmatch(d, g) for d in dirs for g in TOOL_DIRS):
            continue
        a, b = Path(wt, rel), main / rel
        if a.is_symlink() or (a.is_file() and b.is_file() and filecmp.cmp(a, b, shallow=False)):
            continue
        out.append(rel)
    return out


class Judge:
    def __init__(self, repo: Path, default: str, prs: list[dict] | None):
        self.repo, self.prs = repo, prs
        names = [n for n in dict.fromkeys(["develop", default, "main", "master"])
                 if n and git_ok(repo, "rev-parse", "-q", "--verify", f"refs/remotes/origin/{n}")]
        self.protected = PROTECTED | {default}
        self.base_names = names
        self.bases = [f"refs/remotes/origin/{n}" for n in names]  # 짧은 이름은 같은 이름의 로컬 브랜치에 가려진다
        self.trunk = {b: set(git(repo, "rev-list", "--first-parent", b).split()) for b in self.bases}

    def is_ancestor(self, a: str, b: str) -> bool:
        return git_ok(self.repo, "merge-base", "--is-ancestor", a, b)

    def merged_pr_at(self, name: str, sha: str) -> dict | None:
        return next((p for p in self.prs or [] if p["state"] == "MERGED" and p["headRefName"] == name
                     and p["headRefOid"] == sha and p["baseRefName"] in self.base_names
                     and not p["isCrossRepository"]), None)

    def judge(self, name: str, sha: str) -> tuple[str, str, bool]:
        """(판정, 이유, 병합된 PR 이 있나). 마지막 값이 False 면 커밋 없는 새 브랜치일 수 있다."""
        if name in self.protected:
            return KEEP, "protected", False
        prs = self.prs or []
        for p in prs:
            if p["state"] == "OPEN" and name in (p["headRefName"], p["baseRefName"]):
                role = "head" if p["headRefName"] == name else "base"
                return KEEP, f"{role} of open PR #{p['number']}", False
        if used := next((p for p in prs if p["baseRefName"] == name), None):
            return REVIEW, f"PR #{used['number']} was merged or aimed at it, may be a long-lived branch", False
        # 병합 검사보다 먼저, 모든 베이스에 대해: 막 만든 브랜치도 옛 PR head 나 다른 베이스의 조상일 수 있다
        for b in self.bases:
            if sha in self.trunk[b]:
                return SAFE, f"no commits of its own (on {b.removeprefix('refs/remotes/')})", False
        merged = [p for p in prs if p["state"] == "MERGED" and p["headRefName"] == name
                  and not p["isCrossRepository"]]
        for p in merged:
            if p["baseRefName"] not in self.base_names:
                continue
            oid = p["headRefOid"]
            if oid != sha and not git_ok(self.repo, "cat-file", "-e", oid):
                run(["git", "fetch", "-q", "--no-write-fetch-head", "origin", oid], self.repo)
            if oid == sha or self.is_ancestor(sha, oid):
                return SAFE, f"merged in PR #{p['number']}", True
        for b in self.bases:
            if self.is_ancestor(sha, b):
                return SAFE, f"merged into {b.removeprefix('refs/remotes/')}", False
        for b in self.bases:
            r = run(["git", "merge-tree", "--write-tree", b, sha], self.repo)
            if r.returncode == 0 and r.stdout.strip() == git(self.repo, "rev-parse", f"{b}^{{tree}}"):
                # 되돌린 커밋이나 merge 드라이버 때문에도 같아진다 — 증거일 뿐 증명은 아니다
                return REVIEW, f"no merged PR, but merging it into {b.removeprefix('refs/remotes/')} changes nothing", False
        extra = git(self.repo, "rev-list", "--count", sha, "--not", *self.bases)
        why = f"{extra} commits not in {'/'.join(self.base_names)}"
        if merged:
            p = merged[0]
            why = (f"commits beyond merged PR #{p['number']}" if p["baseRefName"] in self.base_names
                   else f"PR #{p['number']} merged into {p['baseRefName']}, not a base") + f", {why}"
        elif closed := [p for p in prs if p["state"] == "CLOSED" and p["headRefName"] == name]:
            why = f"PR #{closed[0]['number']} closed unmerged, {why}"
        elif self.prs is not None:
            why = f"no PR, {why}"
        return REVIEW, f"{why}, last {git(self.repo, 'log', '-1', '--format=%cs', sha)}", False


def parse_worktrees(repo: Path) -> list[dict]:
    out = []
    for block in git(repo, "worktree", "list", "--porcelain").split("\n\n"):
        d = dict((line.split(" ", 1) + [""])[:2] for line in block.splitlines() if line)
        if d:
            out.append(d)
    return out


def judge_worktree(repo: Path, wt: dict, verdict: tuple[str, str, bool], orca: dict | None) -> tuple[str, str]:
    path = wt["worktree"]
    if "prunable" in wt:
        return REVIEW, "folder is gone; only the git record is left"
    if "locked" in wt:
        return KEEP, "locked"
    here = os.path.realpath(os.getcwd())
    real = os.path.realpath(path)
    if here == real or here.startswith(real + "/"):
        return KEEP, "this session runs here"
    info = None if orca is None else orca.get(path)
    if info and (info.get("agents") or info.get("status") == "working"):
        return KEEP, "an agent session is open here"
    if info and info.get("isPinned"):
        return KEEP, "pinned in Orca"
    if not Path(path).is_dir():
        return REVIEW, "folder is gone"
    if busy := busy_processes(real):
        return KEEP, f"running here: {', '.join(busy[:4])}"
    if dirty := git(path, *STATUS):
        return REVIEW, f"{len(dirty.splitlines())} uncommitted files"
    if hidden := hidden_edits(path):
        return REVIEW, f"files hidden from git status (skip-worktree): {', '.join(hidden[:4])}"
    if verdict[0] != SAFE:
        return verdict[0], verdict[1]
    if not verdict[2]:
        return REVIEW, f"{verdict[1]}; may be a fresh worktree"
    if files := precious_ignored(path, repo):
        return REVIEW, f"ignored files only here: {', '.join(files[:4])}{' …' if len(files) > 4 else ''}"
    if orca is not None and info is None:
        return REVIEW, "not known to Orca"
    return SAFE, verdict[1]


def gh_json(repo: Path, *args: str):
    """gh 의 JSON 출력. 실패하거나 잘렸으면 None — 모르는 것으로 친다."""
    if not shutil.which("gh"):
        return None
    r = run(["gh", *args], repo)
    try:
        return json.loads(r.stdout) if r.returncode == 0 else None
    except ValueError:
        return None


def load_prs(repo: Path) -> list[dict] | None:
    """열린 PR 은 하나라도 빠지면 안 되므로 따로 받고, 한도에 닿으면 모르는 것으로 친다."""
    fields = "number,state,headRefName,headRefOid,baseRefName,isCrossRepository"
    with ThreadPoolExecutor(2) as ex:
        got = list(ex.map(lambda st: gh_json(repo, "pr", "list", "--state", st, "--limit", str(PR_LIMIT), "--json", fields),
                          ("open", "all")))
    if not all(isinstance(g, list) for g in got) or len(got[0]) >= PR_LIMIT:
        return None
    return got[0] + [p for p in got[1] if p["state"] != "OPEN"]


def scan(path: Path, orca: dict | None, skip: list[str]) -> Repo:
    repo = Repo(path)
    try:
        repo.path = path = Path(parse_worktrees(path)[0]["worktree"])
        _scan(repo, path, orca, skip)
    except (RuntimeError, OSError) as e:
        repo.items.clear()  # 반쯤 본 레포는 지우지 않는다
        repo.notes.append(f"skipped: {e}")
    return repo


def _scan(repo: Repo, path: Path, orca: dict | None, skip: list[str]) -> None:
    git(path, "remote", "get-url", "origin")
    def tracked() -> dict[str, str]:
        return dict(line.split(" ") for line in
                    git(path, "for-each-ref", "--format=%(refname) %(objectname)", "refs/remotes/origin").splitlines())

    before = tracked()
    # 좁은 fetch 설정이면 origin/develop 이 낡은 채 남으므로 refspec 을 직접 준다. 태그는 건드리지 않는다
    try:
        git(path, "-c", "fetch.pruneTags=false", "-c", "remote.origin.pruneTags=false", "fetch", "-q", "--prune", "--no-tags",
            "origin", "+refs/heads/*:refs/remotes/origin/*")
    finally:  # fetch 는 먼저 prune 하고 나중에 실패할 수 있다
        for ref in before.keys() - tracked().keys():  # 서버에서 지워진 브랜치 — 여기 남은 ref 가 마지막 사본일 수 있다
            backup(path, before[ref])
    head = run(["git", "ls-remote", "--symref", "origin", "HEAD"], path).stdout
    default = head.split("refs/heads/", 1)[1].split()[0] if "refs/heads/" in head else ""
    with ThreadPoolExecutor(3) as ex:
        f_prs = ex.submit(load_prs, path)
        f_info = ex.submit(gh_json, path, "repo", "view", "--json", "isFork")
        f_guarded = ex.submit(gh_json, path, "api", "repos/{owner}/{repo}/branches?protected=true&per_page=100")
    prs, info, guarded = f_prs.result(), f_info.result(), f_guarded.result()
    if prs is None:
        repo.notes.append("no PR data from gh: open PRs unknown, so nothing here is SAFE")
    j = Judge(path, default, prs)
    if not j.bases:
        raise RuntimeError("no base branch on origin")

    def verdict(name: str, sha: str) -> tuple[str, str, bool]:
        if any(fnmatch.fnmatch(name, g) for g in skip):
            return KEEP, "skipped by --skip", False
        v = j.judge(name, sha)
        return (REVIEW, f"{v[1]}; open PRs unknown", v[2]) if prs is None and v[0] == SAFE else v

    refs = [line.split(" ") for line in
            git(path, "for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/remotes/origin").splitlines()]
    local = {r.removeprefix("refs/heads/"): s for r, s in refs if r.startswith("refs/heads/")}
    remote = {r.removeprefix("refs/remotes/origin/"): s for r, s in refs if r.startswith("refs/remotes/origin/")}
    remote.pop("HEAD", None)
    verdicts = {n: verdict(n, s) for n, s in local.items()}

    held: dict[str, str] = {}  # 브랜치 → 그 브랜치를 못 지우게 하는 이유
    for i, wt in enumerate(parse_worktrees(path)):
        name = wt.get("branch", "").removeprefix("refs/heads/")
        if i == 0:
            held[name] = "checked out in the main checkout"
            continue
        v = verdicts.get(name) or (REVIEW, "detached HEAD", False)
        state, why = judge_worktree(path, wt, v, orca)
        known = (orca or {}).get(wt["worktree"]) or {}
        repo.items.append(Item("worktree", name or "(detached)", wt.get("HEAD", ""), state, why,
                               wt["worktree"], known.get("worktreeId", "")))
        if state != SAFE:
            held[name] = f"its worktree stays ({why})"

    for name, sha in local.items():
        state, why, _ = verdicts[name]
        if state == SAFE and name in held:
            state, why = KEEP, held[name]
        repo.items.append(Item("local", name, sha, state, why))
    kept = {i.name for i in repo.items if i.kind == "local" and i.verdict != SAFE}
    for name, sha in remote.items():
        state, why, _ = verdict(name, sha)
        if state == SAFE and name in kept:
            state, why = KEEP, "the local branch stays"
        elif isinstance(guarded, list) and name in {b["name"] for b in guarded}:
            state, why = KEEP, "protected on GitHub"
        elif state == SAFE and not j.merged_pr_at(name, sha):
            state, why = REVIEW, f"{why}; no merged PR at this commit, may be a long-lived branch"
        elif state == SAFE and (not isinstance(guarded, list) or not info or info.get("isFork")):
            state, why = REVIEW, f"{why}; a fork, or GitHub did not say what is protected"
        repo.items.append(Item("remote", name, sha, state, why))


def backup(repo: Path, sha: str) -> None:
    git(repo, "update-ref", f"{BACKUP}/{time.strftime('%F')}/{sha}", sha)


def expire_backups(repo: Path) -> None:
    limit = time.strftime("%F", time.localtime(time.time() - BACKUP_DAYS * 86400))
    for ref in git(repo, "for-each-ref", "--format=%(refname)", BACKUP).splitlines():
        if ref.split("/")[2] < limit:
            git(repo, "update-ref", "-d", ref)


def delete(repo: Repo, i: Item, cli: str | None) -> None:
    """하나를 지운다. 스캔 뒤에 바뀌었거나 실패하면 RuntimeError."""
    if i.kind == "worktree":
        # 스캔과 삭제 사이에 누가 쓰기 시작했을 수 있다(orca rm 은 세션을 멈춘다) — 지금 상태로 다시 판정한다
        wt = next((w for w in parse_worktrees(repo.path) if w["worktree"] == i.path), None)
        if wt is None or wt.get("HEAD") != i.sha or wt.get("branch") != f"refs/heads/{i.name}":
            raise RuntimeError("changed since the scan")
        state, why = judge_worktree(repo.path, wt, (SAFE, i.why, True), orca_worktrees(cli) if cli else None)
        if state != SAFE:
            raise RuntimeError(f"changed since the scan: {why}")
        r = run([cli, "worktree", "rm", "--worktree", f"id:{i.orca_id}", "--json"] if cli
                else ["git", "worktree", "remove", i.path], repo.path)
        if r.returncode or Path(i.path).exists():
            raise RuntimeError(r.stderr or r.stdout or "the folder is still there")
    elif i.kind == "local":
        ref = run(["git", "rev-parse", "-q", "--verify", f"refs/heads/{i.name}"], repo.path)
        if ref.returncode:
            return  # 워크트리와 함께 이미 지워졌다
        if ref.stdout.strip() != i.sha:
            raise RuntimeError("changed since the scan")
        git(repo.path, "branch", "-D", "--", i.name)
    else:
        # lease: 스캔 뒤에 누가 푸시했으면 서버가 거절한다
        git(repo.path, "push", "-q", f"--force-with-lease=refs/heads/{i.name}:{i.sha}", "origin", f":refs/heads/{i.name}")


def apply(repo: Repo, items: list[Item], cli: str | None, log: Path) -> int:
    """실패한 이름은 뒤 단계(로컬 → 원격)에서도 남긴다. 실패 수를 돌려준다."""
    blocked: set[str] = set()
    failed = 0
    for i in sorted(items, key=lambda i: ("worktree", "local", "remote").index(i.kind)):
        if i.name in blocked:
            print(f"  kept    {i.kind:8} {i.name}")
            continue
        try:
            backup(repo.path, i.sha)
            with log.open("a", encoding="utf-8") as f:
                f.write(f"{time.strftime('%F %T')}\t{repo.path}\t{i.kind}\t{i.name}\t{i.sha}\t{i.why}\n")
            delete(repo, i, cli)
            print(f"  deleted {i.kind:8} {i.name}  {i.sha[:10]}")
        except (RuntimeError, OSError) as e:
            failed += 1
            blocked.add(i.name)
            print(f"  FAILED  {i.kind:8} {i.name}  {str(e).strip()[:200]}")
    try:
        expire_backups(repo.path)
    except RuntimeError as e:
        print(f"  ! old backups not expired: {e}")
    return failed


def report(repo: Repo, verbose: bool) -> None:
    shown = [i for i in repo.items if verbose or i.verdict != KEEP or (i.kind == "worktree")]
    if not shown and not repo.notes:
        return
    print(f"\n{repo.path}")
    for n in repo.notes:
        print(f"  ! {n}")
    for verdict in (SAFE, REVIEW, KEEP):
        for i in (i for i in shown if i.verdict == verdict):
            print(f"  {verdict:6} {i.kind:8} {i.name}  [{i.why}]")


def main() -> int:
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    ap.add_argument("repos", nargs="*", type=Path)
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--remote", action="store_true")
    ap.add_argument("--skip", action="append", default=[], metavar="GLOB")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    if a.remote and not a.apply:
        ap.error("--remote only goes with --apply (a scan always lists remote branches)")
    paths = [p.expanduser() for p in a.repos]
    if a.all:
        root = Path(os.environ.get("PULL_ALL_ROOT") or Path.home() / "git")
        if not root.is_dir():
            ap.error(f"no such folder: {root} - pass repo paths, or set PULL_ALL_ROOT to the folder that holds them")
        paths += sorted(p for p in root.iterdir() if (p / ".git").is_dir())
    cli = orca_cli()
    try:
        orca = orca_worktrees(cli) if cli else None
    except (RuntimeError, OSError) as e:
        print(f"! {e} — worktrees stay in REVIEW", file=sys.stderr)
        orca = {}
    with ThreadPoolExecutor(8) as ex:
        repos = list(ex.map(lambda p: scan(p, orca, a.skip), paths or [Path.cwd()]))
    repos = list({r.path: r for r in repos}.values())
    for r in repos:
        report(r, a.verbose)
    print("\n" + "  ".join(
        f"{k}: " + "/".join(str(sum(i.kind == k and i.verdict == v for r in repos for i in r.items)) for v in (SAFE, REVIEW, KEEP))
        for k in ("worktree", "local", "remote")) + "   (SAFE/REVIEW/KEEP)")
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "repo-cleanup"
    state.mkdir(parents=True, exist_ok=True)
    plan_file, log = state / "plan.json", state / "deleted.tsv"
    try:
        plan = json.loads(plan_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        plan = {}
    if not a.apply:
        plan.update({str(r.path): [[i.kind, i.name, i.sha] for i in r.items if i.verdict == SAFE] for r in repos})
        tmp = plan_file.with_suffix(f".{os.getpid()}")
        tmp.write_text(json.dumps(plan), encoding="utf-8")
        tmp.replace(plan_file)
        return 0
    failed = 0
    for r in repos:
        safe = [i for i in r.items if i.verdict == SAFE and (a.remote or i.kind != "remote")]
        items = [i for i in safe if [i.kind, i.name, i.sha] in plan.get(str(r.path), [])]
        if safe:
            print(f"\n{r.path}")
        if len(items) < len(safe):
            print(f"  ! {len(safe) - len(items)} SAFE items were not in the last scan, so they stay. Scan again to include them")
        if items:
            failed += apply(r, items, cli, log)
    print(f"\nlog: {log}   restore: git branch <name> <sha>")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
