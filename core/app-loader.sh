# ── App Registration Loader ──
# Scans ~/.shell.d/apps/*/ and sources all .sh files from registered apps

if [ -d "$HOME/.shell.d/apps" ]; then
    # zsh errors on unmatched globs by default; opt into bash-like behavior.
    [ -n "$ZSH_VERSION" ] && setopt local_options null_glob 2>/dev/null
    for _app_dir in "$HOME/.shell.d/apps"/*/; do
        [ -d "$_app_dir" ] || continue
        while IFS= read -r _app_f; do
            source "$_app_f"
        done < <(find "$_app_dir" -maxdepth 1 -name "*.sh" | sort)
    done
    unset _app_dir _app_f
fi

# ── App Registry Command ──
apps() {
    if [[ "$1" == "-h" ]] || [[ "$1" == "--help" ]] || [[ "$1" == "help" ]]; then
        echo -e "${C_BOLD}${C_CYAN}─── TERMUX APP REGISTRY HELP ───${C_RESET}"
        echo "Usage: apps [list]"
        echo ""
        echo "Description:"
        echo "  Manages and lists registered shell integration applications."
        echo "  Apps are loaded dynamically from ~/.shell.d/apps/<app_name>/"
        echo "  containing manifest.json and any *.sh files to auto-source."
        echo ""
        return 0
    fi

    case "$1" in
        list|"")
            echo -e "${C_CYAN}Registered Apps:${C_RESET}"
            local found=0 _manifest info name ver cmds padded_name
            [ -n "$ZSH_VERSION" ] && setopt local_options null_glob 2>/dev/null
            for _manifest in "$HOME/.shell.d/apps"/*/manifest.json; do
                [ -f "$_manifest" ] || continue
                found=1
                info=$(python3 -c "
import sys, json
m = json.load(open(sys.argv[1]))
print(f\"{m.get('name', 'unknown')}|{m.get('version', '?')}|{', '.join(m.get('commands', []))}\")
" "$_manifest" 2>/dev/null)
                IFS='|' read -r name ver cmds <<< "$info"
                padded_name=$(printf "%-14s" "$name")
                echo -e "  ${padded_name} v${ver} [${cmds}]"
            done
            [ $found -eq 0 ] && echo "  No apps registered."
            ;;
        *)
            echo -e "${C_RED}❌ Unknown option: $1${C_RESET}"
            echo "Usage: apps [list]"
            return 1
            ;;
    esac
}

# Silence zsh's completion system trying to auto-register `apps` and hitting
# `_comps: assignment to invalid subscript range`. Bind it to the no-op completer.
if [ -n "$ZSH_VERSION" ]; then
    # Without compinit (no app ran it, e.g. on NT) compdef fails; that's fine.
    { autoload -Uz compdef && compdef _default apps alm; } 2>/dev/null || true
fi
