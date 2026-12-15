#!/data/data/com.termux/files/usr/bin/env bash
# Smoke test: source all TER modules in bash and zsh, verify key commands exist.
# Run from anywhere: bash ~/ter/smoke.sh
set -u

REPO="$(cd "$(dirname "$0")" && pwd)"
EXPECT="re cls scan adbcon optimize tabname apps ter dvop adb-apk app swapacc airlink url-heal qr auth-code myip mylan mydata mypub rsyn"
# Commands from platform/<name>/ exist only on that platform.
SMOKE_PLATFORM=$(bash --noprofile --norc -c '. "$1/core/00-platform.sh"; printf %s "$TER_PLATFORM"' _ "$REPO")
SMOKE_PLATFORM_LOADER_CHECK=""
if [ "$SMOKE_PLATFORM" = "termux" ]; then
    EXPECT="$EXPECT codext fix-termux"
    SMOKE_PLATFORM_LOADER_CHECK=" && type codext >/dev/null && type fix-termux >/dev/null"
fi
FAIL=0
# NT's /etc/zsh/zshenv exports HOME=/root and zsh reads it even with -f, so a
# test's HOME=... would be ignored and the test would run against the real
# home. Tests that set HOME also pass SMOKE_HOME and start their script with
# this line (a no-op in bash).
SMOKE_HOME_FIX='if [ -n "${SMOKE_HOME:-}" ]; then HOME=$SMOKE_HOME; export HOME; fi; '
SMOKE_OUTPUT=$(mktemp "${TMPDIR:-/tmp}/ter-smoke.XXXXXX") || exit 1
# Tests run under temporary HOMEs; XDG paths (NT sets them to /root/...) would
# send config, cache and data writes to the real home instead.
unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME
# Safety net: no test may install real packages. On NT/Linux the installer
# calls apt-get (as root, or via sudo); these stubs log the attempt and fail.
SMOKE_STUB_BIN=$(mktemp -d "${TMPDIR:-/tmp}/ter-smoke-bin.XXXXXX") || exit 1
for _stub in apt-get apt sudo; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\nexit 1\n' "$_stub" "$SMOKE_STUB_BIN" > "$SMOKE_STUB_BIN/$_stub"
    chmod +x "$SMOKE_STUB_BIN/$_stub"
done
unset _stub
export PATH="$SMOKE_STUB_BIN:$PATH"
export TER_SKIP_OMZ=1
trap 'rm -f "$SMOKE_OUTPUT"; rm -rf "$SMOKE_STUB_BIN"' EXIT

fail() {
    echo "  [FAIL] $1"
    FAIL=$((FAIL+1))
}

check_syntax() {
    local f
    for f in "$REPO"/install.sh "$REPO"/bootstrap.sh "$REPO"/smoke.sh "$REPO"/core/*.sh "$REPO"/network/*.sh "$REPO"/user/*.sh "$REPO"/platform/*/*.sh "$REPO"/extras/*.sh; do
        bash -n "$f" || fail "bash syntax: ${f#$REPO/}"
    done
    for f in "$REPO"/make_motd.py "$REPO"/user/*.py; do
        python3 -m py_compile "$f" || fail "Python syntax: ${f#$REPO/}"
    done
}

check_command_list() {
    if python3 - "$REPO" <<'PY'
import glob, json, os, re, sys
repo = sys.argv[1]
internal = {"style_header", "alias_manager_add", "alias_manager_help", "alias_manager_list", "get_lan_ip", "get_state"}
defined = set()
for path in sum((glob.glob(os.path.join(repo, d, "*.sh")) for d in ("core", "network", "user", "platform/*")), []):
    for line in open(path, errors="ignore"):
        if line.lstrip().startswith("#"):
            continue
        defined.update(re.findall(r"^\s*(?:function\s+)?([a-zA-Z][\w-]*)\s*\(\)", line))
        defined.update(re.findall(r"(?:^|;\s*)\s*alias\s+([^=\s]+)=", line))
groups = json.load(open(os.path.join(repo, "manifest.json")))["command_groups"]
listed = {entry.split()[0] for entries in groups.values() for entry in entries}
missing = sorted(defined - listed - internal)
unknown = sorted(listed - defined - {"opencode", "sug"})  # binaries install.sh deploys
if missing or unknown:
    print("    unlisted:", " ".join(missing), "| undefined:", " ".join(unknown))
    sys.exit(1)
PY
    then
        echo "  [ ok ] manifest lists every TER command"
    else
        fail "manifest lists every TER command"
    fi
}

check_profile() {
    local test_home shell
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-profile.XXXXXX") || { fail "could not create profile test directory"; return; }
    mkdir -p "$test_home/fresh/.config/ter" "$test_home/set/.config/ter"
    printf 'MY_NAME=Test User\nTER_REMOTE=srv1\nTER_REMOTE_HOSTS=srv1 srv2\nTER_PROTECTED_APPS=com.example.keep\n' > "$test_home/set/.config/ter/profile.conf"
    for shell in bash zsh; do
        command -v "$shell" >/dev/null 2>&1 || continue
        if ! HOME="$test_home/fresh" SMOKE_HOME="$test_home/fresh" TEST_REPO="$REPO" "$shell" -c "$SMOKE_HOME_FIX"'source "$TEST_REPO/core/01-config.sh"; [ -z "$MY_NAME" ] && [ -z "$TNL_REMOTE" ] && [ -z "$TER_PROTECTED_APPS" ]' \
            || ! HOME="$test_home/set" SMOKE_HOME="$test_home/set" TEST_REPO="$REPO" "$shell" -c "$SMOKE_HOME_FIX"'source "$TEST_REPO/core/01-config.sh"; [ "$MY_NAME" = "Test User" ] && [ "$TNL_REMOTE" = srv1 ] && [ "$TER_REMOTE_HOSTS" = "srv1 srv2" ]'; then
            fail "profile loading ($shell)"
            rm -rf "$test_home"
            return
        fi
    done
    if HOME="$test_home/set" PYTHONPATH="$REPO/user" python3 -c 'from adb_common import protected_packages as p; raise SystemExit(0 if "com.example.keep" in p() and "com.termux" in p() else 1)' \
        && HOME="$test_home/fresh" PYTHONPATH="$REPO/user" python3 -c 'from adb_common import protected_packages as p; raise SystemExit(0 if "com.example.keep" not in p() else 1)' \
        && ! HOME="$test_home/fresh" env -u TNL_REMOTE -u AGY_SYNC_HOST python3 "$REPO/user/swapacc.py" agy sync >/dev/null 2>&1; then
        echo "  [ ok ] per-device profile"
    else
        fail "per-device profile"
    fi
    rm -rf "$test_home"
}

check_profile_transfer() {
    local test_home shell
    gpg --version >/dev/null 2>&1 || { echo "  [skip] profile export/import (gpg unavailable)"; return; }
    for shell in bash zsh; do
        command -v "$shell" >/dev/null 2>&1 || continue
        test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-pt.XXXXXX") || { fail "could not create profile transfer directory"; return; }
        if HOME="$test_home" SMOKE_HOME="$test_home" TEST_REPO="$REPO" TER_SKIP_RELOAD=1 "$shell" -c "$SMOKE_HOME_FIX"'
            source "$TEST_REPO/core/01-config.sh"
            source "$TEST_REPO/user/ter_cmd.sh"
            a="$HOME/old/.config/ter"; mkdir -p "$a" "$HOME/out" "$HOME/.config/ter" "$HOME/.termux"
            printf "MY_NAME=Moved\n" > "$HOME/.config/ter/profile.conf"
            printf "API_KEY=smoke-plaintext-marker\n" > "$HOME/.config/ter/secrets.env"
            printf "font-data\n" > "$HOME/.config/ter/font.ttf"
            printf "stray\n" > "$HOME/.config/ter/not-exported"
            ter profile -h >/dev/null && [ ! -e "$HOME/out/p.gpg" ] || exit 11
            printf "short\nshort\n" | ter profile export "$HOME/out/p.gpg" >/dev/null 2>&1 && exit 12
            printf "passphrase1\npassphrase1\n" | ter profile export "$HOME/out/p.gpg" >/dev/null 2>&1 || exit 13
            grep -q smoke-plaintext-marker "$HOME/out/p.gpg" && exit 14
            printf "passphrase1\npassphrase1\n" | ter profile export "$HOME/out/p.gpg" >/dev/null 2>&1 && exit 15
            printf "MY_NAME=Local\n" > "$HOME/.config/ter/profile.conf"
            printf "wrong-passphrase\n" | ter profile import "$HOME/out/p.gpg" >/dev/null 2>&1 && exit 16
            grep -q Local "$HOME/.config/ter/profile.conf" || exit 17
            rm -f "$HOME/.config/ter/secrets.env" "$HOME/.config/ter/font.ttf"
            ter profile import "$HOME/out/p.gpg" < <(printf "passphrase1\n") >/dev/null 2>&1 || exit 18
            grep -q Moved "$HOME/.config/ter/profile.conf" || exit 19
            grep -q smoke-plaintext-marker "$HOME/.config/ter/secrets.env" || exit 20
            [ "$(cat "$HOME/.termux/font.ttf")" = font-data ] || exit 21
            grep -q Local "$HOME"/.config/ter/backups/profile_import_*/profile.conf || exit 22
            [ "$MY_NAME" = Moved ] || exit 23
            mkdir "$HOME/evil"; printf "x\n" > "$HOME/evil/evil.sh"
            tar -czf - -C "$HOME/evil" evil.sh | gpg --batch --quiet --pinentry-mode loopback --passphrase passphrase1 --symmetric --output "$HOME/out/evil.gpg" || exit 24
            printf "passphrase1\n" | ter profile import "$HOME/out/evil.gpg" >/dev/null 2>&1 && exit 25
            [ ! -e "$HOME/.config/ter/evil.sh" ] || exit 26
            exit 0
        ' >/dev/null 2>&1; then
            echo "  [ ok ] profile export/import ($shell)"
        else
            fail "profile export/import ($shell, step $?)"
        fi
        HOME="$test_home" gpgconf --kill gpg-agent >/dev/null 2>&1
        rm -rf "$test_home"
    done
}

