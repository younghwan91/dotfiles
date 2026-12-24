#!/usr/bin/env bash
# 이 머신에 dotfiles 를 설치한다. 다시 돌려도 안전하다.
#
#   ./install.sh --profile vanilla|personal
#                              이 OS(darwin / linux / wsl)용 설정을 링크. vanilla = 범용만,
#                              personal = 범용 + personal/ (내 신원·에이전트·크론 값). personal/ 는 이 레포에
#                              없고 별도 비공개 레포다 — 없으면 origin 옆의 <이름>-personal 레포를 clone 한다
#                              (DOTFILES_PERSONAL_REPO 로 바꿀 수 있음, 위치는 DOTFILES_PERSONAL).
#                              고른 값은 ~/.config/dotfiles/profile 에 저장 — 다음부터는 생략 가능
#   ./install.sh --claude-md   claude/CLAUDE.md 도 Claude Code 전역 지시문으로 링크 (personal 은 늘 링크)
#   ./install.sh --brew        macOS: macos/Brewfile 로 `brew bundle` 도 실행
#   ./install.sh --shell       zsh·Oh My Zsh·powerlevel10k·플러그인 2개가 없으면 설치 (헤드리스 서버·컨테이너용 경량 경로)
#   ./install.sh --git-name <이름> --git-email <메일>
#                              git 신원을 ~/.gitconfig.local 에 기록 (DOTFILES_GIT_NAME / DOTFILES_GIT_EMAIL 도 같다).
#                              SSH·자동화처럼 프롬프트가 안 뜨는 설치용. 안 주면: 기존 전역 신원 → 묻기
#
# 이미 있는 실제 파일은 심볼릭 링크로 바꾸기 전에 <file>.bak 으로 옮긴다.
# 머신별·비밀 설정은 *.local 파일에 둔다(이 레포에는 절대 넣지 않는다):
#   ~/.zshrc.local  ~/.zshenv.local  ~/.gitconfig.local
set -euo pipefail
repo="$(cd "$(dirname "$0")" && pwd)"

with_claude_md=0 with_brew=0 with_shell=0 profile=
git_name=${DOTFILES_GIT_NAME:-} git_email=${DOTFILES_GIT_EMAIL:-}
while [ $# -gt 0 ]; do
  case $1 in
    --claude-md) with_claude_md=1 ;;
    --brew) with_brew=1 ;;
    --shell) with_shell=1 ;;
    --git-name) git_name=${2:-}; shift ;;
    --git-name=*) git_name=${1#--git-name=} ;;
    --git-email) git_email=${2:-}; shift ;;
    --git-email=*) git_email=${1#--git-email=} ;;
    --profile) profile=${2:-}; shift ;;
    --profile=*) profile=${1#--profile=} ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
  shift
done

# 프로필: 플래그 → 저장값 → (터미널이면) 묻기. 비대화형에서 모르면 멈춘다.
profile_file="$HOME/.config/dotfiles/profile"
[ -z "$profile" ] && [ -f "$profile_file" ] && profile=$(cat "$profile_file")
if [ -z "$profile" ] && [ -t 0 ]; then
  read -r -p "프로필 (vanilla = 범용만 / personal = 범용 + personal/): " profile
fi
case $profile in
  vanilla|personal) ;;
  "") echo "프로필을 모른다 — install.sh --profile vanilla|personal 로 다시 실행" >&2; exit 2 ;;
  *) echo "알 수 없는 프로필: $profile (vanilla | personal)" >&2; exit 2 ;;
esac

case "$(uname -s)" in
  Darwin) os=darwin ;;
  Linux)  grep -qi microsoft /proc/version 2>/dev/null && os=wsl || os=linux ;;
  *)      os=other ;;
esac

if [ -t 1 ]; then B=$'\e[1m' G=$'\e[32m' Y=$'\e[33m' C=$'\e[36m' D=$'\e[2m' R=$'\e[0m'; else B='' G='' Y='' C='' D='' R=''; fi
echo "${B}${C}▸ dotfiles${R} ${D}os=$os  profile=$profile  repo=${repo/#$HOME/~}${R}"

