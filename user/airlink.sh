# ── AirLink: Universal Cross-Device Auth Bridge & URL Toolkit ──
# Bridges CLI sessions across devices (Termux, remote VM, other phone),
# serves an ephemeral mobile auth gateway, heals soft-wrapped URLs, and
# extracts authorization codes seamlessly.

airlink() {
    _ter_py airlink.py "$@"
}

# Standalone Link Healer
url-heal() {
    _ter_py airlink.py heal "$@"
}

# Standalone Terminal QR Generator
qr() {
    _ter_py airlink.py qr "$@"
}

# Standalone Auth Code Extractor
auth-code() {
    _ter_py airlink.py code "$@"
}

# Shell completions for Bash & Zsh
if [ -n "${BASH_VERSION:-}" ]; then
    _ter_airlink_completions() {
        local cur prev
        cur="${COMP_WORDS[COMP_CWORD]}"
        prev="${COMP_WORDS[COMP_CWORD-1]}"
        local nodes="${TER_REMOTE_HOSTS:-${TNL_REMOTE:-}}"
        if [ -f "$HOME/.ssh/config" ]; then
            nodes=$(grep -E '^Host ' "$HOME/.ssh/config" | grep -v '\*' | awk '{$1=""; print $0}')
        fi
        local common_cmds="agy codex claude opencode gh tailscale jupyter gcloud catch code login reauth"
        local flags="--qr --open --clip --local --relay --no-save --no-launch --reauth --login -h --help"
        if [ "$COMP_CWORD" -eq 1 ]; then
            COMPREPLY=($(compgen -W "$nodes $common_cmds $flags" -- "$cur"))
        elif [ "$COMP_CWORD" -eq 2 ]; then
            COMPREPLY=($(compgen -W "$common_cmds $flags" -- "$cur"))
        fi
    }
    complete -F _ter_airlink_completions airlink 2>/dev/null || true
elif [ -n "${ZSH_VERSION:-}" ]; then
    _ter_zsh_airlink() {
        local -a nodes common_cmds
        if [ -f "$HOME/.ssh/config" ]; then
            nodes=($(grep -E '^Host ' "$HOME/.ssh/config" | grep -v '\*' | awk '{$1=""; print $0}'))
        fi
        common_cmds=(
            'agy:Antigravity CLI'
            'codex:OpenAI Codex CLI'
            'claude:Claude Code CLI'
            'opencode:OpenCode CLI'
            'gh:GitHub CLI'
            'catch:Catch 127.0.0.1 redirect on Phone B'
            'tailscale:Tailscale VPN'
            'jupyter:Jupyter Notebook server'
            'gcloud:Google Cloud SDK'
        )
        if (( CURRENT == 2 )); then
            _describe 'node or command' nodes -- common_cmds
        fi
    }
    if type compdef >/dev/null 2>&1; then
        compdef _ter_zsh_airlink airlink 2>/dev/null || true
    fi
fi
