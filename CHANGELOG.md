# Changelog

All notable changes to TER are documented here.

## [Unreleased]

### Added
- `sug` is TER's suggestion engine: it ranks the grey Zsh suggestion by what
  worked (exit code, frequency, recency, folder, repo). `install.sh` fetches it
  from the repo named by `TER_SUG_REPO` in `profile.conf`, imports existing
  history once, updates it on new releases, and seeds `~/.config/sug/config.toml`
  (workspace on `CDPATH`, `~ws`/`~dl` folders). Native Terminal's own `sug` is
  used as is.
- `install.sh` now sets up Zsh on a new phone: default shell, Oh My Zsh,
  autosuggestions, syntax highlighting, and Nord colors. Existing choices are
  kept. `~/.config/ter/font.ttf` and `colors.properties` fill in only when the
  phone has none, and no default font ships.
- `ter profile export` and `ter profile import` move personal files and
  secrets between phones in a passphrase-encrypted archive. `gnupg` is now a
  core package.
- `swapacc` (also `ter account`) replaces `agy-account`. It saves, switches,
  rotates, removes, and syncs accounts for `agy`, `codex`, `claude`, and
  `opencode`, plus custom CLIs defined as JSON in
  `~/.config/ter/account-plugins/`. `swapacc <cli> l` shows the quota left for
  every saved account (agy, claude, codex), with the last good result cached in
  `~/.cache/ter/swapacc-quota.json`. `swapacc l` lists every account across all
  CLIs. Bare `swapacc` shows each active account's quota live as bars, how
  many saved accounts still have quota, and which one to switch to when low.
  Every view shows accounts as cards: nickname and email, then 7d over 5h
  bars, with agy's Gemini and Claude/GPT side by side. `swapacc <cli> n` now
  skips accounts with no 5h quota left.
- `airlink` now works with any CLI login: it replays `127.0.0.1` callbacks
  (`airlink catch` on the second phone), offers a public relay with `--relay`
  (`cloudflared` or an SSH VM), and saves new sessions through `swapacc`.
- `airlink` portal is one-shot: it and the `cloudflared` tunnel shut down after
  the first code. While the login is pending, a code or redirect URL can also
  be pasted straight into the terminal. `airlink login qr <cli>` combines both
  modes, and `airlink -h` lists every mode.
- `swapacc agy n` looks for Gemini quota first and falls back to an account
  with only Claude/GPT left. `swapacc agy n claude` or `n any` (or
  `SWAPACC_ROTATE_GROUP`) changes the preference.
- `platform/<termux|nt|linux>/` holds modules for a single platform.
  `core/zz-platform.sh` loads only the current platform's directory, so the
  rc loader is unchanged. NT's Zsh history hook moved to `platform/nt/`.
- `codext` and `fix-termux` moved to `platform/termux/` and no longer load on
  NT or plain Linux. `ter doctor` reports codex as native there, and the
  startup `optimize status` line is skipped where `adb` is not installed.
- `ter shortcut` and `ter perms` moved to `platform/termux/ter_termux.sh`. On
  other platforms they print "Termux only" and are hidden from `ter help`.
  `ter wizard` and `ter snapshot` skip their Termux storage and
  `termux-info` steps elsewhere.