# personal 레포부터 받는다 — 못 받으면 아무것도 바꾸기 전에 멈춘다. 예전엔 프로필을 저장하고 ~/.gitconfig 를 바꾼 뒤에
# 실패해, 신원 없이 커밋이 전부 막힌 채로 남았다.
personal=${DOTFILES_PERSONAL:-$repo/personal}
if [ "$profile" = personal ] && [ ! -d "$personal" ]; then
  personal_repo=${DOTFILES_PERSONAL_REPO:-$(git -C "$repo" remote get-url origin 2>/dev/null | sed -E 's#(\.git)?$#-personal\1#')}
  echo "  ${C}clone${R} $personal_repo → ${personal/#$HOME/~}"
  # ~/.gitconfig 에는 자격증명 헬퍼가 없을 수 있다(새 PC, 다시 설치) — gh 를 이 레포의 헬퍼로 적어 두면
  # 비공개 레포를 HTTPS 로 받고 뒤의 pull-all 도 된다(SSH 주소에는 영향 없음).
  cred=(); command -v gh >/dev/null && cred=(-c 'credential.https://github.com.helper=!gh auth git-credential')
  git clone -q ${cred[@]+"${cred[@]}"} "$personal_repo" "$personal" || {
    echo "personal 레포를 clone 못 했다 — 바꾼 것은 없다. 본인의 비공개 레포가 있으면 DOTFILES_PERSONAL_REPO=<url> 로, 없으면 --profile vanilla 로 다시 실행" >&2
    exit 1; }
fi
mkdir -p "$(dirname "$profile_file")"
echo "$profile" > "$profile_file"

