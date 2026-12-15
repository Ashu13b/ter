# ── Termux: Settings Reload ──
unalias fix-termux 2>/dev/null
fix-termux() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        echo "Usage: fix-termux  Reload Termux settings and reset the terminal"
        return 0
    fi
    _ter_reload_settings && reset
}
