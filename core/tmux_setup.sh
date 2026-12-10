# ── Tmux setup ──
# Tmux and its config ship in core; autostart stays off until requested.
# Shared by 'ter tmux enable' and install.sh (--tmux / TER_WITH_TMUX=1).

_ter_tmux_configured() {
    [ -e "$HOME/.config/ter/tmux.conf" ] || [ -e "$HOME/.tmux.conf" ] || [ -L "$HOME/.tmux.conf" ]
}

# Seed the per-user config once, then keep ~/.tmux.conf linked to it.
_ter_tmux_link_config() {
    local template="$1"
    local runtime="$HOME/.config/ter/tmux.conf"
    mkdir -p "$HOME/.config/ter" || return 1
    if [ ! -f "$runtime" ]; then
        if [ -f "$HOME/.tmux.conf" ]; then
            # Migrate: preserve whatever theme the current conf carries.
            cp "$HOME/.tmux.conf" "$runtime" || return 1
        else
            cp "$template" "$runtime" || return 1
        fi
    fi
    if [ -L "$HOME/.tmux.conf" ] && [ "$(readlink -f "$HOME/.tmux.conf" 2>/dev/null)" = "$runtime" ]; then
        return 0
    fi
    if [ -e "$HOME/.tmux.conf" ] || [ -L "$HOME/.tmux.conf" ]; then
        mv "$HOME/.tmux.conf" "$HOME/.tmux.conf.bak.$(date +%s)" || return 1
    fi
    ln -s "$runtime" "$HOME/.tmux.conf"
}

# Replace the key rather than sed-swapping it, so a missing key is still written.
_ter_tmux_set_autostart() {
    local conf="$HOME/.config/ter/startup.conf"
    local tmp
    mkdir -p "$HOME/.config/ter" || return 1
    tmp=$(mktemp "$conf.XXXXXX") || return 1
    {
        if [ -f "$conf" ]; then
            awk '!/^TMUX_AUTOSTART=/' "$conf"
        fi
        printf 'TMUX_AUTOSTART=%s\n' "$1"
    } > "$tmp" && mv "$tmp" "$conf" || { rm -f "$tmp"; return 1; }
}

_ter_tmux_enable() {
    local template="$1"
    if ! command -v tmux >/dev/null 2>&1 && [ "${TER_SKIP_PKG:-0}" != "1" ]; then
        if type _ter_pkg_install >/dev/null 2>&1; then
            _ter_pkg_install tmux || return 1
        else
            command -v pkg >/dev/null 2>&1 || return 1
            DEBIAN_FRONTEND=noninteractive pkg install -y tmux || return 1
        fi
    fi
    _ter_tmux_link_config "$template" || return 1
    _ter_tmux_set_autostart true
}
