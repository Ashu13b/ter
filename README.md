# 🌟 TER: Terminal Environment (v1.5)

TER is a portable, modular terminal environment configuration repository (supporting Termux, Native Terminal, and Linux). It installs a modular shell structure, optional Termux keyboard layout, and an app-registration system. It works completely standalone or can be integrated with other projects (like NEXUS) via the registry system.

> [!TIP]
> For a detailed guide on all custom CLI utilities, usage flags, and offline capabilities, see the [CLI Manual](docs/cli_manual.md). Development context and the project roadmap live in [DEVELOPMENT.md](DEVELOPMENT.md).

---

## 📂 Directory Structure (`~/.shell.d/`)
All modular scripts are automatically sourced on terminal startup. They are organized into directories:

### 📂 `core/` (System Foundation)
* **`00-style.sh`**: Defines global terminal colors (`$C_CYAN`, `$C_RED`, etc.) and the `style_header` function.
* **`01-config.sh`**: Core environment settings.
* **`alias-manager.sh`**: Utility for adding/managing custom aliases.
* **`theme.sh` / `theme_colors.sh`**: Color layouts and CLI prompt custom styling.
* **`app-loader.sh`**: Scans and loads external app contributions and defines the `apps` registry manager.

### 📂 `network/` (Network Utilities)
* **`scan.sh`**: Defines the `scan` command for auditing:
  * `scan net` — Scan the local subnet for active SSH, Web, and database ports.
  * `scan sniff <ip>` — Check if a device is leaking plain-text traffic.
* **`adb_connect.sh`**: Defines the `adbcon` command (Wireless Debugging automatic connection/pairing and offline loopback locking).

### 📂 `user/` (User Shortcuts & Workspace)
* **`aliases.sh`**: Base aliases and functions:
  * `cd ws` / `cd dl` — Smart navigation to `/workspace` and `/Download` directories (via custom `cd()` function).
  * `re` — Reload the Zsh / Bash configurations instantly.
  * `up` — Package manager updater.
  * `cls` — Clear screen.
  * `..` / `...` — Navigate up one/two directory levels.
  * `path` — Print `$PATH` entries, one per line.
  * Personal shortcuts go in `~/.config/ter/aliases.local.sh` (per-device, survives reinstalls).
* **`tab_title.sh`**: Custom cross-shell compatible tab naming function.
* **`optimize.py`**: Background stability engine (see section below).
* **`optimize.sh`**: Shell wrapper alias for `optimize`.
* **`z-run.sh`**: Startup hook that runs a compact background stability check on each new interactive session.
* **`adb_utils.sh`**: High-value ADB integration commands:
  * `adb-sysinfo` — Displays battery, temp, device metrics, and CPU usage.
  * `adb-screengrab` — Captures screenshot, pulls it to path, and deletes tmp on phone.
  * `adb-logcat [filter]` — Streams system logs with optional search filtering.
  * `adb-audit [option]` — Runs the Device Security & Privacy Audit Engine. Running without options shows a usage menu.
    * Options:
      * `-a, --all`          Run full device security & privacy audit
      * `-s, --sideloads`    Scan for sideloaded/ADB-installed apps
      * `-d, --hidden`       Scan for running iconless background apps
      * `-p, --permissions`  Scan granted dangerous privacy permissions (categorized SMS, Microphone, Camera, GPS, etc.)
      * `-y, --system`       Scan active Device Administrators & Accessibility Services
      * `-i, --live`         Scan active Microphone, Camera, or Location access right now
  * `adb-manage [option]` — Unified application action & optimization dashboard. Running without options shows an interactive menu.
    * Options:
      * `-f, --freeze <pkg>`   Freeze (disable) an app completely
      * `-u, --unfreeze <pkg>` Unfreeze (enable) a frozen app
      * `-s, --standby <pkg>`  Tune app standby bucket state
      * `-e, --export <pkg>`   Extract and pull base APK file of an app
      * `-a, --autostart`      Manage boot-start autostart receivers
  * `adb-apk [file|dir|query]` — Smart APK installer. `fzf`-powered
    fuzzy pick from Downloads / workspace when called bare, batch
    install for multiple files, `aapt` package-info preview,
    friendly translation of `INSTALL_FAILED_*` errors, optional
    post-install launch.
    * Options:
      * `-r`                   Reinstall (keep app data)
      * `-f, --force`, `-y`    Skip confirmation prompt

