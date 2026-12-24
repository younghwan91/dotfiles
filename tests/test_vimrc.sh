#!/usr/bin/env bash
# 새 PC 에서 vim 을 처음 열면 Vundle 을 받고 PluginInstall 을 인자 없이 부르는지, LANG 을 바꾸지 않는지 (임시 HOME, 네트워크 없음)
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
command -v vim >/dev/null || { echo "FAIL vim 이 없다"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T" OUT="$T/out" LANG=C.UTF-8; mkdir "$T/bin"
# git clone 대신 진짜 Vundle 과 같은 모양의 명령만 정의한 가짜를 놓는다
cat > "$T/bin/git" <<'S'
#!/bin/sh
d="$HOME/.vim/bundle/Vundle.vim/autoload"; mkdir -p "$d"
cat > "$d/vundle.vim" <<'V'
func! vundle#begin(...)
  com! -nargs=+ -bar Plugin let g:n = get(g:, 'n', 0) + 1
  com! -nargs=* -bang PluginInstall call writefile(['install[' . <q-args> . '] LANG=' . $LANG], $OUT)
endf
func! vundle#end(...)
endf
V
S
chmod +x "$T/bin/git"
PATH="$T/bin:$PATH" timeout 20 vim -T dumb -u "$REPO/vim/vimrc" -c 'autocmd VimEnter * qa!' </dev/null >/dev/null 2>&1
got=$(cat "$OUT" 2>/dev/null)
[ "$got" = 'install[] LANG=C.UTF-8' ] || { echo "FAIL first launch: '$got'"; exit 1; }
echo "test_vimrc: ok"
