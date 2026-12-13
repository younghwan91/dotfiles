# dotfiles

- **Git flow**: work branches (`feat/`, `fix/`, `docs/`, `chore/`) → PR into `develop`, squash-merge (`gh pr merge --squash --delete-branch`). `main` holds released code only: `release/x.y.z` → PR into `main` with a merge commit, then tag `vx.y.z`; `hotfix/` → `main`, then merge `main` back into `develop`. Both branches are PR-only with CI `test` required on an up-to-date branch. Never push straight to either. Keep `Co-Authored-By` trailers in the commits.
- **Commit messages in English**: Conventional Commits (`feat(skills): …`, `fix(install): …`, `docs(claude): …`), the why in the body. Same rule as the global `claude/CLAUDE.md`.
- **Public repo**: personal values live in the separate private repo cloned at `personal/` (gitignored). Before committing, `python3 tests/check_no_personal.py` must report 0 hits; the pre-push hook runs the CI (`.github/workflows/ci.yml`) locally — in light mode for public repos (pytest-style steps run in GitHub CI).
- **Tests**: every step in `.github/workflows/ci.yml`; add new tests there so both CI and the pre-push hook run them.

## Branches (git flow)

- Work PRs (`feat/`, `fix/`, `docs/`, `chore/`) target `develop` and squash-merge.
- `main` takes only `release/x.y.z` (merge commit, then tag `vx.y.z`) and `hotfix/` (then merge `main` back into `develop`).
- Both branches are protected by rulesets ("main via PR", "develop via PR"), with strict status checks; direct pushes are rejected.
