# ── Platform Modules ──
# Sources platform/$TER_PLATFORM/*.sh (sorted) after the rest of core, so the
# rc loader (core → network → user) needs no change. install.sh deploys every
# platform/ subtree; only the active one loads. TER_PLATFORM_DIR overrides the
# base directory (smoke.sh points it at the repo).
# Top-level loop, not a function: zsh/bash would make `typeset`/`declare` in
# the sourced modules local to that function.

_ter_platform_dir="${TER_PLATFORM_DIR:-$HOME/.shell.d/platform}/${TER_PLATFORM:-none}"
if [ -d "$_ter_platform_dir" ]; then
    while IFS= read -r -d "" _ter_platform_f; do
        source "$_ter_platform_f"
    done < <(find "$_ter_platform_dir" -maxdepth 1 -type f -name "*.sh" -print0 | sort -z)
fi
unset _ter_platform_dir _ter_platform_f
