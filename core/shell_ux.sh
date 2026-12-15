# ── Shell UX: Workspace cd, Autosuggestions, Highlighting ──
# Works on every platform; paths come from core/00-platform.sh.

# CDPATH: `cd <project>` reaches any workspace subfolder from anywhere (Tab
# completes them in zsh). Not exported, so scripts' `cd` stays unaffected.
# A CDPATH set earlier (e.g. in ~/.bashrc) wins.
if [ -z "${CDPATH:-}" ]; then
    _ter_ws=$(_ter_workspace_dir)
    [ -d "$_ter_ws" ] && CDPATH=".:$_ter_ws"
    unset _ter_ws
fi

# Zsh autosuggestions + syntax highlighting from Oh My Zsh's custom plugins.
# Loaded at the first prompt, and only if nothing else (e.g. the Zsh setup
# block in ~/.zshrc) loaded them by then: a second load breaks the widgets.
if [ -n "${ZSH_VERSION:-}" ]; then
    zstyle ':completion:*:complete:(cd|pushd):*' tag-order 'local-directories named-directories path-directories' 2>/dev/null

    _ter_zsh_plugins_once() {
        add-zsh-hook -d precmd _ter_zsh_plugins_once
        local base="${ZSH_CUSTOM:-${ZSH:-$HOME/.oh-my-zsh}/custom}/plugins"
        if ! type _zsh_autosuggest_start >/dev/null 2>&1 \
            && [ -r "$base/zsh-autosuggestions/zsh-autosuggestions.zsh" ]; then
            # NEXUS supplies a command-aware strategy when its app is loaded.
            if [ -z "${ZSH_AUTOSUGGEST_STRATEGY:-}" ] && type _zsh_autosuggest_strategy_nexus >/dev/null 2>&1; then
                ZSH_AUTOSUGGEST_STRATEGY=(nexus history completion)
            fi
            source "$base/zsh-autosuggestions/zsh-autosuggestions.zsh"
        fi
        if [ -z "${ZSH_HIGHLIGHT_VERSION:-}" ] \
            && [ -r "$base/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]; then
            source "$base/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
        fi
    }

    case "$-" in
        *i*)
            autoload -Uz add-zsh-hook 2>/dev/null
            add-zsh-hook precmd _ter_zsh_plugins_once 2>/dev/null
            ;;
    esac
fi