ours() {  # 이 레포나 personal/ 을 가리키는 링크인가 — 남의 링크(stow, 다른 dotfiles)는 실제 파일처럼 백업한다
  [ -L "$1" ] || return 1
  case $(readlink "$1") in "$repo"/*|"$personal"/*) return 0 ;; esac
  return 1
}
backup() {
  # 이미 있는 .bak 은 덮지 않는다 — 두 번째 설치가 첫 백업(원래 신원이 든 ~/.gitconfig 등)을 지울 수 있다
  local bak="$1.bak"; [ -e "$bak" ] || [ -L "$bak" ] && bak="$1.bak.$(date +%Y%m%d%H%M%S)"
  mv "$1" "$bak"; echo "  ${Y}백업${R} ${bak/#$HOME/~}"
}
link() {  # link <레포 기준 원본 | 절대 경로> <대상>
  local src dst=$2
  case $1 in /*) src=$1 ;; *) src="$repo/$1" ;; esac
  [ -e "$src" ] || { echo "  ${Y}없음${R} $1"; return; }
  mkdir -p "$(dirname "$dst")"
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    echo "  ${D}✓ ${dst/#$HOME/~}${R}"; return
  fi
  if [ -e "$dst" ] && ! ours "$dst"; then
    if [ ! -L "$dst" ] && cmp -s "$src" "$dst" 2>/dev/null; then rm -rf "$dst"; else backup "$dst"; fi
  fi
  ln -sfn "$src" "$dst"
  echo "  ${G}→${R} ${dst/#$HOME/~}"
}

# ---- 모든 OS ----
bin_dir=${BIN_DIR:-$HOME/.local/bin}
for f in "$repo"/bin/*; do
  # 실행 파일만 — bin/__pycache__ 같은 부산물이 PATH 에 링크된 적이 있다
  [ -f "$f" ] && [ -x "$f" ] && link "bin/$(basename "$f")" "$bin_dir/$(basename "$f")"
done
for l in "$bin_dir"/*; do  # 그런 부산물을 가리키던 옛 링크를 걷는다
  [ -L "$l" ] || continue; t=$(readlink "$l")
  [[ $t == "$repo/bin/"* ]] && { [ ! -f "$t" ] || [ ! -x "$t" ]; } && { rm "$l"; echo "  ${Y}제거${R} ${l/#$HOME/~}"; }
done
link zsh/zshrc  ~/.zshrc
link zsh/zshenv ~/.zshenv
if [ "$os" = darwin ] && [ -e "$repo/zsh/p10k.darwin.zsh" ]; then link zsh/p10k.darwin.zsh ~/.p10k.zsh
else link zsh/p10k.zsh ~/.p10k.zsh; fi
# 링크하기 전에 지금 쓰던 전역 git 신원을 기억한다 — ~/.gitconfig 가 .bak 으로 밀리면 신원도 같이 사라진다.
# dotfiles gitconfig 는 신원을 ~/.gitconfig.local(또는 personal 프로필)에서 읽는다. 아래 "git 신원" 에서 옮긴다.
old_git_name='' old_git_email=''
gitconfig_mark='# dotfiles 의 install.sh 가 만들었다.'
for f in ~/.gitconfig ~/.gitconfig.bak; do
  if [ ! -f "$f" ] || ours "$f"; then continue; fi
  # 이 설치가 만든 파일이면 include 를 따라가지 않는다 — personal 신원이 vanilla 로 바꿀 때 딸려 온다
  inc=--includes; grep -qF "$gitconfig_mark" "$f" && inc=--no-includes
  [ -n "$old_git_name" ] || old_git_name=$(git config --file "$f" $inc user.name 2>/dev/null || true)
  [ -n "$old_git_email" ] || old_git_email=$(git config --file "$f" $inc user.email 2>/dev/null || true)
done
# ~/.gitconfig 는 링크가 아니라 레포 것을 include 하는 실제 파일이다 — 링크면 `git config --global user.email …` 이
# 이 공개 레포의 추적 파일에 메일을 적는다.
include_line="path = $repo/git/gitconfig"
if [ ! -L ~/.gitconfig ] && grep -qxF "	$include_line" ~/.gitconfig 2>/dev/null; then echo "  ${D}✓ ~/.gitconfig${R}"
elif [ ! -L ~/.gitconfig ] && grep -qF "$gitconfig_mark" ~/.gitconfig 2>/dev/null; then
  # 레포를 옮겼다 — 경로만 고친다. git config --global 로 적은 값은 그대로 둔다
  LINE="	$include_line" awk '!d && /^\tpath = .*\/git\/gitconfig$/ {print ENVIRON["LINE"]; d = 1; next} {print}' ~/.gitconfig > ~/.gitconfig.new \
    && mv ~/.gitconfig.new ~/.gitconfig
  echo "  ${G}→${R} ~/.gitconfig (include 경로를 고침)"
else
  if ours ~/.gitconfig; then rm ~/.gitconfig; elif [ -e ~/.gitconfig ]; then backup ~/.gitconfig; else rm -f ~/.gitconfig; fi
  printf '%s 이 PC 만의 설정은 아래에 적거나 git config --global 로.\n[include]\n\t%s\n' "$gitconfig_mark" "$include_line" > ~/.gitconfig
  echo "  ${G}→${R} ~/.gitconfig (include git/gitconfig)"
fi
link git/hooks         ~/.config/git/hooks
link git/ignore        ~/.config/git/ignore
link vim/vimrc  ~/.vimrc
# npm login 은 ~/.npmrc 에 토큰을 적는다 — 링크면 이 공개 레포의 추적 파일에 들어간다. 없을 때만 복사하고, 옛 링크는 실물로 바꾼다.
npmrc=$(readlink ~/.npmrc 2>/dev/null || true)  # 옮기기 전 자리의 dotfiles 를 가리켜도 옛 링크다
if [[ $npmrc == */npm/npmrc ]] && { [ ! -e ~/.npmrc ] || [ -f "${npmrc%/npm/npmrc}/install.sh" ]; }; then
  rm ~/.npmrc; cp "$repo/npm/npmrc" ~/.npmrc; chmod 600 ~/.npmrc; echo "  ${G}→${R} ~/.npmrc (링크 → 복사)"
elif [ ! -e ~/.npmrc ] && [ ! -L ~/.npmrc ]; then
  cp "$repo/npm/npmrc" ~/.npmrc; chmod 600 ~/.npmrc; echo "  ${G}→${R} ~/.npmrc"
fi

# Claude Code 상태 줄 — settings.json 의 statusLine 키만 건드린다.
link claude/hud/statusline.sh ~/.claude/hud/statusline.sh
# personal 은 내 PC 라 전역 CLAUDE.md 도 늘 링크한다 — 옵션을 빠뜨린 PC 하나가 옛 규칙으로 돈 적이 있다
if [ "$with_claude_md" = 1 ] || [ "$profile" = personal ]; then link claude/CLAUDE.md ~/.claude/CLAUDE.md; fi

