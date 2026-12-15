# TER OS: Command Line Interface Manual & Utility Guide

Welcome to the command line interface guide for the unified **TER OS** Termux environment. All custom utilities support offline `-h` and `--help` flags to display comprehensive usage guides.

---

## 1. Commands Overview

| Command | Category | Description | Help Command |
| :--- | :--- | :--- | :--- |
| `adbcon` | Network | Wireless ADB loopback configuration & tunnel manager | `adbcon -h` / `adbcon --help` |
| `adb-sysinfo` | System | Audits device specs, battery level, temp, and top CPU processes | `adb-sysinfo -h` |
| `adb-screengrab` | System | Instantly captures device screen, pulls image, and opens viewer | `adb-screengrab -h` |
| `adb-manage` | Operations | Consolidated app management, standby controller, freezing, and APK export | `adb-manage -h` |
| `adb-apk` | Operations | Smart APK sideloader: fuzzy pick, batch install, aapt preview, friendly errors, optional launch | `adb-apk -h` |
| `adb-logcat` | Logging | Streams real-time Android logs with optional case-insensitive filter | `adb-logcat -h` |
| `adb-audit` | Security | Comprehensive device security, hidden app, and privacy sensor auditer | `adb-audit -h` |
| `dvop` | System | Toggles `development_settings_enabled` via ADB (on/off/toggle/status). `dvop off` confirms first — see caveat in README | `dvop status` |
| `optimize` | Stability | Safely configures background process stability & runs background tasks | `optimize -h` |
| `scan` | Security | Local subnet device discoverer, plain-text protocol sniffer, and vulnerability scanner | `scan -h` |
| `alm` | Utility | Interactive shell alias manager (list, add, edit, reload) | `alm -h` / `alm --help` |
| `apps` | Registry | Termux plug-in app registry loader and manifest visualizer | `apps -h` |
| `codext` | AI / Network | OpenAI Codex launcher with auto-tinyproxy and Termux TLS cert fixes (Termux only) | `codext --help` |
| `opencode` | AI / Environment | OpenCode CLI launcher with Termux glibc bridge and title guard | `opencode --help` |
| `swapacc` | AI / Account | Plugin-based multi-CLI account switcher (`agy`, `codex`, `claude`, `opencode`, + custom JSON plugins) | `swapacc -h` |
| `airlink` | AI / Auth | Generalized cross-device auth bridge, mobile gateway/relay, `127.0.0.1` callback replay & URL toolkit | `airlink -h` |
| `url-heal` | Utility | Fixes soft-wrapped, newline-split, or WhatsApp-broken URLs | `url-heal -h` |
| `qr` | Utility | Renders ASCII QR code for any link/text (auto-heals clipboard) | `qr -h` |
| `auth-code` | Utility | Extracts Google OAuth code from callback URLs or text | `auth-code -h` |
| `sug` | Shell | Ranked command suggestions (zsh ghost text) from what actually worked; installed when `profile.conf` sets `TER_SUG_REPO` | `sug -h` |
| `ter` | System | Master Controller dashboard and interactive theme switcher | `ter -h` / `ter --help` |

---

## 2. Command Details & Offline Usage Guides

### 🛰️ ADB Loopback Connection Manager (`adbcon`)
Handles wireless ADB connections over local Wi-Fi, scans for active debugging ports automatically, routes them to a local offline loopback (`127.0.0.1:5555`), and opens a device shell.

```bash
# Display connection help manual
adbcon -h

# Check ADB status and loopback diagnostics
adbcon status

# Connect/lock loopback without launching interactive shell
adbcon -c

# Plain `adbcon` auto-detects before any wizard: it tries the last working
# port on the *current* Wi-Fi IP, then scans 30000-50000 for a port that
# actually speaks ADB. Wireless Debugging picks a new random port on every
# toggle/reboot, so the saved port is only a first guess.

# Connect directly to port (or IP:port)
adbcon 42587
adbcon 192.168.1.10:42587

# Direct pairing with 6-digit code
adbcon pair 37123 123456

# Disconnect active ADB sessions and clean up local ADB server daemons
adbcon -d
```

