#!/usr/bin/env bash
# install.sh --profile 을 임시 HOME 에서 검사한다. 서비스(systemctl·orca)는 건너뛴다.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
export INSTALL_SKIP_SERVICES=1 GIT_CONFIG_NOSYSTEM=1
# ci-local 훅은 GIT_CONFIG_GLOBAL=/dev/null 을 넣는다 — 임시 HOME 의 ~/.gitconfig 를 읽게 지운다
unset GIT_CONFIG_GLOBAL
pass=0 fail=0 tmps=()
trap 'rm -rf "${tmps[@]}"' EXIT

# 가짜 personal 레포 — 실제 개인 값은 별도 비공개 레포라 여기 없다
P=$(mktemp -d); tmps+=("$P"); export DOTFILES_PERSONAL=$P
mkdir -p "$P/git" "$P/claude/agents"
printf '[user]\n\tname = t\n\temail = t@example.com\n' > "$P/git/gitconfig"
echo t@example.com > "$P/git/allowed-emails"; : > "$P/git/blocked-domains"
echo x > "$P/claude/CLAUDE.md"; echo x > "$P/claude/agents/quant-reviewer.md"
mkdir -p "$P/ssh"; printf 'Host box\n    HostName box.local\n' > "$P/ssh/config"

fresh() { export HOME; HOME=$(mktemp -d); tmps+=("$HOME"); export BIN_DIR="$HOME/bin"; }
inst() { "$REPO/install.sh" "$@" </dev/null >"$HOME/out.txt" 2>&1; }
personal_links() { find "$HOME" -type l -lname "$P/*" | wc -l; }
ok() { pass=$((pass + 1)); }
no() { fail=$((fail + 1)); echo "FAIL $1"; sed 's/^/    /' "$HOME/out.txt" | tail -5; }
points() { [ "$(readlink "$1")" = "$2" ]; }

fresh
if inst --profile vanilla && [ "$(personal_links)" -eq 0 ] && [ "$(cat "$HOME/.config/dotfiles/profile")" = vanilla ]; then ok; else no vanilla_no_personal_links; fi
# 가드와 git 훅이 실제로 걸리는가 — settings.json 의 훅은 guard.py 가 없으면 조용히 통과하므로 링크가 빠져도 티가 안 난다
if points "$HOME/.claude/hooks/guard.py" "$REPO/claude/hooks/guard.py" && grep -q 'hooks/guard.py' "$HOME/.claude/settings.json" \
   && points "$HOME/.config/git/hooks" "$REPO/git/hooks" \
   && [ "$(git config --global --includes --type=path core.hooksPath)" -ef "$REPO/git/hooks" ]; then ok; else no guard_and_git_hooks_active; fi

fresh
if inst --profile personal && points "$HOME/.config/git/allowed-emails" "$P/git/allowed-emails" \
   && points "$HOME/.config/git/blocked-domains" "$P/git/blocked-domains" \
   && points "$HOME/.config/git/profile.gitconfig" "$P/git/gitconfig" \
   && points "$HOME/.claude/agents/quant-reviewer.md" "$P/claude/agents/quant-reviewer.md" \
   && points "$HOME/.claude/CLAUDE.personal.md" "$P/claude/CLAUDE.md"; then ok; else no personal_links; fi

if inst --profile vanilla && [ "$(personal_links)" -eq 0 ]; then ok; else no switch_to_vanilla_removes_personal_links; fi

fresh
if inst --profile vanilla && points "$HOME/.agents/skills/readme-update" "$REPO/claude/skills/readme-update" \
   && points "$HOME/.claude/skills/readme-update" "$REPO/claude/skills/readme-update" \
   && [ -f "$HOME/.claude/skills/readme-update/SKILL.md" ]; then ok; else no skills_linked; fi
if [ ! -e "$HOME/.gemini" ]; then ok; else no no_gemini_dir_without_gemini; fi

fresh; mkdir -p "$HOME/.gemini"
if inst --profile vanilla && points "$HOME/.gemini/config/skills/readme-update" "$REPO/claude/skills/readme-update"; then ok; else no skills_linked_for_antigravity; fi

fresh; inst; rc=$?
if [ $rc -eq 2 ] && grep -q -- '--profile' "$HOME/out.txt"; then ok; else no "no_tty_no_profile (rc=$rc)"; fi