* **`platform/termux/codext.sh`** (Termux only): Defines `codext` command launcher:
  * Auto-starts local `tinyproxy` (port 8888).
  * Injects Termux SSL certificate paths (`SSL_CERT_FILE`, `SSL_CERT_DIR`) and proxy environment variables (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `http_proxy`, `https_proxy`, `all_proxy`).
  * Fixes WebSockets and MCP server handshakes for OpenAI Codex CLI.
* **`swapacc.sh` + `swapacc.py`**: Plugin-based multi-CLI account manager (`agy`, `codex`, `claude`, `opencode`, + custom JSON plugins):
  * Rotates and switches saved profiles (`swapacc <cli> n`, `swapacc <cli> <alias>`).
  * Integrated with `ter account` and cross-device syncing via `swapacc sy <host>`.
* **`airlink.sh` + `airlink.py`**: Generalized cross-device auth bridge & terminal URL toolkit:
  * `airlink [node] <command...>` — Runs any CLI command locally or on a remote VM, intercepts OAuth/login URLs, hosts an ephemeral mobile gateway (LAN, `cloudflared`, or SSH VM relay), replays `127.0.0.1` callbacks, delivers codes back to the terminal, and auto-saves new sessions via `swapacc`.
  * `qr [text]` — Universal terminal ASCII QR code engine; zero arguments auto-reads clipboard, repairs broken links, and renders QR code.
  * `url-heal [url]` — Un-mangles soft-wrapped, newline-split, or WhatsApp-broken URLs into continuous single-line strings.
  * `auth-code [text]` — Extracts Google OAuth authorization codes (`4/0AX...`) from redirect URLs or messages.

---

## 🛡️ Automated Backups (`~/.config/ter/backups/`)

TER features an automated rolling backup engine built into `install.sh`:
* **Location:** `~/.config/ter/backups/backup_YYYYMMDD_HHMMSS_<suffix>/`
* **Contents:** Full timestamped snapshots of `~/.shell.d/` modules, user scripts, and `~/.config/ter/` configurations before any installer deployment.
* **Retention Policy:** Automatically purges older snapshots, retaining the **4 most recent backups**.
* **Preservation:** Custom untracked user scripts in `~/.shell.d/` are preserved during module deployments.

---

## 🔌 App Registration System

TER supports decoupled third-party app additions under `~/.shell.d/apps/`. Any repository or application can register itself as a shell extension by adding a subdirectory under `~/.shell.d/apps/<app-name>/`.

### Manifest File (`manifest.json`)
Each registered app should contain a `manifest.json` file in its registration directory. App `*.sh` files are sourced automatically on terminal startup, so register code only from repositories you trust. Example format:
```json
{
    "name": "NEXUS",
    "version": "6.1",
    "description": "Phone-to-Cloud Master Engine",
    "commands": ["nx", "ncd", "portal", "watch", "cld2lcl", "lcl2net", "cld2net", "sshubu", "fshare"]
}
```

### Component Files
Within `~/.shell.d/apps/<app-name>/`, you can drop:
- `*.sh` files (e.g. `aliases.sh`, `complete.sh`): These are automatically sourced on terminal startup.

### Management Command
- `apps list` or `apps`: Displays all currently registered applications, versions, and commands.
- To uninstall/deregister an app, simply run: `rm -rf ~/.shell.d/apps/<app-name>`

---

## ⌨️ Custom Keyboard Layout (`~/.termux/termux.properties`)
Your touch keyboard has a custom extra-keys row with popups (swipe up on a key to trigger its macro):

