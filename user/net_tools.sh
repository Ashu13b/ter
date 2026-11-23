# ── Network Address + Sync Tools ──
myip() { _ter_py mynet.py all; }
mylan() { _ter_py mynet.py lan; }
mydata() { _ter_py mynet.py data; }
mypub() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        echo "Usage: mypub  Show this device's public IP"
        return 0
    fi
    _ter_py mynet.py public
}

# rsyn: sync one folder pair between this phone and an SSH host.
# Config is parsed as data: ~/.config/ter/rsyn.conf, or legacy ~/rsn.conf.
rsyn() {
    local conf="$HOME/.config/ter/rsyn.conf"
    [ -f "$conf" ] || conf="$HOME/rsn.conf"
    case "${1:-}" in
        up|down) ;;
        *)
            echo "Usage: rsyn up    phone to server"
            echo "       rsyn down  server to phone"
            echo "Config: ~/.config/ter/rsyn.conf (LOCAL=... and REMOTE=host:path/)"
            return 0
            ;;
    esac
    if [ ! -f "$conf" ]; then
        echo "rsyn: create ~/.config/ter/rsyn.conf with:" >&2
        echo '  LOCAL="$HOME/storage/shared/sync/"' >&2
        echo '  REMOTE="myserver:sync/"' >&2
        return 1
    fi
    local key value local_dir="" remote_dir=""
    while IFS='=' read -r key value || [ -n "$key" ]; do
        value="${value%\"}"
        value="${value#\"}"
        case "$key" in
            LOCAL) local_dir="${value//\$HOME/$HOME}" ;;
            REMOTE) remote_dir="$value" ;;
        esac
    done < "$conf"
    if [ -z "$local_dir" ] || [ -z "$remote_dir" ]; then
        echo "rsyn: LOCAL and REMOTE must both be set in $conf" >&2
        return 1
    fi
    if [ "$1" = "up" ]; then
        echo "↑ Uploading: $local_dir → $remote_dir"
        rsync -avz --update "$local_dir" "$remote_dir"
    else
        echo "↓ Downloading: $remote_dir → $local_dir"
        rsync -avz --update "$remote_dir" "$local_dir"
    fi
}
