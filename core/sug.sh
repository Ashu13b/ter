# ── sug: Ranked Command Suggestions ──
# sug ranks the zsh-autosuggestions ghost by what actually worked (exit code,
# frequency, recency, folder, repo). install.sh fetches it when profile.conf
# sets TER_SUG_REPO; Native Terminal ships its own copy and daemon.
# The plugin is cached because `sug init zsh` costs a process per shell; it is
# regenerated whenever the binary is newer than the cache.
if [ -n "${ZSH_VERSION:-}" ]; then
    case "$-" in
        *i*)
            if command -v sug >/dev/null 2>&1; then
                _ter_sug_bin=$(command -v sug)
                _ter_sug_cache="${XDG_CACHE_HOME:-$HOME/.cache}/ter/sug.zsh"
                if [ ! -s "$_ter_sug_cache" ] || [ "$_ter_sug_bin" -nt "$_ter_sug_cache" ]; then
                    mkdir -p "${_ter_sug_cache%/*}" \
                        && sug init zsh > "$_ter_sug_cache.tmp" 2>/dev/null \
                        && mv -f "$_ter_sug_cache.tmp" "$_ter_sug_cache"
                    rm -f "$_ter_sug_cache.tmp"
                fi
                [ -s "$_ter_sug_cache" ] && source "$_ter_sug_cache"
                unset _ter_sug_bin _ter_sug_cache
            fi
            ;;
    esac
fi