fresh; inst --profile personal; inst; rc=$?
if [ $rc -eq 0 ] && points "$HOME/.config/git/allowed-emails" "$P/git/allowed-emails"; then ok; else no saved_profile_reused; fi

fresh; git config --file "$HOME/.gitconfig.local" user.email a@b.c; git config --file "$HOME/.gitconfig.local" user.name a
if inst --profile vanilla && ! grep -q '신원이 없다' "$HOME/out.txt"; then ok; else no vanilla_identity_in_local_detected; fi

fresh; mkdir -p "$HOME/.config/git" "$HOME/.claude/agents"
ln -s "$REPO/git/allowed-emails" "$HOME/.config/git/allowed-emails"   # 옛 위치, 지금은 없음
ln -s "$REPO/claude/agents/quant-reviewer.md" "$HOME/.claude/agents/quant-reviewer.md"
if inst --profile vanilla && [ ! -L "$HOME/.config/git/allowed-emails" ] && [ ! -L "$HOME/.claude/agents/quant-reviewer.md" ]; then ok; else no vanilla_prunes_stale_links; fi

# personal 이 없으면 DOTFILES_PERSONAL_REPO 를 clone 해서 링크한다
fresh; src=$(mktemp -d); tmps+=("$src")
cp -r "$P/." "$src/" && git -C "$src" init -q && git -C "$src" add -A \
  && git -C "$src" -c user.name=t -c user.email=t@example.com commit -qm init
if DOTFILES_PERSONAL="$HOME/p" DOTFILES_PERSONAL_REPO="$src" inst --profile personal && [ -d "$HOME/p/.git" ] && points "$HOME/.config/git/allowed-emails" "$HOME/p/git/allowed-emails"; then ok; else no personal_cloned_when_missing; fi
# HTTPS 로 로그인한 gh 가 있으면 비공개 레포를 받을 때 그 토큰을 쓴다 (~/.gitconfig 는 이미 레포 것이라 헬퍼가 없다)
fresh; mkdir -p "$HOME/stub"; printf '#!/bin/sh\n[ "$*" = "auth git-credential get" ] && printf "username=x\\npassword=from-gh\\n"\n' > "$HOME/stub/gh"; chmod +x "$HOME/stub/gh"
# shellcheck disable=SC2030,SC2031  # 이 검사에서만 바꾼다
if (export PATH="$HOME/stub:$PATH"; DOTFILES_PERSONAL="$HOME/p" DOTFILES_PERSONAL_REPO="$src" inst --profile personal \
     && printf 'protocol=https\nhost=github.com\n\n' | GIT_TERMINAL_PROMPT=0 git -C "$HOME/p" credential fill 2>/dev/null | grep -q '^password=from-gh$'); then ok; else no personal_clone_uses_gh_token; fi

# ssh: 공유 호스트 목록을 링크하고 ~/.ssh/config 맨 끝(Match all 아래)에 Include 를 한 번만 넣는다 —
# 이 PC 의 값이 먼저 잡히게. 예전 방식(맨 위 Include)은 걷어낸다. 기존 내용은 남기고 백업한다.
fresh; mkdir -p "$HOME/.ssh"; printf 'Include config.d/*.conf\n\nHost mine\n    User me\n' > "$HOME/.ssh/config"
inst --profile personal; first=$(cat "$HOME/.ssh/config"); inst --profile personal
if points "$HOME/.ssh/config.d/dotfiles-personal.conf" "$P/ssh/config" \
   && [ "$(head -1 "$HOME/.ssh/config")" = 'Host mine' ] \
   && [ "$(tail -2 "$HOME/.ssh/config" | tr '\n' '|')" = 'Match all|Include config.d/*.conf|' ] \
   && [ "$(grep -c '^Include config.d' "$HOME/.ssh/config")" = 1 ] && grep -q '^    User me' "$HOME/.ssh/config" \
   && [ "$first" = "$(cat "$HOME/.ssh/config")" ] && [ -f "$HOME/.ssh/config.bak-dotfiles" ]; then ok
else cp "$HOME/.ssh/config" "$HOME/out.txt"; no ssh_include_last; fi