check_isolated_install() {
    local test_home
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-install.XXXXXX") || { fail "could not create install test directory"; return; }
    mkdir -p "$test_home/storage"
    if ! HOME="$test_home" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$REPO/install.sh" >/dev/null 2>&1; then
        fail "isolated install"
        rm -rf "$test_home"
        return
    fi

    printf '%s\n' '# custom' > "$test_home/.shell.d/user/custom-local.sh"
    printf '%s\n' '# retired' > "$test_home/.shell.d/user/retired-module.sh"
    printf 'user/retired-module.sh\0' >> "$test_home/.shell.d/.ter-managed-files"
    printf '%s\n' 'important=true' > "$test_home/.config/ter/private.conf"

    if ! HOME="$test_home" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$REPO/install.sh" >/dev/null 2>&1; then
        fail "isolated upgrade"
        rm -rf "$test_home"
        return
    fi

    local nested_backup
    nested_backup=$(find "$test_home/.config/ter/backups" -path '*/ter_config/backups' -print -quit 2>/dev/null)
    if [ "$(cat "$test_home/.shell.d/.ter-repo")" = "$REPO" ] \
        && [ -f "$test_home/.shell.d/core/00-style.sh" ] \
        && [ -f "$test_home/.bashrc" ] \
        && grep -Fq 'if [ "${TER_LOADED_PID:-}" != "$$" ]; then' "$test_home/.bashrc" \
        && ! grep -Fq 'export TER_LOADED=1' "$test_home/.bashrc" \
        && [ -f "$test_home/.shell.d/.ter-managed-files" ] \
        && [ -f "$test_home/.shell.d/user/custom-local.sh" ] \
        && [ ! -e "$test_home/.shell.d/user/retired-module.sh" ] \
        && find "$test_home/.config/ter/backups" -type f -name private.conf -print -quit | grep -q . \
        && [ -z "$nested_backup" ]; then
        echo "  [ ok ] isolated install + upgrade"
    else
        fail "isolated install + upgrade invariants"
    fi

    local shell loader_rc=0
    for shell in bash zsh; do
        command -v "$shell" >/dev/null 2>&1 || continue
        if [ "$shell" = "bash" ]; then
            HOME="$test_home" TMUX=ter-smoke TER_LOADED=1 TER_LOADED_PID=1 \
                bash --noprofile --norc -c \
                'source "$HOME/.bashrc"; type ter >/dev/null && type apps >/dev/null && type swapacc >/dev/null && type airlink >/dev/null && type url-heal >/dev/null && type qr >/dev/null && type auth-code >/dev/null && type opencode >/dev/null'"$SMOKE_PLATFORM_LOADER_CHECK" \
                || loader_rc=1
        else
            HOME="$test_home" SMOKE_HOME="$test_home" TMUX=ter-smoke TER_LOADED=1 TER_LOADED_PID=1 \
                zsh -f -c \
                "$SMOKE_HOME_FIX"'source "$HOME/.zshrc"; type ter >/dev/null && type apps >/dev/null && type swapacc >/dev/null && type airlink >/dev/null && type url-heal >/dev/null && type qr >/dev/null && type auth-code >/dev/null && type opencode >/dev/null'"$SMOKE_PLATFORM_LOADER_CHECK" \
                || loader_rc=1
        fi
    done
    if [ "$loader_rc" -eq 0 ]; then
        echo "  [ ok ] child-shell command loading"
    else
        fail "child-shell command loading"
    fi

    mkdir "$test_home/.config/ter/install.lock"
    printf '%s\n' "$$" > "$test_home/.config/ter/install.lock/pid"
    if HOME="$test_home" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$REPO/install.sh" >/dev/null 2>&1; then
        fail "concurrent install lock"
    else
        echo "  [ ok ] concurrent install lock"
    fi

    rm -f "$test_home/.config/ter/install.lock/pid"
    rmdir "$test_home/.config/ter/install.lock"
    printf '%s\n' '# rollback marker' >> "$test_home/.shell.d/core/00-style.sh"
    printf '%s\n' '/previous/repository' > "$test_home/.shell.d/.ter-repo"
    printf '%s\n' '{"previous":true}' > "$test_home/.shell.d/manifest.json"
    # The failure is injected through the Termux-only termux.properties copy.
    mkdir -p "$test_home/.termux"
    rm -f "$test_home/.termux/termux.properties"
    ln -s /dev/full "$test_home/.termux/termux.properties"
    if HOME="$test_home" TER_PLATFORM=termux TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
        bash "$REPO/install.sh" >/dev/null 2>&1 \
        || ! grep -q '# rollback marker' "$test_home/.shell.d/core/00-style.sh" \
        || [ "$(cat "$test_home/.shell.d/.ter-repo")" != "/previous/repository" ] \
        || ! grep -q 'previous' "$test_home/.shell.d/manifest.json"; then
        fail "post-deploy failure rollback"
    else
        echo "  [ ok ] post-deploy failure rollback"
    fi

    printf '%s\n' '# ── SHELL.D Modular Loader ──' 'if [ -z "$TER_LOADED" ]; then' '    export PATH="$HOME/.local/bin:$PATH"' 'fi' > "$test_home/.zshrc"
    if HOME="$test_home" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
        bash "$REPO/install.sh" >/dev/null 2>&1 \
        || ! grep -Fq 'if [ -z "$TER_LOADED" ]; then' "$test_home/.zshrc" \
        || grep -Fq 'TER_LOADED_PID' "$test_home/.zshrc"; then
        fail "malformed loader guard rejection"
    else
        echo "  [ ok ] malformed loader guard rejection"
    fi
    rm -rf "$test_home"
}

check_zsh_setup() {
    local test_home base repo
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-zsh.XXXXXX") || { fail "could not create zsh test directory"; return; }
    base="$test_home/remote"
    for repo in ohmyzsh/ohmyzsh zsh-users/zsh-autosuggestions zsh-users/zsh-syntax-highlighting; do
        mkdir -p "$base/$repo.git"
        git -C "$base/$repo.git" init -q
        git -C "$base/$repo.git" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
    done
    run_zsh_install() {
        HOME="$1" TER_PLATFORM=termux TER_SKIP_OMZ=0 TER_OMZ_GIT_BASE="$2" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
            bash "$REPO/install.sh" >/dev/null 2>&1
    }

    mkdir -p "$test_home/fresh/.termux" "$test_home/fresh/storage"
    if run_zsh_install "$test_home/fresh" "file://$base" \
        && run_zsh_install "$test_home/fresh" "file://$base" \
        && [ -d "$test_home/fresh/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git" ] \
        && [ -d "$test_home/fresh/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting/.git" ] \
        && [ "$(readlink "$test_home/fresh/.termux/shell")" = "$(command -v zsh)" ] \
        && cmp -s "$REPO/colors.properties" "$test_home/fresh/.termux/colors.properties" \
        && [ ! -e "$test_home/fresh/.termux/font.ttf" ] \
        && [ "$(grep -c '^# ── TER Zsh Setup ──$' "$test_home/fresh/.zshrc")" = 1 ] \
        && [ "$(grep -n 'TER Zsh Setup' "$test_home/fresh/.zshrc" | head -1 | cut -d: -f1)" -lt "$(grep -n 'SHELL.D Modular Loader' "$test_home/fresh/.zshrc" | head -1 | cut -d: -f1)" ] \
        && HOME="$test_home/fresh" zsh -n "$test_home/fresh/.zshrc"; then
        echo "  [ ok ] fresh zsh setup"
    else
        fail "fresh zsh setup"
    fi

    mkdir -p "$test_home/kept/.termux" "$test_home/kept/.config/ter" "$test_home/kept/storage"
    ln -s /bin/custom-shell "$test_home/kept/.termux/shell"
    printf 'mine\n' > "$test_home/kept/.termux/font.ttf"
    printf 'foreground=#111111\n' > "$test_home/kept/.termux/colors.properties"
    printf 'export ZSH="$HOME/.oh-my-zsh"\n' > "$test_home/kept/.zshrc"
    if run_zsh_install "$test_home/kept" "file://$test_home/missing" \
        && [ "$(readlink "$test_home/kept/.termux/shell")" = /bin/custom-shell ] \
        && [ "$(cat "$test_home/kept/.termux/font.ttf")" = mine ] \
        && grep -q '#111111' "$test_home/kept/.termux/colors.properties" \
        && ! grep -q 'TER Zsh Setup' "$test_home/kept/.zshrc" \
        && [ ! -e "$test_home/kept/.oh-my-zsh" ]; then
        echo "  [ ok ] existing shell setup kept, failed download tolerated"
    else
        fail "existing shell setup kept, failed download tolerated"
    fi

    mkdir -p "$test_home/custom/.termux" "$test_home/custom/storage"
    printf 'setopt NO_BEEP\n' > "$test_home/custom/.zshrc"
    if run_zsh_install "$test_home/custom" "file://$base" \
        && ! grep -q 'TER Zsh Setup' "$test_home/custom/.zshrc" \
        && grep -q 'SHELL.D Modular Loader' "$test_home/custom/.zshrc"; then
        echo "  [ ok ] custom .zshrc not modified beyond loader"
    else
        fail "custom .zshrc not modified beyond loader"
    fi

    mkdir -p "$test_home/device/.termux" "$test_home/device/.config/ter" "$test_home/device/storage"
    printf 'device-font\n' > "$test_home/device/.config/ter/font.ttf"
    printf 'foreground=#222222\n' > "$test_home/device/.config/ter/colors.properties"
    if run_zsh_install "$test_home/device" "file://$base" \
        && [ "$(cat "$test_home/device/.termux/font.ttf")" = device-font ] \
        && grep -q '#222222' "$test_home/device/.termux/colors.properties" \
        && printf 'picked\n' > "$test_home/device/.termux/font.ttf" \
        && printf 'foreground=#333333\n' > "$test_home/device/.termux/colors.properties" \
        && run_zsh_install "$test_home/device" "file://$base" \
        && [ "$(cat "$test_home/device/.termux/font.ttf")" = picked ] \
        && grep -q '#333333' "$test_home/device/.termux/colors.properties"; then
        echo "  [ ok ] per-device font and colors seed once"
    else
        fail "per-device font and colors seed once"
    fi
    rm -rf "$test_home"
}

check_tmux_opt_in() {
    local test_home shell
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-tmux.XXXXXX") || { fail "could not create tmux test directory"; return; }
    mkdir -p "$test_home/fresh/storage" "$test_home/kept/storage" "$test_home/kept/.config/ter" "$test_home/opt/storage"

    if HOME="$test_home/fresh" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
        bash "$REPO/install.sh" --minimal >/dev/null 2>&1 \
        && [ -L "$test_home/fresh/.tmux.conf" ] \
        && [ -f "$test_home/fresh/.config/ter/tmux.conf" ] \
        && ! grep -qs 'TMUX_AUTOSTART=true' "$test_home/fresh/.config/ter/startup.conf"; then
        echo "  [ ok ] core has tmux config, autostart off"
    else
        fail "core has tmux config, autostart off"
    fi

    printf '# custom tmux config\n' > "$test_home/kept/.config/ter/tmux.conf"
    ln -s "$test_home/kept/.config/ter/tmux.conf" "$test_home/kept/.tmux.conf"
    if HOME="$test_home/kept" TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
        bash "$REPO/install.sh" >/dev/null 2>&1 \
        && [ -L "$test_home/kept/.tmux.conf" ] \
        && [ "$(cat "$test_home/kept/.config/ter/tmux.conf")" = "# custom tmux config" ]; then
        echo "  [ ok ] existing tmux config preserved"
    else
        fail "existing tmux config preserved"
    fi

    if HOME="$test_home/opt" TER_WITH_TMUX=1 TER_SKIP_PKG=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 \
        bash "$REPO/install.sh" >/dev/null 2>&1 \
        && [ -L "$test_home/opt/.tmux.conf" ] \
        && cmp -s "$REPO/tmux.conf.template" "$test_home/opt/.config/ter/tmux.conf" \
        && grep -qx 'TMUX_AUTOSTART=true' "$test_home/opt/.config/ter/startup.conf"; then
        echo "  [ ok ] tmux opt-in install"
    else
        fail "tmux opt-in install"
    fi

    for shell in bash zsh; do
        command -v "$shell" >/dev/null 2>&1 || continue
        mkdir -p "$test_home/theme-$shell"
        if HOME="$test_home/theme-$shell" SMOKE_HOME="$test_home/theme-$shell" TEST_REPO="$REPO" "$shell" $([ "$shell" = bash ] && echo --noprofile --norc || echo -f) -c "$SMOKE_HOME_FIX"'
            source "$TEST_REPO/core/01-config.sh"
            source "$TEST_REPO/core/tmux_setup.sh"
            source "$TEST_REPO/user/ter_cmd.sh"
            ter toggle tmux >/dev/null 2>&1 && exit 1
            _ter_set_theme c >/dev/null || exit 1
            _ter_theme_next >/dev/null || exit 1
            [ "$(_ter_current_theme)" = "Midnight Indigo & Soft Lavender" ] || exit 1
            [ ! -e "$HOME/.tmux.conf" ]
        ' >/dev/null 2>&1; then
            echo "  [ ok ] theme rotation without tmux ($shell)"
        else
            fail "theme rotation without tmux ($shell)"
        fi
    done

    mkdir -p "$test_home/cmd/.config/ter"
    printf 'WELCOME_DASHBOARD=false\nOPTIMIZE_STATUS=true' > "$test_home/cmd/.config/ter/startup.conf"
    if HOME="$test_home/cmd" TER_REPO_DIR="$REPO" TER_SKIP_PKG=1 bash --noprofile --norc -c '
        source "$TER_REPO_DIR/core/01-config.sh"
        source "$TER_REPO_DIR/core/tmux_setup.sh"
        source "$TER_REPO_DIR/user/ter_cmd.sh"
        ter tmux enable >/dev/null || exit 1
        [ -L "$HOME/.tmux.conf" ] || exit 1
        grep -qx "TMUX_AUTOSTART=true" "$HOME/.config/ter/startup.conf" || exit 1
        ter tmux disable >/dev/null || exit 1
        grep -qx "TMUX_AUTOSTART=false" "$HOME/.config/ter/startup.conf" || exit 1
        grep -qx "WELCOME_DASHBOARD=false" "$HOME/.config/ter/startup.conf" || exit 1
        grep -qx "OPTIMIZE_STATUS=true" "$HOME/.config/ter/startup.conf" || exit 1
        [ -f "$HOME/.config/ter/tmux.conf" ]
    ' >/dev/null 2>&1; then
        echo "  [ ok ] ter tmux enable/disable"
    else
        fail "ter tmux enable/disable"
    fi
    rm -rf "$test_home"
}