# Claude Code 가드 훅 + 에이전트 — 가드는 --dangerously-skip-permissions 에서도 비밀값 열람과
# 되돌릴 수 없는 명령을 막는다. settings.json 에는 statusLine, PreToolUse 항목, permissions.deny 만 병합한다.
link claude/hooks/guard.py ~/.claude/hooks/guard.py
if command -v python3 >/dev/null; then
  python3 "$repo/claude/merge_settings.py" "$HOME/.claude/settings.json" --statusline \
    || echo "  ${Y}참고${R} Claude Code 설정에 가드 훅을 못 넣었다 — 위 메시지를 보고 고친 뒤 install.sh 를 다시"
fi

# Orca 에이전트 스킬(orca-cli, orchestration, computer-use)을 ~/.agents/skills 에 깔고 Claude Code 에 링크한다.
# CLI 는 리눅스에서 `orca-ide`(/usr/bin/orca 는 GNOME 화면 낭독기), macOS 에서 `orca`
# (Orca → Settings → General → Orca CLI 에서 등록). 다시 돌려도 안전: 그대로인 사본은 "No change" 로 나온다.
orca_cli=orca-ide; [ "$os" = darwin ] && orca_cli=orca
if [ -z "${INSTALL_SKIP_SERVICES:-}" ] && command -v $orca_cli >/dev/null; then
  $orca_cli skills install --skill orca-cli --skill orchestration --skill computer-use --agent claude 2>&1 \
    | sed "s/^/  ${D}orca 스킬${R} /" || echo "  ${Y}참고${R} Orca 스킬 설치 실패 — 나중에 install.sh 를 다시"
fi