# personal 은 --claude-md 없이도 전역 CLAUDE.md 를 링크하고, vanilla 는 옵션이 있어야 한다
fresh; inst --profile personal
if points "$HOME/.claude/CLAUDE.md" "$REPO/claude/CLAUDE.md"; then ok; else no personal_links_claude_md; fi
fresh; inst --profile vanilla
if [ ! -e "$HOME/.claude/CLAUDE.md" ]; then ok; else no vanilla_claude_md_opt_in; fi

# bin/ 의 실행 파일만 링크하고, 부산물(__pycache__)을 가리키던 옛 링크는 걷는다
fresh; mkdir -p "$BIN_DIR"; ln -s "$REPO/bin/__pycache__" "$BIN_DIR/__pycache__"
if inst --profile vanilla && [ -L "$BIN_DIR/pull-all" ] && [ ! -e "$BIN_DIR/__pycache__" ] && [ ! -L "$BIN_DIR/__pycache__" ]; then ok; else no bin_links_executables_only; fi

# zshrc 는 프로필 파일이 없으면 DOTFILES_PROFILE 을 비워 둔다 — setup 스크립트가 그걸 선택으로 오인하면 안 된다
if command -v zsh >/dev/null; then
  fresh
  got=$(HOME="$HOME" zsh -fc "$(sed -n '/install.sh 가 고른/,/export DOTFILES DOTFILES_OS/p' "$REPO/zsh/zshrc"); print -r -- \"[\$DOTFILES_PROFILE]\"" 2>&1)
  if [ "$got" = "[]" ]; then ok; else echo "    got: $got" > "$HOME/out.txt"; no zshrc_no_profile_leaves_empty; fi
elif [ -n "${CI:-}" ]; then echo "CI 에는 zsh 가 있어야 한다" > "$HOME/out.txt"; no zsh_missing_in_ci
fi

# git 신원: 설치 전 ~/.gitconfig 의 신원은 .bak 으로 밀려도 ~/.gitconfig.local 로 옮겨진다 (실제로 잃은 적 있음)
fresh; printf '[user]\n\tname = Old Me\n\temail = old@example.com\n' > "$HOME/.gitconfig"
if inst --profile vanilla && [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = old@example.com ] \
   && [ "$(git config --file "$HOME/.gitconfig.local" user.name)" = "Old Me" ] && [ -f "$HOME/.gitconfig.bak" ] \
   && [ "$(HOME=$HOME git config --global --includes user.email)" = old@example.com ]; then ok; else no vanilla_migrates_old_identity; fi
# 이미 링크된 뒤 다시 돌려도 .bak 에서 되살리고, 두 번째 백업이 첫 .bak 을 덮지 않는다
fresh; printf '[user]\n\tname = B\n\temail = bak@example.com\n' > "$HOME/.gitconfig.bak"; echo '[core]' > "$HOME/.gitconfig"
if inst --profile vanilla && [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = bak@example.com ] \
   && grep -q bak@example.com "$HOME/.gitconfig.bak" && ls "$HOME"/.gitconfig.bak.* >/dev/null 2>&1; then ok; else no vanilla_identity_from_bak_and_no_clobber; fi
# ~/.gitconfig 는 실제 파일 — git config --global 이 이 레포를 고치지 않고, 다시 돌려도 그 값이 남는다. 옛 링크는 바꾼다
fresh; ln -s "$REPO/git/gitconfig" "$HOME/.gitconfig"; before=$(cat "$REPO/git/gitconfig")
if inst --profile vanilla && [ ! -L "$HOME/.gitconfig" ] && [ ! -e "$HOME/.gitconfig.bak" ] && git config --global commit.gpgsign true \
   && inst --profile vanilla && [ "$(git config --global commit.gpgsign)" = true ] && [ "$(git config --global --includes alias.tree)" != "" ] \
   && [ "$before" = "$(cat "$REPO/git/gitconfig")" ]; then ok; else no gitconfig_real_file; fi
# 남의 링크(stow 등)도 백업하고 신원을 옮긴다
fresh; printf '[user]\n\tname = S\n\temail = stow@example.com\n' > "$HOME/mine"; ln -s "$HOME/mine" "$HOME/.gitconfig"; echo x > "$HOME/z"; ln -s "$HOME/z" "$HOME/.zshrc"
if inst --profile vanilla && points "$HOME/.zshrc.bak" "$HOME/z" && points "$HOME/.gitconfig.bak" "$HOME/mine" \
   && [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = stow@example.com ]; then ok; else no foreign_links_backed_up; fi