check_optional_defaults() {
    local test_home
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-optional.XXXXXX") || { fail "could not create optional test directory"; return; }
    mkdir -p "$test_home/storage"
    if TEST_HOME="$test_home" TEST_REPO="$REPO" bash --noprofile --norc -c '
        pkg() { echo "$*" >> "$TEST_HOME/pkg.log"; case "$*" in *" neovim "*) [ "${PKG_FAIL_STANDARD:-0}" != "1" ] ;; esac; }
        dpkg() { return 1; }
        export -f pkg dpkg
        run() { HOME="$TEST_HOME" TER_PLATFORM=termux TER_SKIP_AGY=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$TEST_REPO/install.sh" "$@" >/dev/null 2>&1; }
        run --minimal || exit 1
        grep -qw android-tools "$TEST_HOME/pkg.log" && grep -qw rsync "$TEST_HOME/pkg.log" || exit 1
        ! grep -qw neovim "$TEST_HOME/pkg.log" || exit 1
        : > "$TEST_HOME/pkg.log"
        run --with android || exit 1
        grep -qw apksigner "$TEST_HOME/pkg.log" && ! grep -qw neovim "$TEST_HOME/pkg.log" || exit 1
        : > "$TEST_HOME/pkg.log"
        run || exit 1
        grep -qw apksigner "$TEST_HOME/pkg.log" || exit 1
        : > "$TEST_HOME/pkg.log"
        run --all --skip-ai || exit 1
        grep -qw neovim "$TEST_HOME/pkg.log" && grep -qw ollama "$TEST_HOME/pkg.log" || exit 1
        awk "/glibc-repo/ && !r {r=NR} /^update/ && !u {u=NR} /glibc-runner/ && !g {g=NR} END {exit !(r && u && g && r < u && u < g)}" "$TEST_HOME/pkg.log" || exit 1
        PKG_FAIL_STANDARD=1 run --all --skip-ai || exit 1
        ! run --with not-a-bundle || exit 1
        # NT/Linux get the same general tools; only Termux-specific packages are dropped.
        # Functions, not PATH stubs: install.sh puts Termux bin first on PATH.
        mkdir -p "$TEST_HOME/nt"
        apt-get() { echo "$*" >> "$TEST_HOME/apt.log"; }
        apt-cache() { return 0; }
        sudo() { shift; "$@"; }
        export -f apt-get apt-cache sudo
        nt() { HOME="$TEST_HOME/nt" TER_PLATFORM=nt TER_SKIP_AGY=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$TEST_REPO/install.sh" "$@" >/dev/null 2>&1; }
        nt || exit 1
        grep -qw rsync "$TEST_HOME/apt.log" && grep -qw ripgrep "$TEST_HOME/apt.log" && grep -qw neovim "$TEST_HOME/apt.log" || exit 1
        ! grep -qw -e termux-api -e proot-distro -e resolv-conf "$TEST_HOME/apt.log"
    '; then
        echo "  [ ok ] package tiers and bundle selection"
    else
        fail "package tiers and bundle selection"
    fi

    mkdir -p "$test_home/menu/storage"
    if TEST_HOME="$test_home/menu" TEST_REPO="$REPO" bash --noprofile --norc -c '
        pkg() { echo "$*" >> "$TEST_HOME/pkg.log"; }
        dpkg() { return 1; }
        export -f pkg dpkg
        run() { HOME="$TEST_HOME" TER_PLATFORM=termux TER_MENU_INPUT="$TEST_HOME/answers" TER_MENU_OUTPUT=/dev/null TER_SKIP_AGY=1 TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$TEST_REPO/install.sh" "$@" >/dev/null 2>&1; }
        conf="$TEST_HOME/.config/ter/bundles.conf"
        printf "x\ny\nn\nc\nn\ny\ns\n" > "$TEST_HOME/answers"
        run --choose || exit 1
        [ "$(cat "$conf")" = "standard android" ] || exit 1
        grep -qw dx "$TEST_HOME/pkg.log" && ! grep -qw apksigner "$TEST_HOME/pkg.log" || exit 1
        : > "$TEST_HOME/pkg.log"
        run || exit 1
        ! grep -qw apksigner "$TEST_HOME/pkg.log" || exit 1
        : > "$TEST_HOME/pkg.log"
        run --with android || exit 1
        grep -qw apksigner "$TEST_HOME/pkg.log" || exit 1
        printf "a\n" > "$TEST_HOME/answers"
        run --choose --skip-ai || exit 1
        [ "$(cat "$conf")" = "standard ai android network dev media-ml" ] || exit 1
        : > "$TEST_HOME/answers"
        run --choose --skip-ai || exit 1
        [ "$(cat "$conf")" = "standard" ]
    '; then
        echo "  [ ok ] interactive yes/no/all/skip/choose menu"
    else
        fail "interactive yes/no/all/skip/choose menu"
    fi

    if HOME="$test_home" TEST_REPO="$REPO" bash --noprofile --norc -c '
        shopt -s expand_aliases
        rm -f "$HOME/.config/ter/aliases.local.sh"
        source "$TEST_REPO/user/aliases.sh" || exit 1
        alias ter-smoke-local >/dev/null 2>&1 && exit 1
        mkdir -p "$HOME/.config/ter"
        echo "alias ter-smoke-local=true" > "$HOME/.config/ter/aliases.local.sh"
        source "$TEST_REPO/user/aliases.sh" || exit 1
        alias ter-smoke-local >/dev/null 2>&1
    ' >/dev/null 2>&1; then
        echo "  [ ok ] per-device aliases"
    else
        fail "per-device aliases"
    fi
    rm -rf "$test_home"
}

check_package_failure() {
    local test_home
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-pkg-fail.XXXXXX") || { fail "could not create package test directory"; return; }
    mkdir -p "$test_home/storage"
    if TEST_HOME="$test_home" TEST_REPO="$REPO" bash --noprofile --norc -c '
        pkg() { return 1; }
        export -f pkg
        HOME="$TEST_HOME" TER_PLATFORM=termux TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$TEST_REPO/install.sh" >/dev/null 2>&1
    '; then
        fail "required package failure propagation"
    else
        echo "  [ ok ] required package failure propagation"
    fi
    rm -rf "$test_home"
}

run_in() {
    local shell="$1"
    local label="$2"
    if ! command -v "$shell" >/dev/null 2>&1; then
        echo "  [skip] $label not installed"
        return
    fi

    local rc=0
    "$shell" --noprofile --norc 2>/dev/null -c '
        smoke_failed=0
        shopt -s expand_aliases 2>/dev/null
        export TER_PLATFORM_DIR='"$REPO"'/platform
        for dir in core network user; do
            for f in '"$REPO"'/$dir/*.sh; do
                [ -f "$f" ] || continue
                # shellcheck disable=SC1090
                source "$f" 2>/dev/null || { echo "SOURCE_FAIL:$f"; smoke_failed=1; }
            done
        done
        for cmd in '"$EXPECT"'; do
            type "$cmd" >/dev/null 2>&1 || { echo "MISSING:$cmd"; smoke_failed=1; }
        done
        [ "$smoke_failed" -eq 0 ] || exit 1
        echo SMOKE_COMPLETE
    ' > "$SMOKE_OUTPUT" 2>&1 || rc=$?

    if [ "$rc" -ne 0 ] || ! grep -q '^SMOKE_COMPLETE$' "$SMOKE_OUTPUT" \
        || grep -q "^SOURCE_FAIL\|^MISSING" "$SMOKE_OUTPUT"; then
        echo "  [FAIL] $label:"
        sed 's/^/    /' "$SMOKE_OUTPUT"
        FAIL=$((FAIL+1))
    else
        echo "  [ ok ] $label"
    fi
    : > "$SMOKE_OUTPUT"
}

check_adb_validation() {
    local adb_test_dir
    # shellcheck disable=SC1090
    source "$REPO/network/adb_connect.sh"
    if _adbcon_valid_ipv4 "192.168.1.10" \
        && ! _adbcon_valid_ipv4 "256.1.1.1" \
        && ! _adbcon_valid_ipv4 "1.2.3" \
        && _adbcon_valid_port "1" \
        && _adbcon_valid_port "65535" \
        && ! _adbcon_valid_port "0" \
        && ! _adbcon_valid_port "65536" \
        && _adbcon_valid_pair_code "123456" \
        && ! _adbcon_valid_pair_code "12345" \
        && ! _adbcon_valid_pair_code "12ab56" \
        && PATH=/nonexistent adbcon --help >/dev/null \
        && ! adbcon --unknown >/dev/null 2>&1; then
        echo "  [ ok ] adb input validation"
    else
        fail "adb input validation"
        return
    fi

    adb_test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-adb-timeout.XXXXXX") || { fail "could not create adb timeout test directory"; return; }
    printf '%s\n' '#!/bin/sh' 'sleep 2' > "$adb_test_dir/adb"
    chmod +x "$adb_test_dir/adb"
    if PATH="$adb_test_dir:$PATH" ADBCON_TIMEOUT_SECONDS=1 _adbcon_timed devices >/dev/null 2>&1; then
        fail "adb timeout enforcement"
    else
        echo "  [ ok ] adb timeout enforcement"
    fi
    if _adbcon_pair_succeeded 0 "Successfully paired to 192.168.1.2:12345" \
        && ! _adbcon_pair_succeeded 0 "device is not paired" \
        && ! _adbcon_pair_succeeded 1 "Successfully paired"; then
        echo "  [ ok ] adb pairing result validation"
    else
        fail "adb pairing result validation"
    fi
    if (
        _adbcon_timed() { [ "$1" != "kill-server" ]; }
        adbcon disconnect >/dev/null 2>&1
    ); then
        fail "adb disconnect failure propagation"
    else
        echo "  [ ok ] adb disconnect failure propagation"
    fi

    # With no device and non-tty stdin, adbcon must exit instead of prompting.
    if (
        XDG_CONFIG_HOME="$adb_test_dir"
        _adbcon_timed() { return 1; }
        adbcon </dev/null
    ) >"$SMOKE_OUTPUT" 2>&1; then
        fail "adb non-interactive guard"
    elif grep -q "not a TTY" "$SMOKE_OUTPUT"; then
        echo "  [ ok ] adb non-interactive guard"
    else
        fail "adb non-interactive guard"
    fi
    : > "$SMOKE_OUTPUT"

    _adbcon_parse_endpoint "192.168.1.5:42587"
    local ep_ip="$PARSED_IP" ep_port="$PARSED_PORT"
    _adbcon_parse_endpoint ":42587"
    local ep_port2="$PARSED_PORT"
    if [ "$ep_ip" = "192.168.1.5" ] && [ "$ep_port" = "42587" ] && [ "$ep_port2" = "42587" ] \
        && adbcon status >/dev/null 2>&1; then
        echo "  [ ok ] adb endpoint parsing & status"
    else
        fail "adb endpoint parsing & status"
    fi

    # Port scan must report only ports that speak ADB, not every open port.
    if command -v python3 >/dev/null 2>&1; then
        local scan_out
        scan_out=$(ADB_SH="$REPO/network/adb_connect.sh" python3 - <<'PY' 2>/dev/null
import os, socket, subprocess, threading
def serve(reply):
    s = socket.socket()
    for port in range(48000, 49999):  # inside the 30000-50000 scan range
        try:
            s.bind(("127.0.0.1", port)); break
        except OSError:
            continue
    s.listen(4)
    def loop():
        while True:
            c, _ = s.accept()
            try:
                c.recv(64)
                if reply: c.sendall(reply)
            finally:
                c.close()
    threading.Thread(target=loop, daemon=True).start()
    return s.getsockname()[1]
fake_adb, other = serve(b"STLS" + bytes(20)), serve(b"")
out = subprocess.run(["bash", "-c", '. "$1"; _adbcon_scan_ports 127.0.0.1', "_",
                      os.environ["ADB_SH"]], capture_output=True, text=True).stdout.split()
print("ok" if str(fake_adb) in out and str(other) not in out else "bad", fake_adb, other)
PY
)
        if [ "${scan_out%% *}" = "ok" ]; then
            echo "  [ ok ] adb port scan protocol filter"
        else
            fail "adb port scan protocol filter"
        fi
    fi
    rm -rf "$adb_test_dir"
}

check_net_heal() {
    local test_dir prefix hosts ok dns mode before after
    test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-net-heal.XXXXXX") || { fail "could not create net-heal test dir"; return; }
    prefix="$test_dir/prefix"
    hosts="$prefix/etc/hosts"
    mkdir -p "$prefix/etc"

    # Source the shared module in a clean shell: it heals once at source time,
    # exactly like the loader, and "$2" forces a refresh.
    heal() {
        PREFIX="$1" bash --noprofile --norc -c '. "$1"; _ter_heal_dns "$2"' _ "$REPO/core/net_heal.sh" "${2:-}"
    }

    dns=0
    python3 -c 'import socket; socket.gethostbyname("oauth2.googleapis.com")' >/dev/null 2>&1 && dns=1
    [ "$dns" -eq 1 ] || echo "  [note] net-heal: no DNS here, skipping pin/TTL assertions"

    # Legacy layout: unmarked header + bare pins + user lines, empty resolv.conf.
    : > "$prefix/etc/resolv.conf"
    printf '%s\n' \
        '127.0.0.1 localhost' \
        '10.9.9.9 keep.example.test' \
        '# Auto-resolved Google API hosts for glibc/Go network stability' \
        '203.0.113.9 oauth2.googleapis.com' \
        '203.0.113.9 accounts.google.com' \
        > "$hosts"
    chmod 640 "$hosts"

    heal "$prefix" --force >/dev/null 2>&1
    heal "$prefix" --force >/dev/null 2>&1

    ok=1
    # Legacy pins and their header are pruned whether or not DNS works.
    grep -qF 'Auto-resolved Google API hosts' "$hosts" && ok=0
    grep -qF '203.0.113.9' "$hosts" && ok=0
    [ "$(grep -c ' oauth2\.googleapis\.com$' "$hosts")" -le 1 ] || ok=0
    # Unmanaged lines survive the rewrite.
    grep -qxF '127.0.0.1 localhost' "$hosts" || ok=0
    grep -qxF '10.9.9.9 keep.example.test' "$hosts" || ok=0
    # Repeated runs never duplicate the managed block.
    [ "$(grep -cF '# >>> TER net-heal >>>' "$hosts")" -le 1 ] || ok=0
    [ "$(grep -cF '# <<< TER net-heal <<<' "$hosts")" -le 1 ] || ok=0
    if [ "$dns" -eq 1 ]; then
        [ "$(grep -cF '# >>> TER net-heal >>>' "$hosts")" = "1" ] || ok=0
        grep -q '^# TER net-heal stamp [0-9]' "$hosts" || ok=0
        grep -q ' oauth2\.googleapis\.com$' "$hosts" || ok=0
    fi
    # The atomic replace must keep the file mode.
    mode=$(stat -c %a "$hosts" 2>/dev/null || true)
    [ -z "$mode" ] || [ "$mode" = "640" ] || ok=0
    # A missing resolver gets seeded...
    grep -q '^nameserver ' "$prefix/etc/resolv.conf" || ok=0
    # ...but a configured one is never clobbered.
    printf 'nameserver 9.9.9.9\n' > "$prefix/etc/resolv.conf"
    heal "$prefix" >/dev/null 2>&1
    [ "$(cat "$prefix/etc/resolv.conf")" = "nameserver 9.9.9.9" ] || ok=0
    if [ "$dns" -eq 1 ]; then
        # A fresh block costs no lookup: a plain startup pass leaves it untouched.
        before=$(cksum < "$hosts")
        heal "$prefix" >/dev/null 2>&1
        after=$(cksum < "$hosts")
        [ "$before" = "$after" ] || ok=0
        # Past the TTL the stale block is repinned.
        sed -i 's/^# TER net-heal stamp [0-9]*/# TER net-heal stamp 0/' "$hosts"
        # Guard against a vacuous assertion if the stamp format ever changes.
        grep -q '^# TER net-heal stamp 0 ' "$hosts" || ok=0
        heal "$prefix" >/dev/null 2>&1
        grep -q '^# TER net-heal stamp 0 ' "$hosts" && ok=0
    fi

    if [ "$ok" -eq 1 ]; then
        echo "  [ ok ] net-heal hosts block, TTL refresh & legacy pruning"
    else
        fail "net-heal hosts block, TTL refresh & legacy pruning"
    fi
    rm -rf "$test_dir"
}

check_codext_scope() {
    local test_home
    # shellcheck disable=SC1090
    source "$REPO/platform/termux/codext.sh"
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-codext.XXXXXX") || { fail "could not create codext test directory"; return; }
    printf '%s\n' 'Port 8888' > "$test_home/tinyproxy.conf"
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$test_home/codex"
    chmod +x "$test_home/codex"

    if (
        curl() { printf '%s\n' '<title>Stats [tinyproxy]</title>'; }
        _codext_proxy_ready 8888
    ) && ! (
        curl() { printf '%s\n' 'unrelated service'; }
        _codext_proxy_ready 8888
    ); then
        echo "  [ ok ] codext listener ownership"
    else
        fail "codext listener ownership"
    fi

    if CODEXT_TINYPROXY_CONFIG="$test_home/tinyproxy.conf" CODEXT_BIN="$test_home/codex" TER_SOURCE="$REPO" \
        bash --noprofile --norc -c '
            before_http=${HTTP_PROXY-__unset__}
            before_ssl=${SSL_CERT_FILE-__unset__}
            source "$TER_SOURCE/platform/termux/codext.sh"
            tinyproxy() { return 0; }
            _codext_proxy_ready() { return 0; }
            codext || exit 1
            [ "${HTTP_PROXY-__unset__}" = "$before_http" ] &&
                [ "${SSL_CERT_FILE-__unset__}" = "$before_ssl" ]
        '; then
        echo "  [ ok ] codext environment scope"
    else
        fail "codext environment scope"
    fi
    rm -rf "$test_home"
}

check_tab_title() {
    local test_home
    # Titles are off by default on NT/Linux; the formatting tests below need
    # them on. The gating tests further down set TER_TAB_TITLE themselves.
    local TER_TAB_TITLE=1
    # shellcheck disable=SC1090
    source "$REPO/user/tab_title.sh"
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-title.XXXXXX") || { fail "could not create tab_title test directory"; return; }

    # Test title control-character sanitization
    local raw_title expected_title
    raw_title=$(
        unset TMUX
        _ter_set_title "$(printf 'evil\007\033]2;pwn\007')"
    )
    expected_title=$(printf '\033]0;evil]2;pwn\007')
    if [ "$raw_title" != "$expected_title" ]; then
        fail "tab_title control character sanitization"
        rm -rf "$test_home"
        return
    fi

    # Test preexec command formatting
    local captured=""
    _ter_set_title() { captured="$1"; }
    _ter_where() { echo "phone"; }
    _ter_short_pwd() { echo "…ter"; }

    _ter_preexec_title "   adb devices"
    if [ "$captured" != "📱/adb:devices/…ter" ]; then
        fail "tab_title adb single subcommand parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "adb -s 192.168.1.5:5555 shell"
    if [ "$captured" != "📱/adb:shell/…ter" ]; then
        fail "tab_title adb options parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "ssh -p 2222 user@oracle-server.internal"
    if [ "$captured" != "☁️/oracle-server" ]; then
        fail "tab_title ssh hostname parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "vim -u NONE /tmp/test.txt"
    if [ "$captured" != "📱/vim/test.txt" ]; then
        fail "tab_title editor flag parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "FOO=1 bar=2 claude"
    if [ "$captured" != "✦ claude ✦ 📱/…ter" ]; then
        fail "tab_title env prefix parsing"
        rm -rf "$test_home"
        return
    fi

    # Standalone variable assignment should not crash/loop and should not alter tab title
    captured="INITIAL_TITLE"
    _ter_preexec_title "A=1"
    if [ "$captured" != "INITIAL_TITLE" ]; then
        fail "tab_title standalone assignment handling"
        rm -rf "$test_home"
        return
    fi

    # SSH with -o Option=Value must not strip ssh command
    _ter_preexec_title "ssh -o StrictHostKeyChecking=no user@oracle-server.internal"
    if [ "$captured" != "☁️/oracle-server" ]; then
        fail "tab_title ssh options with equals parsing"
        rm -rf "$test_home"
        return
    fi

    # Generic command with arguments containing equals sign
    _ter_preexec_title "git config user.email=foo@bar.com"
    if [ "$captured" != "📱/git/…ter" ]; then
        fail "tab_title command with equals argument parsing"
        rm -rf "$test_home"
        return
    fi

    # Wrapper + env assignment chaining
    _ter_preexec_title "sudo FOO=bar vim /tmp/test.txt"
    if [ "$captured" != "📱/vim/test.txt" ]; then
        fail "tab_title sudo + env wrapper parsing"
        rm -rf "$test_home"
        return
    fi

    # Wrapper with CLI flags
    _ter_preexec_title "sudo -u postgres psql"
    if [ "$captured" != "📱/psql/…ter" ]; then
        fail "tab_title sudo with option argument parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "sudo -E vim /tmp/test.txt"
    if [ "$captured" != "📱/vim/test.txt" ]; then
        fail "tab_title sudo with boolean flag parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "env -i FOO=bar python3 script.py"
    if [ "$captured" != "📱/python3/script.py" ]; then
        fail "tab_title env wrapper with flags parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "sudo --preserve-env vim /tmp/test.txt"
    if [ "$captured" != "📱/vim/test.txt" ]; then
        fail "tab_title sudo with long flag parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "sudo --user=postgres psql"
    if [ "$captured" != "📱/psql/…ter" ]; then
        fail "tab_title sudo with long option equals parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "sudo --user postgres psql"
    if [ "$captured" != "📱/psql/…ter" ]; then
        fail "tab_title sudo with long option arg parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "env --ignore-environment python3 script.py"
    if [ "$captured" != "📱/python3/script.py" ]; then
        fail "tab_title env with long flag parsing"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "oc"
    if [ "$captured" != "✦ oc ✦ 📱/…ter" ]; then
        fail "tab_title opencode hijack"
        rm -rf "$test_home"
        return
    fi

    _ter_preexec_title "opencode run --continue"
    if [ "$captured" != "✦ opencode ✦ 📱/…ter" ]; then
        fail "tab_title opencode arg parsing"
        rm -rf "$test_home"
        return
    fi

    # Test PS1 escape cleanup (both string representation and literal escape bytes, OSC 0 and OSC 2)
    BASH_VERSION="5.2.0"
    PS1='\[\e]0;\u@\h: \w\a\]\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ '
    _ter_sanitize_ps1
    if [ "$PS1" != '\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ ' ]; then
        fail "tab_title PS1 title stripping (escaped OSC 0)"
        rm -rf "$test_home"
        return
    fi

    PS1='\[\e]2;\u@\h: \w\a\]\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ '
    _ter_sanitize_ps1
    if [ "$PS1" != '\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ ' ]; then
        fail "tab_title PS1 title stripping (escaped OSC 2)"
        rm -rf "$test_home"
        return
    fi

    PS1=$(printf '\033]0;ubuntu\007\\[\\033[01;32m\\]\\u@\\h\\[\\033[00m\\]:\\w\\$ ')
    _ter_sanitize_ps1
    if [ "$PS1" != '\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ ' ]; then
        fail "tab_title PS1 title stripping (literal bytes OSC 0)"
        rm -rf "$test_home"
        return
    fi

    PS1=$(printf '\033]2;ubuntu\007\\[\\033[01;32m\\]\\u@\\h\\[\\033[00m\\]:\\w\\$ ')
    _ter_sanitize_ps1
    if [ "$PS1" != '\[\033[01;32m\]\u@\h\[\033[00m\]:\w\$ ' ]; then
        fail "tab_title PS1 title stripping (literal bytes OSC 2)"
        rm -rf "$test_home"
        return
    fi

    # Test startup.conf without trailing newline
    mkdir -p "$test_home/.config/ter"
    printf 'TMUX_AUTOSTART=false\nWELCOME_DASHBOARD=false\nOPTIMIZE_STATUS=true' > "$test_home/.config/ter/startup.conf"
    (
        HOME="$test_home"
        source "$REPO/core/01-config.sh"
        if [ "$TMUX_AUTOSTART" != "false" ] || [ "$WELCOME_DASHBOARD" != "false" ] || [ "$OPTIMIZE_STATUS" != "true" ]; then
            exit 1
        fi
    )
    if [ $? -ne 0 ]; then
        fail "startup.conf parsing without trailing newline"
        rm -rf "$test_home"
        return
    fi

    # Test platform/client gating for Termux-specific tab titles
    if (unset TER_TAB_TITLE SSH_CONNECTION SSH_CLIENT LC_TER_CLIENT; TER_PLATFORM=nt _ter_tab_title_enabled); then
        fail "tab_title should be disabled on nt"
        rm -rf "$test_home"; return
    fi
    if (unset TER_TAB_TITLE SSH_CONNECTION SSH_CLIENT LC_TER_CLIENT; TER_PLATFORM=linux _ter_tab_title_enabled); then
        fail "tab_title should be disabled on plain linux"
        rm -rf "$test_home"; return
    fi
    if ! (unset TER_TAB_TITLE SSH_CONNECTION SSH_CLIENT LC_TER_CLIENT; TER_PLATFORM=termux _ter_tab_title_enabled); then
        fail "tab_title should be enabled on termux"
        rm -rf "$test_home"; return
    fi
    if (unset TER_TAB_TITLE SSH_CONNECTION; SSH_CLIENT="1 2 3" LC_TER_CLIENT=nt _ter_tab_title_enabled); then
        fail "tab_title should be disabled when SSHing from nt"
        rm -rf "$test_home"; return
    fi
    if ! (unset TER_TAB_TITLE SSH_CONNECTION; SSH_CLIENT="1 2 3" LC_TER_CLIENT=termux _ter_tab_title_enabled); then
        fail "tab_title should be enabled when SSHing from termux"
        rm -rf "$test_home"; return
    fi
    if (unset TER_TAB_TITLE SSH_CONNECTION; SSH_CLIENT="1 2 3" LC_TER_CLIENT="" _ter_tab_title_enabled); then
        fail "tab_title should be disabled for unknown SSH client"
        rm -rf "$test_home"; return
    fi
    if ! (TER_TAB_TITLE=1 TER_PLATFORM=nt _ter_tab_title_enabled); then
        fail "tab_title TER_TAB_TITLE=1 override"
        rm -rf "$test_home"; return
    fi
    if (TER_TAB_TITLE=0 TER_PLATFORM=termux _ter_tab_title_enabled); then
        fail "tab_title TER_TAB_TITLE=0 override"
        rm -rf "$test_home"; return
    fi

    echo "  [ ok ] tab_title behavioral validation"
    rm -rf "$test_home"
}

check_swapacc() {
    local test_dir test_home
    test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-agy.XXXXXX") || { fail "could not create agy test dir"; return; }
    local token_file="$test_dir/antigravity-oauth-token"
    local accounts_dir="$test_dir/accounts"

    mkdir -p "$accounts_dir"
    printf '{"id_token_email": "acc1@example.com", "token": {"expiry": "2026-10-30T10:00:00Z", "refresh_token": "ref1"}}' > "$token_file"

    if ! AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save >/dev/null 2>&1 \
        || [ ! -f "$accounts_dir/ac/antigravity-oauth-token" ]; then
        fail "swapacc agy bare save"
        rm -rf "$test_dir"
        return
    fi

    printf '{"id_token_email": "acc2@example.com", "token": {"expiry": "2026-10-30T10:00:00Z", "refresh_token": "ref2"}}' > "$token_file"
    AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save custom2 >/dev/null 2>&1
    if [ ! -f "$accounts_dir/custom2/antigravity-oauth-token" ]; then
        fail "swapacc agy custom alias save"
        rm -rf "$test_dir"
        return
    fi

    if AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save ac >/dev/null 2>&1 \
        || ! grep -q "acc1@example.com" "$accounts_dir/ac/antigravity-oauth-token"; then
        fail "swapacc agy overwrite protection"
        rm -rf "$test_dir"
        return
    fi

    if AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save dup2 >/dev/null 2>&1; then
        fail "swapacc agy duplicate email check"
        rm -rf "$test_dir"
        return
    fi

    if ! AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save >/dev/null 2>&1 \
        || ! grep -q "acc1@example.com" "$accounts_dir/ac/antigravity-oauth-token" \
        || ! grep -q "acc2@example.com" "$accounts_dir/custom2/antigravity-oauth-token"; then
        fail "swapacc agy bare save update"
        rm -rf "$test_dir"
        return
    fi

    printf '{"id_token_email": "acct3@example.com", "token": {"expiry": null}}' > "$token_file"
    if ! AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save >/dev/null 2>&1 \
        || [ ! -f "$accounts_dir/acc/antigravity-oauth-token" ] \
        || ! SWAPACC_NO_QUOTA=1 AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy list >/dev/null 2>&1; then
        fail "swapacc agy colliding prefix / null expiry"
        rm -rf "$test_dir"
        return
    fi
    AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy rm acc >/dev/null 2>&1

    if ! AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy ac >/dev/null 2>&1 \
        || ! grep -q "acc1@example.com" "$token_file"; then
        fail "swapacc agy direct switch"
        rm -rf "$test_dir"
        return
    fi

    if ! SWAPACC_NO_QUOTA=1 AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy n >/dev/null 2>&1 \
        || ! grep -q "acc2@example.com" "$token_file"; then
        fail "swapacc agy rotate"
        rm -rf "$test_dir"
        return
    fi

    if ! AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy rm ac >/dev/null 2>&1 \
        || [ -d "$accounts_dir/ac" ]; then
        fail "swapacc agy rm"
        rm -rf "$test_dir"
        return
    fi

    if AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy rm .. >/dev/null 2>&1 \
        || [ ! -d "$test_dir" ] \
        || AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save "../../escaped" >/dev/null 2>&1; then
        fail "swapacc path traversal protection"
        rm -rf "$test_dir"
        return
    fi

    if AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" agy save -h >/dev/null 2>&1 && [ -d "$accounts_dir/-h" ]; then
        fail "swapacc created '-h' alias"
        rm -rf "$test_dir"
        return
    fi

    local hook_out
    hook_out=$(AGY_DIR="$test_dir" python3 "$REPO/user/swapacc.py" --hook-info agy 2>/dev/null)
    if ! echo "$hook_out" | grep -q '"plugin": "agy"'; then
        fail "swapacc --hook-info agy ($hook_out)"
        rm -rf "$test_dir"
        return
    fi

    local parsed_host injection_check
    parsed_host=$(TNL_REMOTE=myserver AGY_SYNC_HOST= python3 -c "import sys; sys.path.insert(0, '$REPO/user'); from importlib.machinery import SourceFileLoader; mod = SourceFileLoader('swapacc', '$REPO/user/swapacc.py').load_module(); print(mod.parse_host_port('')[0], mod.parse_host_port('myhost:2222')[1], mod.parse_host_port('[::1]:2222'))" 2>/dev/null)
    if [ "$parsed_host" != "myserver 2222 ('::1', '2222')" ]; then
        fail "swapacc host/port parsing ($parsed_host)"
        rm -rf "$test_dir"
        return
    fi

    injection_check=$(python3 -c "
import sys; sys.path.insert(0, '$REPO/user')
from importlib.machinery import SourceFileLoader
mod = SourceFileLoader('swapacc', '$REPO/user/swapacc.py').load_module()
for bad_host in ('myserver; bad', '-Fbad', 'myserver\nbad'):
    try:
        mod.parse_host_port(bad_host)
        print('FAIL_HOST')
    except ValueError:
        pass
try:
    mod.parse_host_port('myserver', port_override='bad_port')
    print('FAIL_PORT')
except ValueError:
    pass
print('OK')
" 2>/dev/null)
    if [ "$injection_check" != "OK" ]; then
        fail "swapacc parse_host_port check ($injection_check)"
        rm -rf "$test_dir"
        return
    fi
    rm -rf "$test_dir"

    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-swapacc.XXXXXX") || { fail "could not create swapacc test dir"; return; }
    mkdir -p "$test_home/.codex" "$test_home/.claude" "$test_home/.local/share/opencode" "$test_home/.config/ter/account-plugins"

    # 1. Verify built-in plugins + summary output
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" plugins 2>/dev/null | grep -q "codex"; then
        fail "swapacc plugins missing built-in codex"
        rm -rf "$test_home"
        return
    fi

    # 2. Codex plugin (JWT email extraction, save, non-overwrite, direct switch)
    HOME="$test_home" python3 - <<'PY'
import base64, json, os, pathlib
def mk_jwt(email):
    hdr = base64.urlsafe_b64encode(b'{"alg":"none"}').decode().rstrip("=")
    pay = base64.urlsafe_b64encode(json.dumps({"email": email}).encode()).decode().rstrip("=")
    return f"{hdr}.{pay}.sig"
h = pathlib.Path(os.environ["HOME"])
(h / ".codex/auth.json").write_text(json.dumps({"auth_mode": "chatgpt", "tokens": {"id_token": mk_jwt("cx1@example.com"), "refresh_token": "r1"}}))
PY
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" codex s cx1 >/dev/null 2>&1; then
        fail "swapacc codex save"
        rm -rf "$test_home"
        return
    fi
    HOME="$test_home" python3 - <<'PY'
import base64, json, os, pathlib
hdr = base64.urlsafe_b64encode(b'{"alg":"none"}').decode().rstrip("=")
pay = base64.urlsafe_b64encode(json.dumps({"email": "cx2@example.com"}).encode()).decode().rstrip("=")
h = pathlib.Path(os.environ["HOME"])
(h / ".codex/auth.json").write_text(json.dumps({"auth_mode": "chatgpt", "tokens": {"id_token": f"{hdr}.{pay}.sig", "refresh_token": "r2"}}))
PY
    if HOME="$test_home" python3 "$REPO/user/swapacc.py" codex s cx1 >/dev/null 2>&1; then
        fail "swapacc codex allowed overwriting different account"
        rm -rf "$test_home"
        return
    fi
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" codex s cx2 >/dev/null 2>&1 \
        || ! HOME="$test_home" python3 "$REPO/user/swapacc.py" codex cx1 >/dev/null 2>&1 \
        || ! HOME="$test_home" python3 "$REPO/user/swapacc.py" codex l 2>/dev/null | grep -q "👉 .*cx1.*cx1@example.com"; then
        fail "swapacc codex direct switch / list"
        rm -rf "$test_home"
        return
    fi
    if ! SWAPACC_NO_QUOTA=1 HOME="$test_home" python3 "$REPO/user/swapacc.py" list 2>/dev/null | grep -q "cx2@example.com"; then
        fail "swapacc list shows saved accounts across CLIs"
        rm -rf "$test_home"
        return
    fi

    # 3. Claude plugin (.credentials.json + companion ~/.claude.json preserving extra keys)
    printf '{"claudeAiOauth":{"refreshToken":"cr1","expiresAt":1800000000000,"subscriptionType":"max"}}\n' > "$test_home/.claude/.credentials.json"
    printf '{"keepSetting":42,"oauthAccount":{"emailAddress":"cl1@example.com"},"userID":"u1"}\n' > "$test_home/.claude.json"
    HOME="$test_home" python3 "$REPO/user/swapacc.py" claude s c1 >/dev/null 2>&1
    printf '{"claudeAiOauth":{"refreshToken":"cr2","expiresAt":1800000000000,"subscriptionType":"pro"}}\n' > "$test_home/.claude/.credentials.json"
    printf '{"keepSetting":42,"oauthAccount":{"emailAddress":"cl2@example.com"},"userID":"u2"}\n' > "$test_home/.claude.json"
    HOME="$test_home" python3 "$REPO/user/swapacc.py" claude s c2 >/dev/null 2>&1
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" claude c1 >/dev/null 2>&1 \
        || ! grep -q '"cl1@example.com"' "$test_home/.claude.json" \
        || ! grep -q '"keepSetting": 42' "$test_home/.claude.json"; then
        fail "swapacc claude companion json restore"
        rm -rf "$test_home"
        return
    fi

    # 4. OpenCode plugin (provider fallback + fingerprint uniqueness)
    printf '{"openrouter":{"type":"api","key":"k1"}}\n' > "$test_home/.local/share/opencode/auth.json"
    HOME="$test_home" python3 "$REPO/user/swapacc.py" opencode s oc1 >/dev/null 2>&1
    printf '{"openrouter":{"type":"api","key":"k2"}}\n' > "$test_home/.local/share/opencode/auth.json"
    if HOME="$test_home" python3 "$REPO/user/swapacc.py" opencode s oc1 >/dev/null 2>&1; then
        fail "swapacc opencode overwrote distinct key fingerprint"
        rm -rf "$test_home"
        return
    fi

    # 5. Drop-in custom JSON plugin
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" plugin init mycli >/dev/null 2>&1; then
        fail "swapacc plugin init"
        rm -rf "$test_home"
        return
    fi
    mkdir -p "$test_home/.mycli"
    printf '{"email":"custom@example.com","refresh_token":"mr1"}\n' > "$test_home/.mycli/auth.json"
    if ! HOME="$test_home" python3 "$REPO/user/swapacc.py" mycli s m1 >/dev/null 2>&1 \
        || [ ! -f "$test_home/.mycli/accounts/m1/auth.json" ]; then
        fail "swapacc custom json plugin save"
        rm -rf "$test_home"
        return
    fi

    echo "  [ ok ] swapacc multi-CLI plugin operations"
    rm -rf "$test_home"
    check_swapacc_quota
}

check_swapacc_quota() {
    local test_home stub_pid port out
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-quota.XXXXXX") || { fail "could not create quota test home"; return; }
    mkdir -p "$test_home/.gemini/antigravity-cli/accounts/a1" "$test_home/.claude" "$test_home/.codex"

    # Local stub for the Google token, agy, Claude and Codex usage endpoints.
    python3 - "$test_home/port" >/dev/null 2>&1 <<'PY' &
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/token":
            return self.reply(200, {"access_token": "AT"})
        if self.path == "/v1internal:fetchAvailableModels" and self.headers.get("Authorization") == "Bearer AT":
            return self.reply(200, {"models": {
                "gemini-3-flash": {"quotaInfo": {"remainingFraction": 0.5, "resetTime": "2099-01-01T00:00:00Z"}},
                "claude-sonnet": {"quotaInfo": {"resetTime": "2099-01-02T00:00:00Z"}},
                "chat_1": {"isInternal": True, "quotaInfo": {"remainingFraction": 1}}}})
        self.reply(401, {})
    def do_GET(self):
        if self.path == "/api/oauth/usage" and self.headers.get("anthropic-beta"):
            return self.reply(200, {"five_hour": {"utilization": 30.0, "resets_at": "2099-01-01T00:00:00+00:00"}})
        if self.path == "/wham/usage" and self.headers.get("ChatGPT-Account-Id") == "acct":
            return self.reply(200, {"rate_limit": {"primary_window": {"used_percent": 25, "limit_window_seconds": 18000, "reset_after_seconds": 600}}})
        self.reply(404, {})
    def log_message(self, *a): pass
srv = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_port))
srv.serve_forever()
PY
    stub_pid=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$test_home/port" ] && break; sleep 0.3; done
    port=$(cat "$test_home/port" 2>/dev/null)
    if [ -z "$port" ]; then
        fail "swapacc quota stub server did not start"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi

    printf '{"id_token_email":"q1@example.com","token":{"access_token":"old","expiry":"2000-01-01T00:00:00Z","refresh_token":"r1"}}' \
        > "$test_home/.gemini/antigravity-cli/accounts/a1/antigravity-oauth-token"
    printf '{"claudeAiOauth":{"accessToken":"c","refreshToken":"r","expiresAt":4102444800000}}' > "$test_home/.claude/.credentials.json"
    printf '{"oauthAccount":{"emailAddress":"c@example.com"}}' > "$test_home/.claude.json"
    local jwt
    jwt="e30.$(printf '{"exp":4102444800}' | base64 | tr -d '=\n' | tr '/+' '_-').sig"
    printf '{"tokens":{"access_token":"%s","account_id":"acct","refresh_token":"r"},"email":"x@example.com"}' "$jwt" > "$test_home/.codex/auth.json"

    local env_args=(HOME="$test_home" XDG_CACHE_HOME="$test_home/cache"
        AGY_OAUTH_CLIENT_ID=id AGY_OAUTH_CLIENT_SECRET=secret
        SWAPACC_GOOGLE_TOKEN_URL="http://127.0.0.1:$port/token"
        SWAPACC_AGY_API_BASE="http://127.0.0.1:$port"
        SWAPACC_CLAUDE_API_BASE="http://127.0.0.1:$port"
        SWAPACC_CODEX_API_BASE="http://127.0.0.1:$port"
        SWAPACC_AGY_CMD=)
    local strip='s/\x1b\[[0-9;]*m//g'

    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" agy list 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "a1  q1@example.com" || ! echo "$out" | grep -q "Gemini *▰.* 50% ↻.*Claude/GPT *▱* *0% ↻"; then
        fail "swapacc agy quota pools ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    # agy's own /usage (weekly + 5h buckets) wins over the API pools; disabled buckets are hidden.
    mkdir -p "$test_home/bin"
    cat > "$test_home/bin/agy" <<'SH'
#!/bin/sh
[ -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" ] || exit 1
echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.22,"reset_time":"2099-01-01T00:00:00Z"},{"window":"5h","disabled":true,"remaining_fraction":1}]}]}}}'
SH
    chmod +x "$test_home/bin/agy"
    out=$(env "${env_args[@]}" SWAPACC_AGY_CMD="$test_home/bin/agy" python3 "$REPO/user/swapacc.py" agy list 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "Gemini 7d .* 22% ↻" || ! echo "$out" | grep -q "Gemini 5h .*off"; then
        fail "swapacc agy /usage buckets ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" claude list 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "5h  *▰.* 70%"; then
        fail "swapacc claude quota ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" codex list 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "5h  *▰.* 75% ↻"; then
        fail "swapacc codex quota ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "^ *5h  *▰.* 70% ↻" || ! echo "$out" | grep -q "(unsaved)  x@example.com"; then
        fail "swapacc summary live quota ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    # Rotation only lands on an account whose 5h limit has quota left.
    local agy_dir="$test_home/.gemini/antigravity-cli"
    mkdir -p "$agy_dir/accounts/a2"
    printf '{"id_token_email":"q2@example.com","token":{"access_token":"old","expiry":"2000-01-01T00:00:00Z","refresh_token":"r2"}}' \
        > "$agy_dir/accounts/a2/antigravity-oauth-token"
    cp "$agy_dir/accounts/a1/antigravity-oauth-token" "$agy_dir/antigravity-oauth-token"
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" agy n 2>&1 | sed "$strip")
    if ! grep -q "q2@example.com" "$agy_dir/antigravity-oauth-token"; then
        fail "swapacc rotate to account with quota ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    if env "${env_args[@]}" SWAPACC_AGY_CMD="$test_home/bin/agy" python3 "$REPO/user/swapacc.py" agy n >/dev/null 2>&1 \
        || ! grep -q "q2@example.com" "$agy_dir/antigravity-oauth-token"; then
        fail "swapacc rotate skips accounts without 5h quota"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    # agy rotation prefers Gemini: skip an account with only Claude/GPT left, unless asked otherwise.
    local pref_dir="$test_home/pref"
    mkdir -p "$pref_dir/accounts/b1" "$pref_dir/accounts/b2" "$pref_dir/accounts/b3"
    local acct
    for acct in b1 b2 b3; do
        printf '{"id_token_email":"%s@example.com","token":{"refresh_token":"r"}}' "$acct" \
            > "$pref_dir/accounts/$acct/antigravity-oauth-token"
    done
    cp "$pref_dir/accounts/b1/antigravity-oauth-token" "$pref_dir/antigravity-oauth-token"
    cat > "$test_home/bin/agy-pref" <<'SH'
#!/bin/sh
gem=0; grep -q b3@ "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" && gem=0.6
echo '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":'$gem',"reset_time":"2099-01-01T00:00:00Z"},{"window":"5h","remaining_fraction":'$gem',"reset_time":"2099-01-01T00:00:00Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.5},{"window":"5h","remaining_fraction":1}]}]}}}'
SH
    chmod +x "$test_home/bin/agy-pref"
    out=$(env "${env_args[@]}" AGY_DIR="$pref_dir" XDG_CACHE_HOME="$test_home/cache-pref" SWAPACC_AGY_CMD="$test_home/bin/agy-pref" \
        python3 "$REPO/user/swapacc.py" agy n 2>&1 | sed "$strip")
    if ! grep -q "b3@example.com" "$pref_dir/antigravity-oauth-token"; then
        fail "swapacc agy rotate prefers Gemini ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" AGY_DIR="$pref_dir" XDG_CACHE_HOME="$test_home/cache-pref" SWAPACC_AGY_CMD="$test_home/bin/agy-pref" \
        python3 "$REPO/user/swapacc.py" agy n claude 2>&1 | sed "$strip")
    if ! grep -q "b1@example.com" "$pref_dir/antigravity-oauth-token"; then
        fail "swapacc agy rotate with group override ($out)"
        kill "$stub_pid" 2>/dev/null; rm -rf "$test_home"; return
    fi

    kill "$stub_pid" 2>/dev/null; wait "$stub_pid" 2>/dev/null
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" agy list 2>&1 | sed "$strip")
    if ! echo "$out" | grep -q "a1  q1@example.com.*(cached" || ! echo "$out" | grep -q "Gemini 7d .* 22%"; then
        fail "swapacc quota cache fallback ($out)"
        rm -rf "$test_home"; return
    fi
    # Same email on agy and claude: claude's cache fallback must not show agy's Gemini limits.
    printf '{"oauthAccount":{"emailAddress":"q1@example.com"}}' > "$test_home/.claude.json"
    out=$(env "${env_args[@]}" python3 "$REPO/user/swapacc.py" claude list 2>&1 | sed "$strip")
    if echo "$out" | grep -q "Gemini"; then
        fail "swapacc quota cache shared across CLIs ($out)"
        rm -rf "$test_home"; return
    fi
    if [ "$(stat -c %a "$test_home/cache/ter/swapacc-quota.json" 2>/dev/null)" != "600" ]; then
        fail "swapacc quota cache permissions"
        rm -rf "$test_home"; return
    fi

    # Exhausted accounts with a future reset are served from cache unless -f/--force is passed.
    cat > "$test_home/bin/agy-exhaust" <<'SH'
