#!/bin/bash
# ── TER: Terminal Environment Setup ──
set -euo pipefail

# Sanitize PATH: prioritize Termux system binaries when present.
[ -d "/data/data/com.termux/files/usr/bin" ] && export PATH="/data/data/com.termux/files/usr/bin:$PATH"

info() { echo -e "\e[34m[INFO]\e[0m $*"; }
success() { echo -e "\e[32m[OK]\e[0m $*"; }
warn() { echo -e "\e[33m[WARN]\e[0m $*"; }

REPO_DIR=$(cd "$(dirname "$0")" && pwd)
TARGET="$HOME/.shell.d"
if [ -f "$REPO_DIR/core/00-platform.sh" ]; then
    . "$REPO_DIR/core/00-platform.sh"
fi

TER_ALL_BUNDLES="standard ai android network dev media-ml"
BUNDLE_CONF="$HOME/.config/ter/bundles.conf"
REQUESTED_BUNDLES=""
BUNDLE_BASE="auto"
TER_MODULES="${TER_MODULES:-all}"
expect_with=0

# Parse CLI arguments early
for arg in "$@"; do
    if [ "$expect_with" = "1" ]; then
        REQUESTED_BUNDLES="$REQUESTED_BUNDLES ${arg//,/ }"
        expect_with=0
        continue
    fi
    case "$arg" in
        --skip-pkg) export TER_SKIP_PKG=1 ;;
        --ai|--with-ai) export TER_INSTALL_AI=1; REQUESTED_BUNDLES="$REQUESTED_BUNDLES ai" ;;
        --tmux|--with-tmux) export TER_WITH_TMUX=1 ;;
        --with) expect_with=1 ;;
        --with=*) with_value="${arg#--with=}"; REQUESTED_BUNDLES="$REQUESTED_BUNDLES ${with_value//,/ }" ;;
        --all) BUNDLE_BASE="all" ;;
        --minimal) BUNDLE_BASE="minimal" ;;
        --choose) BUNDLE_BASE="choose" ;;
        --core-only) TER_MODULES="core" ;;
    esac
done
if [ "$expect_with" = "1" ]; then
    echo "--with needs a bundle list. Available: $TER_ALL_BUNDLES" >&2
    exit 1
fi
for bundle in $REQUESTED_BUNDLES; do
    case " $TER_ALL_BUNDLES " in
        *" $bundle "*) ;;
        *) echo "Unknown bundle: $bundle. Available: $TER_ALL_BUNDLES" >&2; exit 1 ;;
    esac
done

echo -e "\n\e[1;35m══ TER: Terminal Environment Installer ══\e[0m\n"

_ter_has_bundle() {
    case " $SELECTED_BUNDLES " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

_ter_bundle_info() {
    case "$1" in
        standard) echo "editors and everyday tools (~125 MB)" ;;
        ai) echo "agy, Claude Code, Codex, opencode (400 MB+)" ;;
        android) echo "APK signing and Java runtime (~290 MB)" ;;
        network) echo "DNS tools, Tailscale, Cloudflare (~35 MB)" ;;
        dev) echo "compilers, Rust, Java (~1.5 GB)" ;;
        media-ml) echo "media, OCR, local AI models (~650 MB)" ;;
    esac
}

_ter_bundle_all_packages() {
    [ -f "$REPO_DIR/packages/$1.txt" ] || return 0
    sed -E 's/[[:space:]]*#.*$//' "$REPO_DIR/packages/$1.txt" | awk 'NF { print $1 }'
}

# Bundle contents minus anything the user declined in the package picker.
_ter_bundle_packages() {
    local package
    while IFS= read -r package; do
        case " $SKIPPED_PACKAGES " in
            *" $package "*) ;;
            *) printf '%s\n' "$package" ;;
        esac
    done < <(_ter_bundle_all_packages "$1")
}

_ter_menu_available() {
    [ -n "${TER_MENU_INPUT:-}" ] || { [ -t 1 ] && { : < /dev/tty; } 2>/dev/null; }
}

# Reads from fd 3 and prompts on fd 4. End of input accepts the default.
_ter_menu_read() {
    local prompt="$1" default="$2" allowed="$3" answer
    while true; do
        printf '%s' "$prompt" >&4
        if ! IFS= read -r answer <&3; then
            printf '\n' >&4
            MENU_REPLY="$default"
            MENU_EOF=1
            return 0
        fi
        answer="${answer// /}"
        answer="${answer,,}"
        answer="${answer:0:1}"
        [ -n "$answer" ] || answer="$default"
        case "$allowed" in
            *"$answer"*) MENU_REPLY="$answer"; return 0 ;;
        esac
        echo "  Please answer one of: ${allowed//?/& }" >&4
    done
}

_ter_pick_packages() {
    local bundle="$1" mode="ask" package reply kept=0
    local -a packages
    mapfile -t packages < <(_ter_bundle_all_packages "$bundle")
    echo "  y keep  n skip  a keep the rest  s skip the rest" >&4
    for package in "${packages[@]}"; do
        case "$package" in
            *-repo) continue ;;
        esac
        case "$mode" in
            yes) reply=y ;;
            no) reply=n ;;
            *)
                _ter_menu_read "  $package [Y/n/a/s]: " y "ynas"
                reply="$MENU_REPLY"
                if [ "$MENU_EOF" = "1" ]; then mode=yes; fi
                ;;
        esac
        case "$reply" in
            a) mode=yes; reply=y ;;
            s) mode=no; reply=n ;;
        esac
        if [ "$reply" = "y" ]; then
            kept=$((kept + 1))
        else
            SKIPPED_PACKAGES="$SKIPPED_PACKAGES $package"
        fi
    done
    if [ "$kept" -gt 0 ]; then
        SELECTED_BUNDLES="$SELECTED_BUNDLES $bundle"
    fi
}

