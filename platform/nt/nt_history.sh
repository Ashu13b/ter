# ── Native Terminal: Verified History under Zsh ──
# NT's /etc/profile.d/20-native-terminal-history.sh appends "<rc>\t<command>"
# to $NT_HIST from Bash's PROMPT_COMMAND, which Zsh never runs. Mirror it with
# Zsh hooks so TER's Zsh sessions keep feeding the same file. Bash is left to NT.
# Loaded only on NT (platform/nt/, via core/zz-platform.sh).

if [ -n "${ZSH_VERSION:-}" ]; then
    export NT_HIST="${NT_HIST:-/workspace/logs/nt_verified_history}"

    _ter_nt_hist_preexec() {
        _ter_nt_hist_cmd="$1"
    }

    # Zsh hands every precmd hook the command's real $?, so hook order is irrelevant.
    _ter_nt_hist_precmd() {
        local rc=$? cmd="${_ter_nt_hist_cmd:-}"
        _ter_nt_hist_cmd=""
        [ -n "$cmd" ] || return 0
        cmd="${cmd//$'\n'/ }"
        [ -d "${NT_HIST%/*}" ] || mkdir -p "${NT_HIST%/*}" 2>/dev/null || return 0
        printf '%s\t%s\n' "$rc" "$cmd" >> "$NT_HIST" 2>/dev/null
        return 0
    }

    autoload -Uz add-zsh-hook 2>/dev/null
    add-zsh-hook preexec _ter_nt_hist_preexec 2>/dev/null
    add-zsh-hook precmd _ter_nt_hist_precmd 2>/dev/null
fi