# personal 레포를 못 받으면 아무것도 바꾸지 않는다
fresh; echo keep > "$HOME/.gitconfig"
if ! DOTFILES_PERSONAL="$HOME/p" DOTFILES_PERSONAL_REPO="$HOME/none" inst --profile personal && [ "$(cat "$HOME/.gitconfig")" = keep ] \
   && [ ! -e "$HOME/.config/dotfiles/profile" ] && [ ! -e "$HOME/.zshrc" ]; then ok; else no failed_personal_changes_nothing; fi
# 비대화형: 플래그·환경변수로 신원을 준다
fresh
if inst --profile vanilla --git-name "Flag Me" --git-email flag@example.com \
   && [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = flag@example.com ] \
   && [ "$(git config --file "$HOME/.gitconfig.local" user.name)" = "Flag Me" ] && ! grep -q '신원이 없다' "$HOME/out.txt"; then ok; else no identity_flags; fi
fresh
if DOTFILES_GIT_NAME=E DOTFILES_GIT_EMAIL=env@example.com inst --profile vanilla \
   && [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = env@example.com ]; then ok; else no identity_env; fi
fresh
if inst --profile vanilla && grep -q -- '--git-email' "$HOME/out.txt"; then ok; else no no_identity_hint_names_flags; fi

# 선택 서비스(systemd 사용자 버스, Orca 스킬)가 실패해도 설치는 끝까지 간다 — 중간에 멈추면 personal 링크와 신원이 빠진다
fresh; mkdir -p "$HOME/stub"
for c in systemctl orca-ide orca; do printf '#!/bin/sh\nexit 1\n' > "$HOME/stub/$c"; chmod +x "$HOME/stub/$c"; done
# shellcheck disable=SC2030,SC2031
if (unset INSTALL_SKIP_SERVICES; export PATH="$HOME/stub:$PATH" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=url.file:///nonexistent/.insteadOf GIT_CONFIG_VALUE_0=https://github.com/
    inst --profile personal) && points "$HOME/.config/git/allowed-emails" "$P/git/allowed-emails" && grep -q 'Orca 스킬 설치 실패' "$HOME/out.txt"; then ok; else no optional_services_do_not_abort; fi

# VS Code 확장 목록은 두 곳에 있다(macOS 는 Brewfile, Linux 는 extensions.txt) — 어긋나면 안 된다
if diff <(sed -n 's/^vscode "\(.*\)"/\1/p' "$REPO/macos/Brewfile" | sort) <(sort "$REPO/macos/vscode/extensions.txt"); then ok; else no vscode_extension_lists_match; fi

# ~/.npmrc 는 복사한다 — 링크면 npm login 의 토큰이 공개 레포 파일에 적힌다. 옛 링크는 실물로, 이미 있는 파일은 그대로
fresh; ln -s "$REPO/npm/npmrc" "$HOME/.npmrc"; inst --profile vanilla
if [ ! -L "$HOME/.npmrc" ] && cmp -s "$HOME/.npmrc" "$REPO/npm/npmrc" && echo token >> "$HOME/.npmrc" && inst --profile vanilla && grep -q token "$HOME/.npmrc"; then ok; else no npmrc_copied_not_linked; fi

# 다른 폴더·이름으로 clone 해도 zsh 레이어와 repos-doctor 가 그 자리를 쓴다
fresh; mkdir -p "$HOME/src/mydots"; git -C "$REPO" ls-files -z | (cd "$REPO" && xargs -0 tar c) | tar x -C "$HOME/src/mydots"
# shellcheck disable=SC2016  # $DOTFILES 는 zsh 가 푼다
if bash "$HOME/src/mydots/install.sh" --profile vanilla > "$HOME/out.txt" 2>&1 && [ "$(env -u DOTFILES zsh -ic 'echo $DOTFILES' 2>/dev/null | tail -1)" -ef "$HOME/src/mydots" ] \
   && doc=$("$HOME/src/mydots/bin/repos-doctor" -v "$HOME/none"; :) && grep -q "✓.*/.gitconfig → dotfiles" <<<"$doc" && ! grep -E 'dotfiles 를|링크다' <<<"$doc"; then ok; else no works_from_another_folder; fi

