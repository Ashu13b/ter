# ── Termux-only `ter` Subcommands ──
# Dispatched from `ter` in user/ter_cmd.sh, which prints "Termux only" on other
# platforms. Each function receives ter's full argument list ($1 = subcommand).

_ter_safe_shortcut_name() {
    case "$1" in
        ""|*/*|*..*|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
}

# Open Android permission screens Termux needs for widget/shortcut foreground.
_ter_cmd_perms() {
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
}

# Create/list/remove Home Screen Shortcuts (via Termux:Widget).
_ter_cmd_shortcut() {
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
}
