export TER_VERSION="1.5"

# Ensure user-local CLI shims (swapacc, airlink, opencode) are on PATH.
case ":${PATH:-}:" in
    *":$HOME/.local/bin:"*) ;;
    *) export PATH="$HOME/.local/bin:${PATH:-/usr/bin:/bin}" ;;
esac

# Shell Identity
[ -n "${ZSH_VERSION:-}" ] && export CURRENT_SHELL="zsh"
[ -n "${BASH_VERSION:-}" ] && export CURRENT_SHELL="bash"

# Per-device identity and hosts. Parsed as data, never executed as shell code.
_ter_load_profile() {
    local profile="$HOME/.config/ter/profile.conf" key value
    MY_NAME=""
    TNL_REMOTE=""
    TER_REMOTE_HOSTS=""
    TER_PROTECTED_APPS=""
    TER_SUG_REPO=""
    if [ -f "$profile" ]; then
        while IFS='=' read -r key value || [ -n "$key" ]; do
            value="${value%\"}"
            value="${value#\"}"
            case "$key" in
                MY_NAME) MY_NAME="$value" ;;
                TER_REMOTE) TNL_REMOTE="$value" ;;
                TER_REMOTE_HOSTS) TER_REMOTE_HOSTS="$value" ;;
                TER_PROTECTED_APPS) TER_PROTECTED_APPS="$value" ;;
                TER_SUG_REPO) TER_SUG_REPO="$value" ;;
            esac
        done < "$profile"
    fi
    export MY_NAME TNL_REMOTE TER_REMOTE_HOSTS TER_PROTECTED_APPS TER_SUG_REPO
}
_ter_load_profile

# Termux DNS resolver + Google API hosts healing (and the stale-IP refresh) lives
# in core/net_heal.sh, which the loader sources right after this module and which
# install.sh / extras/install-ai-agents.sh source directly.

# Let TER's tab-title logic (tab_title.sh) control the terminal/session name.
# These CLIs would otherwise overwrite it while running. codex has no env var —
# disable via `[tui] terminal_title = []` in ~/.codex/config.toml.
export OPENCODE_DISABLE_TERMINAL_TITLE=1
export CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1

# Parse startup preferences as data, never as shell code. Keeping this in the
# early core layer lets later startup modules reuse one fast, validated read.
_ter_load_startup_config() {
    local startup_file="$HOME/.config/ter/startup.conf"
    local key value extra
    TMUX_AUTOSTART=false
    WELCOME_DASHBOARD=true
    OPTIMIZE_STATUS=false
    [ -f "$startup_file" ] || return 0
    while IFS='=' read -r key value extra || [ -n "$key" ]; do
        [ -z "${extra:-}" ] || continue
        case "$key:$value" in
            TMUX_AUTOSTART:true|TMUX_AUTOSTART:false) TMUX_AUTOSTART="$value" ;;
            WELCOME_DASHBOARD:true|WELCOME_DASHBOARD:false) WELCOME_DASHBOARD="$value" ;;
            OPTIMIZE_STATUS:true|OPTIMIZE_STATUS:false) OPTIMIZE_STATUS="$value" ;;
        esac
    done < "$startup_file"
    export TMUX_AUTOSTART WELCOME_DASHBOARD OPTIMIZE_STATUS
}
_ter_load_startup_config

# Run a TER Python tool: deployed copy first, then the source checkout.
_ter_py() {
    local name="$1" script="$HOME/.shell.d/user/$1"
    shift
    [ -f "$script" ] || script="${TER_REPO_DIR:-$HOME/ter}/user/$name"
    if [ ! -f "$script" ]; then
        echo "ter: tool not found: $name" >&2
        return 1
    fi
    python3 "$script" "$@"
}

# Secrets — load env vars from ~/.config/ter/secrets.env if present.
# Template lives at ~/ter/secrets.template (copy + fill, never commit values).
if [ -f "$HOME/.config/ter/secrets.env" ]; then
    set -a
    . "$HOME/.config/ter/secrets.env"
    set +a
fi
