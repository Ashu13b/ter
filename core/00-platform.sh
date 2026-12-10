# ── Platform Adapter (Termux / Native Terminal / Linux) ──
# Detects the runtime once at shell startup with zero external commands.
# Shared detection rules with nexus-1:
#   termux : $PREFIX under /data/data/com.termux OR /data/data/com.termux exists
#   nt     : /opt/native-terminal exists OR any NT_* env var is set
#   linux  : fallback for plain Linux / VM
# Override via TER_PLATFORM=termux|nt|linux (used by tests).

_ter_has_nt_env() {
    if [ -n "${ZSH_VERSION:-}" ]; then
        eval 'local -a _nt_vars; _nt_vars=(${(k)parameters[(I)NT_*]}); [ ${#_nt_vars[@]} -gt 0 ]'
    elif [ -n "${BASH_VERSION:-}" ]; then
        eval 'local _nt_vars="${!NT_@}"; [ -n "$_nt_vars" ]'
    else
        [ -n "${NT_SESSION:-}${NT_HOST:-}${NT_GUEST:-}${NT_API_PORT:-}${NT_API_URL:-}" ]
    fi
}

_ter_detect_platform() {
    case "${TER_PLATFORM:-}" in
        termux|nt|linux)
            export TER_PLATFORM
            return 0
            ;;
    esac
    case "${PREFIX:-}" in
        /data/data/com.termux*)
            TER_PLATFORM="termux"
            ;;
        *)
            if [ -d "/data/data/com.termux" ]; then
                TER_PLATFORM="termux"
            elif [ -d "/opt/native-terminal" ] || _ter_has_nt_env; then
                TER_PLATFORM="nt"
            else
                TER_PLATFORM="linux"
            fi
            ;;
    esac
    export TER_PLATFORM
}
_ter_detect_platform

_ter_is_termux() { [ "${TER_PLATFORM:-}" = "termux" ]; }
_ter_is_nt()     { [ "${TER_PLATFORM:-}" = "nt" ]; }
_ter_is_linux()  { [ "${TER_PLATFORM:-}" = "linux" ]; }
_ter_has_android_tools() { command -v adb >/dev/null 2>&1; }

_ter_prefix() {
    if _ter_is_termux; then
        printf '%s\n' "${PREFIX:-/data/data/com.termux/files/usr}"
    else
        printf '%s\n' "${PREFIX:-/usr}"
    fi
}

_ter_motd_path() {
    if _ter_is_termux; then
        printf '%s/etc/motd\n' "$(_ter_prefix)"
    else
        printf '%s/.config/ter/motd\n' "$HOME"
    fi
}

_ter_workspace_dir() {
    case "${TER_PLATFORM:-linux}" in
        termux) printf '%s\n' "/storage/emulated/0/workspace" ;;
        nt)     printf '%s\n' "/workspace" ;;
        *)      printf '%s\n' "${TER_WORKSPACE_DIR:-$HOME/workspace}" ;;
    esac
}

_ter_download_dir() {
    case "${TER_PLATFORM:-linux}" in
        termux) printf '%s\n' "/storage/emulated/0/Download" ;;
        nt)
            if [ -d "/workspace/Download" ]; then
                printf '%s\n' "/workspace/Download"
            else
                printf '%s\n' "/workspace"
            fi
            ;;
        *) printf '%s\n' "${XDG_DOWNLOAD_DIR:-$HOME/Downloads}" ;;
    esac
}

_ter_state_dir() {
    if _ter_is_termux; then
        printf '%s/.termux\n' "$HOME"
    else
        printf '%s/.config/ter\n' "$HOME"
    fi
}

_ter_apt_cmd() {
    if [ "$(id -u)" -eq 0 ]; then
        DEBIAN_FRONTEND=noninteractive apt-get "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo DEBIAN_FRONTEND=noninteractive apt-get "$@"
    else
        return 1
    fi
}

_ter_pkg_install() {
    [ "$#" -gt 0 ] || return 0
    if _ter_is_termux; then
        command -v pkg >/dev/null 2>&1 || return 1
        DEBIAN_FRONTEND=noninteractive pkg install -y "$@"
    elif command -v apt-get >/dev/null 2>&1; then
        _ter_apt_cmd update -qq && _ter_apt_cmd install -y "$@"
    else
        return 1
    fi
}

_ter_pkg_upgrade() {
    if _ter_is_termux; then
        command -v pkg >/dev/null 2>&1 || return 1
        pkg update && pkg upgrade -y
    elif command -v apt-get >/dev/null 2>&1; then
        _ter_apt_cmd update && _ter_apt_cmd upgrade -y
    else
        return 1
    fi
}

_ter_pkg_hint() {
    if _ter_is_termux; then
        printf 'pkg install %s\n' "$*"
    else
        printf 'sudo apt install %s\n' "$*"
    fi
}

_ter_clip_get() {
    if _ter_is_termux && command -v termux-clipboard-get >/dev/null 2>&1; then
        termux-clipboard-get
    elif _ter_is_nt; then
        # NT loopback API (127.0.0.1:8430) stub; NT side will implement.
        return 1
    elif command -v wl-paste >/dev/null 2>&1; then
        wl-paste
    elif command -v xclip >/dev/null 2>&1; then
        xclip -o -selection clipboard
    elif command -v xsel >/dev/null 2>&1; then
        xsel -ob
    else
        return 1
    fi
}

_ter_clip_set() {
    local text="${1-}"
    if [ -z "$text" ] && [ ! -t 0 ]; then
        text=$(cat)
    fi
    if _ter_is_termux && command -v termux-clipboard-set >/dev/null 2>&1; then
        printf '%s' "$text" | termux-clipboard-set
    elif _ter_is_nt; then
        # Fallback OSC 52 until NT loopback API endpoint is wired.
        if command -v base64 >/dev/null 2>&1; then
            local b64
            b64=$(printf '%s' "$text" | base64 | tr -d '\r\n')
            printf '\033]52;c;%s\a' "$b64"
            return 0
        fi
        return 1
    elif command -v wl-copy >/dev/null 2>&1; then
        printf '%s' "$text" | wl-copy
    elif command -v xclip >/dev/null 2>&1; then
        printf '%s' "$text" | xclip -selection clipboard
    elif command -v xsel >/dev/null 2>&1; then
        printf '%s' "$text" | xsel -ib
    else
        return 1
    fi
}

_ter_open_url() {
    local url="${1:?url required}"
    if _ter_is_termux && command -v termux-open-url >/dev/null 2>&1; then
        termux-open-url "$url"
    elif _ter_is_nt; then
        # NT loopback API / OSC 8 stub; NT side will implement.
        printf '\033]8;;%s\033\\%s\033]8;;\033\\\n' "$url" "$url"
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$url" >/dev/null 2>&1 &
    else
        return 1
    fi
}

_ter_notify() {
    local title="${1:-TER}" body="${2:-}"
    if _ter_is_termux && command -v termux-notification >/dev/null 2>&1; then
        termux-notification --title "$title" --content "$body"
    elif _ter_is_nt; then
        # OSC 9 notification stub; NT loopback API can replace this.
        printf '\033]9;%s: %s\a' "$title" "$body"
    elif command -v notify-send >/dev/null 2>&1; then
        notify-send "$title" "$body"
    else
        return 0
    fi
}

_ter_reload_settings() {
    if _ter_is_termux && command -v termux-reload-settings >/dev/null 2>&1; then
        termux-reload-settings
    fi
}