#!/bin/sh
echo "called" >> "$SWAPACC_TEST_LOG"
echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0,"reset_time":"2099-01-01T00:00:00Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0,"reset_time":"2099-01-01T00:00:00Z"}]}]}}}'
SH
    chmod +x "$test_home/bin/agy-exhaust"
    : > "$test_home/exhaust.log"
    env "${env_args[@]}" XDG_CACHE_HOME="$test_home/cache-ex" SWAPACC_AGY_CMD="$test_home/bin/agy-exhaust" SWAPACC_TEST_LOG="$test_home/exhaust.log" \
        python3 "$REPO/user/swapacc.py" agy list >/dev/null 2>&1
    local before
    before=$(wc -l < "$test_home/exhaust.log" | tr -d ' ')
    out=$(env "${env_args[@]}" XDG_CACHE_HOME="$test_home/cache-ex" SWAPACC_AGY_CMD="$test_home/bin/agy-exhaust" SWAPACC_TEST_LOG="$test_home/exhaust.log" \
        python3 "$REPO/user/swapacc.py" agy list 2>&1 | sed "$strip")
    if [ "$before" = "0" ] || [ "$(wc -l < "$test_home/exhaust.log" | tr -d ' ')" != "$before" ] || ! echo "$out" | grep -q "(cached"; then
        fail "swapacc skipped live check for cached exhausted account ($out)"
        rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" XDG_CACHE_HOME="$test_home/cache-ex" SWAPACC_AGY_CMD="$test_home/bin/agy-exhaust" SWAPACC_TEST_LOG="$test_home/exhaust.log" \
        python3 "$REPO/user/swapacc.py" agy list -f 2>&1 | sed "$strip")
    if [ "$(wc -l < "$test_home/exhaust.log" | tr -d ' ')" != "$((before * 2))" ] || echo "$out" | grep -q "(cached"; then
        fail "swapacc -f forces live check for exhausted account ($out)"
        rm -rf "$test_home"; return
    fi

    # swapacc --statusline, cache clear, doctor, and best rotation
    out=$(env "${env_args[@]}" XDG_CACHE_HOME="$test_home/cache-ex" python3 "$REPO/user/swapacc.py" --statusline agy 2>/dev/null)
    if ! echo "$out" | grep -q "agy:a2 0%"; then
        fail "swapacc --statusline ($out)"
        rm -rf "$test_home"; return
    fi
    if ! env "${env_args[@]}" XDG_CACHE_HOME="$test_home/cache-ex" python3 "$REPO/user/swapacc.py" cache clear agy >/dev/null 2>&1 \
        || [ -f "$test_home/cache-ex/ter/swapacc-quota.json" ]; then
        fail "swapacc cache clear agy"
        rm -rf "$test_home"; return
    fi
    local best_dir="$test_home/best"
    mkdir -p "$best_dir/accounts/b1" "$best_dir/accounts/b2" "$best_dir/accounts/b3"
    for acct in b1 b2 b3; do
        printf '{"id_token_email":"%s@example.com","token":{"refresh_token":"r"}}' "$acct" \
            > "$best_dir/accounts/$acct/antigravity-oauth-token"
    done
    cp "$best_dir/accounts/b1/antigravity-oauth-token" "$best_dir/antigravity-oauth-token"
    cat > "$test_home/bin/agy-best" <<'SH'
