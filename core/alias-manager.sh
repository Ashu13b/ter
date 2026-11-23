#!/bin/bash
# 🛠️ TER: Alias Manager
# Part of TER Core - Personal aliases live in ~/.config/ter/aliases.local.sh

alias_manager_help() {
    echo -e "\e[34m╔════════════════════════════════════════════╗\e[0m"
    echo -e "\e[34m║\e[0m \e[32mTER ALIAS MANAGER (alm)\e[0m              \e[34m║\e[0m"
    echo -e "\e[34m╠════════════════════════════════════════════╣\e[0m"
    echo -e "\e[34m║\e[0m \e[33malm list\e[0m   - Show all custom aliases       \e[34m║\e[0m"
    echo -e "\e[34m║\e[0m \e[33malm add\e[0m    - Interactively add a new alias \e[34m║\e[0m"
    echo -e "\e[34m║\e[0m \e[33malm edit\e[0m   - Open alias file in editor     \e[34m║\e[0m"
    echo -e "\e[34m║\e[0m \e[33malm reload\e[0m - Refresh shell aliases         \e[34m║\e[0m"
    echo -e "\e[34m╚════════════════════════════════════════════╝\e[0m"
}

alias_manager_list() {
    echo -e "\e[32mCurrent Custom Aliases:\e[0m"
    grep -h "^alias " ~/.shell.d/user/aliases.sh ~/.config/ter/aliases.local.sh 2>/dev/null | sed 's/alias //g' | column -t -s '='
}

alias_manager_add() {
    local name cmd file="$HOME/.config/ter/aliases.local.sh"
    echo -n "Enter alias name (e.g., gs): "
    read -r name
    echo -n "Enter command (e.g., git status): "
    read -r cmd
    case "$name" in
        ""|*[!A-Za-z0-9._-]*)
            echo -e "\e[31m✘ Error: Use only letters, numbers, dot, dash, and underscore in the name.\e[0m"
            return 1
            ;;
    esac
    if [ -z "$cmd" ]; then
        echo -e "\e[31m✘ Error: Name and command cannot be empty.\e[0m"
        return 1
    fi
    mkdir -p "$HOME/.config/ter"
    printf 'alias %s=%q\n' "$name" "$cmd" >> "$file"
    source "$file"
    echo -e "\e[32m✔ Added alias $name for '$cmd'\e[0m"
}

alm() {
    if [[ -z "$1" ]] || [[ "$1" == "-h" ]] || [[ "$1" == "--help" ]] || [[ "$1" == "help" ]]; then
        alias_manager_help
        return 0
    fi

    case "$1" in
        list)   alias_manager_list ;;
        add)    alias_manager_add ;;
        edit)   mkdir -p ~/.config/ter && ${EDITOR:-nano} ~/.config/ter/aliases.local.sh && source ~/.shell.d/user/aliases.sh ;;
        reload) source ~/.shell.d/user/aliases.sh && echo -e "\e[32m✔ Aliases reloaded.\e[0m" ;;
        *)
            echo -e "\e[31m❌ Unknown option: $1\e[0m"
            alias_manager_help
            return 1
            ;;
    esac
}