# 레포를 옮기고 다시 설치해도 git config --global 로 적은 값이 남고, ~/git 이 링크여도 repos-doctor 가 맞다고 한다. 옛 .npmrc 링크도 고친다
mv "$HOME/src" "$HOME/data"; ln -s data "$HOME/link"; git config --global commit.gpgsign true; rm "$HOME/.npmrc"; ln -s "$HOME/src/mydots/npm/npmrc" "$HOME/.npmrc"
if bash "$HOME/link/mydots/install.sh" --profile vanilla > "$HOME/out.txt" 2>&1 && [ "$(git config --global commit.gpgsign)" = true ] \
   && [ -n "$(git config --global --includes alias.tree)" ] && [ -f "$HOME/.npmrc" ] && [ ! -L "$HOME/.npmrc" ] \
   && doc=$("$HOME/link/mydots/bin/repos-doctor" -v "$HOME/none"; :) && [ "$(grep -c '✓.*→ dotfiles' <<<"$doc")" = 3 ]; then ok; else no moved_clone; fi
# personal → vanilla: personal 의 신원이 ~/.gitconfig.local 로 넘어오지 않는다
fresh; inst --profile personal && inst --profile vanilla
if [ -z "$(git config --global --includes user.email)" ]; then ok; else no personal_identity_left_after_vanilla; fi

# --shell: Oh My Zsh·p10k·플러그인을 clone 하고(설치 스크립트는 안 돌려 링크한 zshrc 가 그대로), 다시 돌려도 안전
G=$(mktemp -d); tmps+=("$G")
for r in ohmyzsh/ohmyzsh romkatv/powerlevel10k zsh-users/zsh-autosuggestions zsh-users/zsh-syntax-highlighting; do
  mkdir -p "$G/$r" && git -C "$G/$r" init -q && echo x > "$G/$r/f" && cp "$G/$r/f" "$G/$r/oh-my-zsh.sh" && git -C "$G/$r" add . \
    && git -C "$G/$r" -c user.name=t -c user.email=t@example.com commit -qm init
done
fresh
if DOTFILES_SHELL_GIT_BASE="file://$G" inst --profile vanilla --shell && [ -f "$HOME/.oh-my-zsh/f" ] \
   && [ -f "$HOME/.oh-my-zsh/custom/themes/powerlevel10k/f" ] && [ -f "$HOME/.oh-my-zsh/custom/plugins/zsh-autosuggestions/f" ] \
   && [ -f "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting/f" ] && points "$HOME/.zshrc" "$REPO/zsh/zshrc" \
   && DOTFILES_SHELL_GIT_BASE="file://$G" inst --profile vanilla --shell; then ok; else no shell_installs_omz_p10k; fi
# Oh My Zsh 받기가 실패했으면 다시 돌렸을 때 제대로 깐다
fresh; mkdir -p "$HOME/.oh-my-zsh/custom/themes"
DOTFILES_SHELL_GIT_BASE="file:///nonexistent" inst --profile vanilla --shell
if [ ! -e "$HOME/.oh-my-zsh" ] && DOTFILES_SHELL_GIT_BASE="file://$G" inst --profile vanilla --shell && [ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" ]; then ok; else no shell_recovers_after_failed_clone; fi
# 깨진 settings.json 은 그대로 두고 설치는 끝까지 간다
fresh; mkdir -p "$HOME/.claude"; echo '{"a": ' > "$HOME/.claude/settings.json"
if inst --profile personal && [ "$(cat "$HOME/.claude/settings.json")" = '{"a": ' ] && points "$HOME/.config/git/allowed-emails" "$P/git/allowed-emails"; then ok; else no broken_settings_json_kept; fi
fresh
if inst --profile vanilla && [ ! -d "$HOME/.oh-my-zsh" ] && grep -q -- '--shell' "$HOME/out.txt"; then ok; else no shell_opt_in_with_hint; fi

echo "test_install: $pass/$((pass + fail)) pass"
[ $fail -eq 0 ]