# Bundle picker. Uses /dev/tty so it also works through `curl | bash`.
_ter_pick_bundles() {
    local mode="ask" index=0 total=0 bundle default hint allowed reply
    MENU_EOF=0
    SELECTED_BUNDLES=""
    SKIPPED_PACKAGES=""
    for bundle in $TER_ALL_BUNDLES; do total=$((total + 1)); done
    exec 3< "${TER_MENU_INPUT:-/dev/tty}" 4> "${TER_MENU_OUTPUT:-/dev/tty}"
    echo "Core (all TER tools and what they need) is always installed." >&4
    echo "Optional bundles:" >&4
    echo "  y yes to this  n no to this  a yes to all remaining" >&4
    echo "  s skip all remaining  c choose packages one by one" >&4
    for bundle in $TER_ALL_BUNDLES; do
        index=$((index + 1))
        if [ "$bundle" = "standard" ]; then
            default=y
            hint="Y/n/a/s"
        else
            default=n
            hint="y/N/a/s"
        fi
        # The ai bundle is one runtime plus its agent installer.
        if [ "$bundle" = "ai" ]; then
            allowed="ynas"
        else
            allowed="ynasc"
            hint="$hint/c"
        fi
        case "$mode" in
            yes) reply=y ;;
            no) reply=n ;;
            defaults) reply="$default" ;;
            *)
                _ter_menu_read "[$index/$total] $bundle: $(_ter_bundle_info "$bundle") [$hint]: " "$default" "$allowed"
                reply="$MENU_REPLY"
                if [ "$MENU_EOF" = "1" ]; then mode=defaults; fi
                ;;
        esac
        case "$reply" in
            a) mode=yes; reply=y ;;
            s) mode=no; reply=n ;;
        esac
        case "$reply" in
            y) SELECTED_BUNDLES="$SELECTED_BUNDLES $bundle" ;;
            c)
                _ter_pick_packages "$bundle"
                if [ "$MENU_EOF" = "1" ]; then mode=defaults; fi
                ;;
        esac
    done
    exec 3<&- 4>&-
}

# Saved choices persist across updates; --with adds to them.
SKIP_CONF="$HOME/.config/ter/packages-skip.conf"
SKIPPED_PACKAGES=""
[ -f "$SKIP_CONF" ] && SKIPPED_PACKAGES=$(tr '\n' ' ' < "$SKIP_CONF")
PREVIOUS_BUNDLES=""
[ -f "$BUNDLE_CONF" ] && PREVIOUS_BUNDLES=$(cat "$BUNDLE_CONF")
SELECTED_BUNDLES=""
if [ "$BUNDLE_BASE" = "all" ]; then
    SELECTED_BUNDLES="$TER_ALL_BUNDLES"
    SKIPPED_PACKAGES=""
elif [ "$BUNDLE_BASE" = "minimal" ]; then
    SELECTED_BUNDLES="$REQUESTED_BUNDLES"
    SKIPPED_PACKAGES=""
else
    if [ "$BUNDLE_BASE" = "choose" ]; then
        if ! _ter_menu_available; then
            echo "--choose needs an interactive terminal." >&2
            exit 1
        fi
        _ter_pick_bundles
    elif [ -f "$BUNDLE_CONF" ]; then
        SELECTED_BUNDLES="$PREVIOUS_BUNDLES"
    elif [ -z "${REQUESTED_BUNDLES// /}" ] && [ ! -e "$TARGET/.ter-managed-files" ] \
        && [ "${TER_SKIP_PKG:-0}" != "1" ] && _ter_menu_available; then
        _ter_pick_bundles
    else
        SELECTED_BUNDLES="standard"
    fi
    SELECTED_BUNDLES="$SELECTED_BUNDLES $REQUESTED_BUNDLES"
fi
# Asking for a bundle by name restores anything previously skipped in it.
for bundle in $REQUESTED_BUNDLES; do
    while IFS= read -r package; do
        SKIPPED_PACKAGES=" $SKIPPED_PACKAGES "
        SKIPPED_PACKAGES="${SKIPPED_PACKAGES// $package / }"
    done < <(_ter_bundle_all_packages "$bundle")
done
normalized_bundles=""
for bundle in $TER_ALL_BUNDLES; do
    if _ter_has_bundle "$bundle"; then
        normalized_bundles="${normalized_bundles:+$normalized_bundles }$bundle"
    fi
done
SELECTED_BUNDLES="$normalized_bundles"
info "Bundles: core${SELECTED_BUNDLES:+ $SELECTED_BUNDLES}"

_ter_map_pkg_for_apt() {
    case "$1" in
        termux-*|*-repo|glibc-runner|proot-distro|resolv-conf|ndk-sysroot|libc++|command-not-found|dx|tailscale-termux|tinyproxy|which|aapt|aapt2|clinfo|opencl-vendor-driver)
            return 1 ;;
        python) echo "python3" ;;
        python-pip) echo "python3-pip" ;;
        python-cryptography) echo "python3-cryptography" ;;
        python-numpy) echo "python3-numpy" ;;
        python-psutil) echo "python3-psutil" ;;
        python-scipy) echo "python3-scipy" ;;
        openssh) echo "openssh-client" ;;
        openjdk-17) echo "openjdk-17-jdk" ;;
        ncurses-utils) echo "ncurses-bin" ;;
        inetutils) echo "inetutils-ping" ;;
        mandoc) echo "man-db" ;;
        rust) echo "rustc" ;;
        android-tools) echo "adb" ;;
        libxslt) echo "xsltproc" ;;
        tesseract) echo "tesseract-ocr" ;;
        poppler) echo "poppler-utils" ;;
        vulkan-headers) echo "libvulkan-dev" ;;
        opencl-vendor-driver) echo "ocl-icd-opencl-dev" ;;
        *) echo "$1" ;;
    esac
}

_ter_resolve_pkg_list() {
    local pkg mapped
    for pkg in "$@"; do
        if _ter_is_termux; then
            printf '%s\n' "$pkg"
        else
            mapped=$(_ter_map_pkg_for_apt "$pkg") || continue
            if command -v apt-cache >/dev/null 2>&1; then
                apt-cache show "$mapped" >/dev/null 2>&1 || continue
            fi
            printf '%s\n' "$mapped"
        fi
    done
}

