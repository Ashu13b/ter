# ── TER OS Master Controller ──
# Interactive settings panel for startup features

# Older loaders may not export this yet; discover the installed source checkout.
if [ -z "${TER_REPO_DIR:-}" ] && [ -r "$HOME/.shell.d/.ter-repo" ]; then
    IFS= read -r TER_REPO_DIR < "$HOME/.shell.d/.ter-repo"
    export TER_REPO_DIR
fi

_ter_safe_shortcut_name() {
    case "$1" in
        ""|*/*|*..*|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
}

# Only these names may enter or leave a profile archive.
_ter_profile_files() {
    printf '%s\n' profile.conf aliases.local.sh termux.properties colors.properties font.ttf secrets.env
}

_ter_profile_default_file() {
    if [ -d "$HOME/storage/downloads" ] && [ -w "$HOME/storage/downloads" ]; then
        printf '%s\n' "$HOME/storage/downloads/ter-profile.tgz.gpg"
    else
        printf '%s\n' "$HOME/ter-profile.tgz.gpg"
    fi
}

# A partial package upgrade can leave gpg installed but unable to start.
_ter_profile_need_gpg() {
    command -v gpg >/dev/null 2>&1 || { echo "gpg is missing. Run: pkg install gnupg"; return 1; }
    gpg --version >/dev/null 2>&1 || { echo "gpg cannot start. Run: apt install --only-upgrade libgcrypt"; return 1; }
}

_ter_profile_export() {
    local out="${1:-$(_ter_profile_default_file)}" cfg="$HOME/.config/ter" pass="" confirm=""
    case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
    _ter_profile_need_gpg || return 1
    if [ -e "$out" ]; then
        echo "$out already exists. Move it, or pass another path."
        return 1
    fi
    [ -d "$(dirname "$out")" ] || { echo "Folder not found: $(dirname "$out")"; return 1; }
    printf 'New passphrase (8+ characters): ' >&2
    IFS= read -rs pass
    echo >&2
    printf 'Repeat passphrase: ' >&2
    IFS= read -rs confirm
    echo >&2
    if [ "${#pass}" -lt 8 ] || [ "$pass" != "$confirm" ]; then
        echo "Passphrases must match and have at least 8 characters."
        return 1
    fi
    (
        umask 077
        set -o pipefail
        cd "$cfg" 2>/dev/null || { echo "No profile files to export."; exit 1; }
        set --
        while IFS= read -r name; do
            if [ -f "$name" ]; then set -- "$@" "$name"; fi
        done < <(_ter_profile_files)
        [ "$#" -gt 0 ] || { echo "No profile files to export."; exit 1; }
        tmp="$out.tmp.$$"
        trap 'rm -f "$tmp"' EXIT
        if tar -czf - -- "$@" | gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 3 \
            --symmetric --cipher-algo AES256 --output "$tmp" 3< <(printf '%s\n' "$pass") && mv "$tmp" "$out"; then
            echo "Exported $# files to $out"
        else
            echo "Export failed."
            exit 1
        fi
    )
}

_ter_profile_import() {
    local src="${1:-$(_ter_profile_default_file)}" cfg="$HOME/.config/ter" pass=""
    case "$src" in /*) ;; *) src="$PWD/$src" ;; esac
    _ter_profile_need_gpg || return 1
    [ -f "$src" ] || { echo "Profile archive not found: $src"; return 1; }
    printf 'Passphrase: ' >&2
    IFS= read -rs pass
    echo >&2
    mkdir -p "$cfg" "$HOME/.termux"
    (
        umask 077
        stage=$(mktemp -d "$cfg/.profile-import.XXXXXX") || exit 1
        trap 'rm -rf "$stage"' EXIT
        if ! gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt \
            --output "$stage/archive.tgz" "$src" 3< <(printf '%s\n' "$pass") 2>/dev/null; then
            echo "Could not decrypt. Check the passphrase and file."
            exit 1
        fi
        mkdir "$stage/files"
        if ! tar -tzf "$stage/archive.tgz" > "$stage/list" 2>/dev/null || [ ! -s "$stage/list" ]; then
            echo "This is not a TER profile archive."
            exit 1
        fi
        while IFS= read -r name; do
            if ! _ter_profile_files | grep -Fxq -- "$name"; then
                echo "Refusing archive with unexpected entry: $name"
                exit 1
            fi
        done < "$stage/list"
        tar -xzf "$stage/archive.tgz" -C "$stage/files" --no-same-owner 2>/dev/null || { echo "Could not unpack the archive."; exit 1; }
        while IFS= read -r name; do
            if [ -L "$stage/files/$name" ] || [ ! -f "$stage/files/$name" ]; then
                echo "Refusing archive with unsafe entry: $name"
                exit 1
            fi
        done < "$stage/list"

        # Everything about to be replaced is kept first.
        keep="$cfg/backups/profile_import_$(date +%Y%m%d_%H%M%S)_$$"
        mkdir -p "$keep"
        while IFS= read -r name; do
            if [ -f "$cfg/$name" ]; then cp -p "$cfg/$name" "$keep/$name" || exit 1; fi
            case "$name" in
                termux.properties|colors.properties|font.ttf)
                    if [ -f "$HOME/.termux/$name" ]; then cp -p "$HOME/.termux/$name" "$keep/termux-$name" || exit 1; fi
                    ;;
            esac
        done < "$stage/list"
        while IFS= read -r name; do
            cp "$stage/files/$name" "$cfg/$name" && chmod 600 "$cfg/$name" || exit 1
            case "$name" in
                termux.properties|colors.properties|font.ttf)
                    cp "$stage/files/$name" "$HOME/.termux/$name" || exit 1
                    ;;
            esac
        done < "$stage/list"
        echo "Imported profile. Previous files saved in $keep"
    ) || return 1
    _ter_load_profile
    if [ "${TER_SKIP_RELOAD:-0}" != "1" ] && command -v termux-reload-settings >/dev/null 2>&1; then
        termux-reload-settings
    fi
    echo "Open a new session to use your aliases and secrets."
}

_ter_apply_theme() {
    local active_fg="$1"
    local inactive_fg="$2"
    local accent="$3"
    local tab_fg="$4"
    local name="$5"

    local conf_file="$HOME/.tmux.conf"

    # ~/.tmux.conf is a symlink to the per-user runtime copy
    # (~/.config/ter/tmux.conf, seeded by install.sh). Resolve the symlink so
    # theme edits land on the real file and the repo stays clean.
    [ ! -e "$conf_file" ] && return 0
    local targets
    targets=$(readlink -f "$conf_file" 2>/dev/null || echo "$conf_file")

    # Escape sed-replacement metachars (\, &, /) in the human-readable name.
    local name_esc
    name_esc=$(printf '%s' "$name" | sed -e 's/[\\&/]/\\&/g')

    for file in $targets; do
        [ -f "$file" ] || continue
        # Resolve symlinks so we rewrite the actual file, not a dangling link.
        local real; real=$(readlink -f "$file" 2>/dev/null || echo "$file")
        local tmp; tmp=$(mktemp "${real}.XXXXXX") || { echo "mktemp failed"; return 1; }
        sed -E \
            -e "s/status-left \"#\[range=user\|new_win,fg=colour[0-9]+,bold\]/status-left \"#\[range=user\|new_win,fg=colour$active_fg,bold\]/" \
            -e "s/status-right ' #\[fg=colour[0-9]+,bg=default,bold\]/status-right ' #\[fg=colour$active_fg,bg=default,bold\]/" \
            -e "s/status-format\[1\] \"#\[align=left\]     #\[list=on\]#\{W:             ,#\[bg=colour[0-9]+\]/status-format\[1\] \"#\[align=left\]     #\[list=on\]#\{W:             ,#\[bg=colour$accent\]/" \
            -e "s/window-status-current-style bg=colour[0-9]+,fg=colour[0-9]+/window-status-current-style bg=colour$accent,fg=colour$tab_fg/" \
            -e "s/# Soothing eye-preserving pane styles \((.*) - Transparent Backgrounds\)/# Soothing eye-preserving pane styles ($name_esc - Transparent Backgrounds)/" \
            -e "s/window-style 'bg=default,fg=colour[0-9]+'/window-style 'bg=default,fg=colour$inactive_fg'/" \
            -e "s/window-active-style 'bg=default,fg=colour[0-9]+'/window-active-style 'bg=default,fg=colour$active_fg'/" \
            "$real" > "$tmp" && mv "$tmp" "$real" || { rm -f "$tmp"; echo "theme write failed for $real"; return 1; }
    done

    tmux source-file "$conf_file" 2>/dev/null || true
}

# ── Theme registry ──
# Single source of truth for palettes:
# key -> "inactive|active|accent|p_line|p_accent|Name"
# (first three drive the tmux status bar; p_* drive the native prompt via
#  ~/.config/ter/prompt_colors.sh)
_ter_theme_spec() {
    case "$1" in
        C|c|solarized)  printf '%s\n' "108|253|136|108|136|Solarized & Sage Green" ;;
        F|f|midnight)   printf '%s\n' "189|253|211|146|176|Midnight Indigo & Soft Lavender" ;;
        G|g|charcoal)   printf '%s\n' "223|187|215|180|209|Charcoal Coffee & Warm Sand" ;;
        H|h|aubergine)  printf '%s\n' "224|181|173|174|168|Aubergine Wine & Peach Cream" ;;
        I|i|obsidian)   printf '%s\n' "179|137|179|179|214|Obsidian Black & Amber Gold" ;;
        J|j|nord)       printf '%s\n' "110|139|75|110|75|Nord Frost & Glacier Blue" ;;
        K|k|ocean)      printf '%s\n' "66|109|80|73|80|Ocean Deep & Aqua Glow" ;;
        L|l|rose)       printf '%s\n' "181|218|168|181|218|Rose Quartz & Blush Pink" ;;
        M|m|matrix)     printf '%s\n' "65|114|46|71|118|Matrix Emerald & Neon Lime" ;;
        N|n|sunset)     printf '%s\n' "131|209|202|173|202|Sunset Ember & Coral Bloom" ;;
    esac
}

_ter_theme_keys() {
    printf '%s\n' C F G H I J K L M N
}

# Write per-user prompt colors; sourced by core/theme.sh on every startup.
# Lives outside the repo so theme choice survives reinstalls cleanly.
_ter_apply_prompt_colors() {
    local dir="$HOME/.config/ter"
    mkdir -p "$dir"
    cat > "$dir/prompt_colors.sh" <<EOF
# Generated by 'ter theme' — per-user native-prompt colors (256-color).
export TER_P_LINE='$1'
export TER_P_ACCENT='$2'
export TER_THEME_NAME='$3'
EOF
}

# Active palette name; older installs only recorded it in the tmux config.
_ter_current_theme() {
    local name=""
    if [ -r "$HOME/.config/ter/prompt_colors.sh" ]; then
        name=$(sed -n "s/^export TER_THEME_NAME='\(.*\)'$/\1/p" "$HOME/.config/ter/prompt_colors.sh")
    fi
    if [ -z "$name" ]; then
        name=$(sed -n -E 's/.*Soothing eye-preserving pane styles \((.*) - Transparent Backgrounds\).*/\1/p' "$HOME/.tmux.conf" 2>/dev/null)
    fi
    printf '%s' "$name"
}

