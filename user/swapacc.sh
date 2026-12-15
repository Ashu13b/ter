# ── swapacc: Plugin-based Multi-CLI Account Switcher ──
# Wraps swapacc.py to manage accounts across agy, codex, claude, opencode, and custom CLI plugins.

swapacc() {
    _ter_py swapacc.py "$@"
}

_ter_swapacc_plugins() {
    [ -n "${ZSH_VERSION:-}" ] && setopt local_options null_glob 2>/dev/null || true
    local pdir="${SWAPACC_PLUGINS_DIR:-$HOME/.config/ter/account-plugins}"
    local list="agy codex claude opencode clasp gh kaggle supabase wrangler" f
    if [ -d "$pdir" ]; then
        for f in "$pdir"/*.json; do
            [ -f "$f" ] || continue
            f="${f##*/}"
            list="$list ${f%.json}"
        done
    fi
    printf '%s\n' "$list"
}

_ter_swapacc_accounts_dir() {
    local cli="$1"
    case "$cli" in
        agy) printf '%s\n' "${AGY_DIR:-$HOME/.gemini/antigravity-cli}/accounts" ;;
        codex) printf '%s\n' "${CODEX_HOME:-$HOME/.codex}/accounts" ;;
        claude) printf '%s\n' "${CLAUDE_DIR:-$HOME/.claude}/accounts" ;;
        opencode) printf '%s\n' "${OPENCODE_DATA_DIR:-$HOME/.local/share/opencode}/accounts" ;;
        clasp) printf '%s\n' "$HOME/.config/ter/clasp-accounts" ;;
        kaggle) printf '%s\n' "$HOME/.kaggle/accounts" ;;
        supabase) printf '%s\n' "$HOME/.supabase/accounts" ;;
        wrangler) printf '%s\n' "$HOME/.config/.wrangler/config/accounts" ;;
        *)
            local pfile="${SWAPACC_PLUGINS_DIR:-$HOME/.config/ter/account-plugins}/${cli}.json"
            if [ -f "$pfile" ] && command -v python3 >/dev/null 2>&1; then
                python3 -c 'import json,os,sys; d=json.load(open(sys.argv[1])); print(os.path.join(os.path.expanduser(d["base_dir"]), d.get("accounts_dir","accounts")))' "$pfile" 2>/dev/null
            fi
            ;;
    esac
}

if [ -n "${BASH_VERSION:-}" ]; then
    _ter_swapacc_completions() {
        local cur prev cli
        cur="${COMP_WORDS[COMP_CWORD]}"
        prev="${COMP_WORDS[COMP_CWORD-1]}"
        local plugins
        plugins=$(_ter_swapacc_plugins)

        if [ "$COMP_CWORD" -eq 1 ]; then
            COMPREPLY=($(compgen -W "$plugins list save s save-all doctor plugins plugin sync sy -h --help" -- "$cur"))
            return 0
        fi

        cli="${COMP_WORDS[1]}"
        if [ "$cli" = "sync" ] || [ "$cli" = "sy" ] || [ "$prev" = "sync" ] || [ "$prev" = "sy" ] || [ "$prev" = "sync-phone" ]; then
            local hosts="${TER_REMOTE_HOSTS:-} ${TER_REMOTE:-} ${TNL_REMOTE:-} ${AGY_SYNC_HOST:-}"
            if [ -f "$HOME/.ssh/config" ]; then
                local ssh_hosts
                ssh_hosts=$(awk 'tolower($1)=="host" {for(i=2;i<=NF;i++) if($i !~ /[*?]/) print $i}' "$HOME/.ssh/config" 2>/dev/null)
                hosts="$hosts $ssh_hosts"
            fi
            COMPREPLY=($(compgen -W "$hosts" -- "$cur"))
            return 0
        fi

        if [ "$cli" = "plugin" ]; then
            [ "$COMP_CWORD" -eq 2 ] && COMPREPLY=($(compgen -W "list init" -- "$cur"))
            return 0
        fi

        local adir accts="" d
        adir=$(_ter_swapacc_accounts_dir "$cli")
        if [ -n "$adir" ] && [ -d "$adir" ]; then
            for d in "$adir"/*; do
                [ -d "$d" ] && accts="$accts ${d##*/}"
            done
        fi

        if [ "$COMP_CWORD" -eq 2 ]; then
            local subcmds="list ls l status save s add switch sw u use next n r rotate rm d remove delete sync sy"
            COMPREPLY=($(compgen -W "$subcmds $accts" -- "$cur"))
            return 0
        fi

        case "$prev" in
            switch|sw|u|use|rm|d|remove|delete)
                COMPREPLY=($(compgen -W "$accts" -- "$cur"))
                return 0
                ;;
        esac
    }
    complete -F _ter_swapacc_completions swapacc 2>/dev/null || true
elif [ -n "${ZSH_VERSION:-}" ]; then
    _ter_zsh_swapacc() {
        setopt local_options null_glob 2>/dev/null || true
        local -a top_cmds subcmds accts hosts
        top_cmds=($(_ter_swapacc_plugins) 'list' 'save' 's' 'save-all' 'doctor' 'plugins' 'plugin' 'sync' 'sy')
        subcmds=(
            'list:List active and saved accounts'
            'l:List active and saved accounts'
            'save:Save current session'
            's:Save current session'
            'switch:Switch to a saved account'
            'sw:Switch to a saved account'
            'u:Switch to a saved account'
            'next:Rotate to next account'
            'n:Rotate to next account'
            'r:Rotate to next account'
            'rm:Remove a saved account'
            'd:Remove a saved account'
            'sync:Sync accounts to remote host'
            'sy:Sync accounts to remote host'
        )
        if (( CURRENT == 2 )); then
            compadd -a top_cmds
            return 0
        fi
        local cli="$words[2]"
        if [ "$cli" = "plugin" ] && (( CURRENT == 3 )); then
            compadd list init
            return 0
        fi
        local adir
        adir=$(_ter_swapacc_accounts_dir "$cli")
        if [ -n "$adir" ] && [ -d "$adir" ]; then
            local d
            for d in "$adir"/*; do
                [ -d "$d" ] && accts+=("${d:t}")
            done
        fi
        if [ "$cli" = "sync" ] || [ "$cli" = "sy" ] || { (( CURRENT == 4 )) && { [ "$words[3]" = "sync" ] || [ "$words[3]" = "sy" ] || [ "$words[3]" = "sync-phone" ]; }; }; then
            hosts=($(printf '%s %s %s %s\n' "${TER_REMOTE_HOSTS:-}" "${TER_REMOTE:-}" "${TNL_REMOTE:-}" "${AGY_SYNC_HOST:-}"))
            if [ -f "$HOME/.ssh/config" ]; then
                hosts+=($(awk 'tolower($1)=="host" {for(i=2;i<=NF;i++) if($i !~ /[*?]/) print $i}' "$HOME/.ssh/config" 2>/dev/null))
            fi
            _describe 'host' hosts
        elif (( CURRENT == 3 )); then
            _describe 'subcommand' subcmds
            [ "${#accts[@]}" -gt 0 ] && _describe 'account' accts
        elif (( CURRENT == 4 )); then
            case "$words[3]" in
                switch|sw|u|use|rm|d|remove|delete)
                    _describe 'account' accts
                    ;;
            esac
        fi
    }
    if type compdef >/dev/null 2>&1; then
        compdef _ter_zsh_swapacc swapacc 2>/dev/null || true
    fi
fi