# 이 레포의 스킬(claude/skills/<이름>/SKILL.md) — 실물은 ~/.agents/skills 에 링크하고(Codex·Gemini 등 Agent Skills 표준 도구가 읽는 자리),
# Claude Code 는 ~/.claude/skills 에서 같은 폴더를 본다. Orca 스킬과 같은 배치다.
for d in "$repo"/claude/skills/*/; do
  [ -f "$d/SKILL.md" ] || continue
  n=$(basename "$d")
  link "claude/skills/$n" "$HOME/.agents/skills/$n"
  link "claude/skills/$n" "$HOME/.claude/skills/$n"
  # Antigravity(Gemini) CLI 는 ~/.gemini/config/skills 만 읽는다 — 쓰는 머신에서만 같은 폴더를 건다.
  [ -d "$HOME/.gemini" ] && link "claude/skills/$n" "$HOME/.gemini/config/skills/$n"
done

# 외부 스킬 — 한국어 윤문(epoko77-ai/im-not-ai, MIT). readme-update 가 한국어 README 를 다듬을 때 쓴다.
# 판을 고정한다(커밋 sha) — 남의 레포 머리가 바뀌어도 이 머신에 깔리는 코드는 읽고 고른 그 판이다. 올릴 때는 sha 를 바꾸는 PR 로.
im_not_ai_sha=e9793d75a584169108906ee5f7332b27898efef4  # 40자 전체 — 짧은 sha 는 같은 이름의 태그가 먼저 잡힌다
im_not_ai_dir="$HOME/.local/share/agent-skills/im-not-ai"
if [ -z "${INSTALL_SKIP_SERVICES:-}" ] && command -v git >/dev/null; then
  { [ -d "$im_not_ai_dir/.git" ] || git clone -q https://github.com/epoko77-ai/im-not-ai "$im_not_ai_dir"; } \
    && { git -C "$im_not_ai_dir" cat-file -e "$im_not_ai_sha^{commit}" 2>/dev/null || git -C "$im_not_ai_dir" fetch -q origin 2>/dev/null; }; git -C "$im_not_ai_dir" checkout -q "$im_not_ai_sha" 2>/dev/null \
    && (cd "$im_not_ai_dir" && ./install.sh --claude-only >/dev/null 2>&1) \
    && echo "  ${G}→${R} humanize-korean @ ${im_not_ai_sha:0:7}" || echo "  ${Y}참고${R} humanize-korean 설치 실패 — 나중에 install.sh 를 다시"
  # Claude 밖의 에이전트(Codex·Antigravity 등)는 upstream 의 범용 번들을 쓴다 — 같은 진단·윤문·마무리 역할 파일과
  # 같은 스크립트·게이트로 light·standard·heavy 를 다 돈다(하위 에이전트가 없으면 역할을 순서대로 직접 실행).
  hk="$im_not_ai_dir/codex/skills/humanize-korean"
  if [ -f "$hk/SKILL.md" ]; then
    link "$hk" "$HOME/.agents/skills/humanize-korean"
    [ -d "$HOME/.gemini" ] && link "$hk" "$HOME/.gemini/config/skills/humanize-korean"
  fi
fi

# ---- macOS ----
if [ "$os" = darwin ]; then
  link macos/karabiner.json          ~/.config/karabiner/karabiner.json
  link macos/vscode/settings.json    "$HOME/Library/Application Support/Code/User/settings.json"
  if [ $with_brew = 1 ] && command -v brew >/dev/null; then
    # 하나라도 실패하면(App Store 로그인 안 함 등) 1 로 끝난다 — 나머지 설치는 계속한다
    brew bundle --file "$repo/macos/Brewfile" || echo "  ${Y}참고${R} brew bundle 에서 실패한 항목이 있다 — 위 출력을 보고 다시: brew bundle --file $repo/macos/Brewfile"
  fi
fi

# ---- Linux: Google Drive 마운트 (사용자 서비스. gdrive 리모트가 생긴 뒤에만 켠다) ----
if [ "$os" = linux ] && [ -z "${INSTALL_SKIP_SERVICES:-}" ] && command -v systemctl >/dev/null; then
  link linux/systemd/rclone-gdrive.service ~/.config/systemd/user/rclone-gdrive.service
  # 사용자 버스가 없으면(컨테이너·su) 실패한다 — 여기서 멈추면 아래 personal 링크와 git 신원이 빠진다
  if ! systemctl --user daemon-reload 2>/dev/null; then
    echo "  ${Y}참고${R} systemd 사용자 세션이 없다 — 로그인한 세션에서 install.sh 를 다시 실행"
  elif command -v rclone >/dev/null && rclone listremotes 2>/dev/null | grep -qx 'gdrive:'; then
    systemctl --user enable --now rclone-gdrive.service >/dev/null 2>&1 && echo "  ${G}→${R} rclone-gdrive.service (~/gdrive)"
  else
    echo "  ${Y}참고${R} gdrive 리모트가 아직 없다 — setup/MANUAL.md §3 을 한 뒤 install.sh 를 다시 실행"
  fi
fi

# ---- Linux 데스크톱 (WSL 은 윈도우 쪽 VS Code 를 쓴다) ----
if [ "$os" = linux ] && command -v code >/dev/null; then
  link macos/vscode/settings.json ~/.config/Code/User/settings.json
fi

# ---- 프로필 ----
# personal: 범용 위에 personal/(별도 비공개 레포) 의 값을 얹는다. vanilla: personal 을 가리키는 링크를 걷어낸다.
personal_links=(
  "$personal/git/gitconfig:$HOME/.config/git/profile.gitconfig"
  "$personal/git/allowed-emails:$HOME/.config/git/allowed-emails"
  "$personal/git/blocked-domains:$HOME/.config/git/blocked-domains"
  "$personal/claude/CLAUDE.md:$HOME/.claude/CLAUDE.personal.md"
)
[ -f "$personal/ssh/config" ] && personal_links+=("$personal/ssh/config:$HOME/.ssh/config.d/dotfiles-personal.conf")
for f in "$personal"/claude/agents/*.md; do
  [ -e "$f" ] && personal_links+=("$f:$HOME/.claude/agents/$(basename "$f")")
done
for pair in "${personal_links[@]}"; do
  src=${pair%%:*} dst=${pair#*:}
  if [ "$profile" = personal ]; then
    link "$src" "$dst"
  fi
done
if [ "$profile" = vanilla ]; then
  # personal 링크, 그리고 프로필 도입 전 옛 위치(git/allowed-emails, claude/agents)를 가리키는 끊긴 링크
  for dst in ~/.config/git/profile.gitconfig ~/.config/git/allowed-emails ~/.config/git/blocked-domains \
             ~/.claude/CLAUDE.personal.md ~/.claude/agents/*.md ~/.ssh/config.d/dotfiles-personal.conf; do
    [ -L "$dst" ] || continue
    t=$(readlink "$dst")
    if [[ $t == "$personal/"* || $t == "$repo/personal/"* ]] || { [[ $t == "$repo/"* ]] && [ ! -e "$dst" ]; }; then
      rm "$dst"; echo "  ${Y}제거${R} ${dst/#$HOME/~} (personal)"
    fi
  done
fi
# ssh: 공유 호스트 목록은 ~/.ssh/config.d/*.conf 로 링크하고 ~/.ssh/config 맨 끝에서 Include 한다.
# 맨 끝(Match all 아래)이라 이 PC 의 ~/.ssh/config 값이 먼저 잡힌다 — ssh 는 처음 얻은 값을 쓴다.
# 처음엔 맨 위에 넣었는데, 그러면 PC 마다 다르게 둔 HostName(예: .local 이 안 풀리는 PC 의 IP)을 덮었다.
if compgen -G "$HOME/.ssh/config.d/*.conf" >/dev/null; then
  chmod 700 ~/.ssh ~/.ssh/config.d 2>/dev/null || true
  touch ~/.ssh/config
  want=$(awk 'NR==1 && $0=="Include config.d/*.conf" {skip=1; next} skip && $0=="" {skip=0; next} {skip=0; print}' ~/.ssh/config \
         | awk '{a[NR]=$0} END {n=NR; while (n>0 && a[n]=="") n--; for (i=1;i<=n;i++) print a[i]}' \
         | sed '/^Match all$/{N; /\nInclude config\.d\/\*\.conf$/d;}')
  want=$(printf '%s\n\nMatch all\nInclude config.d/*.conf' "$want" | sed '1{/^$/d;}')
  if [ "$want" != "$(cat ~/.ssh/config)" ]; then
    cp -p ~/.ssh/config ~/.ssh/config.bak-dotfiles
    printf '%s\n' "$want" > ~/.ssh/config.new && chmod 600 ~/.ssh/config.new && mv ~/.ssh/config.new ~/.ssh/config
    echo "  ${G}→${R} ~/.ssh/config: 맨 끝에 Include config.d/*.conf (이전 것은 ~/.ssh/config.bak-dotfiles)"
  fi
fi
# ---- git 신원 ----
# 순서: --git-name/--git-email(또는 DOTFILES_GIT_*) → (vanilla) 설치 전 전역 신원 → (터미널이면) 묻기 → 안내.
# 명시한 값은 어느 프로필이든 ~/.gitconfig.local 에 쓴다. 옮기기·묻기는 vanilla 만 — personal 은 프로필 파일이 신원이다.
set_local_identity() {  # set_local_identity <이름> <메일> <출처>
  [ -n "$1" ] && git config --file ~/.gitconfig.local user.name "$1"
  [ -n "$2" ] && git config --file ~/.gitconfig.local user.email "$2"
  echo "  ${G}→${R} ~/.gitconfig.local user.name/email ($3)"
}
if [ -n "$git_name$git_email" ]; then
  set_local_identity "$git_name" "$git_email" "옵션"
fi
if [ "$profile" = vanilla ] && [ -z "$(git config --global --includes user.email 2>/dev/null)" ]; then
  if [ -n "$old_git_email" ]; then
    set_local_identity "$old_git_name" "$old_git_email" "설치 전 ~/.gitconfig 에서 옮김"
  elif [ -t 0 ]; then
    read -r -p "git 이름: " gname; read -r -p "git 메일: " gmail
    set_local_identity "$gname" "$gmail" "입력"
  else
    echo "  ${Y}참고${R} git 신원이 없다 — install.sh --git-name <이름> --git-email <메일> 로 다시 실행"
  fi
fi

# ---- 셸 (--shell): zsh 설정만 링크하고 바이너리·프레임워크가 없으면 프롬프트가 안 뜬다 ----
# setup/<os>.sh 는 앱·패키지까지 깔아 무겁다. 여기는 zshrc 가 기대하는 것만: zsh, Oh My Zsh, p10k, 플러그인 2개.
shell_missing() {
  ! command -v zsh >/dev/null || [ ! -f ~/.oh-my-zsh/oh-my-zsh.sh ] || [ ! -d ~/.oh-my-zsh/custom/themes/powerlevel10k ] \
    || [ ! -d ~/.oh-my-zsh/custom/plugins/zsh-autosuggestions ] || [ ! -d ~/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting ]
}
if [ "$with_shell" = 0 ] && [ -t 0 ] && [ -t 1 ] && shell_missing; then
  read -r -p "zsh 프롬프트에 필요한 것(zsh·Oh My Zsh·p10k)이 빠졌다. 지금 설치할까? [y/N] " a
  case $a in y|Y|yes) with_shell=1 ;; esac
fi
if [ "$with_shell" = 1 ]; then
  if ! command -v zsh >/dev/null && [ -z "${INSTALL_SKIP_SERVICES:-}" ]; then
    sudo_=(); [ "$(id -u)" = 0 ] || sudo_=(sudo -n)
    if command -v apt-get >/dev/null; then "${sudo_[@]}" apt-get install -y -qq zsh >/dev/null 2>&1
    elif command -v dnf >/dev/null; then "${sudo_[@]}" dnf install -y -q zsh >/dev/null 2>&1
    elif command -v apk >/dev/null; then "${sudo_[@]}" apk add -q zsh >/dev/null 2>&1
    elif command -v brew >/dev/null; then brew install -q zsh >/dev/null 2>&1
    fi || true
    command -v zsh >/dev/null && echo "  ${G}→${R} zsh" \
      || echo "  ${Y}참고${R} zsh 를 못 깔았다(sudo 비밀번호?) — sudo apt-get install -y zsh 를 직접"
  fi
  gh_base=${DOTFILES_SHELL_GIT_BASE:-https://github.com}  # 테스트·미러용
  zc=~/.oh-my-zsh/custom
  for pair in "ohmyzsh/ohmyzsh:$HOME/.oh-my-zsh" \
              "romkatv/powerlevel10k:$zc/themes/powerlevel10k" \
              "zsh-users/zsh-autosuggestions:$zc/plugins/zsh-autosuggestions" \
              "zsh-users/zsh-syntax-highlighting:$zc/plugins/zsh-syntax-highlighting"; do
    src=${pair%%:*} dst=${pair#*:}
    # Oh My Zsh 받기가 한 번 실패하면 테마·플러그인만 든 ~/.oh-my-zsh 가 남아, 다시 돌려도 있는 것으로 봤다
    if [ "$dst" = "$HOME/.oh-my-zsh" ] && [ -d "$dst" ] && [ ! -f "$dst/oh-my-zsh.sh" ]; then
      bak="$dst.bak.$(date +%Y%m%d%H%M%S)"; mv "$dst" "$bak"; echo "  ${Y}백업${R} ${bak/#$HOME/~} (Oh My Zsh 본체가 없다)"
    fi
    [ -d "$dst" ] && { echo "  ${D}✓ ${dst/#$HOME/~}${R}"; continue; }
    # Oh My Zsh 공식 설치 스크립트는 ~/.zshrc 를 템플릿으로 바꾸려 든다 — clone 만 하면 링크한 zshrc 가 그대로다
    if git clone -q --depth=1 "$gh_base/$src" "$dst" 2>/dev/null; then echo "  ${G}→${R} ${dst/#$HOME/~}"
    else
      echo "  ${Y}참고${R} $src 를 못 받았다 — 네트워크를 확인하고 install.sh --shell 을 다시"
      [ "$dst" != "$HOME/.oh-my-zsh" ] || break
    fi
  done
  if command -v zsh >/dev/null && [ "$(basename "${SHELL:-}")" != zsh ]; then
    echo "  ${Y}참고${R} 로그인 셸이 zsh 가 아니다 — chsh -s \"\$(command -v zsh)\""
  fi
fi

# ---- 점검 ----
echo
shell_missing && echo "  ${Y}참고${R} zsh·Oh My Zsh·powerlevel10k 중 빠진 게 있다 — install.sh --shell (가볍게) 또는 setup/<os>.sh (전체)"
command -v git-lfs >/dev/null || echo "  ${Y}참고${R} git-lfs 가 없다 — gitconfig 의 LFS 필터 때문에 LFS 를 쓰는 레포에서 git add 가 실패한다"
command -v python3 >/dev/null || echo "  ${Y}참고${R} python3 가 없다 — Claude Code 가드와 커밋 메시지 검사가 꺼져 있다. 깔고 install.sh 를 다시"
for c in jq node; do command -v $c >/dev/null || echo "  ${Y}참고${R} 상태 줄에 $c 가 필요하다"; done
for f in ~/.zshrc.bak ~/.gitconfig.bak; do
  [ -e "$f" ] && echo "  ${Y}참고${R} ${f/#$HOME/~} 를 확인 — 머신별·비밀 설정은 ${f%.bak}.local 로 옮길 것"
done
echo "  ${G}완료${R} — 새 셸을 연다 (exec zsh)"