# Install required packages (idempotent — pkg/apt is a no-op if already present).
if [ -f "$REPO_DIR/packages.txt" ] && [ "${TER_SKIP_PKG:-0}" != "1" ]; then
    if [ "$TER_MODULES" = "core" ]; then
        RAW_PKGS=(zsh bash git ca-certificates curl jq nano procps findutils coreutils sed grep gawk diffutils file ncurses-utils less which)
        [ "${TER_WITH_TMUX:-0}" = "1" ] && RAW_PKGS+=(tmux)
        _ter_is_termux && RAW_PKGS+=(termux-tools termux-api)
    else
        # Strip comments and blank lines without allowing package names to glob.
        mapfile -t RAW_PKGS < <(sed -E 's/[[:space:]]*#.*$//' "$REPO_DIR/packages.txt" | awk 'NF { print $1 }')
    fi
    mapfile -t PKGS < <(_ter_resolve_pkg_list "${RAW_PKGS[@]}")
    if [ "${#PKGS[@]}" -gt 0 ]; then
        if _ter_is_termux && command -v pkg >/dev/null 2>&1; then
            info "Ensuring packages: ${PKGS[*]}"
            # Auto-heal interrupted dpkg state from previously aborted/killed runs
            dpkg --configure -a >/dev/null 2>&1 || true
            # Preserve user-edited Termux configuration during unattended runs.
            if DEBIAN_FRONTEND=noninteractive pkg install -y \
                -o Dpkg::Options::=--force-confold "${PKGS[@]}" >/dev/null 2>&1; then
                success "Packages OK."
            else
                # Try auto-repairing dpkg once in case of lock/interrupted package
                dpkg --configure -a >/dev/null 2>&1 || true
                if DEBIAN_FRONTEND=noninteractive pkg install -y \
                    -o Dpkg::Options::=--force-confold "${PKGS[@]}" >/dev/null 2>&1; then
                    success "Packages OK (after dpkg repair)."
                else
                    echo "Required package installation failed; TER was not deployed." >&2
                    echo "Tip: Run 'dpkg --configure -a' or use 'TER_SKIP_PKG=1 bash install.sh' if packages are already installed." >&2
                    exit 1
                fi
            fi
        elif ! _ter_is_termux && command -v apt-get >/dev/null 2>&1; then
            info "Ensuring packages (apt): ${PKGS[*]}"
            if _ter_pkg_install "${PKGS[@]}" >/dev/null 2>&1; then
                success "Packages OK."
            else
                echo "Required package installation failed; TER was not deployed." >&2
                echo "Tip: Use 'TER_SKIP_PKG=1 bash install.sh' if packages are already installed." >&2
                exit 1
            fi
        fi
    fi
fi

# airlink's qr command needs this Python module, which has no Termux package.
if [ "$TER_MODULES" != "core" ] && [ "${TER_SKIP_PKG:-0}" != "1" ] && command -v python3 >/dev/null 2>&1 \
    && ! python3 -c 'import qrcode' >/dev/null 2>&1; then
    python3 -m pip install --quiet qrcode >/dev/null 2>&1 \
        && success "Python qrcode module installed." \
        || warn "Could not install Python qrcode module; 'qr' will be unavailable."
fi

# Bundles are best-effort: a failure here never blocks deployment.
if [ "${TER_SKIP_PKG:-0}" != "1" ]; then
    if _ter_is_termux && command -v pkg >/dev/null 2>&1; then
        # Repository packages must land, and the index refresh, before their contents.
        NEW_REPOS=()
        for bundle in $SELECTED_BUNDLES; do
            while IFS= read -r package; do
                case "$package" in
                    *-repo) dpkg -s "$package" >/dev/null 2>&1 || NEW_REPOS+=("$package") ;;
                esac
            done < <(_ter_bundle_packages "$bundle")
        done
        if [ "${#NEW_REPOS[@]}" -gt 0 ]; then
            info "Enabling repositories: ${NEW_REPOS[*]}"
            if DEBIAN_FRONTEND=noninteractive pkg install -y "${NEW_REPOS[@]}" >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive pkg update -y >/dev/null 2>&1 || warn "Package index refresh had warnings."
            else
                warn "Could not enable repositories: ${NEW_REPOS[*]}"
            fi
        fi
    fi
    for bundle in $SELECTED_BUNDLES; do
        mapfile -t RAW_BUNDLE_PKGS < <(_ter_bundle_packages "$bundle")
        mapfile -t BUNDLE_PKGS < <(_ter_resolve_pkg_list "${RAW_BUNDLE_PKGS[@]}")
        [ "${#BUNDLE_PKGS[@]}" -gt 0 ] || continue
        info "Ensuring $bundle bundle (${#BUNDLE_PKGS[@]} packages)..."
        if _ter_is_termux && command -v pkg >/dev/null 2>&1; then
            if DEBIAN_FRONTEND=noninteractive pkg install -y \
                -o Dpkg::Options::=--force-confold "${BUNDLE_PKGS[@]}" >/dev/null 2>&1; then
                success "Bundle $bundle OK."
            else
                warn "Bundle $bundle failed; continuing. Retry: bash install.sh --with $bundle"
            fi
        elif ! _ter_is_termux && command -v apt-get >/dev/null 2>&1; then
            if _ter_pkg_install "${BUNDLE_PKGS[@]}" >/dev/null 2>&1; then
                success "Bundle $bundle OK."
            else
                warn "Bundle $bundle failed; continuing. Retry: bash install.sh --with $bundle"
            fi
        fi
    done
fi

# DNS resolver + Google API hosts healing has a single implementation shared
# with the shell modules and the AI-agent installer: core/net_heal.sh.
if [ -f "$REPO_DIR/core/net_heal.sh" ]; then
    . "$REPO_DIR/core/net_heal.sh"
fi

# Storage permission (cd ws / cd dl depend on ~/storage existing).
if _ter_is_termux && [ ! -d "$HOME/storage" ] && command -v termux-setup-storage >/dev/null 2>&1; then
    info "Requesting storage permission (accept the Android prompt)..."
    termux-setup-storage
fi

if [ -L "$TARGET" ]; then
    echo "Refusing to deploy through symlinked runtime root: $TARGET" >&2
    exit 1
fi

had_runtime=0
had_config=0
[ -d "$TARGET" ] && had_runtime=1
[ -d "$HOME/.config/ter" ] && had_config=1

info "Creating directory layout..."
mkdir -p "$TARGET"/{core,network,user,platform,apps,docs}
_ter_is_termux && mkdir -p "$HOME/.termux"
mkdir -p "$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/ter"
BACKUP_ROOT="$CONFIG_DIR/backups"
INSTALL_LOCK="$CONFIG_DIR/install.lock"
mkdir -p "$BACKUP_ROOT"
backup_stage=""
inventory_stage=""
deploy_dirs=()
deploy_stages=()
deploy_backups=()
committed=0
install_committing=0
aux_stage=""
aux_paths=()
aux_states=()

# Prevent concurrent installs from interleaving directory swaps and backups.
if ! mkdir "$INSTALL_LOCK" 2>/dev/null; then
    lock_pid=$(cat "$INSTALL_LOCK/pid" 2>/dev/null || true)
    if [[ "$lock_pid" =~ ^[0-9]+$ ]] && kill -0 "$lock_pid" 2>/dev/null; then
        echo "Another TER install is running (pid $lock_pid)." >&2
        exit 1
    fi
    rm -f "$INSTALL_LOCK/pid"
    if ! rmdir "$INSTALL_LOCK" 2>/dev/null || ! mkdir "$INSTALL_LOCK"; then
        echo "Cannot acquire install lock: $INSTALL_LOCK" >&2
        exit 1
    fi