### 📱 Device Metrics & System Info (`adb-sysinfo`)
Queries the connected device via ADB loopback to fetch and display hardware model details, Android version, charge status/battery temp, and top CPU consumer processes.
```bash
adb-sysinfo -h
```

### 📸 Screenshot Grabber (`adb-screengrab`)
Grabs the screen image from the phone, pulls the PNG file locally with a timestamp prefix, deletes the remote temporary file, and opens it using the default system viewer.
```bash
adb-screengrab -h
```

### ⚡ System Optimizer & RAM Purge (`optimize`)
Manage background constraints, monitor CPU/battery health, and reclaim RAM:
```bash
optimize status             # Quick background status audit
optimize status -f          # Detailed table of limits & locks
optimize info               # Live device health, battery %, temp & top CPU processes
optimize purge              # Force-stop background bloat, restrict buckets & reclaim RAM
optimize tier               # Smart usage-based tiering (Speed compile VIPs, deep sleep bloat)
optimize allow <app ...>    # Allow app(s) to run freely in background (Active + Doze Whitelist)
optimize restrict <app ...> # Force app(s) to deep sleep when idle
optimize auto               # Auto-restrict heavy background apps (shopping, food, etc.)
optimize apps               # List all installed apps and their background standby status
```

### 📦 Unified App Manager & Sideloader (`app`)
Clean, single interface for APK installations, freezing bloat, and package inspection:
```bash
# Sideload APK files (browse ~/Download, fuzzy pick, batch install)
app install
app install myapp.apk
app install -r myapp.apk     # Reinstall while keeping data

# Freeze / Disable an application completely (0 RAM / CPU)
app freeze <package_name>

# Unfreeze / Re-enable an application
app unfreeze <package_name>

# List installed packages
app list                    # 3rd-party apps
app list -d                 # Frozen / disabled apps only
app list -a                 # All apps including system

# Extract and pull base APK to current directory
app export <package_name>

# Launch app directly on device screen
app open <package_name>
```

### 📦 Smart APK Installer (`adb-apk`)
Fuzzy-picks APKs from `~/storage/downloads`, `/storage/emulated/0/workspace`, and `$HOME`, previews package info with `aapt`, installs one or many, translates `INSTALL_FAILED_*` errors into plain English, and optionally launches the app after install.
```bash
# Bare — fzf browser over Downloads / workspace / cwd
adb-apk

# Fuzzy search by name across the same paths
adb-apk chrome

# Install one or many APK files
adb-apk app.apk
adb-apk *.apk

# Reinstall keeping app data (signature must match)
adb-apk -r app.apk

# Force / skip confirmation prompt
adb-apk -f app.apk
```
Requires `fzf` for the browser mode. `dvop off` will kill the ADB
channel — run `adbcon` first, and if you toggled dvop off see the
recovery ladder printed by `adbcon`.

### 🛠️ Developer Options Toggle (`dvop`)
Flips the Android `development_settings_enabled` global via the current ADB session — hides Developer Options from banking / Play-Integrity / GPS-spoof checks with no phone reboot.
```bash
dvop status        # ON / OFF
dvop on            # show Developer Options in Settings
dvop off           # hide — prompts because Wireless Debugging dies with it
dvop off -y        # skip the confirmation prompt
dvop toggle        # flip whichever way makes sense
```
⚠ `dvop off` also disables Wireless Debugging → your ADB session dies. Recovery: on the phone re-enable Developer Options + Wireless Debugging, then run `adbcon`. See `docs/dvop-experiment-findings.md` for the full write-up on why no CLI-only self-recovery is possible on OxygenOS 15.

### 📋 Real-Time Log Viewer (`adb-logcat`)
Streams Android system logs in real time. Can optionally filter stream lines by keywords.
```bash
# Stream all system logs
adb-logcat

# Stream log lines matching "Camera" (case-insensitive)
adb-logcat camera
```