- `core/shell_ux.sh`: `cd <project>` jumps into any workspace folder from
  anywhere (CDPATH from the platform's workspace dir, not exported), and Zsh
  loads autosuggestions and syntax highlighting at the first prompt when no
  rc file did. NT gets both for the first time; Termux is unchanged.

### Removed
- `ter sync`, `user/opencode.sh` (use the installed `opencode` launcher),
  `extras/install-claude.sh` (use `ter install-ai claude`), `.context.md`,
  `DEVELOPMENT.md`, unused config variables, `style_link`, and the `agy-ac`,
  `agy-ls`, `agy-next`, and `kill-all-bg` aliases.
- `agy-account` and `ter agy` (use `swapacc agy` or `ter account agy`).

### Fixed
- Native Terminal: notifications and clipboard failed because TER never found
  NT's device API token and port. They are now read from
  `/etc/native-terminal/`, like NT's own `phone` CLI, and clipboard reads
  return the text instead of the raw JSON reply.
- Native Terminal fakes `SSH_CONNECTION` in every local shell, so TER treated
  local NT shells as SSH sessions and never set `LC_TER_CLIENT`. The new
  `_ter_in_ssh` check ignores that fake value, and `LC_TER_CLIENT` is now set
  even when `TER_PLATFORM` is preset.
- Native Terminal's verified history (`$NT_HIST`) only recorded Bash commands.
  `platform/nt/nt_history.sh` adds the same logging for Zsh.
- `adbcon`'s Wireless Debugging port scan timed out on NT: proot made its
  300-thread scan take over 4 minutes. It now uses batched non-blocking
  connects (~5s on Termux, ~35s on NT) with a 90s safety limit.
- `core/app-loader.sh` returned an error under Zsh when no app had run
  `compinit` (as on NT).
- `smoke.sh` now passes on NT. Zsh tests no longer run against the real home
  (NT's `/etc/zsh/zshenv` forces `HOME=/root`, which Zsh reads even with
  `-f`); stub `apt-get`/`apt`/`sudo` keep any test from installing real
  packages; and tests of Termux-only install paths run as Termux.
- `airlink agy` showed no usable QR: agy opened the browser on the same phone
  (it ignores `$BROWSER`, so `xdg-open` and friends are now shadowed), and the
  QR was printed mid-frame, where agy's own redraw covered it. The QR now waits
  until the CLI's output settles.
- `swapacc <cli> l` could leave the terminal in raw mode (lines stair-stepped
  across the screen, seen over SSH): the parallel agy quota lookups opened the
  terminal directly. They now run detached from it, and swapacc restores the
  terminal mode afterwards.
- `swapacc` quota cards on narrow screens no longer misalign the stacked
  Gemini and Claude/GPT bars.
- `swapacc agy l` showed 100% for accounts whose weekly limit was mostly
  used. It now reads agy's own `/usage` and shows the weekly and 5-hour
  limits for Gemini and Claude/GPT.
- `scan net` no longer falls back to a hardcoded network.
- `ter wizard` and `ter perms` prompts now work in Zsh.
- `alm add` and `alm edit` now use `~/.config/ter/aliases.local.sh`, so aliases
  survive reinstalls.
- `optimize` and `app audit` no longer use the undefined `TER_REPO` variable.
- `TER_VERSION` now matches the manifest.

### Changed
- `bat` maps to Ubuntu's `batcat` on Native Terminal and plain Linux.
- `manifest.json` is the single command list for `welcome` and `ter help`.
- `welcome` now shows the login banner with live status and commands.
  `ter toggle banner` controls the login banner.
- `myip`, `mylan`, `mydata`, `mypub`, and `rsyn` are now TER core commands
  (`user/net_tools.sh`, `user/mynet.py`), with no third-party Python modules.
- **Package tiers**: `packages.txt` is now Tier 1 (every TER-made command ships
  in core, plus what those commands need and light starters from each bundle). `packages/*.txt` holds the `standard` default and the
  `ai`, `android`, `network`, `dev`, and `media-ml` bundles. Choose with the
  first-run menu (yes, no, yes to all, skip the rest, or choose packages one by
  one), `--choose`, `--with`, `--all`, or `--minimal`; choices are saved in
  `~/.config/ter/bundles.conf` and `packages-skip.conf`. TER never uninstalls
  packages.
- **Tmux autostart is now off by default**: core installs tmux and its config,
  and `ter tmux enable` turns autostart on. Existing tmux
  configs and `startup.conf` choices are preserved.
- `agy` is only auto-installed when the `ai` bundle is selected.
- The active theme name is stored in `~/.config/ter/prompt_colors.sh`, so
  `ter theme next`, `ter info`, and the dashboard work without tmux.
- **De-personalized**: names, SSH hosts, protected apps, and keyboard macros moved
  to per-device files (`profile.conf`, `termux.properties`). See `ter profile`.
- Personal aliases moved out of the defaults.
  `user/aliases.sh` now sources `~/.config/ter/aliases.local.sh` when present.

## [1.5] — 2026-08-22

### Added
- `agy-account` module (`user/agy-account.py`, `user/agy-account.sh`): multi-account manager and session rotator for Antigravity CLI (`agy`); integrated into `ter account`, `agy account`, `welcome` dashboard, and deployed to `~/.local/bin/agy-account`.
- `ter theme next` / `rotate` — cycles through palettes with wrap-around;
  menu gains `[R]` and five new themes: Nord Frost (j), Ocean Deep (k),
  Rose Quartz (l), Matrix Emerald (m), Sunset Ember (n). Theme definitions
  consolidated into a single registry used by CLI, menu, and rotation.
- Startup self-check: a one-line warning prints when core commands
  (`ter`/`apps`) are missing after module load.
- Version-controlled pre-commit hook (`hooks/pre-commit`); installer copies
  it into `.git/hooks/`.

### Changed
- **Theming retargeted at the native Termux prompt**: `ter theme` now also
  writes per-user prompt colors (`~/.config/ter/prompt_colors.sh`, survives
  reinstalls); the bash prompt honors them too (was hardcoded).
- **Tmux config is no longer tracked as themed state**: repo ships
  `tmux.conf.template` (default palette); `install.sh` seeds a per-user
  `~/.config/ter/tmux.conf` and links `~/.tmux.conf` to it, so theme choices
  never dirty the repo. Tmux itself remains optional/legacy — autostart off.
- `install.sh` upgrades stale-but-guarded loader blocks in rc files
  (old word-splitting bodies) to the current null-delimited loader; bare
  marker comments elsewhere in rc files are preserved.
- `smoke.sh` syntax-checks `extras/*.sh`.
- `make_motd.py` derives paths from its own location and uses `shutil.copy`.

### Docs
- Refreshed `AGENTS.md`, `CLAUDE.md`, `.context.md`, `DEVELOPMENT.md`;
  added roadmap to `DEVELOPMENT.md`.

## [1.4] — 2026-07-03

### Changed
- Rename `devopts` → `dvop` (shorter, matches muscle memory).
- `dvop off` now confirms before flipping — the toggle also kills the
  Wireless Debugging daemon, so the message spells out the phone-side
  recovery ladder. Skip prompt with `dvop off -y`.
- `adbcon` prints the recovery ladder (previously-paired vs fresh-pair)
  when the loopback channel is dead.
- `ter info` now shows ADB connection state and current `dvop` value so
  lockout risk is visible before you flip.
- `adbcon` gained three detectable-precondition checks driven by the
  dvop-experiments findings:
  - Separates `wlan*` (STA / client link) from `ap*`/`swlan*` (hotspot).
    If only AP is up, aborts early with the "join a real Wi-Fi network"
    hint instead of wasting a 15s scan against the fallback IP.
  - Warns when the user-supplied phone IP is outside our `/24`
    (guest-network client isolation, VLAN split, wrong SSID).
  - Treats `unauthorized` device state as a revoked pairing — skips
    remaining port probes and retry loop, bounces straight to
    fresh-pair mode.

### Docs
- `docs/dvop-experiment-findings.md` — full write-up of the
  `feature/dvop-experiments` investigation, now merged to main:
  why self-granting `WRITE_SECURE_SETTINGS` is blocked on OxygenOS 15
  (three walls), why post-reboot recovery needs a real Wi-Fi STA (the
  phone's own hotspot can't rescue itself — single-radio constraint),
  and why "fake Wi-Fi" workarounds (VPN, USB-tether, Wi-Fi Direct) all
  miss the `TRANSPORT_WIFI` gate in `AdbDebuggingManager`.
  Conclusion: keep `dvop` as-is; the 7-tap dance stays the only
  unrooted escape from a self-inflicted lockout.

## [1.3] — 2026-06-22

### Added
- `ter wizard` — interactive first-run setup: storage permission, git
  identity, SSH key generation, `gh auth login`, secrets scaffold.
- `secrets.template` — curated list of expected env-var names. `ter wizard`
  copies it to `~/.config/ter/secrets.env` (gitignored); `core/01-config.sh`
  auto-sources that file each shell.
- `ter doctor` now warns when secrets named in the template are unset in
  the environment.
- `extras/install-claude.sh` — installs Claude Code CLI via npm.
- `extras/install-gcloud.sh` — provisions Google Cloud CLI inside a
  proot-distro Debian rootfs and writes a thin `gcloud` wrapper on the
  Termux side.
- `devopts on|off|toggle|status` — flip Android Developer Options via ADB
  without a phone reboot. Hides `development_settings_enabled` from
  Play-Integrity / GPS-spoof / banking-app checks.

### Fixed
- `install.sh` creates `~/.bashrc` / `~/.zshrc` if missing so the loader is
  installed on a truly fresh Termux (previously skipped when rc absent).
- `install.sh` strips inline `#` comments from `packages.txt` before
  `pkg install` (was passing comment text as package names).

## [1.2] — 2026-06-22

### Added
- `ter doctor` — drift detector comparing `~/ter` vs `~/.shell.d`.
- `ter sync` — copy drifted runtime files back into the repo.
- `ter update` — `git pull --ff-only` followed by `install.sh`.
- `ter snapshot` — diagnostic dump (uname, termux-info, pkgs, storage perm)
  to `device.lock` (gitignored).
- `ter info` — one-screen "where am I" status.
- `ter theme` — interactive CLI switcher across five eye-preserving themes
  (Solarized, Midnight, Charcoal, Aubergine, Obsidian).
- `bootstrap.sh` — curl-bash entry point for a fresh Termux: installs git,
  clones the repo, runs `install.sh` and `smoke.sh`.
- `packages.txt` — curated minimum package list; `install.sh` runs
  `pkg install -y` against it on every deploy.
- `smoke.sh` — sources every module in bash + zsh and verifies key commands
  (`re cls scan adbcon optimize tabname apps ter`). Auto-wired as the
  pre-commit hook.
- Tab title pipeline encoding `cmd / where / folder #PID`, with environment
  detection (termux vs ssh:host) and a PID suffix for agent sessions
  (`claude`, `agy`, `ai`, `aichat`, `aider`).
- Double-height tmux status bar; amber-on-black active tab for high contrast.

### Changed
- `install.sh`: `apps/` directory is never wiped during redeploy; loader is
  installed into both `.bashrc` and `.zshrc` with a `TER_LOADED` re-entry
  guard; old unguarded loader blocks are upgraded in place.
- `~/.tmux.conf` is now a symlink to the repo copy so themes only need
  to be written in one place.
- `motd` is regenerated by `install.sh` (no longer tracked in git).
- `_ter_apply_theme` writes atomically (tempfile + mv) and escapes sed
  replacement metachars so `&` in theme names no longer corrupts the conf.
- Termux extra-keys: first key tap = DRAWER (side pane), swipe-up = KEYBOARD.
- Startup banner is guarded against re-source duplication.
- Tmux `allow-rename off` + `automatic-rename off` so external apps (e.g.
  Claude Code) cannot overwrite the title set by `tab_title.sh`.

### Removed
- Unused `welcome.hook` contract from app registry docs.

## [1.1] — earlier in 2026

See `DEVELOPMENT.md` for the v1.0 → v1.1 walkthrough (alias cleanup,
welcome-screen retirement, `optimize` compact mode).

## [1.0] — initial release
- Modular shell loader (`~/.shell.d/`), app registration system, `scan`,
  `adbcon`, `optimize`, custom keyboard layout, tmux-first workflow.