fi
printf '%s\n' "$$" > "$INSTALL_LOCK/pid"
cleanup_install_lock() {
    if [ -n "$backup_stage" ] && [ -d "$backup_stage" ]; then
        rm -rf "$backup_stage"
    fi
    if [ -n "$inventory_stage" ] && [ -f "$inventory_stage" ]; then
        rm -f "$inventory_stage"
    fi

    # Restore every directory already swapped if the install is interrupted.
    if [ "$install_committing" -eq 1 ]; then
        for ((cleanup_i=committed-1; cleanup_i>=0; cleanup_i--)); do
            cleanup_dir="${deploy_dirs[$cleanup_i]}"
            cleanup_dst="$TARGET/$cleanup_dir"
            cleanup_backup="${deploy_backups[$cleanup_i]}"
            cleanup_new="$TARGET/.$cleanup_dir.interrupted.$$"
            if [ -d "$cleanup_backup" ]; then
                if [ -e "$cleanup_dst" ] || [ -L "$cleanup_dst" ]; then
                    if mv "$cleanup_dst" "$cleanup_new" 2>/dev/null \
                        && mv "$cleanup_backup" "$cleanup_dst" 2>/dev/null; then
                        rm -rf "$cleanup_new"
                    fi
                else
                    mv "$cleanup_backup" "$cleanup_dst" 2>/dev/null || true
                fi
            fi
        done

        # Restore files outside the swapped module directories as part of the
        # same transaction (shell rc files, metadata, Termux/tmux config, etc.).
        for ((cleanup_i=${#aux_paths[@]}-1; cleanup_i>=0; cleanup_i--)); do
            cleanup_dst="${aux_paths[$cleanup_i]}"
            if [ "${aux_states[$cleanup_i]}" = "present" ]; then
                if rm -f -- "$cleanup_dst" 2>/dev/null \
                    && cp -a -- "$aux_stage/$cleanup_i" "$cleanup_dst" 2>/dev/null; then
                    :
                else
                    echo "Rollback failed for $cleanup_dst; restore it from $aux_stage." >&2
                fi
            elif ! rm -f -- "$cleanup_dst" 2>/dev/null; then
                echo "Rollback failed while removing new file $cleanup_dst." >&2
            fi
        done
    fi

    for cleanup_stage in "${deploy_stages[@]}"; do
        if [ -d "$cleanup_stage" ]; then
            rm -rf "$cleanup_stage"
        fi
    done
    if [ -n "$aux_stage" ] && [ -d "$aux_stage" ] && [ "$install_committing" -eq 0 ]; then
        rm -rf "$aux_stage"
    fi

    # Keep the lock until rollback and stage cleanup are fully complete.
    rm -f "$INSTALL_LOCK/pid"
    rmdir "$INSTALL_LOCK" 2>/dev/null || true
}
trap cleanup_install_lock EXIT

# Create automated timestamped backup of current TER environment before changes
if [ "$had_runtime" -eq 1 ] || [ "$had_config" -eq 1 ]; then
    backup_stamp=$(date +%Y%m%d_%H%M%S)
    backup_stage=$(mktemp -d "$BACKUP_ROOT/.stage_$backup_stamp.XXXXXX")
    mkdir -p "$backup_stage/shell.d" "$backup_stage/ter_config"
    backup_failed=0

    if [ "$had_runtime" -eq 1 ] && ! cp -Rp "$TARGET"/. "$backup_stage/shell.d"/; then
        backup_failed=1
    fi
    if [ "$had_config" -eq 1 ]; then
        for entry in "$CONFIG_DIR"/* "$CONFIG_DIR"/.[!.]* "$CONFIG_DIR"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            entry_name=${entry##*/}
            case "$entry_name" in
                backups|install.lock) continue ;;
            esac
            cp -Rp -- "$entry" "$backup_stage/ter_config/" || backup_failed=1
        done
    fi
    if [ "$backup_failed" -ne 0 ]; then
        rm -rf "$backup_stage"
        echo "TER backup failed; deployment was not started." >&2
        exit 1
    fi

    backup_suffix=${backup_stage##*.}
    backup_dir="$BACKUP_ROOT/backup_${backup_stamp}_$backup_suffix"
    mv "$backup_stage" "$backup_dir"
    backup_stage=""

    success "TER backup snapshot saved to $backup_dir"
fi

# Snapshot every file mutated outside the managed module directories. These
# copies remain until the entire install succeeds and are restored on failure.
aux_stage=$(mktemp -d "$CONFIG_DIR/.install-rollback.XXXXXX")
snapshot_aux_file() {
    local path="$1" index=${#aux_paths[@]}
    aux_paths+=("$path")
    if [ -e "$path" ] || [ -L "$path" ]; then
        cp -a -- "$path" "$aux_stage/$index" || {
            echo "Cannot stage rollback copy for $path" >&2
            exit 1
        }
        aux_states+=("present")
    else
        aux_states+=("missing")
    fi
}
snapshot_aux_file "$TARGET/.ter-repo"
snapshot_aux_file "$TARGET/manifest.json"
snapshot_aux_file "$HOME/.termux/termux.properties"
snapshot_aux_file "$HOME/.termux/colors.properties"
snapshot_aux_file "$HOME/.termux/font.ttf"
snapshot_aux_file "$HOME/.termux/shell"
snapshot_aux_file "$HOME/.tmux.conf"
snapshot_aux_file "$HOME/.bashrc"
snapshot_aux_file "$HOME/.zshrc"
snapshot_aux_file "$HOME/.local/bin/swapacc"
snapshot_aux_file "$HOME/.local/bin/airlink"
snapshot_aux_file "$HOME/.local/bin/url-heal"
snapshot_aux_file "$HOME/.local/bin/qr"
snapshot_aux_file "$HOME/.local/bin/auth-code"
snapshot_aux_file "$HOME/.local/bin/opencode"
snapshot_aux_file "$REPO_DIR/motd"
if [ "${TER_SKIP_MOTD:-0}" != "1" ] && [ -e "/data/data/com.termux/files/usr/etc/motd" ]; then
    snapshot_aux_file "/data/data/com.termux/files/usr/etc/motd"
fi
if [ -d "$REPO_DIR/.git" ]; then
    snapshot_aux_file "$REPO_DIR/.git/hooks/pre-commit"
fi

managed_inventory="$TARGET/.ter-managed-files"
was_managed() {
    local rel="$1"
    if [ -f "$managed_inventory" ] && grep -Fzxq -- "$rel" "$managed_inventory"; then
        return 0
    fi
    # Without an inventory, ownership cannot be proven. Preserve the file for
    # one upgrade; the inventory written by this install governs later removal.
    return 1
}

info "Staging shell modules..."
for dir in core network user platform docs; do
    if [ "$TER_MODULES" = "core" ] && [ "$dir" = "network" ]; then
        continue
    fi
    src="$REPO_DIR/$dir"
    dst="$TARGET/$dir"
    [ -d "$src" ] || continue
    # Safety: only operate on paths under TARGET.
    case "$dst" in
        "$TARGET"/*) ;;
        *) info "Skipping $dir (unsafe target: $dst)"; continue ;;
    esac
    # Stage first, then swap the directory. A failed copy never leaves a
    # partially deployed module tree; apps/ remains outside this managed set.
    if [ -L "$dst" ]; then
        for old_stage in "${deploy_stages[@]}"; do
            rm -rf "$old_stage"
        done
        echo "Refusing to replace symlinked module directory: $dst" >&2
        exit 1
    fi
    stage=$(mktemp -d "$TARGET/.$dir.stage.XXXXXX")
    if ! cp -R "$src"/. "$stage"/; then
        rm -rf "$stage"
        for old_stage in "${deploy_stages[@]}"; do
            rm -rf "$old_stage"
        done
        echo "Failed to stage $dir; deployment was not started." >&2
        exit 1
    fi
    if [ "$TER_MODULES" = "core" ] && [ "$dir" = "user" ]; then
        (
            cd "$stage"
            for item in *; do
                case "$item" in
                    aliases.sh|tab_title.sh|ter_cmd.sh|welcome.sh|z-run.sh) ;;
                    02-tmux.sh) [ "${TER_WITH_TMUX:-0}" = "1" ] || rm -rf "$item" ;;
                    *) rm -rf "$item" ;;
                esac
            done
        )
    fi

    # Preserve only genuinely custom files. Files recorded as managed (or
    # previously tracked by Git) are intentionally removed when absent in src.
    if [ -d "$dst" ]; then
        if ! (
            cd "$dst"
            preserve_failed=0
            while IFS= read -r -d "" relfile; do
                relfile="${relfile#./}"
                managed_rel="$dir/$relfile"
                if [ ! -e "$stage/$relfile" ] && [ ! -L "$stage/$relfile" ] && ! was_managed "$managed_rel"; then
                    mkdir -p "$(dirname "$stage/$relfile")"
                    cp -Pp "$relfile" "$stage/$relfile" || preserve_failed=1
                fi
            done < <(find . \( -type f -o -type l \) ! -name "*.pyc" ! -path "*/__pycache__/*" -print0)
            [ "$preserve_failed" -eq 0 ]
        ); then
            rm -rf "$stage"
            for old_stage in "${deploy_stages[@]}"; do
                rm -rf "$old_stage"
            done
            echo "Failed to preserve custom files from $dir; deployment was not started." >&2
            exit 1
        fi
    fi

    deploy_dirs+=("$dir")
    deploy_stages+=("$stage")
done

# Build the new managed-file inventory before changing the live tree.
inventory_stage=$(mktemp "$TARGET/.ter-managed-files.stage.XXXXXX")
for dir in "${deploy_dirs[@]}"; do
    (
        cd "$REPO_DIR/$dir"
        while IFS= read -r -d "" relfile; do
            printf '%s\0' "$dir/${relfile#./}"
        done < <(find . \( -type f -o -type l \) -print0)
    )
done | sort -z > "$inventory_stage"

install_committing=1
for ((i=0; i<${#deploy_dirs[@]}; i++)); do
    dir="${deploy_dirs[$i]}"
    dst="$TARGET/$dir"
    stage="${deploy_stages[$i]}"
    backup="$TARGET/.$dir.rollback.$$"
    if ! mv "$dst" "$backup"; then
        deploy_error=1
    else
        deploy_backups+=("$backup")
        committed=$((committed+1))
        if mv "$stage" "$dst"; then
            deploy_error=0
        else
            if mv "$backup" "$dst"; then
                committed=$((committed-1))
                unset 'deploy_backups[committed]'
            else
                # Keep this backup registered so EXIT cleanup retries it.
                echo "Immediate restore failed for $dir; retrying during rollback." >&2
            fi
            deploy_error=1
        fi
    fi

    if [ "$deploy_error" -ne 0 ]; then
        for ((j=committed-1; j>=0; j--)); do
            rollback_dir="${deploy_dirs[$j]}"
            rollback_dst="$TARGET/$rollback_dir"
            rollback_new="$TARGET/.${rollback_dir}.failed.$$"
            if mv "$rollback_dst" "$rollback_new" && mv "${deploy_backups[$j]}" "$rollback_dst"; then
                rm -rf "$rollback_new"
            else
                echo "Rollback failed for $rollback_dir; restore from the latest TER backup." >&2
            fi
        done
        for ((j=i; j<${#deploy_stages[@]}; j++)); do
            [ ! -e "${deploy_stages[$j]}" ] || rm -rf "${deploy_stages[$j]}"
        done
        rm -f "$inventory_stage"
        echo "Deployment failed while swapping $dir; previous modules were restored." >&2
        exit 1
    fi
done

success "Shell modules and docs deployed to $TARGET"

# Runtime modules use this to find the source checkout even when it was cloned
# somewhere other than ~/ter.
printf '%s\n' "$REPO_DIR" > "$TARGET/.ter-repo"

# TER's own manifest — read by welcome.sh to render the command surface.
if [ -f "$REPO_DIR/manifest.json" ]; then
    cp "$REPO_DIR/manifest.json" "$TARGET/manifest.json"
fi

if [ -d "$REPO_DIR/extras" ]; then
    mkdir -p "$TARGET/extras"
    cp -R "$REPO_DIR/extras"/. "$TARGET/extras"/
fi

if [ -f "$TARGET/user/swapacc.py" ]; then
    mkdir -p "$HOME/.local/bin"
    cp "$REPO_DIR/user/swapacc.py" "$HOME/.local/bin/swapacc"
    chmod +x "$HOME/.local/bin/swapacc"
    if command -v termux-fix-shebang >/dev/null 2>&1; then
        termux-fix-shebang "$HOME/.local/bin/swapacc" >/dev/null 2>&1 || true
    fi
    success "swapacc deployed to ~/.local/bin/swapacc"
fi

if [ -f "$TARGET/user/airlink.py" ]; then
    mkdir -p "$HOME/.local/bin"
    cp "$REPO_DIR/user/airlink.py" "$HOME/.local/bin/airlink"
    chmod +x "$HOME/.local/bin/airlink"
    if command -v termux-fix-shebang >/dev/null 2>&1; then
        termux-fix-shebang "$HOME/.local/bin/airlink" >/dev/null 2>&1 || true
    fi
    for link_name in url-heal qr auth-code; do
        ln -sf "$HOME/.local/bin/airlink" "$HOME/.local/bin/$link_name"
    done
    success "airlink (and url-heal, qr, auth-code) deployed to ~/.local/bin/"
fi

# sug: ranked command suggestions. Downloaded from the GitHub repo that
# profile.conf names in TER_SUG_REPO (it may be private: gh uses your login).
# A sug installed by something else (Native Terminal ships one) is left alone.
_ter_install_sug() {
    local repo="$1" arch asset tmp tag current rc=1
    case "$(uname -m)" in
        aarch64|arm64) arch=aarch64 ;;
        x86_64|amd64) arch=x86_64 ;;
        *) return 1 ;;
    esac
    asset="sug-$arch-linux-musl"
    tag=$(gh release view -R "$repo" --json tagName -q .tagName 2>/dev/null) || return 1
    current=$("$HOME/.local/bin/sug" -V 2>/dev/null | awk '{ print $2 }')
    [ -n "$current" ] && [ "v$current" = "$tag" ] && return 0
    tmp=$(mktemp -d) || return 1
    if gh release download "$tag" -R "$repo" -p "$asset" -p "$asset.sha256" -D "$tmp" >/dev/null 2>&1 \
        && (cd "$tmp" && sha256sum -c "$asset.sha256" >/dev/null 2>&1) \
        && chmod +x "$tmp/$asset" && "$tmp/$asset" -V >/dev/null 2>&1; then
        mkdir -p "$HOME/.local/bin" && mv -f "$tmp/$asset" "$HOME/.local/bin/sug" && rc=0
    fi
    rm -rf "$tmp"
    [ "$rc" = 0 ] || return 1
    # First install: seed the ranking from existing history (idempotent).
    [ -n "$current" ] || {
        "$HOME/.local/bin/sug" import zsh >/dev/null 2>&1
        "$HOME/.local/bin/sug" import bash >/dev/null 2>&1
    }
    return 0
}

TER_SUG_REPO_CONF=""
if [ -f "$HOME/.config/ter/profile.conf" ]; then
    TER_SUG_REPO_CONF=$(sed -n 's/^TER_SUG_REPO="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$HOME/.config/ter/profile.conf" | tail -n 1)
fi
sug_path=$(command -v sug 2>/dev/null || true)
if [ -n "$TER_SUG_REPO_CONF" ] && [ "${TER_SKIP_SUG:-0}" != "1" ] && command -v gh >/dev/null 2>&1 \
    && { [ -z "$sug_path" ] || [ "$sug_path" = "$HOME/.local/bin/sug" ]; }; then
    if _ter_install_sug "$TER_SUG_REPO_CONF"; then
        success "sug ready at ~/.local/bin/sug ($("$HOME/.local/bin/sug" -V 2>/dev/null))"
    else
        warn "Could not install sug from $TER_SUG_REPO_CONF (check 'gh auth status')."
    fi
fi

# Seed sug's folder config once: the workspace joins CDPATH, and ~ws / ~dl
# become named folders. A config the user already has is never touched.
sug_conf="${XDG_CONFIG_HOME:-$HOME/.config}/sug/config.toml"
ws_dir=$(_ter_workspace_dir)
if command -v sug >/dev/null 2>&1 || [ -x "$HOME/.local/bin/sug" ]; then
    if [ ! -e "$sug_conf" ] && [ -d "$ws_dir" ]; then
        mkdir -p "${sug_conf%/*}"
        {
            echo "# Seeded by TER: roots join CDPATH, marks become ~name folders."
            echo "[roots]"
            echo "paths = [\"$ws_dir\"]"
            echo ""
            echo "[marks]"
            echo "ws = \"$ws_dir\""
            dl_dir=$(_ter_download_dir)
            [ -d "$dl_dir" ] && [ "$dl_dir" != "$ws_dir" ] && echo "dl = \"$dl_dir\""
        } > "$sug_conf"
        success "sug folder config seeded at $sug_conf"
    fi
fi

if _ter_is_termux && { [ "$TER_MODULES" != "core" ] || _ter_has_bundle ai; } && [ -f "$REPO_DIR/extras/opencode-runner.sh" ]; then
    mkdir -p "$HOME/.local/bin"
    cp "$REPO_DIR/extras/opencode-runner.sh" "$HOME/.local/bin/opencode"
    chmod +x "$HOME/.local/bin/opencode"
    if command -v termux-fix-shebang >/dev/null 2>&1; then
        termux-fix-shebang "$HOME/.local/bin/opencode" >/dev/null 2>&1 || true
    fi
    success "opencode deployed to ~/.local/bin/opencode"
fi


# Termux UI/keyboard/shell config only applies inside Termux.
if _ter_is_termux; then
    # A per-device keyboard in ~/.config/ter overrides the generic default.
    if [ -f "$HOME/.config/ter/termux.properties" ]; then
        cp "$HOME/.config/ter/termux.properties" "$HOME/.termux/termux.properties"
        success "Per-device keyboard layout deployed."
    elif [ -f "$REPO_DIR/termux.properties" ]; then
        cp "$REPO_DIR/termux.properties" "$HOME/.termux/termux.properties"
        success "Keyboard layout deployed."
    fi

    # Colors and font are seeded only when missing, so a later pick is never reverted.
    # No default font ships: Termux's built-in monospace is the safe fallback.
    if [ ! -e "$HOME/.termux/colors.properties" ]; then
        if [ -f "$HOME/.config/ter/colors.properties" ]; then
            cp "$HOME/.config/ter/colors.properties" "$HOME/.termux/colors.properties"
            success "Personal colors restored."
        elif [ -f "$REPO_DIR/colors.properties" ]; then
            cp "$REPO_DIR/colors.properties" "$HOME/.termux/colors.properties"
            success "Default colors deployed."
        fi
    fi
    if [ ! -e "$HOME/.termux/font.ttf" ] && [ -f "$HOME/.config/ter/font.ttf" ]; then
        cp "$HOME/.config/ter/font.ttf" "$HOME/.termux/font.ttf"
        success "Personal font restored."
    fi

    # Zsh becomes the login shell only when none has been chosen.
    if [ ! -e "$HOME/.termux/shell" ] && [ ! -L "$HOME/.termux/shell" ] && command -v zsh >/dev/null 2>&1; then
        ln -s "$(command -v zsh)" "$HOME/.termux/shell"
        success "Zsh set as the default shell."
    fi
fi

# Clone to a stage path so an interrupted download is never treated as installed.
_ter_clone_shell_addon() {
    local repo="$1" dst="$2" stage="$2.ter-stage.$$"
    [ -e "$dst" ] && return 0
    mkdir -p "$(dirname "$dst")"
    rm -rf "$stage"
    if GIT_TERMINAL_PROMPT=0 git clone --quiet --depth 1 "${TER_OMZ_GIT_BASE:-https://github.com}/$repo.git" "$stage" >/dev/null 2>&1 \
        && mv "$stage" "$dst"; then
        success "Installed $repo."
    else
        rm -rf "$stage"
        warn "Could not download $repo. Re-run install.sh when online."
    fi
    return 0
}
if [ "${TER_SKIP_OMZ:-${TER_SKIP_PKG:-0}}" != "1" ] && command -v git >/dev/null 2>&1; then
    _ter_clone_shell_addon ohmyzsh/ohmyzsh "$HOME/.oh-my-zsh"
    if [ -d "$HOME/.oh-my-zsh" ]; then
        _ter_clone_shell_addon zsh-users/zsh-autosuggestions "$HOME/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
        _ter_clone_shell_addon zsh-users/zsh-syntax-highlighting "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting"
    fi
fi

# Goes above the loader: plugins must load after .bashrc defines TER's widgets.
# Only a .zshrc holding nothing but the TER loader receives it.
ZSH_SETUP_BLOCK='# ── TER Zsh Setup ──
export ZSH="$HOME/.oh-my-zsh"
ZSH_AUTOSUGGEST_STRATEGY=(history completion)
ZSH_AUTOSUGGEST_HISTORY_IGNORE="cd *"
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=10000
setopt APPEND_HISTORY SHARE_HISTORY HIST_IGNORE_DUPS HIST_IGNORE_ALL_DUPS
setopt HIST_SAVE_NO_DUPS HIST_REDUCE_BLANKS
setopt AUTO_PARAM_SLASH AUTO_REMOVE_SLASH LIST_TYPES
autoload -Uz compinit
if [ -f "$HOME/.zcompdump-${HOST}-${ZSH_VERSION}" ]; then
    compinit -C
else
    compinit
fi
[ -r "$ZSH/plugins/git/git.plugin.zsh" ] && source "$ZSH/plugins/git/git.plugin.zsh"
[ -f "$HOME/.bashrc" ] && source "$HOME/.bashrc"
[ -r "$ZSH/custom/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh" ] && \
    source "$ZSH/custom/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh"
[ -r "$ZSH/custom/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ] && \
    source "$ZSH/custom/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
# ── End TER Zsh Setup ──
'

if { [ "$TER_MODULES" != "core" ] || [ "${TER_WITH_TMUX:-0}" = "1" ]; } && [ -f "$REPO_DIR/tmux.conf.template" ] && [ -f "$REPO_DIR/core/tmux_setup.sh" ]; then
    # Tmux ships in core with autostart off; --tmux turns autostart on.
    # 'ter theme' edits the runtime copy and the repo stays clean
    # (no theme churn in git status).
    . "$REPO_DIR/core/tmux_setup.sh"
    if [ "${TER_WITH_TMUX:-0}" = "1" ]; then
        if _ter_tmux_enable "$REPO_DIR/tmux.conf.template"; then
            success "Tmux enabled."
        else
            warn "Tmux setup failed; continuing without it."
        fi
    else
        _ter_tmux_link_config "$REPO_DIR/tmux.conf.template"
        success "Tmux config ready (autostart unchanged)."
    fi
fi

if [ -f "$REPO_DIR/make_motd.py" ] && [ "${TER_SKIP_MOTD:-0}" != "1" ]; then
    (cd "$REPO_DIR" && python3 make_motd.py >/dev/null 2>&1) && success "MOTD regenerated."
fi
if [ -f "$REPO_DIR/motd" ] && [ "${TER_SKIP_MOTD:-0}" != "1" ]; then
    MOTD_TARGET=$(_ter_motd_path)
    mkdir -p "$(dirname "$MOTD_TARGET")" 2>/dev/null || true
    if [ -w "$MOTD_TARGET" ] || { [ ! -e "$MOTD_TARGET" ] && [ -w "$(dirname "$MOTD_TARGET")" ]; }; then
        cp "$REPO_DIR/motd" "$MOTD_TARGET"
        success "System MOTD updated."
    fi
fi

LOADER_MARKER="SHELL.D Modular Loader"
LOADER_BLOCK='
# ── SHELL.D Modular Loader ──
if [ "${TER_LOADED_PID:-}" != "$$" ]; then
    TER_LOADED_PID=$$
    export PATH="$HOME/.local/bin:$PATH"
    if [ -r "$HOME/.shell.d/.ter-repo" ]; then
        IFS= read -r TER_REPO_DIR < "$HOME/.shell.d/.ter-repo"
        export TER_REPO_DIR
    fi
    for dir in core network user; do
        if [ -d "$HOME/.shell.d/$dir" ]; then
            while IFS= read -r -d "" f; do
                source "$f"
            done < <(find "$HOME/.shell.d/$dir" -maxdepth 1 -type f -name "*.sh" -print0 | sort -z)
        fi
    done
fi'

# Remove every SHELL.D loader block (any generation) from an rc file.
# A marker counts as a block start only when the NEXT line begins a known
# loader body (guarded, legacy-guarded, or unguarded); blocks end at the
# first column-0 'fi' or 'done'. Bare marker comments elsewhere are left alone,
# as are inner if/fi/done (always indented).
strip_loader_blocks() {
    python3 - "$1" << 'PY'
import sys, re
path = sys.argv[1]
text = open(path).read()
pat = re.compile(
    r'\n?# ── SHELL\.D Modular Loader ──\n'
    r'(?:'
    r'if \[ "\$\{TER_LOADED_PID:-\}" != "\$\$" \]; then\n.*?\nfi\n'
    r'|if \[ -z "\$TER_LOADED" \]; then\n.*?\nfi\n'
    r'|(?:export PATH=.*?\n)?for dir in core network user; do\n.*?\ndone\n?'
    r')',
    re.DOTALL)
new = pat.sub('\n', text)
if new == text:
    sys.exit(1)
open(path, 'w').write(new)
PY
}

[ -f "$HOME/.zshrc" ] || touch "$HOME/.zshrc"
zshrc_stage="$aux_stage/zshrc-setup"
cp "$HOME/.zshrc" "$zshrc_stage"
strip_loader_blocks "$zshrc_stage" || true
if ! grep -qvE '^[[:space:]]*(#|$)' "$zshrc_stage"; then
    { printf '%s\n' "$ZSH_SETUP_BLOCK"; cat "$HOME/.zshrc"; } > "$zshrc_stage"
    cat "$zshrc_stage" > "$HOME/.zshrc"
    success "Zsh setup added to .zshrc"
fi

for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    # Fresh Termux may ship without an rc file; create one so the loader sticks.
    [ -f "$rc" ] || touch "$rc"
    if grep -q "$LOADER_MARKER" "$rc" 2>/dev/null \
        && grep -Fq 'if [ -z "$TER_LOADED" ]; then' "$rc" 2>/dev/null; then
        if ! grep -Fq '    export TER_LOADED=1' "$rc" 2>/dev/null; then
            echo "Malformed legacy loader guard in $rc; deployment was not completed." >&2
            exit 1
        fi
        sed -i \
            -e 's/if \[ -z "$TER_LOADED" \]; then/if [ "${TER_LOADED_PID:-}" != "$$" ]; then/' \
            -e 's/    export TER_LOADED=1/    TER_LOADED_PID=$$/' "$rc" || {
            echo "Failed to migrate loader guard in $rc; deployment was not completed." >&2
            exit 1
        }
        success "Loader guard upgraded in $(basename "$rc")"
    fi
    if grep -q "$LOADER_MARKER" "$rc" 2>/dev/null; then
        if grep -q "TER_LOADED_PID" "$rc" 2>/dev/null \
            && grep -q "TER_REPO_DIR" "$rc" 2>/dev/null; then
            info "Loader (guarded, current) already present in $(basename "$rc")"
        else
            if grep -q "TER_REPO_DIR" "$rc" 2>/dev/null; then
                info "Upgrading unguarded loader in $(basename "$rc")..."
            else
                info "Upgrading stale guarded loader in $(basename "$rc")..."
            fi
            strip_loader_blocks "$rc" || {
                echo "Failed to strip old loader block in $rc; deployment was not completed." >&2
                exit 1
            }
            printf '%s\n' "$LOADER_BLOCK" >> "$rc"
            success "Loader upgraded in $(basename "$rc")"
        fi
    else
        info "Adding module loader to $(basename "$rc")..."
        printf '%s\n' "$LOADER_BLOCK" >> "$rc"
        success "Loader added to $(basename "$rc")"
    fi
done

if [ "${TER_SKIP_RELOAD:-0}" != "1" ] && command -v termux-reload-settings &>/dev/null; then
    termux-reload-settings
fi

# Install pre-commit smoke hook (idempotent). The canonical hook lives in
# hooks/pre-commit so it is version-controlled and cannot drift from this copy.
HOOK="$REPO_DIR/.git/hooks/pre-commit"
if [ "${TER_SKIP_HOOK:-0}" != "1" ] && [ -d "$REPO_DIR/.git" ] && { [ ! -e "$HOOK" ] || [ ! -s "$HOOK" ] || ! grep -q "smoke.sh" "$HOOK"; }; then
    if [ -f "$REPO_DIR/hooks/pre-commit" ]; then
        cp "$REPO_DIR/hooks/pre-commit" "$HOOK"
    else
        cat > "$HOOK" << 'HOOK_EOF'
#!/data/data/com.termux/files/usr/bin/env bash
# Auto-installed by ter/install.sh — runs shell smoke test before commit.
REPO="$(git rev-parse --show-toplevel)"
[ -x "$REPO/smoke.sh" ] || exit 0
"$REPO/smoke.sh" >/dev/null 2>&1 || {
    echo "✗ pre-commit: smoke.sh failed. Run 'bash smoke.sh' to see details."
    exit 1
}
HOOK_EOF
    fi
    chmod +x "$HOOK"
    success "Pre-commit smoke hook installed."
fi

# The complete install succeeded. Publish the matching inventory only now, then
# discard rollback copies. Until this point, any error restores the old modules.
mv "$inventory_stage" "$managed_inventory"
inventory_stage=""
install_committing=0
for backup in "${deploy_backups[@]}"; do
    rm -rf "$backup"
done
rm -rf "$aux_stage"
aux_stage=""

# Prune only after every install step succeeds, so a failed attempt never
# consumes one of the four retained recovery points.
backup_dirs=()
mapfile -t backup_dirs < <(ls -1dt -- "$BACKUP_ROOT"/backup_* 2>/dev/null || true)
for ((i=4; i<${#backup_dirs[@]}; i++)); do
    rm -rf -- "${backup_dirs[$i]}"
done

# AI agents installation: full suite when the ai bundle is newly selected,
# or auto-ensure agy if that bundle is active and agy is missing.
case " $PREVIOUS_BUNDLES " in
    *" ai "*) ;;
    *)
        if _ter_has_bundle ai && [ "${TER_SKIP_PKG:-0}" != "1" ]; then
            export TER_INSTALL_AI=1
        fi
        ;;
esac
INSTALL_AI="${TER_INSTALL_AI:-0}"
for arg in "$@"; do
    case "$arg" in
        --ai|--with-ai) INSTALL_AI=1 ;;
        --skip-ai|--no-ai) INSTALL_AI=0; export TER_SKIP_AGY=1 ;;
    esac
done

if [ "$INSTALL_AI" -eq 1 ] && [ -f "$REPO_DIR/extras/install-ai-agents.sh" ]; then
    info "Installing clean AI agent suite (agy, codex, opencode, claude)..."
    bash "$REPO_DIR/extras/install-ai-agents.sh" all || info "AI agent setup finished."
elif _ter_is_termux && _ter_has_bundle ai && [ "${TER_SKIP_AGY:-0}" != "1" ] && [ "${TER_SKIP_PKG:-0}" != "1" ] && ! command -v agy >/dev/null 2>&1; then
    info "Antigravity CLI (agy) not found; auto-installing standalone Termux port..."
    if [ -f "$REPO_DIR/extras/install-ai-agents.sh" ]; then
        bash "$REPO_DIR/extras/install-ai-agents.sh" agy || warn "agy setup completed with warnings."
    fi
fi

mkdir -p "$HOME/.config/ter"
printf '%s\n' "$SELECTED_BUNDLES" > "$BUNDLE_CONF"
: > "$SKIP_CONF"
for package in $SKIPPED_PACKAGES; do
    printf '%s\n' "$package" >> "$SKIP_CONF"
done

manual_path="$HOME/.shell.d/docs/cli_manual.md"
echo -e "\n\e[1;32m✔ TER environment installed successfully!\e[0m"
echo -e "📖 Read the local CLI manual: $manual_path"
echo -e "Run: source ~/.bashrc (or open a new terminal)\n"