### 🛡️ Master Security & Privacy Audit Engine (`adb-audit`)
Conducts security scans for sideloaded/ADB-installed apps, iconless hidden packages running in the background, dangerous permissions, and checks active camera/microphone/GPS sensor accesses.
```bash
# Run full system security audit
adb-audit -a

# Find running iconless hidden background apps
adb-audit -d

# Check if any application is actively using the Microphone/Camera right now
adb-audit -i
```

### ⚙️ Background Stability Engine (`optimize`)
Manages the background runner system. Raises the Android Phantom Process limit safely to `2048` and whitelists Termux from battery optimization, ensuring that long-running processes (e.g. databases, SSH, servers) are never killed by Android.
```bash
# Audit background stability state (WakeLock, Phantom limit, Battery exemption)
optimize status

# Apply background optimizations (raised phantom limits and whitelist exemption)
optimize fix
optimize fix --apps

# Adaptive usage-based optimization (AOT speed compiles VIP apps, deep sleeps rare apps)
optimize tier
optimize tier --dry-run     # Preview tier categorization without applying

# Allow apps to run freely in background without getting killed (Active + Doze Whitelist)
optimize allow whatsapp telegram obsidian

# Restrict RAM and battery hogs to deep sleep when not in use
optimize restrict swiggy flipkart zomato

# Auto-restrict background bloatware while protecting chats and tools
optimize auto

# Kill non-essential background processes and reclaim RAM instantly
optimize purge

# Inspect all installed third-party apps and their background states
optimize apps

# Start a command in background, keeping a CPU WakeLock
optimize run <task_name> "<command>"

# List all active background tasks running under WakeLocks
optimize list

# View logs or tail output for a background task
optimize log <task_name>
```

### 📡 Network Scanner (`scan`)
Probes local subnets, audits IP addresses for open plain-text channels, and audits common vulnerable services.
```bash
# Discover other devices on the current network
scan net

# Audit plain-text channels (FTP, Telnet, HTTP, POP3) on a host
scan sniff <ip_address>

# Scan common risk ports (SSH, ADB, VNC, HTTP-Alt)
scan vuln <ip_address>
```

### 🛠️ Shell Alias Manager (`alm`)
Handles interactive adding, modifying, and reloading of shell shortcuts. Renamed from `am` to avoid confusion with Android's Activity Manager (`am start …` inside `adb shell`).
```bash
# List all custom aliases
alm list

# Add a new custom alias interactively
alm add
```

### 🔌 App Registry (`apps`)
Queries installed modular plugins inside `~/.shell.d/apps/` and prints their commands and metadata.
```bash
# List all registered dynamic app plugins
apps list
```

### 💡 Ranked Command Suggestions (`sug`)
`sug` ranks the grey Zsh suggestion by what worked: exit code, how often and how recently, the current folder, repo and host. TER loads its plugin in every interactive Zsh (`core/sug.sh`) and puts it first in the suggestion order.
- **Install:** set `TER_SUG_REPO=<owner>/<repo>` in `~/.config/ter/profile.conf` and run `install.sh`. It downloads the static release with your `gh` login, checks the checksum, and imports your Zsh and Bash history once. Later installs update it when a newer release exists. Native Terminal ships its own `sug`, which TER uses as is.
- **Folders:** on first install TER writes `~/.config/sug/config.toml`: the workspace joins `CDPATH`, and `~ws` / `~dl` become named folders (`cd ~ws/proj`).
```bash
sug stats          # what it has learned
sug forget 'typo*' # drop commands from the ranking
sug doctor         # check the plugin, daemon and socket
```

### ⚙️ Master Controller & Theme Switcher (`ter`)
Launches the interactive settings panel for system startup configuration and provides an eye-preserving theme switcher menu.
```bash
# Open the master settings dashboard (indicates active theme)
ter

# Switch themes interactively
ter theme

# Set up optional tmux tabs (package, config, autostart)
ter tmux enable

# Turn tmux autostart off and keep the config
ter tmux disable

# Toggle autostart once tmux is set up
ter toggle tmux
```

### 🤖 Multi-CLI Account Manager (`swapacc` / `ter account`)
Plugin-based account manager for **Antigravity CLI (`agy`)**, **Codex (`codex`)**, **Claude Code (`claude`)**, **OpenCode (`opencode`)**, and custom JSON plugins.