_ter_set_theme() {
    local spec inactive active rest accent pline paccent name
    spec=$(_ter_theme_spec "$1")
    if [ -z "$spec" ]; then
        echo "Unknown theme: $1"
        echo "Available themes: c f g h i j k l m n (or 'ter theme next')"
        return 1
    fi
    inactive="${spec%%|*}"
    rest="${spec#*|}"
    active="${rest%%|*}"
    rest="${rest#*|}"
    accent="${rest%%|*}"
    rest="${rest#*|}"
    pline="${rest%%|*}"
    rest="${rest#*|}"
    paccent="${rest%%|*}"
    name="${rest#*|}"
    _ter_apply_theme "$inactive" "$active" "$accent" 232 "$name"
    _ter_apply_prompt_colors "$pline" "$paccent" "$name"
    echo -e "\033[1;32m✓ Theme updated to $name.\033[0m"
}

# Rotate to the palette after the currently applied one (wraps around).
_ter_theme_next() {
    local cur key spec name prev_key="" first_key=""
    cur=$(_ter_current_theme)
    while IFS= read -r key; do
        [ -n "$first_key" ] || first_key="$key"
        spec=$(_ter_theme_spec "$key") || continue
        name="${spec##*|}"
        if [ "$name" = "$cur" ]; then
            prev_key="$key"
            continue
        fi
        if [ -n "$prev_key" ]; then
            _ter_set_theme "$key"
            return
        fi
    done < <(_ter_theme_keys)
    # Unknown current theme or wrapped past the last palette -> go to first.
    _ter_set_theme "$first_key"
}

