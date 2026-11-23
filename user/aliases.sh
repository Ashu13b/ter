# ── Listing ──
alias ls='ls --color=auto --group-directories-first'; alias ll='ls -lah'

# ── Navigation ──
cd() {
    if [ "$1" = "ws" ]; then
        builtin cd /storage/emulated/0/workspace
    elif [ "$1" = "dl" ]; then
        builtin cd /storage/emulated/0/Download
    else
        builtin cd "$@"
    fi
}
alias ..='cd ..'; alias ...='cd ../..'

# ── Package Management ──
unalias up 2>/dev/null
up() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        echo "Usage: up  Update the package index and upgrade all packages"
        return 0
    fi
    pkg update && pkg upgrade -y
}
alias re='unset TER_LOADED_PID; [ -n "$ZSH_VERSION" ] && source ~/.zshrc || source ~/.bashrc'

# ── Utility ──
alias cls='clear'
alias path='echo -e ${PATH//:/\\n}'

# ── Network Utilities ──
get_lan_ip() {
    python3 -c "import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect(('8.8.8.8', 80)); print(s.getsockname()[0]); s.close()" 2>/dev/null || echo "127.0.0.1"
}

# (NEXUS commands like watch/portal are provided by ~/.shell.d/apps/nexus/aliases.sh)

# ── Fix/Kill ──
unalias fix-termux 2>/dev/null
fix-termux() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        echo "Usage: fix-termux  Reload Termux settings and reset the terminal"
        return 0
    fi
    termux-reload-settings && reset
}
# unstuck: clear leaked xterm mouse-tracking after a dead SSH/tailscale/vim
# session leaves Termux echoing `65;39;38M`-style garbage on every touch.
alias unstuck='printf "\e[?1000l\e[?1002l\e[?1003l\e[?1006l"'

# ── Per-Device Aliases ──
# Personal shortcuts live outside the repo and survive reinstalls.
if [ -f "$HOME/.config/ter/aliases.local.sh" ]; then
    source "$HOME/.config/ter/aliases.local.sh"
fi