```bash
# Active account per CLI with live quota bars, saved-account readiness, and a switch hint when low
swapacc
swapacc l                         # every account with quota left, across all CLIs
swapacc plugins                   # list built-in & custom plugins

# Per-CLI commands: swapacc <cli> <subcmd> (also short verbs: l, s, sw, n, d, sy)
swapacc agy                       # list agy accounts with quota left (same as: swapacc agy l)
swapacc agy s [alias]             # save current session (never overwrites other accounts)
swapacc agy gk                    # quick-switch directly by alias (or: swapacc agy sw gk)
swapacc agy n                     # rotate to the next saved account that still has 5h quota
swapacc agy n claude              # same, but look for Claude/GPT quota first (or: n any)
swapacc agy best                  # switch to the saved account with the most quota left (alias: b)
swapacc agy d old-alias           # remove a saved account profile
swapacc cache clear [cli]         # clear cached quota data (all CLIs or one CLI)
swapacc doctor                    # audit saved tokens, duplicates, and cache health
swapacc --statusline [cli]        # compact zero-network readout for prompts/tmux

# Switch other CLIs the exact same way
swapacc codex l
swapacc codex s work
swapacc claude n
swapacc opencode l

# Sync all active/saved plugin accounts & swapacc to remote host (default: TER_REMOTE)
swapacc sy
swapacc sy myserver
swapacc agy sy phone -p 8022

# Add a custom CLI plugin template (~/.config/ter/account-plugins/<name>.json)
swapacc plugin init mycli

# Also accessible via 'ter account':
ter account agy l
```

**Account cards.** `swapacc`, `swapacc l`, and `swapacc <cli> l` show each account as a card: the nickname and email, then one bar per limit with the 7d row above the 5h row. agy puts Gemini on the left and Claude/GPT on the right; on narrow screens (under about 65 columns) the groups stack, each named once with its 7d and 5h bars aligned beneath; `off` means agy turned that 5h limit off because the weekly one is used up.

**Quota-aware rotation.** `swapacc <cli> n` moves round-robin to the next account whose 5h limit (and 7d) still has quota. Accounts the cache shows as empty until a future reset are skipped without a lookup; the next one is checked live. Accounts that cannot be checked (stale token, offline) are used only when no checked account has quota, and the command fails when every other account is empty. For agy, rotation looks for **Gemini** quota first: an account with only Claude/GPT left is used when no other account has Gemini, and the command says when Gemini comes back. `swapacc agy n claude` prefers Claude/GPT instead, `swapacc agy n any` takes any group, and `SWAPACC_ROTATE_GROUP` changes the default. Below 1% left, a limit counts as used up.

**Quota in `list`.** Listing a CLI queries each saved account's remaining quota in parallel:

| CLI | Shown | Notes |
|---|---|---|
| `agy` | `Gemini` and `Claude/GPT` weekly (`7d`) and `5h` limits, percent left and time to reset | Read from agy's own `/usage`, run per account in a throwaway `HOME` (about 10 s each, 3 at a time; `SWAPACC_AGY_CMD` overrides the command). Without agy it falls back to the API pools, which miss the weekly limit. Saved tokens are refreshed in memory only (Google does not rotate refresh tokens). The OAuth client is read from the installed `agy` binary and cached in `~/.cache/ter/swapacc-oauth-client.json`; override it with `AGY_OAUTH_CLIENT_ID` / `AGY_OAUTH_CLIENT_SECRET`. |
| `claude` | `5h` and `7d` windows | Only while the stored access token is valid. Claude rotates refresh tokens, so stale snapshots show `stale token (switch to refresh)`. |
| `codex` | `5h` and `7d` windows | Same rule as Claude. |
| `opencode`, custom | nothing | No quota API. |

When a lookup fails (offline, for example), the last good result from `~/.cache/ter/swapacc-quota.json` is shown with its age. Accounts whose cached quota is already exhausted until a known future reset are also served from cache without a live lookup; pass `-f` / `--force` (e.g. `swapacc -f`, `swapacc agy l -f`, `swapacc agy n -f`) to force a live check for all accounts. Set `SWAPACC_NO_QUOTA=1` to skip the lookup.

