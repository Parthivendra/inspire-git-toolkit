#!/usr/bin/env bash
set -e

# ================================================
# Inspire Git Toolkit - Installer
# Supports Bash and zsh users on macOS and Linux
# ================================================

VERSION="3.3.2"
URL="https://raw.githubusercontent.com/parthivendra/inspire-git-toolkit/main/inspire-git-toolkit.sh"
DEST="$HOME/.local/share/inspire-git-toolkit.sh"
SOURCE_LINE="source \"$DEST\""
ZSH_START='# >>> inspire-git-toolkit >>>'
ZSH_END='# <<< inspire-git-toolkit <<<'

CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
RESET='\033[0m'

case "${SHELL##*/}" in
    zsh) SHELL_KIND=zsh; SHELL_RC="$HOME/.zshrc" ;;
    *)   SHELL_KIND=bash; SHELL_RC="$HOME/.bashrc" ;;
esac

remove_zsh_block() {
    [ -f "$SHELL_RC" ] || return 0
    awk -v start="$ZSH_START" -v end="$ZSH_END" '
        $0 == start { skip=1; next }
        $0 == end { skip=0; next }
        !skip { print }
    ' "$SHELL_RC" > "${SHELL_RC}.tmp"
    mv "${SHELL_RC}.tmp" "$SHELL_RC"
}

if [[ "$1" == "--uninstall" ]]; then
    echo -e "${RED}Uninstalling Inspire Git Toolkit...${RESET}"
    rm -f "$DEST"
    if [[ "$SHELL_KIND" == zsh ]]; then
        remove_zsh_block
    elif [[ -f "$SHELL_RC" ]]; then
        grep -Fxv "$SOURCE_LINE" "$SHELL_RC" > "${SHELL_RC}.tmp" || true
        mv "${SHELL_RC}.tmp" "$SHELL_RC"
    fi
    echo -e "${GREEN}Uninstalled. Reload $SHELL_RC to finish.${RESET}"
    exit 0
fi

echo -e "${CYAN}Inspire Git Toolkit v${VERSION}${RESET}"
command -v curl >/dev/null 2>&1 || { echo -e "${RED}curl is required.${RESET}"; exit 1; }

if [[ "$SHELL_KIND" == zsh ]]; then
    BASH_BIN=""
    for candidate in /opt/homebrew/bin/bash /usr/local/bin/bash; do
        if [[ -x "$candidate" ]] && "$candidate" -c '(( BASH_VERSINFO[0] >= 4 ))'; then
            BASH_BIN="$candidate"
            break
        fi
    done
    if [[ -z "$BASH_BIN" ]]; then
        BASH_BIN="$(command -v bash || true)"
    fi
    if [[ -z "$BASH_BIN" ]] || ! "$BASH_BIN" -c '(( BASH_VERSINFO[0] >= 4 ))'; then
        echo -e "${YELLOW}This toolkit requires Bash 4 or newer. On macOS, install it with:${RESET}"
        echo "  brew install bash"
        echo "Then run this installer again."
        exit 1
    fi
fi

mkdir -p "$(dirname "$DEST")"
curl -fsSL "$URL" -o "$DEST"
chmod +x "$DEST"

if [[ "$SHELL_KIND" == zsh ]]; then
    remove_zsh_block
    cat >> "$SHELL_RC" <<EOF
$ZSH_START
_inspire_git_toolkit() {
    "$BASH_BIN" -c 'source "\$1"; shift; "\$@"' _ "$DEST" "\$@"
}
gs()  { _inspire_git_toolkit gs "\$@"; }
gf()  { _inspire_git_toolkit gf "\$@"; }
gq()  { _inspire_git_toolkit gq "\$@"; }
gp()  { _inspire_git_toolkit gp "\$@"; }
gc()  { _inspire_git_toolkit gc "\$@"; }
gqa() { _inspire_git_toolkit gqa "\$@"; }
gl()  { _inspire_git_toolkit gl "\$@"; }
gi()  { _inspire_git_toolkit gi "\$@"; }
igt() { _inspire_git_toolkit igt "\$@"; }
$ZSH_END
EOF
else
    touch "$SHELL_RC"
    if ! grep -Fxq "$SOURCE_LINE" "$SHELL_RC"; then
        printf '\n%s\n' "$SOURCE_LINE" >> "$SHELL_RC"
    fi
fi

echo -e "${GREEN}Installation complete.${RESET}"
echo "Reload your shell with: source $SHELL_RC"
echo "Try: gs, gf, gq, gqa -n, gl"