#!/bin/sh
f=0.3; grep -q b3@ "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" && f=0.9
echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":'$f',"reset_time":"2099-01-01T00:00:00Z"},{"window":"5h","remaining_fraction":'$f',"reset_time":"2099-01-01T00:00:00Z"}]}]}}}'
SH
    chmod +x "$test_home/bin/agy-best"
    out=$(env "${env_args[@]}" AGY_DIR="$best_dir" XDG_CACHE_HOME="$test_home/cache-best" SWAPACC_AGY_CMD="$test_home/bin/agy-best" \
        python3 "$REPO/user/swapacc.py" agy best 2>&1 | sed "$strip")
    if ! grep -q "b3@example.com" "$best_dir/antigravity-oauth-token"; then
        fail "swapacc agy best ($out)"
        rm -rf "$test_home"; return
    fi
    if ! env "${env_args[@]}" AGY_DIR="$best_dir" HOME="$test_home/doc-empty" python3 "$REPO/user/swapacc.py" doctor >/dev/null 2>&1; then
        fail "swapacc doctor healthy check"
        rm -rf "$test_home"; return
    fi
    cp "$best_dir/accounts/b1/antigravity-oauth-token" "$best_dir/accounts/b1-dup-copy" 2>/dev/null || true
    mkdir -p "$best_dir/accounts/b1dup"
    cp "$best_dir/accounts/b1/antigravity-oauth-token" "$best_dir/accounts/b1dup/antigravity-oauth-token"
    if env "${env_args[@]}" AGY_DIR="$best_dir" HOME="$test_home/doc-empty" python3 "$REPO/user/swapacc.py" doctor >/dev/null 2>&1; then
        fail "swapacc doctor should flag duplicate identity"
        rm -rf "$test_home"; return
    fi

    # swapacc save (bulk save all active accounts)
    save_all_dir="$test_home/save-all"
    mkdir -p "$save_all_dir/agy" "$save_all_dir/home/.codex"
    cat > "$save_all_dir/agy/antigravity-oauth-token" <<EOF
{"email":"bulk1@example.com","access_token":"tok-bulk1","refresh_token":"ref-bulk1"}
EOF
    cat > "$save_all_dir/home/.codex/auth.json" <<EOF
{"tokens":{"access_token":"tok-cx-bulk","refresh_token":"ref-cx-bulk","account_id":"acct-bulk"},"email":"bulk-cx@example.com"}
EOF
    out=$(env "${env_args[@]}" AGY_DIR="$save_all_dir/agy" HOME="$save_all_dir/home" python3 "$REPO/user/swapacc.py" save 2>&1)
    if ! printf '%s' "$out" | grep -q "2 new saved" \
        || [ ! -d "$save_all_dir/agy/accounts" ] || [ ! -d "$save_all_dir/home/.codex/accounts" ]; then
        fail "swapacc save (bulk) initial save ($out)"
        rm -rf "$test_home"; return
    fi
    out=$(env "${env_args[@]}" AGY_DIR="$save_all_dir/agy" HOME="$save_all_dir/home" python3 "$REPO/user/swapacc.py" save-all 2>&1)
    if ! printf '%s' "$out" | grep -q "2 refreshed"; then
        fail "swapacc save-all refresh ($out)"
        rm -rf "$test_home"; return
    fi

    echo "  [ ok ] swapacc quota lookup & cache"
    rm -rf "$test_home"
}