### ⚡ Cross-Device Auth Bridge & URL Toolkit (`airlink`)
Generalized cross-device auth bridge (Termux, remote VM, other mobile phones). Captures any CLI login URL, serves a LAN/Tailscale gateway or public relay (`--relay` via `cloudflared`/SSH), replays `127.0.0.1` loopback callbacks, and auto-saves updated tokens via `swapacc`.

```bash
# 1. Cross-device auth (auto-hosts LAN gateway or --relay on mobile data)
airlink agy                   # Run any CLI with cross-device URL bridge
                              # Portal page: sign-in link on top, paste box below. Paste the code
                              # there or straight into this terminal; the portal closes after one code.
airlink codex                 # Works with 127.0.0.1 loopback callbacks too
airlink --relay codex         # Public relay (cloudflared or SSH VM) when not on same Wi-Fi
airlink login claude          # Fresh sign-in (safely backs up current session via swapacc)
airlink catch '<portal_url>'  # On Phone B Termux: auto-catch 127.0.0.1 redirect & deliver back
airlink myserver gh auth login # Run on remote VM 'myserver'
airlink gh auth login       # GitHub device flow across phones

# 2. Direct QR code mode (renders OAuth link QR directly in terminal, skips gateway)
airlink qr agy
airlink --qr agy
airlink login qr agy          # Mode words combine: new account + direct QR

# 3. Open in local phone browser (otherwise the CLI is never allowed to open one)
airlink --open agy

# 4. Standalone modular tools
url-heal                    # Fixes whatever broken URL is in your clipboard
qr                          # Renders QR code for clipboard (auto-heals links)
qr "https://github.com"     # Renders QR for explicit text
auth-code                   # Extracts clean '4/0AX...' from clipboard URL or message
```

---

### 🤖 Clean AI Agent Suite Installation

To deploy the full AI agent suite (`agy`, `codex`, `opencode`, `claude`) to another phone without accounts or personal tokens:

```bash
# 1. During initial phone bootstrap:
curl -fsSL https://raw.githubusercontent.com/Ashu13b/ter/main/bootstrap.sh | bash -s -- --ai

# 2. Or from inside an existing ter install:
ter install-ai

# 3. Or install a specific agent only:
ter install-ai agy        # only Antigravity CLI (VA39 standalone port)
ter install-ai codex      # only OpenAI Codex CLI
ter install-ai opencode   # only OpenCode CLI + glibc-runner
ter install-ai claude     # only Claude Code CLI
```

---

---

## 3. Troubleshooting & Common Issues

### ❌ Linker Symbol Errors on `adb` (protobuf / abseil-cpp mismatch)

If running `adb` or `adb-apk` fails with a linker error similar to:
* `CANNOT LINK EXECUTABLE "adb": cannot locate symbol "...protobuf..."`
* `cannot locate symbol "...abseil..." referenced by "libprotobuf.so"`

**Why it happens:**
This is a standard Termux packaging sync mismatch. A package upgrade has updated `android-tools` (which contains `adb`) to a version built against newer libraries, but your local shared libraries (`libprotobuf` and `abseil-cpp`) were not automatically upgraded to their matching versions.

**How to fix it:**
Run the following package upgrade commands in your Termux shell to sync the dependencies to their latest repository builds:

```bash
# Upgrade the core protobuf library
apt install -y libprotobuf

# Upgrade the abseil-cpp library dependency
apt install -y abseil-cpp
```

Once upgraded, verify that the linker errors are resolved by running:
```bash
adb version
```

---

### 🔄 Persistence & Device Reboot Guide

For detailed information on what survives reboots, whether turning Developer Options OFF ruins optimizations, and the post-reboot routine, see [docs/persistence_and_reboot.md](file:///data/data/com.termux/files/home/ter/docs/persistence_and_reboot.md).

---

> [!NOTE]
> All help flags can be executed completely offline. They bypass active ADB loopback connectivity checks so you can query commands and inspect usages without being connected to an Android device.