_ter_is_ignored() {
    local rel_path="$1"
    local file_name="${rel_path##*/}"
    
    # Built-in ignore defaults
    case "$file_name" in
        *.pyc|*.tmp|*.bak|tmp_*|test_*|scratch_*) return 0 ;;
    esac
    case "$rel_path" in
        */__pycache__/*|__pycache__/*|local/*|*/local/*) return 0 ;;
    esac

    # Check .terignore
    local ignore_file="$HOME/.shell.d/.terignore"
    [ -f "$ignore_file" ] || ignore_file="${TER_REPO_DIR:-$HOME/ter}/.terignore"
    if [ -f "$ignore_file" ]; then
        local pat
        while IFS= read -r pat || [ -n "$pat" ]; do
            pat=$(echo "$pat" | sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
            [ -n "$pat" ] || continue
            case "$rel_path" in
                $pat) return 0 ;;
            esac
            case "$file_name" in
                $pat) return 0 ;;
            esac
        done < "$ignore_file"
    fi
    return 1
}

# `read -p` means something else in zsh, so prompt portably.
_ter_prompt() {
    printf '%s' "$1"
    IFS= read -r "$2"
}

ter() {
    local conf="$HOME/.config/ter/startup.conf"
    mkdir -p "$HOME/.config/ter"
    
    # Initialize defaults if missing, then parse only the supported values.
    # Do not source this user-editable data file as shell code.
    if [ ! -f "$conf" ]; then
        cat > "$conf" << 'EOF'
TMUX_AUTOSTART=false
WELCOME_DASHBOARD=true
OPTIMIZE_STATUS=false
EOF
    fi
    if type _ter_load_startup_config >/dev/null 2>&1; then
        _ter_load_startup_config
    else
        TMUX_AUTOSTART=false
        WELCOME_DASHBOARD=true
        OPTIMIZE_STATUS=false
    fi

    # Help screen
    if [ "$1" = "-h" ] || [ "$1" = "--help" ] || [ "$1" = "help" ]; then
        echo ""
        echo -e "\033[1;36m  ⌨️  TER OS — Quick Reference\033[0m"
        echo -e "\033[1;36m  ━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
        echo ""
        if [ -n "${TMUX:-}" ] || _ter_tmux_configured; then
            echo -e "\033[1;33m  TMUX SHORTCUTS (Prefix: ~)\033[0m"
            echo "  ~ c      New tab"
            echo "  ~ n / p  Next / Prev tab"
            echo "  ~ |      Split vertical"
            echo "  ~ -      Split horizontal"
            echo "  ~ ←↑↓→   Jump splits"
            echo "  ~ x      Close split/tab"
            echo "  ~ m      Mouse ON/OFF"
            echo "  Tap ⏭    Cycle tabs"
            echo ""
        fi
        echo -e "\033[1;33m  KEYBOARD (Swipe Up)\033[0m"
        echo "  ~ ↑      |  (pipe)"
        echo "  ESC ↑    exit"
        echo "  / ↑      Ctrl+C"
        echo "  ssh ↑    portal"
        echo "  p ↑      clear"
        echo ""
        echo -e "\033[1;33m  TER COMMANDS\033[0m"
        echo "  ter           Settings panel"
        echo "  ter wizard    First-run setup (git, ssh, gh, secrets, profile)"
        echo "  ter profile   Show this device's name, hosts, and protected apps (edit|export|import)"
        echo "  ter toggle    tmux|banner|status"
        echo "  ter tmux      Set up optional tmux tabs (enable | disable)"
        echo "  ter theme     Switch eye-preserving themes ('ter theme next' rotates)"
        echo "  ter doctor    Check repo vs deployed drift & runtime health (or diagnose)"
        echo "  ter update    git pull + redeploy"
        echo "  ter snapshot  Diagnose pkg/storage state → device.lock"
        echo "  ter info      One-screen status (version, drift, pkgs)"
        echo "  ter shortcut  Pin shortcuts to home screen (add | list | rm)"
        echo "  ter perms     Grant Android/ColorOS permissions for foreground shortcuts"
        echo "  ter account   Multi-CLI account switcher & rotator (or swapacc)"
        echo "  ter install-ai Install clean AI agent suite (agy, codex, opencode, claude)"
        echo "  ter fix-dns   Refresh DNS resolver and pinned Google API hosts"
        echo ""
        echo -e "\033[1;33m  ALL COMMANDS\033[0m"
        _ter_print_commands
        echo ""
        echo -e "\033[1;36m  📖 Full manual: cat ~/.shell.d/docs/cli_manual.md\033[0m"
        echo ""
        return
    fi

    # Manage CLI accounts: ter account ... -> swapacc
    if [ "$1" = "account" ] || [ "$1" = "swapacc" ]; then
        shift
        swapacc "$@"
        return
    fi

    # Install clean AI agents on demand
    if [ "$1" = "install-ai" ] || [ "$1" = "setup-ai" ]; then
        local repo="${TER_REPO_DIR:-$HOME/ter}"
        local installer="$repo/extras/install-ai-agents.sh"
        if [ ! -f "$installer" ]; then
            installer="$HOME/.shell.d/extras/install-ai-agents.sh"
        fi
        if [ ! -f "$installer" ]; then
            echo "ter: installer not found ($installer)" >&2
            return 1
        fi
        shift
        bash "$installer" "${1:-all}"
        return
    fi

    # Heal DNS and auto-resolve Google API domains
    if [ "$1" = "fix-dns" ] || [ "$1" = "heal-dns" ] || [ "$1" = "dns" ]; then
        echo -e "\033[1;34m[INFO]\033[0m Refreshing DNS resolver & Google API hosts..."
        if type _ter_heal_dns >/dev/null 2>&1; then
            # --force bypasses the freshness TTL and repins every domain.
            _ter_heal_dns --force
            echo -e "\033[1;32m[OK]\033[0m DNS & /etc/hosts refreshed successfully."
        else
            echo "ter: _ter_heal_dns helper not loaded." >&2
        fi
        return
    fi

    # Diagnostics check for doctor / diagnose
    if [ "$1" = "doctor" ] || [ "$1" = "diagnose" ]; then
        local repo="${TER_REPO_DIR:-$HOME/ter}"
        local live="$HOME/.shell.d"
        local diffs=0 quiet=0 only_ai=0
        [ "${2:-}" = "-q" ] || [ "${2:-}" = "--quiet" ] && quiet=1
        [ "${2:-}" = "ai" ] && only_ai=1

        if [ "$only_ai" -eq 0 ]; then
            [ "$quiet" -eq 0 ] && echo -e "\n\033[1;36m  🩺 TER Doctor — repo vs runtime check\033[0m"
            for dir in core network user platform docs; do
                [ -d "$repo/$dir" ] || continue
                while IFS= read -r f; do
                    rel="${f#$repo/$dir/}"
                    target="$live/$dir/$rel"
                    _ter_is_ignored "$dir/$rel" && continue
                    if [ ! -e "$target" ]; then
                        [ "$quiet" -eq 0 ] && echo -e "  \033[1;33m+ missing\033[0m  $dir/$rel"
                        diffs=$((diffs+1))
                    elif ! cmp -s "$f" "$target"; then
                        [ "$quiet" -eq 0 ] && echo -e "  \033[1;31m≠ drift  \033[0m  $dir/$rel"
                        diffs=$((diffs+1))
                    fi
                done < <(find "$repo/$dir" -type f 2>/dev/null)
            done
            # Reverse: files in live but not in repo (excluding apps/ and ignored files)
            for dir in core network user platform docs; do
                [ -d "$live/$dir" ] || continue
                while IFS= read -r f; do
                    rel="${f#$live/$dir/}"
                    _ter_is_ignored "$dir/$rel" && continue
                    if [ ! -e "$repo/$dir/$rel" ]; then
                        [ "$quiet" -eq 0 ] && echo -e "  \033[1;35m? new/untracked \033[0m  $dir/$rel"
                        diffs=$((diffs+1))
                    fi
                done < <(find "$live/$dir" -type f 2>/dev/null)
            done
            if [ "$quiet" -eq 0 ]; then
                if [ "$diffs" -eq 0 ]; then
                    echo -e "  \033[1;32m✓ clean — repo and runtime match.\033[0m"
                else
                    echo -e "\n  \033[1;33m$diffs difference(s) found.\033[0m Run 'bash ~/ter/install.sh' to redeploy."
                fi
            elif [ "$diffs" -gt 0 ]; then
                echo -e "\033[1;33m⚠ ter doctor:\033[0m $diffs repo↔runtime drift(s) — run \`ter doctor\` for detail."
            fi
            # Secrets check: warn on vars listed in template but unset in environment.
            if [ -f "${TER_REPO_DIR:-$HOME/ter}/secrets.template" ]; then
                local unset_n=0 missing_vars=""
                while IFS= read -r line; do
                    local var="${line%%=*}"
                    [ -z "$var" ] && continue
                    if [ -z "$(printenv "$var" 2>/dev/null)" ]; then
                        unset_n=$((unset_n+1))
                        missing_vars="$missing_vars $var"
                    fi
                done < <(grep -E '^[A-Z_][A-Z0-9_]*=' "${TER_REPO_DIR:-$HOME/ter}/secrets.template")
                if [ "$unset_n" -gt 0 ]; then
                    if [ "$quiet" -eq 0 ]; then
                        echo -e "\n  \033[1;33m⚠ $unset_n secret(s) unset:\033[0m$missing_vars"
                        echo -e "    Edit ~/.config/ter/secrets.env (copy from secrets.template)."
                    fi
                fi
            fi
            # Services health check
            if [ -f "$PREFIX/etc/ssh/sshd_config" ]; then
                local sshd_port sshd_status
                sshd_port=$(awk '/^Port /{print $2; exit}' "$PREFIX/etc/ssh/sshd_config")
                sshd_port="${sshd_port:-8022}"
                sshd_status=$(sv status sshd 2>/dev/null | awk '{print $1}')
                if ! nc -w 1 -z 127.0.0.1 "$sshd_port" 2>/dev/null; then
                    if [ "$quiet" -eq 1 ]; then
                        echo -e "\033[1;33m⚠ ter doctor:\033[0m sshd not listening on :$sshd_port — run \`sv up sshd\`."
                    else
                        echo -e "\n  \033[1;33m⚠ sshd not listening on :$sshd_port\033[0m (sv: ${sshd_status:-unknown})"
                        echo -e "    Fix: \033[1;37msv up sshd\033[0m  (or \033[1;37msv restart sshd\033[0m)"
                    fi
                fi
            fi
        fi

        # AI CLI & Runtime Health Diagnostics (adaptive: checks tools only if present)
        if [ "$quiet" -eq 0 ]; then
            echo -e "\n\033[1;36m  🤖 AI Agents & Runtime Diagnostics\033[0m"

            # 1. agy (Antigravity CLI)
            local agy_bin=""
            agy_bin=$(command -v agy 2>/dev/null || true)
            if [ -n "$agy_bin" ]; then
                local agy_ver agy_patch="vanilla/unpatched" agy_warn=""
                agy_ver=$(agy --version 2>/dev/null | head -n 1 || echo "installed")
                local agy_dir
                agy_dir=$(dirname "$agy_bin")
                if [ -f "$agy_dir/agy.va39" ] || [ -f "$HOME/.local/bin/agy.va39" ] || [ -f "${PREFIX:-/data/data/com.termux/files/usr}/bin/agy.va39" ]; then
                    agy_patch="VA39 patched"
                fi
                if [ -n "${PREFIX:-}" ] && [ ! -f "$PREFIX/glibc/lib/ld-linux-aarch64.so.1" ]; then
                    agy_warn=" (glibc loader missing; run 'pkg install glibc-repo && pkg install glibc')"
                elif [ -n "${PREFIX:-}" ] && [ ! -r "$PREFIX/etc/resolv.conf" ]; then
                    agy_warn=" (resolv.conf missing; run 'pkg install resolv-conf')"
                fi
                local agy_token="${AGY_DIR:-$HOME/.gemini/antigravity-cli}/antigravity-oauth-token"
                local agy_acct=""
                if [ -f "$agy_token" ] && command -v jq >/dev/null 2>&1; then
                    local email
                    email=$(jq -r '.id_token_email // .email // empty' "$agy_token" 2>/dev/null)
                    [ -n "$email" ] && agy_acct=", acct: $email"
                fi
                echo -e "  \033[1;32m✓ agy\033[0m        $agy_ver [$agy_patch$agy_acct]$agy_warn"
            else
                echo -e "  \033[0;37m○ agy\033[0m        not installed (optional: install via wallentx/antigravity-cli-termux)"
            fi

            # 2. codex (OpenAI Codex CLI)
            local codex_bin="${CODEXT_BIN:-$HOME/.local/bin/codex}"
            if [ ! -x "$codex_bin" ]; then
                codex_bin=$(command -v codex 2>/dev/null || true)
            fi
            if [ -n "$codex_bin" ] && [ -x "$codex_bin" ]; then
                local codex_fix="codext wrapper available"
                local codex_warn=""
                if ! type codext >/dev/null 2>&1; then
                    # codext is a Termux-only workaround (platform/termux/).
                    codex_fix="native"
                elif ! command -v tinyproxy >/dev/null 2>&1; then
                    codex_warn=" (tinyproxy missing; run 'pkg install tinyproxy' for codext)"
                elif [ -n "${PREFIX:-}" ] && [ ! -r "$PREFIX/etc/tls/cert.pem" ]; then
                    codex_warn=" (ca-certificates missing; run 'pkg install ca-certificates')"
                else
                    codex_fix="codext proxy ready"
                fi
                echo -e "  \033[1;32m✓ codex\033[0m      ready [$codex_fix]$codex_warn"
            else
                echo -e "  \033[0;37m○ codex\033[0m      not installed (optional)"
            fi

            # 3. opencode
            local oc_bin=""
            if [ -f "$HOME/.opencode/bin/opencode" ]; then
                oc_bin="$HOME/.opencode/bin/opencode"
            elif [ -f "$HOME/.local/share/opencode/bin/opencode" ]; then
                oc_bin="$HOME/.local/share/opencode/bin/opencode"
            elif command -v opencode >/dev/null 2>&1; then
                oc_bin=$(command -v opencode 2>/dev/null || true)
            fi
            if [ -n "$oc_bin" ] && [ -e "$oc_bin" ]; then
                local oc_fix="direct" oc_warn=""
                if command -v glibc-runner >/dev/null 2>&1; then
                    oc_fix="glibc-runner ready"
                elif [ -n "${PREFIX:-}" ] && [ -x "$PREFIX/glibc/bin/ld.so" ]; then
                    oc_fix="glibc ld.so ready"
                elif [ -n "${PREFIX:-}" ]; then
                    oc_warn=" (glibc-runner missing; run 'pkg install glibc-runner')"
                fi
                echo -e "  \033[1;32m✓ opencode\033[0m   ready [$oc_fix]$oc_warn"
            else
                echo -e "  \033[0;37m○ opencode\033[0m   not installed (optional)"
            fi

            # 4. claude (Claude Code)
            if command -v claude >/dev/null 2>&1; then
                local claude_ver
                claude_ver=$(claude --version 2>/dev/null | head -n 1 || echo "ready")
                echo -e "  \033[1;32m✓ claude\033[0m     $claude_ver"
            else
                echo -e "  \033[0;37m○ claude\033[0m     not installed (optional: npm i -g @anthropic-ai/claude-code)"
            fi
        fi

        [ "$quiet" -eq 0 ] && echo ""
        return
    fi

    # Diagnostic snapshot of the current device.
    if [ "$1" = "snapshot" ]; then
        local out="${TER_REPO_DIR:-$HOME/ter}/device.lock"
        echo -e "\n\033[1;36m  📸 TER Snapshot → device.lock\033[0m"
        {
            echo "# device.lock — generated by 'ter snapshot' on $(date -Iseconds)"
            echo "# Diagnostic only. Source of truth for required pkgs is packages.txt."
            echo ""
            echo "## uname"
            uname -a 2>/dev/null
            echo ""
            echo "## termux-info"
            command -v termux-info >/dev/null 2>&1 && termux-info 2>/dev/null || echo "(termux-info not installed)"
            echo ""
            echo "## storage permission"
            [ -d "$HOME/storage" ] && echo "granted" || echo "MISSING (run termux-setup-storage)"
            echo ""
            echo "## installed packages"
            command -v pkg >/dev/null 2>&1 && pkg list-installed 2>/dev/null | sed -n 's|/.*||p' | sort -u
            echo ""
            echo "## ter required (packages.txt)"
            local pkgs_file="${TER_REPO_DIR:-$HOME/ter}/packages.txt"
            local want=""
            if [ -f "$pkgs_file" ]; then
                want=$(sed -E 's/[[:space:]]*#.*$//' "$pkgs_file" | awk 'NF {print $1}' | sort -u)
                echo "$want"
            fi
            echo ""
            echo "## ter required NOT installed"
            if [ -n "$want" ] && command -v pkg >/dev/null 2>&1; then
                local have
                have=$(pkg list-installed 2>/dev/null | sed -n 's|/.*||p' | sort -u)
                comm -23 <(echo "$want") <(echo "$have")
            fi
        } > "$out"
        echo "  written: $out"
        local missing; missing=$(awk '/^## ter required NOT installed$/{flag=1; next} /^$/{flag=0} flag' "$out" | grep -v '^$' | wc -l)
        if [ "$missing" -gt 0 ]; then
            echo -e "  \033[1;33m⚠ $missing required pkg(s) missing — run install.sh.\033[0m\n"
        else
            echo -e "  \033[1;32m✓ all required packages present.\033[0m\n"
        fi
        return
    fi

    # One-screen "where am I" status.
    if [ "$1" = "info" ]; then
        local repo="${TER_REPO_DIR:-$HOME/ter}"
        local sha tag dirty drift theme status_line
        sha=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo "?")
        tag=$(git -C "$repo" describe --tags --always 2>/dev/null || echo "$sha")
        git -C "$repo" diff --quiet 2>/dev/null && dirty="clean" || dirty="dirty"
        # Drift = number of files differing between repo and runtime.
        drift=0
        for d in core network user platform docs; do
            [ -d "$repo/$d" ] && [ -d "$HOME/.shell.d/$d" ] || continue
            while IFS= read -r f; do
                rel="${f#$repo/$d/}"
                t="$HOME/.shell.d/$d/$rel"
                [ -e "$t" ] && cmp -s "$f" "$t" || drift=$((drift+1))
            done < <(find "$repo/$d" -type f 2>/dev/null)
        done
        theme=$(_ter_current_theme)
        status_line=$([ "${OPTIMIZE_STATUS:-true}" = "true" ] && echo "on" || echo "off")
        local pkgs_missing="?"
        if [ -f "$repo/packages.txt" ] && command -v pkg >/dev/null 2>&1; then
            want=$(grep -vE '^\s*(#|$)' "$repo/packages.txt" | sort -u)
            have=$(pkg list-installed 2>/dev/null | sed -n 's|/.*||p' | sort -u)
            pkgs_missing=$(comm -23 <(echo "$want") <(echo "$have") | grep -vc '^$')
        fi
        echo -e "\n\033[1;36m  ℹ  TER Info\033[0m"
        echo -e "  \033[1;33mversion\033[0m   ${TER_VERSION:-?}  (${tag}, ${dirty})"
        echo -e "  \033[1;33mrepo\033[0m      $repo"
        echo -e "  \033[1;33mtheme\033[0m     ${theme:-default}"
        echo -e "  \033[1;33mdrift\033[0m     $drift file(s) differ from runtime"
        echo -e "  \033[1;33mpackages\033[0m  $pkgs_missing missing (vs packages.txt)"
        echo -e "  \033[1;33mstatus\033[0m    $status_line"
        echo -e "  \033[1;33mshell\033[0m     ${CURRENT_SHELL:-?}  pid=$$"
        echo -e "  \033[1;33mtmux\033[0m      ${TMUX:+attached}${TMUX:-detached}"
        # ADB + dvop visibility so lockout risk is obvious before running `dvop off`.
        if command -v adb >/dev/null 2>&1; then
            local adb_state="disconnected" dvop_state="?"
            if adb devices 2>/dev/null | grep -q "device$"; then
                adb_state="connected"
                dvop_state=$(adb shell settings get global development_settings_enabled 2>/dev/null | tr -d '\r')
                [ "$dvop_state" = "1" ] && dvop_state="ON" || dvop_state="OFF"
            fi
            echo -e "  \033[1;33madb\033[0m       $adb_state  (dvop=$dvop_state)"
        fi
        # Active agy account
        local agy_token="${AGY_DIR:-$HOME/.gemini/antigravity-cli}/antigravity-oauth-token"
        if [ -f "$agy_token" ] && command -v jq >/dev/null 2>&1; then
            local agy_email
            agy_email=$(jq -r '.id_token_email // .email // empty' "$agy_token" 2>/dev/null)
            if [ -n "$agy_email" ]; then
                echo -e "  \033[1;33magy\033[0m       $agy_email"
            fi
        fi
        echo ""
        return
    fi

    # First-run interactive setup. Idempotent — re-run any time.
    if [ "$1" = "wizard" ]; then
        echo -e "\n\033[1;36m  🧙 TER Wizard — first-run setup\033[0m"
        echo -e "\033[1;36m  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

        # Storage permission.
        if [ ! -d "$HOME/storage" ]; then
            echo "→ requesting Android storage permission"
            command -v termux-setup-storage >/dev/null && termux-setup-storage
        else
            echo "✓ storage permission granted"
        fi

        # Git identity.
        local g_name g_email
        g_name=$(git config --global user.name 2>/dev/null)
        g_email=$(git config --global user.email 2>/dev/null)
        if [ -z "$g_name" ]; then
            _ter_prompt "git user.name: " g_name
            [ -n "$g_name" ] && git config --global user.name "$g_name"
        else
            echo "✓ git user.name=$g_name"
        fi
        if [ -z "$g_email" ]; then
            _ter_prompt "git user.email: " g_email
            [ -n "$g_email" ] && git config --global user.email "$g_email"
        else
            echo "✓ git user.email=$g_email"
        fi

        # SSH key.
        if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
            _ter_prompt "Generate ed25519 SSH key? [Y/n] " yn
            case "$yn" in
                ""|[Yy]*) ssh-keygen -t ed25519 -C "${g_email:-termux}" -f "$HOME/.ssh/id_ed25519" -N "";;
            esac
        else
            echo "✓ ssh key present: ~/.ssh/id_ed25519"
        fi

        # GitHub auth.
        if command -v gh >/dev/null 2>&1; then
            if ! gh auth status >/dev/null 2>&1; then
                _ter_prompt "Run 'gh auth login' now? [Y/n] " yn
                case "$yn" in ""|[Yy]*) gh auth login;; esac
            else
                echo "✓ gh authenticated"
            fi
        fi

        # Secrets scaffold.
        local sec_dir="$HOME/.config/ter"
        local sec_file="$sec_dir/secrets.env"
        if [ ! -f "$sec_file" ] && [ -f "${TER_REPO_DIR:-$HOME/ter}/secrets.template" ]; then
            mkdir -p "$sec_dir"
            cp "${TER_REPO_DIR:-$HOME/ter}/secrets.template" "$sec_file"
            chmod 600 "$sec_file"
            echo "→ created $sec_file — edit to fill in values"
        else
            echo "✓ secrets file: $sec_file"
        fi

        # Per-device profile.
        local profile="$sec_dir/profile.conf" p_name p_remote
        if [ ! -f "$profile" ]; then
            _ter_prompt "Your name for the welcome screen (optional): " p_name
            _ter_prompt "Default SSH host for sync (optional): " p_remote
            mkdir -p "$sec_dir"
            printf 'MY_NAME=%s\nTER_REMOTE=%s\nTER_REMOTE_HOSTS=%s\nTER_PROTECTED_APPS=\n' "$p_name" "$p_remote" "$p_remote" > "$profile"
            chmod 600 "$profile"
            _ter_load_profile
            echo "→ created $profile"
        else
            echo "✓ profile: $profile"
        fi

        echo -e "\n  \033[1;32m✓ Wizard done.\033[0m Open a new shell or run 're'.\n"
        return
    fi

    # Pull from GitHub and redeploy.
    if [ "$1" = "update" ]; then
        local repo="${TER_REPO_DIR:-$HOME/ter}"
        echo -e "\n\033[1;36m  ⬇  TER Update\033[0m"
        ( cd "$repo" && git pull --ff-only ) || { echo "git pull failed"; return 1; }
        ( cd "$repo" && bash install.sh ) || return 1
        echo -e "  \033[1;32m✓ Updated. Run 're' or open a new terminal.\033[0m\n"
        return
    fi

    # Open Android permission screens Termux needs for widget/shortcut foreground.
    if [ "$1" = "perms" ]; then
        echo -e "\n\033[1;36m  🔐 TER Perms — foreground unlock for widget/shortcut taps\033[0m"
        echo -e "\033[1;36m  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
        echo -e "  Widget shortcuts (~/.shortcuts/) can only open Termux in the"
        echo -e "  foreground if these are granted:"
        echo ""
        echo -e "  \033[1;33m1) Android: Display over other apps\033[0m"
        echo -e "     Bypasses Background Activity Launch (BAL) restrictions."
        echo -e "     → grant the \033[1;37mtoggle for Termux\033[0m in the screen that just opened."
        am start -a android.settings.action.MANAGE_OVERLAY_PERMISSION -d package:com.termux >/dev/null 2>&1 \
            || am start -a android.settings.action.MANAGE_OVERLAY_PERMISSION >/dev/null 2>&1
        echo ""
        _ter_prompt "  Press Enter after granting overlay permission... " _
        echo ""
        local perm_step=2 perm_brand
        perm_brand=$(getprop ro.product.brand 2>/dev/null | tr '[:upper:]' '[:lower:]')
        case "$perm_brand" in
            oneplus|oppo|realme)
                echo -e "  \033[1;33m2) ColorOS: Allow background pop-up / start\033[0m"
                echo -e "     ColorOS/OxygenOS adds a second BAL wall on top of Google's."
                echo -e "     → in Termux app details: \033[1;37mManage permissions\033[0m →"
                echo -e "       \033[1;37mAllow background activities\033[0m (name varies by OS version)."
                am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:com.termux >/dev/null 2>&1
                echo ""
                _ter_prompt "  Press Enter after configuring background start... " _
                echo ""
                perm_step=3
                ;;
        esac
        echo -e "  \033[1;33m${perm_step}) Battery optimization: don't optimize Termux\033[0m"
        echo -e "     Prevents the OS from killing Termux mid-tap. Without this,"
        echo -e "     widget taps land on a dead process and no-op silently."
        am start -a android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS >/dev/null 2>&1
        echo ""
        _ter_prompt "  Press Enter after whitelisting Termux from battery optimization... " _
        echo ""
        echo -e "  \033[1;33m$((perm_step + 1))) Notification permission (Android 13+)\033[0m"
        echo -e "     Termux:Widget uses a foreground service that needs a"
        echo -e "     notification channel. Missing = service can't start."
        am start -a android.settings.APP_NOTIFICATION_SETTINGS --es android.provider.extra.APP_PACKAGE com.termux >/dev/null 2>&1
        echo ""
        echo -e "  \033[1;32m✓ With these granted, widget taps reliably foreground Termux\033[0m"
        echo -e "  \033[1;32m  and background \`am start\`/service calls succeed.\033[0m"
        echo ""
        return
    fi

    # Per-device name, hosts, and protected apps.
    if [ "$1" = "profile" ]; then
        local profile="$HOME/.config/ter/profile.conf"
        case "${2:-}:${3:-}" in
            -h:*|--help:*|help:*|export:-h|export:--help|import:-h|import:--help)
                echo "Usage: ter profile [edit | export [file] | import [file]]"
                echo "  edit     Edit this device's name, hosts, and protected apps"
                echo "  export   Save personal files and secrets to a passphrase-encrypted archive"
                echo "  import   Restore an archive after install. Current files are backed up"
                return
                ;;
            export:*) _ter_profile_export "${3:-}"; return ;;
            import:*) _ter_profile_import "${3:-}"; return ;;
        esac
        if [ "${2:-}" = "edit" ] && [ "$#" -eq 2 ]; then
            if [ ! -f "$profile" ]; then
                printf 'MY_NAME=\nTER_REMOTE=\nTER_REMOTE_HOSTS=\nTER_PROTECTED_APPS=\n' > "$profile"
                chmod 600 "$profile"
            fi
            ${EDITOR:-nano} "$profile" && _ter_load_profile
        elif [ -f "$profile" ]; then
            echo "$profile"
            cat "$profile"
        else
            echo "No profile yet. Run: ter wizard, or ter profile edit"
        fi
        return
    fi

    # Optional tmux setup (off by default)
    if [ "$1" = "tmux" ]; then
        case "${2:-}" in
            enable)
                if _ter_tmux_enable "${TER_REPO_DIR:-$HOME/ter}/tmux.conf.template"; then
                    echo -e "\033[1;32m✓ Tmux enabled.\033[0m Open a new terminal session to start it."
                else
                    echo -e "\033[1;31m✗ Tmux setup failed.\033[0m"
                    return 1
                fi
                ;;
            disable)
                _ter_tmux_set_autostart false || return 1
                echo -e "\033[1;32m✓ Tmux autostart disabled.\033[0m Your config was kept."
                ;;
            *)
                echo "Usage: ter tmux [enable|disable]"
                return 1
                ;;
        esac
        return
    fi

    # Handle toggles
    if [ "$1" = "toggle" ]; then
        case "$2" in
            tmux)
                if [ "$TMUX_AUTOSTART" = "true" ]; then
                    _ter_tmux_set_autostart false || return 1
                elif _ter_tmux_configured; then
                    _ter_tmux_set_autostart true || return 1
                else
                    echo "Tmux is not set up. Run: ter tmux enable"
                    return 1
                fi
                ;;
            banner|welcome)
                if [ "$WELCOME_DASHBOARD" = "true" ]; then 
                    sed -i 's/WELCOME_DASHBOARD=true/WELCOME_DASHBOARD=false/' "$conf"
                    touch "$HOME/.hushlogin"
                else 
                    sed -i 's/WELCOME_DASHBOARD=false/WELCOME_DASHBOARD=true/' "$conf"
                    rm -f "$HOME/.hushlogin"
                fi
                ;;
            status)
                if [ "$OPTIMIZE_STATUS" = "true" ]; then sed -i 's/OPTIMIZE_STATUS=true/OPTIMIZE_STATUS=false/' "$conf"; else sed -i 's/OPTIMIZE_STATUS=false/OPTIMIZE_STATUS=true/' "$conf"; fi
                ;;
            *)
                echo "Usage: ter toggle [tmux|banner|status]"
                return
                ;;
        esac
        echo -e "\033[1;32m✓ Toggled $2.\033[0m Run 're' to reload terminal."
        return
    fi

    # Create/list/remove Home Screen Shortcuts (via Termux:Widget).
    if [ "$1" = "shortcut" ]; then
        # ter shortcut list
        if [ "$2" = "list" ] || [ "$2" = "ls" ]; then
            local dir="$HOME/.shortcuts" f n cmd_line
            echo -e "\n\033[1;36m  📱 Shortcuts in ~/.shortcuts/\033[0m"
            if [ ! -d "$dir" ] || [ -z "$(ls -A "$dir" 2>/dev/null)" ]; then
                echo "  (none)"
                echo ""
                return 0
            fi
            for f in "$dir"/*; do
                [ -f "$f" ] || continue
                n=$(basename "$f")
                # `ter shortcut` writes a line: `echo -e "  \e[37mCommand: <cmd>\e[0m\n"` — parse that.
                cmd_line=$(sed -n 's/^echo -e "  \\e\[37mCommand: \(.*\)\\e\[0m\\n"$/\1/p' "$f" 2>/dev/null | head -1)
                printf "  \033[1;33m%-20s\033[0m %s\n" "$n" "${cmd_line:-<custom / hand-edited>}"
            done
            echo ""
            return 0
        fi

        # ter shortcut rm <name>
        if [ "$2" = "rm" ] || [ "$2" = "remove" ] || [ "$2" = "del" ]; then
            local n="$3"
            if ! _ter_safe_shortcut_name "$n"; then
                echo "Shortcut name must use only letters, digits, dot, underscore, or hyphen."
                return 1
            fi
            local f="$HOME/.shortcuts/$n"
            if [ ! -e "$f" ]; then
                echo -e "  \033[1;33m✗ Not found:\033[0m $f"
                return 1
            fi
            rm -f "$f"
            echo -e "  \033[1;32m✓ Removed:\033[0m ~/.shortcuts/$n"
            return 0
        fi

        if [ -n "$2" ]; then
            local name="$2"
            if ! _ter_safe_shortcut_name "$name"; then
                echo "Shortcut name must use only letters, digits, dot, underscore, or hyphen."
                return 1
            fi
            shift 2
            # Parse optional flags: --silent skips the "Press Enter to exit" tail.
            local silent=0
            local args=()
            local a
            for a in "$@"; do
                case "$a" in
                    --silent|-s) silent=1 ;;
                    *) args+=("$a") ;;
                esac
            done
            local cmd="${args[*]}"
            if [ -z "$cmd" ]; then
                echo "Usage: ter shortcut <name> [--silent] <command>"
                echo "       ter shortcut list"
                echo "       ter shortcut rm <name>"
                echo "Example: ter shortcut adb-wizard adbcon"
                return 1
            fi

            mkdir -p "$HOME/.shortcuts"

            # Build the script. Termux:Widget foregrounds Termux on tap
            # (user gesture), so no BAL bypass hop is needed.
            local tail_block
            if [ "$silent" -eq 1 ]; then
                tail_block=''
            else
                tail_block=$'\necho -e "\\n\\e[1;32m✔ Execution finished.\\e[0m"\necho -ne "Press Enter to exit..."\nread -r'
            fi
            cat > "$HOME/.shortcuts/$name" << EOF
#!/data/data/com.termux/files/usr/bin/bash
# Generated by 'ter shortcut' on $(date -Iseconds)
# Termux:Widget foregrounds Termux on tap; native \`am\` (termux-am) handles intents.
[ -f "\$HOME/.bashrc" ] && source "\$HOME/.bashrc" >/dev/null 2>&1
termux-toast "Running shortcut: $name..." 2>/dev/null
echo -e "🚀 \e[1;36mRunning: $name\e[0m"
echo -e "  \e[37mCommand: $cmd\e[0m\n"
$cmd${tail_block}
EOF
            chmod +x "$HOME/.shortcuts/$name"
            echo -e "✅ \033[1;32mCreated shortcut:\033[0m ~/.shortcuts/$name$([ "$silent" -eq 1 ] && echo " (silent)")"

            # 3. Trigger ADB pinning activity if ADB is available
            # Note: We source adb_utils.sh to get _get_adb_device helper if needed
            local dev=""
            if command -v adb &>/dev/null; then
                # Sourcing is done inside subshell to avoid polluting namespace
                dev=$(source "$HOME/.shell.d/user/adb_utils.sh" 2>/dev/null && _get_adb_device 2>/dev/null)
            fi

            if [ -n "$dev" ]; then
                echo "📱 Requesting launcher to pin shortcut via ADB..."
                # Start TermuxCreateShortcutActivity to request pinning on screen
                adb -s "$dev" shell am start -n com.termux.widget/com.termux.widget.TermuxCreateShortcutActivity >/dev/null 2>&1
                if [ $? -eq 0 ]; then
                    echo -e "🎉 \e[1;32mShortcut creation activity launched on phone screen!\e[0m"
                    echo "   Select '$name' in the popup to place it on your home screen."
                else
                    echo -e "⚠️  Could not launch Termux:Widget activity automatically."
                    echo "   Make sure 'Termux:Widget' app is installed on your phone."
                fi
            else
                echo -e "💡 Run \`adbcon\` first to automatically trigger the Android home screen pinning dialog."
                echo "   Otherwise, add the 'Termux Widget' to your home screen manually."
            fi
            return 0
        fi

        # Help / interactive mode
        echo -e "\n\033[1;36m  📱 TER OS Home Screen Shortcut Creator\033[0m"
        echo -e "\033[1;36m  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
        echo "Usage: ter shortcut <name> [--silent] <command>"
        echo "       ter shortcut list"
        echo "       ter shortcut rm <name>"
        echo ""
        echo "Examples:"
        echo "  ter shortcut adb-wizard adbcon"
        echo "  ter shortcut sys-info adb-sysinfo"
        echo "  ter shortcut dvop-off --silent 'dvop off -f -s'"
        echo ""
        echo "Flags:"
        echo "  --silent, -s   Skip 'Press Enter to exit' tail (fire-and-forget)."
        echo ""
        echo "Note: Requires the 'Termux:Widget' app installed on your phone."
        return 0
    fi

    # Handle theme selection
    if [ "$1" = "theme" ]; then
        if [ "$2" = "next" ] || [ "$2" = "rotate" ]; then
            _ter_theme_next
            return
        fi
        if [ -n "$2" ]; then
            _ter_set_theme "$2"
            return
        fi

        # Interactive Menu
        echo -e "\n\033[1;36m  🎨 TER OS Theme Switcher\033[0m"
        echo -e "\033[1;36m  ━━━━━━━━━━━━━━━━━━━━━━\033[0m"
        echo "  [C] Solarized & Sage Green        [H] Aubergine Wine & Peach Cream"
        echo "  [F] Midnight Indigo & Soft Lavender  [I] Obsidian Black & Amber Gold"
        echo "  [G] Charcoal Coffee & Warm Sand   [J] Nord Frost & Glacier Blue"
        echo "  [K] Ocean Deep & Aqua Glow        [L] Rose Quartz & Blush Pink"
        echo "  [M] Matrix Emerald & Neon Lime    [N] Sunset Ember & Coral Bloom"
        echo ""
        echo "  [R] Rotate to next theme"
        echo ""
        _ter_prompt "Select theme [C-N/R]: " choice
        case "$choice" in
            R|r)
                _ter_theme_next
                ;;
            "")
                echo "No changes made."
                return
                ;;
            *)
                if ! _ter_set_theme "$choice"; then
                    echo "No changes made."
                    return
                fi
                ;;
        esac
        return
    fi

    # Display Dashboard
    echo -e "\n\033[1;35m┌──────────────────────────────────────────────┐\033[0m"
    echo -e "\033[1;35m│\033[0m         ⚙️  \033[1mTER OS MASTER CONTROLLER\033[0m         \033[1;35m│\033[0m"
    echo -e "\033[1;35m├──────────────────────────────────────────────┤\033[0m"
    
    local t_state=$([ "$TMUX_AUTOSTART" = "true" ] && echo -e "\033[1;32mON \033[0m" || echo -e "\033[1;31mOFF\033[0m")
    local w_state=$([ "$WELCOME_DASHBOARD" = "true" ] && echo -e "\033[1;32mON \033[0m" || echo -e "\033[1;31mOFF\033[0m")
    local s_state=$([ "$OPTIMIZE_STATUS" = "true" ] && echo -e "\033[1;32mON \033[0m" || echo -e "\033[1;31mOFF\033[0m")
    
    local raw_theme=$(_ter_current_theme)
    raw_theme="${raw_theme:-Default}"
    local theme_disp="${raw_theme:0:21}"
    local padded_theme=$(printf "%-30s" "  Theme: $theme_disp")
    
    echo -e "\033[1;35m│\033[0m  $t_state  [Tmux Tabs]      (ter toggle tmux)   \033[1;35m│\033[0m"
    echo -e "\033[1;35m│\033[0m  $w_state  [Login Banner]   (ter toggle banner) \033[1;35m│\033[0m"
    echo -e "\033[1;35m│\033[0m  $s_state  [Status Audit]   (ter toggle status) \033[1;35m│\033[0m"
    echo -e "\033[1;35m│\033[0m$padded_theme(ter theme)     \033[1;35m│\033[0m"
    echo -e "\033[1;35m└──────────────────────────────────────────────┘\033[0m\n"
}
