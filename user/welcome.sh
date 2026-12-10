# Print the manifest-driven command list; shared by `welcome` and `ter help`.
_ter_print_commands() {
    local manifest="$HOME/.shell.d/manifest.json" grp cmds
    [ -f "$manifest" ] || manifest="${TER_REPO_DIR:-$HOME/ter}/manifest.json"
    if [ ! -f "$manifest" ] || ! command -v jq >/dev/null 2>&1; then
        echo -e "  ${C_DIM}(install jq to list commands)${C_RESET}"
        return 0
    fi
    while IFS=$'\t' read -r grp cmds; do
        [ -n "$grp" ] || continue
        printf "  ${C_CYAN}%-10s${C_RESET} %s\n" "$grp" "$cmds"
    done < <(jq -r '.command_groups // {} | to_entries[] | "\(.key)\t\(.value | join("  "))"' "$manifest" 2>/dev/null)
}

# Login banner plus live status, commands, and registered apps.
welcome() {
    [ -n "${ZSH_VERSION:-}" ] && setopt local_options null_glob
    local user_name="${MY_NAME:-Operator}"
    local upper_name; upper_name=$(printf '%s' "$user_name" | tr '[:lower:]' '[:upper:]')
    local ip; ip=$(get_lan_ip)
    local dt; dt=$(date "+%Y-%m-%d %H:%M")
    local app_count=0 d mf name ver desc cmds grp grp_cmds
    if [ -d "$HOME/.shell.d/apps" ]; then
        for d in "$HOME/.shell.d/apps"/*/; do
            [ -d "$d" ] && app_count=$((app_count + 1))
        done
    fi

    local RULE="${C_MAGENTA}────────────────────────────────────────────────────────────${C_RESET}"
    local banner
    if type _ter_motd_path >/dev/null 2>&1; then
        banner=$(_ter_motd_path)
    else
        banner="${PREFIX:-/data/data/com.termux/files/usr}/etc/motd"
    fi
    [ -f "$banner" ] || banner="${TER_REPO_DIR:-$HOME/ter}/motd"
    [ -f "$banner" ] && cat "$banner"

    echo -e "  ${C_BOLD}WELCOME, ${C_YELLOW}${upper_name}${C_RESET}"
    echo -e "  ${C_DIM}IP:${C_RESET} ${C_GREEN}${ip}${C_RESET}  ${C_DIM}|  Time:${C_RESET} ${C_BLUE}${dt}${C_RESET}  ${C_DIM}|  Apps:${C_RESET} ${C_CYAN}${app_count}${C_RESET}"
    echo -e "$RULE"
    echo -e "  ${C_BOLD}${C_BLUE}▰▰▰ TER COMMANDS${C_RESET}"
    _ter_print_commands

    if [ "$app_count" -gt 0 ] && command -v jq >/dev/null 2>&1; then
        echo -e "$RULE"
        echo -e "  ${C_BOLD}${C_CYAN}▰▰▰ REGISTERED APPS (${app_count})${C_RESET}"
        for mf in "$HOME/.shell.d/apps"/*/manifest.json; do
            [ -f "$mf" ] || continue
            name=$(jq -r '.name // "unknown"' "$mf" 2>/dev/null)
            ver=$(jq -r '.version // ""' "$mf" 2>/dev/null)
            desc=$(jq -r '.description // ""' "$mf" 2>/dev/null)
            printf "  ${C_YELLOW}%s${C_RESET} ${C_DIM}v%s${C_RESET} — ${C_DIM}%s${C_RESET}\n" "$name" "$ver" "$desc"
            if jq -e '.command_groups' "$mf" >/dev/null 2>&1; then
                while IFS=$'\t' read -r grp grp_cmds; do
                    [ -n "$grp" ] || continue
                    printf "    ${C_CYAN}%-10s${C_RESET} %s\n" "$grp" "$grp_cmds"
                done < <(jq -r '.command_groups // {} | to_entries[] | "\(.key)\t\(.value | join("  "))"' "$mf" 2>/dev/null)
            else
                cmds=$(jq -r '.commands // [] | join("  ")' "$mf" 2>/dev/null)
                [ -n "$cmds" ] && printf "    ${C_GREEN}%s${C_RESET}\n" "$cmds"
            fi
        done
    fi
    echo -e "$RULE\n"
}