| Normal Key | Swipe Up (Popup) Action | Purpose |
|:---|:---|:---|
| **DRAWER** | KEYBOARD | Tap: Open side drawer / Swipe up: Toggle software keyboard |
| **TAB** | SHIFT TAB | Standard tab completion |
| **CTRL** | ALT | Terminal Control/Alt modifiers |
| **~** | `\|` | Pipe character |
| **ESC** | `CTRL c` | Cancel/Exit running process |
| **/** | `ter` | Open the TER control panel |
| **cl** | `exit` | Tap: Clear screen / Swipe: Close session |
| **p** | `ter help` | Tap: Paste clipboard / Swipe: Show commands |
| **← / ↓ / →** | HOME / UP / END | Cursor navigation & command history |

---

## 🪟 Tmux Workspace Manager (optional)
TER includes a Tmux setup customized for mobile thumbs and gesture workflows.
* **Prefix Key:** `~` (Tilde) — the central command hub.
* **Tabs (Windows):**
  * `~` + `c`: Create new tab
  * `~` + `p` / `n`: Previous / Next tab
  * Bottom Right `⏭` Button: Tap the status bar to jump to next tab.
* **Panes (Split Screens):**
  * `~` + `|` / `-`: Split vertically / horizontally
  * `~` + `Left/Right/Up/Down`: Jump between splits
  * `~` + `x`: Close split
* **Mouse Mode:**
  * `~` + `m`: Toggle mouse ON/OFF (ON for taps/clicks, OFF for native kinetic scrolling)
  * Swipe up/down for ultra-fast, smooth 5-line scrolling.

---

## 🎨 Theme Switcher (`ter theme`)

Ten eye-preserving palettes that color your **native Termux prompt** (and the
tmux status bar, if you use tmux):
Solarized & Sage Green (`c`), Midnight Indigo & Soft Lavender (`f`),
Charcoal Coffee & Warm Sand (`g`), Aubergine Wine & Peach Cream (`h`),
Obsidian Black & Amber Gold (`i`), Nord Frost & Glacier Blue (`j`),
Ocean Deep & Aqua Glow (`k`), Rose Quartz & Blush Pink (`l`),
Matrix Emerald & Neon Lime (`m`), Sunset Ember & Coral Bloom (`n`).

- `ter theme <key>` — apply directly; `ter theme` — interactive menu.
- `ter theme next` — rotate to the next palette (wraps around).
- Prompt colors live in `~/.config/ter/prompt_colors.sh` (per-user, survives reinstalls).

---

## 🪟 Tmux (optional / legacy)

TER grew out of a tmux-driven mobile workflow and still ships full support:
a mobile-friendly config (prefix `~`, touch scrolling, 2-line tab bar). The
core install includes tmux and its config, with autostart **off**. Run
`ter tmux enable` to start it automatically and `ter tmux disable` to stop. The
theme switcher keeps the tmux bar in sync.

---

## 📱 Drawer / Side Panel Naming (`~/.shell.d/user/tab_title.sh`)
The custom function `tabname()` dynamically renames the Termux side-drawer session tabs:
* **Usage:** Run `tabname <custom name>` to rename the current tab.
* **Auto-naming:** If run without arguments, it automatically detects the current directory name or active services and sets it as the tab title.

---

## ⚙️ Background Task & Stability Manager (`optimize`)

`optimize` is a background stability utility that exempts Termux from Android background constraints and runs tasks reliably.

### Startup Behavior
On every new interactive terminal session, a **compact one-line** stability summary is printed automatically:
```
⚙ BG  WakeLock:✓  Phantom:✓  Battery:✓  [STABLE]
```

### Commands

| Command | Description |
|:---|:---|
| `optimize status` | Quick compact stability audit (one-liner) |
| `optimize status -f` | Full detailed audit with descriptions (verbose box) |
| `optimize info` | Live device metrics, battery %, temperature, & top CPU processes |
| `optimize fix` | Optimize via ADB (phantom limit → 2048, battery whitelist) |
| `optimize tier` | Adaptive usage-based optimization (AOT speed compiles VIP apps, deep sleeps rare apps) |
| `optimize purge` | Terminate non-essential background processes & reclaim RAM instantly |
| `optimize allow <apps>` | Allow app(s) to run freely (Active Standby + Doze Whitelist) |
| `optimize restrict <apps>` | Force app(s) into restricted deep sleep when idle |
| `optimize apps` | List installed third-party apps and background status |
| `optimize run <name> <cmd>` | Launch command in background with WakeLock & logging |
| `optimize list` | List all active background tasks |
| `optimize stop <name>` | Terminate a running background task |
| `optimize log <name>` | Show log path and tail last 20 lines |
| `optimize -h` | Show full help with examples |

> [!NOTE]
> **Reboot & Developer Options Persistence:** Want to know what survives reboots, whether turning Developer Options OFF ruins optimizations, or the 60-second post-reboot routine? Read the [Persistence, Reboot & Developer Options Guide](docs/persistence_and_reboot.md).

---

## 🚀 Installation

**Fresh Termux (one-liner):**
```bash
curl -fsSL https://raw.githubusercontent.com/Ashu13b/ter/main/bootstrap.sh | bash
```
This installs git, clones the repo, installs required packages (`packages.txt`), requests storage permission, and deploys configs. Add `--smoke` to run the smoke test afterward.

**Choose what to install.** Core is always installed and includes every TER-made tool (`ter`, `airlink`, `swapacc`, `optimize`, `adbcon`, `scan`, `myip`, `rsyn`, and more) plus the packages they need and, on Termux, a few light starters from each area (`ripgrep`, `htop`, `unzip`, `socat`, `mosh`, `autossh`, `make`, `patchelf`, `proot-distro`, `llama-cpp`, `clinfo`). Native Terminal and plain Linux already ship everyday tools, so there the starters move into their bundles and no bundle is selected by default. On first run a menu offers these bundles, or pass flags to skip it:

- `standard` (default on Termux): editors and everyday tools.
- `ai`: agy, Claude Code, Codex, opencode.
- `android`: APK signing and its Java runtime.
- `network`: DNS tools, tunnels, Tailscale, Cloudflare.
- `dev`: compilers, Rust, Java (large).
- `media-ml`: media, OCR, local AI models (large).

```bash
bash ~/ter/install.sh --with ai,android   # add bundles to your selection
bash ~/ter/install.sh --all               # install everything
bash ~/ter/install.sh --minimal           # core only
bash ~/ter/install.sh --choose            # reopen the menu
```
The menu asks about each bundle: `y` yes to this, `n` no, `a` yes to all remaining, `s` skip all remaining, or `c` to choose its packages one by one.

Your selection is saved in `~/.config/ter/bundles.conf` and reused by later updates. TER never uninstalls packages.

**Already cloned:**
```bash
git clone https://github.com/Ashu13b/ter.git ~/ter
bash ~/ter/install.sh
```

**First run (interactive setup):**
```bash
ter wizard
```
Walks through storage permission, git identity, SSH key, `gh auth login`, and scaffolds `~/.config/ter/secrets.env` from `secrets.template`.

**Developer Options quick-toggle:**
- `dvop on|off|toggle|status` — flips `development_settings_enabled` via `adbcon`. Effect is immediate (no phone reboot). Useful when a banking / Play-Integrity / GPS-spoof-detecting app refuses to run while dev options are visible.
- ⚠ `dvop off` also disables Wireless Debugging → your ADB session dies. Recovery: on the phone re-enable Developer Options + Wireless Debugging, then run `adbcon`. New pairing (only if the port changed) also needs same Wi-Fi as Termux.

**Day-to-day:**
- `ter update` — pull and redeploy
- `ter doctor` — check repo vs deployed drift, warn on unset secrets
- `ter snapshot` — diagnostic device dump → `device.lock`
- `ter info` — one-screen status

**Optional installs (`extras/`):**
- `ter install-ai claude` — Claude Code CLI via npm
- `bash ~/ter/extras/install-gcloud.sh` — gcloud inside proot-distro debian

**Secrets:**
`secrets.template` lists expected env-var names. Copy to `~/.config/ter/secrets.env` (auto-done by `ter wizard`), fill in values; `core/01-config.sh` sources it each shell. The live file is gitignored.

Then reload your terminal or run `re`.

---

## 👤 Personal Profile

TER ships with no personal values. Each phone keeps its own in `~/.config/ter/`, outside git:

- `profile.conf`: your name, default SSH host, known hosts, and extra apps `optimize` must protect. Set it with `ter wizard` or `ter profile edit`.
- `aliases.local.sh`: personal aliases, managed by `alm`.
- `termux.properties`: optional personal keyboard that replaces the default.
- `colors.properties`: optional personal colors, used instead of the default Nord theme when the phone has no colors set.
- `font.ttf`: optional personal font, used only when the phone has no font set. TER ships no default font.

To move them, including `secrets.env`, to another phone:

```bash
ter profile export    # old phone: writes a passphrase-encrypted archive to Downloads
ter profile import    # new phone, after install: restores it and backs up current files
```

SSH keys are not included. Keep secrets and SSH keys out of the repo.

---

## 🗺️ Roadmap

1. **`ter export|import`:** one-command migration to a new phone.
2. **Battery and thermal intelligence in `optimize`:** throttling status, auto-drop WakeLock on low battery or high temperature, and charge-full notifications.
3. **Permission-change watcher:** a scheduled `adb-audit -p` diff that alerts when an app gains camera, microphone, or location access.
4. **Notification hooks for `optimize run`:** completion toasts for long background jobs.
5. **Downloads organizer:** `tidy dl` to sort `/Download` by type or date and remove duplicates.
6. **`scan` additions:** hotspot client list, quick speed test, and a port-forward helper.
7. **`ter pkgs add <pkg>`:** install a package and record it in the right tier.
8. **Auto theme rotation:** an opt-in flag that applies `ter theme next` once per session.
9. **CI:** GitHub Actions running `bash smoke.sh`.