check_airlink() {
    local help_out
    help_out=$(bash -c "source '$REPO/core/01-config.sh' && source '$REPO/user/airlink.sh' && airlink -h" 2>/dev/null)
    if ! echo "$help_out" | grep -q "AirLink: Universal"; then
        fail "airlink help output"
        return
    fi
    local healed
    healed=$(python3 "$REPO/user/airlink.py" heal "https://example.com/oauth?a=1
&b=2")
    if [ "$healed" != "https://example.com/oauth?a=1&b=2" ]; then
        fail "url-heal parsing ($healed)"
        return
    fi
    local code
    code=$(python3 "$REPO/user/airlink.py" code "http://localhost/?code=4/0AXtest99&state=xyz")
    if [ "$code" != "4/0AXtest99" ]; then
        fail "auth-code extraction ($code)"
        return
    fi

    # Test server token authorization and code validation
    local srv_test
    srv_test=$(python3 -c "
import sys, urllib.request, urllib.parse
sys.path.insert(0, '$REPO/user')
import airlink
recv = []
srv = airlink.AirLinkServer('https://example.com', 'test', lambda c: recv.append(c))
srv.start()
try:
    # 1. Unauthenticated GET -> 403
    try:
        urllib.request.urlopen(f'http://127.0.0.1:{srv.port}/')
        print('FAIL_GET_NOAUTH')
        sys.exit(1)
    except urllib.error.HTTPError as e:
        if e.code != 403:
            print(f'FAIL_GET_CODE_{e.code}')
            sys.exit(1)
    # 2. Authenticated GET -> 200
    with urllib.request.urlopen(f'http://127.0.0.1:{srv.port}/?token={srv.auth_token}') as res:
        if res.status != 200:
            print('FAIL_GET_AUTH')
            sys.exit(1)
    # 3. Unauthenticated POST -> 403
    data = urllib.parse.urlencode({'code': '4/0AX4XfWh1234567890abcdef'}).encode()
    try:
        urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{srv.port}/submit', data=data))
        print('FAIL_POST_NOAUTH')
        sys.exit(1)
    except urllib.error.HTTPError as e:
        if e.code != 403:
            print(f'FAIL_POST_CODE_{e.code}')
            sys.exit(1)
    # 4. Authenticated POST with invalid payload -> 400
    data = urllib.parse.urlencode({'token': srv.auth_token, 'code': 'rm -rf /\necho pwned'}).encode()
    try:
        urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{srv.port}/submit', data=data))
        print('FAIL_POST_BADCODE')
        sys.exit(1)
    except urllib.error.HTTPError as e:
        if e.code != 400:
            print(f'FAIL_POST_BADCODE_{e.code}')
            sys.exit(1)
    # 5. Authenticated valid POST -> 200
    valid_code = '4/0AX4XfWh1234567890abcdef'
    data = urllib.parse.urlencode({'token': srv.auth_token, 'code': valid_code}).encode()
    with urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{srv.port}/submit', data=data)) as res:
        if res.status != 200 or recv != [valid_code]:
            print('FAIL_POST_VALID')
            sys.exit(1)
    print('OK')
finally:
    srv.stop()
" 2>/dev/null)
    if [ "$srv_test" != "OK" ]; then
        fail "airlink gateway server security check ($srv_test)"
        return
    fi

    # Test loopback redirect extraction, /meta endpoint, and 127.0.0.1 callback replay
    local cb_test
    cb_test=$(python3 -c "
import sys, json, threading, http.server, socketserver, urllib.request, urllib.parse
sys.path.insert(0, '$REPO/user')
import airlink

got_cb = []
class MockOAuthServer(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        got_cb.append(self.path)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'OK')

mock = socketserver.TCPServer(('127.0.0.1', 0), MockOAuthServer)
mock_port = mock.server_address[1]
threading.Thread(target=mock.serve_forever, daemon=True).start()
try:
    oauth_url = f'https://auth.example.com/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A{mock_port}%2Fauth%2Fcallback&state=st1'
    lb = airlink.extract_loopback_redirect(oauth_url)
    assert lb and lb['port'] == mock_port, f'bad lb {lb}'
    recv = []
    srv = airlink.AirLinkServer(oauth_url, 'codex', lambda p: recv.append(p), loopback_info=lb)
    srv.start()
    try:
        with urllib.request.urlopen(f'http://127.0.0.1:{srv.port}/meta?token={srv.auth_token}') as r:
            meta = json.loads(r.read().decode())
            assert meta['loopback_port'] == mock_port
        cb_url = f'http://127.0.0.1:{mock_port}/auth/callback?code=code1234567890&state=st1'
        data = urllib.parse.urlencode({'token': srv.auth_token, 'code': cb_url}).encode()
        with urllib.request.urlopen(urllib.request.Request(f'http://127.0.0.1:{srv.port}/submit', data=data)) as r:
            assert r.status == 200 and recv == [cb_url]
        ok, msg = airlink.replay_loopback_callback(recv[0], expected_port=mock_port)
        assert ok and got_cb == ['/auth/callback?code=code1234567890&state=st1'], f'replay failed {ok} {msg} {got_cb}'
    finally:
        srv.stop()
finally:
    mock.shutdown()
    mock.server_close()
print('OK')
" 2>/dev/null)
    if [ "$cb_test" != "OK" ]; then
        fail "airlink loopback callback replay check ($cb_test)"
        return
    fi

    local relay_test
    relay_test=$(PYTHONPATH="$REPO/user" python3 -c "
import airlink
assert airlink.run_airlink(['login', '--relay', 'true']) == 0
assert airlink.run_airlink(['--relay', 'true']) == 0
print('OK')
" 2>/dev/null | tail -n 1)
    if [ "$relay_test" != "OK" ]; then
        fail "airlink --relay argument parsing check ($relay_test)"
        return
    fi

    echo "  [ ok ] airlink suite operations"
}

check_shell_ux() {
    local test_dir out
    test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-ux.XXXXXX") || { fail "could not create shell UX test dir"; return; }
    mkdir -p "$test_dir/ws/proj-alpha" "$test_dir/home"

    out=$(env -u CDPATH HOME="$test_dir/home" TER_PLATFORM=linux TER_WORKSPACE_DIR="$test_dir/ws" \
        bash --noprofile --norc -c '
            . "$1/core/00-platform.sh"; . "$1/core/shell_ux.sh"
            cd / && cd proj-alpha >/dev/null && printf "%s|" "${PWD##*/}"
            bash -c "printf %s \${CDPATH:-unexported}"; printf "|"
            CDPATH=/keep; . "$1/core/shell_ux.sh"; printf "%s\n" "$CDPATH"
        ' _ "$REPO" 2>&1)
    if [ "$out" != "proj-alpha|unexported|/keep" ]; then
        fail "shell UX CDPATH (got: $out)"
        rm -rf "$test_dir"; return
    fi

    if command -v zsh >/dev/null 2>&1; then
        local plug="$test_dir/home/.oh-my-zsh/custom/plugins"
        mkdir -p "$plug/zsh-autosuggestions" "$plug/zsh-syntax-highlighting" "$test_dir/zdot"
        printf '%s\n' '_zsh_autosuggest_start() { :; }' 'print -r -- SUGG_LOADED >> "$HOME/loads"' \
            > "$plug/zsh-autosuggestions/zsh-autosuggestions.zsh"
        printf '%s\n' 'ZSH_HIGHLIGHT_VERSION=fake' 'print -r -- HL_LOADED >> "$HOME/loads"' \
            > "$plug/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
        printf '%s\n' "export HOME='$test_dir/home'" ". '$REPO/core/00-platform.sh'" ". '$REPO/core/shell_ux.sh'" > "$test_dir/zdot/.zshrc"
        printf 'true\ntrue\nexit\n' | env -u ZSH -u ZSH_CUSTOM -u ZSH_HIGHLIGHT_VERSION HOME="$test_dir/home" \
            ZDOTDIR="$test_dir/zdot" TER_PLATFORM=linux zsh -i >/dev/null 2>&1
        out=$(tr '\n' ' ' < "$test_dir/home/loads" 2>/dev/null)
        if [ "$out" != "SUGG_LOADED HL_LOADED " ]; then
            fail "shell UX zsh plugins load once (got: $out)"
            rm -rf "$test_dir"; return
        fi
    fi
    echo "  [ ok ] shell UX: workspace CDPATH, zsh plugins load once"
    rm -rf "$test_dir"
}

# sug: plugin cached and sourced per interactive zsh; installer fetches it from
# the profile's repo once per version and seeds the folder config.
check_sug() {
    local test_dir out safe_path="" d
    test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-sug.XXXXXX") || { fail "could not create sug test dir"; return; }
    mkdir -p "$test_dir/fakebin" "$test_dir/home" "$test_dir/zdot" "$test_dir/ws"

    if command -v zsh >/dev/null 2>&1; then
        printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$HOME/sug.calls"' \
            '[ "$*" = "init zsh" ] && echo "print -r -- SUG_PLUGIN >> \"\$HOME/loads\""' > "$test_dir/fakebin/sug"
        chmod +x "$test_dir/fakebin/sug"
        # NT's /etc/zsh resets HOME and PATH, so the rc sets both again.
        printf '%s\n' "export HOME='$test_dir/home'" "export PATH='$test_dir/fakebin':\$PATH" ". '$REPO/core/sug.sh'" > "$test_dir/zdot/.zshrc"
        for d in 1 2; do
            printf 'exit\n' | HOME="$test_dir/home" ZDOTDIR="$test_dir/zdot" XDG_CACHE_HOME="$test_dir/cache" \
                PATH="$test_dir/fakebin:$PATH" zsh -i >/dev/null 2>&1
        done
        out="$(tr '\n' ' ' < "$test_dir/home/loads" 2>/dev/null)/$(grep -c 'init zsh' "$test_dir/home/sug.calls" 2>/dev/null)"
        if [ "$out" != "SUG_PLUGIN SUG_PLUGIN /1" ]; then
            fail "sug plugin cached and loaded per zsh (got: $out)"
            rm -rf "$test_dir"; return
        fi
    fi

    # Hide any real sug (Termux ~/.local/bin, NT /usr/local/bin) from the installer.
    for d in $(printf '%s' "$PATH" | tr ':' ' '); do
        [ -x "$d/sug" ] || safe_path="${safe_path:+$safe_path:}$d"
    done
    mkdir -p "$test_dir/inst/.config/ter"
    printf 'TER_SUG_REPO=me/sug\n' > "$test_dir/inst/.config/ter/profile.conf"
    if TEST_DIR="$test_dir" TEST_REPO="$REPO" PATH="$safe_path" bash --noprofile --norc -c '
        gh() {
            local asset="" dir=""
            case "$1 $2" in
                "release view") echo v9.9.9 ;;
                "release download")
                    echo download >> "$TEST_DIR/gh.log"
                    while [ $# -gt 0 ]; do
                        case "$1" in -p) [ -z "$asset" ] && asset="$2"; shift ;; -D) dir="$2"; shift ;; esac
                        shift
                    done
                    printf "#!/bin/sh\necho \"sug 9.9.9\"\n" > "$dir/$asset"
                    (cd "$dir" && sha256sum "$asset" > "$asset.sha256") ;;
            esac
        }
        export -f gh
        run() { HOME="$TEST_DIR/inst" TER_PLATFORM=linux TER_WORKSPACE_DIR="$TEST_DIR/ws" TER_SKIP_PKG=1 \
            TER_SKIP_MOTD=1 TER_SKIP_RELOAD=1 TER_SKIP_HOOK=1 bash "$TEST_REPO/install.sh" >/dev/null 2>&1; }
        run && run || exit 1
        [ "$("$TEST_DIR/inst/.local/bin/sug" -V)" = "sug 9.9.9" ] || exit 1
        [ "$(grep -c download "$TEST_DIR/gh.log")" = 1 ] || exit 1
        grep -qx "ws = \"$TEST_DIR/ws\"" "$TEST_DIR/inst/.config/sug/config.toml"
    '; then
        echo "  [ ok ] sug: plugin cache, versioned install, folder config"
    else
        fail "sug installer download, version check and config seed"
    fi
    rm -rf "$test_dir"
}

# Each platform must load its own platform/<name>/ modules and nothing else.
check_platform_modules() {
    local p out want test_home probes="_ter_nt_hist_precmd codext fix-termux _ter_cmd_shortcut"
    if ! command -v zsh >/dev/null 2>&1; then
        echo "  [skip] platform module isolation (zsh not installed)"
        return
    fi
    test_home=$(mktemp -d "${TMPDIR:-/tmp}/ter-plat.XXXXXX") || { fail "could not create platform test home"; return; }
    for p in termux nt linux; do
        case "$p" in
            termux) want="codext fix-termux _ter_cmd_shortcut" ;;
            nt)     want="_ter_nt_hist_precmd" ;;
            linux)  want="" ;;
        esac
        out=$(HOME="$test_home" SMOKE_HOME="$test_home" TER_PLATFORM="$p" TER_PLATFORM_DIR="$REPO/platform" zsh -f -c "$SMOKE_HOME_FIX"'
            for dir in core network user; do
                for f in "$1"/$dir/*.sh; do source "$f" >/dev/null 2>&1; done
            done
            shift
            found=""
            for fn in "$@"; do type "$fn" >/dev/null 2>&1 && found="${found:+$found }$fn"; done
            printf "%s\n" "$found"
        ' _ "$REPO" $probes 2>/dev/null)
        if [ "$out" != "$want" ]; then
            fail "platform modules for $p: expected '$want', got '$out'"
            rm -rf "$test_home"; return
        fi
    done

    # Termux-only ter subcommands: work on termux, refuse cleanly elsewhere.
    out=$(HOME="$test_home" TER_PLATFORM=termux TER_PLATFORM_DIR="$REPO/platform" bash --noprofile --norc -c '
        for dir in core network user; do
            for f in "$1"/$dir/*.sh; do source "$f" >/dev/null 2>&1; done
        done
        ter shortcut smoke-sc --silent echo hi >/dev/null 2>&1 || exit 1
        ter shortcut list | grep -q "smoke-sc" || exit 1
        ter shortcut rm smoke-sc >/dev/null || exit 1
        ter shortcut "../x" echo hi >/dev/null 2>&1 && exit 1
        echo ok
    ' _ "$REPO" 2>&1 | tail -1)
    if [ "$out" != "ok" ]; then
        fail "ter shortcut on termux (got: $out)"
        rm -rf "$test_home"; return
    fi
    out=$(HOME="$test_home" TER_PLATFORM=nt TER_PLATFORM_DIR="$REPO/platform" bash --noprofile --norc -c '
        for dir in core network user; do
            for f in "$1"/$dir/*.sh; do source "$f" >/dev/null 2>&1; done
        done
        ter shortcut list 2>&1; echo "rc=$?"
        ter help 2>/dev/null | grep -c "ter shortcut"
    ' _ "$REPO" 2>&1)
    if [ "$out" != "$(printf 'ter shortcut: Termux only (this is nt).\nrc=1\n0')" ]; then
        fail "ter shortcut off termux (got: $out)"
        rm -rf "$test_home"; return
    fi
    echo "  [ ok ] platform modules load only on their platform"
    rm -rf "$test_home"
}

check_nt_platform() {
    local test_dir out
    test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ter-nt.XXXXXX") || { fail "could not create nt test dir"; return; }
    mkdir -p "$test_dir/etc" "$test_dir/home" "$test_dir/bin" "$test_dir/zdot"
    printf 'nt-secret\r\n' > "$test_dir/etc/device_token"
    printf '9431\n' > "$test_dir/etc/diagnostic_port"
    # Fake curl: answers the clipboard GET the way NT's device API does.
    printf '%s\n' '#!/bin/sh' 'printf "%s" "{\"status\":\"ok\",\"text\":\"pasted\"}"' > "$test_dir/bin/curl"
    chmod +x "$test_dir/bin/curl"

    out=$(env -u NT_API_PORT -u NT_API_URL -u NT_API_TOKEN -u TER_NT_TOKEN -u TER_NT_API_URL \
        HOME="$test_dir/home" TER_NT_ETC="$test_dir/etc" TER_PLATFORM=nt PATH="$test_dir/bin:$PATH" \
        bash --noprofile --norc -c '
            . "$1"
            printf "%s|%s|" "$(_ter_nt_token)" "$(_ter_nt_api_url)"
            printf "%s|" "$(_ter_clip_get)"
            printf "%s\n" "$(NT_API_TOKEN=env-tok _ter_nt_token)"
        ' _ "$REPO/core/00-platform.sh" 2>&1)
    if [ "$out" != "nt-secret|http://127.0.0.1:9431|pasted|env-tok" ]; then
        fail "nt API token/port/clipboard discovery (got: $out)"
        rm -rf "$test_dir"; return
    fi

    out=$(bash --noprofile --norc -c '
        . "$1"
        r() { if _ter_in_ssh; then printf ssh; else printf local; fi; printf " "; }
        (unset SSH_CLIENT SSH_CONNECTION; r)
        (unset SSH_CLIENT; SSH_CONNECTION="127.0.0.1 1 127.0.0.1 1" r)
        (SSH_CLIENT="127.0.0.1 39872 8023" SSH_CONNECTION="127.0.0.1 1 127.0.0.1 1" r)
        (unset SSH_CLIENT; SSH_CONNECTION="10.0.0.2 5000 10.0.0.1 22" r)
        unset SSH_CLIENT LC_TER_CLIENT; SSH_CONNECTION="127.0.0.1 1 127.0.0.1 1" TER_PLATFORM=nt
        _ter_detect_platform; printf "%s\n" "$LC_TER_CLIENT"
    ' _ "$REPO/core/00-platform.sh" 2>&1)
    if [ "$out" != "local local ssh ssh nt" ]; then
        fail "_ter_in_ssh / NT fake SSH_CONNECTION handling (got: $out)"
        rm -rf "$test_dir"; return
    fi

    if command -v zsh >/dev/null 2>&1; then
        printf '%s\n' ". '$REPO/core/00-platform.sh'" ". '$REPO/core/zz-platform.sh'" > "$test_dir/zdot/.zshrc"
        printf '(exit 7)\necho hi >/dev/null\nexit\n' \
            | ZDOTDIR="$test_dir/zdot" TER_PLATFORM=nt TER_PLATFORM_DIR="$REPO/platform" NT_HIST="$test_dir/logs/hist" zsh -i >/dev/null 2>&1
        out=$(cat "$test_dir/logs/hist" 2>/dev/null)
        if [ "$out" != "$(printf '7\t(exit 7)\n0\techo hi >/dev/null')" ]; then
            fail "nt verified history under zsh (got: $out)"
            rm -rf "$test_dir"; return
        fi
    fi

    echo "  [ ok ] nt platform: API discovery, fake SSH env, zsh history"
    rm -rf "$test_dir"
}

check_ai_diagnostics() {
    local diag_output
    diag_output=$(REPO="$REPO" TER_REPO_DIR="$REPO" bash -c 'source "'$REPO'/user/ter_cmd.sh"; ter diagnose ai' 2>/dev/null)
    if echo "$diag_output" | grep -Fq "AI Agents & Runtime Diagnostics"; then
        echo "  [ ok ] ter diagnose AI runner"
    else
        fail "ter diagnose AI runner output mismatch"
    fi
}

echo "TER smoke test — $REPO"
check_syntax
check_command_list
check_profile
check_profile_transfer
check_isolated_install
check_zsh_setup
check_tmux_opt_in
check_optional_defaults
check_package_failure
check_adb_validation
check_net_heal
check_codext_scope
check_tab_title
check_shell_ux
check_sug
check_platform_modules
check_nt_platform
check_swapacc
check_airlink
check_ai_diagnostics
# zsh doesn't support --noprofile; use -f instead.
run_in bash "bash"
if command -v zsh >/dev/null 2>&1; then
    zsh_rc=0
    zsh -f -c '
        smoke_failed=0
        export TER_PLATFORM_DIR='"$REPO"'/platform
        for dir in core network user; do
            for f in '"$REPO"'/$dir/*.sh; do
                [ -f "$f" ] || continue
                source "$f" 2>/dev/null || { echo "SOURCE_FAIL:$f"; smoke_failed=1; }
            done
        done
        for cmd in '"$EXPECT"'; do
            type "$cmd" >/dev/null 2>&1 || { echo "MISSING:$cmd"; smoke_failed=1; }
        done
        [ "$smoke_failed" -eq 0 ] || exit 1
        echo SMOKE_COMPLETE
    ' > "$SMOKE_OUTPUT" 2>&1 || zsh_rc=$?
    if [ "$zsh_rc" -ne 0 ] || ! grep -q '^SMOKE_COMPLETE$' "$SMOKE_OUTPUT" \
        || grep -q "^SOURCE_FAIL\|^MISSING" "$SMOKE_OUTPUT"; then
        echo "  [FAIL] zsh:"
        sed 's/^/    /' "$SMOKE_OUTPUT"
        FAIL=$((FAIL+1))
    else
        echo "  [ ok ] zsh"
    fi
    : > "$SMOKE_OUTPUT"
else
    echo "  [skip] zsh not installed"
fi

if [ "$FAIL" -eq 0 ]; then
    echo "✓ all checks passed"
    exit 0
else
    echo "✗ $FAIL shell(s) failed"
    exit 1
fi
