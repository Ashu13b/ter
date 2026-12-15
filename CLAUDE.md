# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

TER is a Termux shell environment (v1.5) that can be copied to any Android phone (Zsh primary / Bash fallback). It is a *configuration* repo, not an application. Edits in `~/ter/` are deployed by copying files into the runtime directory `~/.shell.d/`.

## Core workflow

- **Always edit in `~/ter/`** (this repo, the source of truth). Never edit `~/.shell.d/` directly — it is overwritten on every install.
- **Deploy after every change**: `bash ~/ter/install.sh`. The installer wipes and re-copies `core/`, `network/`, `user/`, `docs/` into `~/.shell.d/`, deploys `termux.properties` and `motd`, links the tmux config (autostart stays off until `ter tmux enable`), and appends the guarded SHELL.D loader block to both `~/.bashrc` and `~/.zshrc` if missing. `.zshrc` also sources `.bashrc`.
- **Run the smoke suite** after changes: `bash ~/ter/smoke.sh`. It checks syntax, isolated installs (under a temporary `HOME`), module loading in Bash and Zsh, and command-level regressions.
- **Test in a new terminal** after deploying, and run the command you changed.
- **Reload current shell**: `re` (alias).
- **Shell compatibility**: every `.sh` must work under both Bash and Zsh. Use `$CURRENT_SHELL` guards where behavior diverges.

## Loader contract

`install.sh` appends a loader to `.bashrc` that, in order, sources every `*.sh` (maxdepth 1, sorted) under `~/.shell.d/core/`, then `network/`, then `user/`. File ordering inside a directory is lexical — that is why files use numeric prefixes (`00-style.sh`, `01-config.sh`, `02-tmux.sh`). Anything dropped into these directories is auto-sourced; nothing imports anything explicitly.

Platform-specific modules live in `platform/<termux|nt|linux>/`. `install.sh` deploys the whole `platform/` tree, and `core/zz-platform.sh` (sorted last in core) sources only `platform/$TER_PLATFORM/*.sh`, so the rc loader block never changes. `TER_PLATFORM` comes from `core/00-platform.sh`; `TER_PLATFORM_DIR` overrides the base (smoke.sh sets it to the repo). Code that only makes sense on one platform belongs there, not behind guards in `core/` or `user/`. ADB tools stay in `user/`: they work from any platform that has `adb`.

## App registration system

Third-party projects register under `~/.shell.d/apps/<name>/` with a `manifest.json` (name, version, description, commands) plus any `*.sh` files (auto-sourced by `core/app-loader.sh`). `apps list` enumerates them. Two apps are registered today, and neither is deployed by this repo's installer: NEXUS (source in `~/nexus/app/`, deployed by `~/nexus/setup.sh`) and ASSISTANT (`a`, `assistant`).

## Key entry points

- `core/app-loader.sh` — scans `~/.shell.d/apps/` and defines the `apps` registry command.
- `core/theme.sh` + `core/theme_colors.sh` — prompt/theme. Theme switching is exposed via `ter theme` (see `user/ter_cmd.sh`); the active palette is stored in `~/.config/ter/prompt_colors.sh`, and the tmux config is updated too when one exists.
- `core/tmux_setup.sh` — tmux setup shared by `ter tmux enable` and `install.sh`. Core installs tmux and its config; autostart is off by default.
- `core/net_heal.sh` — the single DNS resolver + `/etc/hosts` healer (`_ter_heal_dns`), sourced by the loader, `install.sh`, and `extras/install-ai-agents.sh`. It only seeds `resolv.conf` when none exists and refreshes the pinned Google API hosts once they are older than `TER_NET_HEAL_TTL_DAYS` (default 7); `ter fix-dns` forces a refresh.
- `core/sug.sh` — loads the `sug` Zsh plugin (cached in `~/.cache/ter/sug.zsh`, regenerated when the binary is newer). `install.sh` downloads `sug` from the GitHub repo named by `TER_SUG_REPO` in `profile.conf` (skipped when another `sug` is on PATH, e.g. Native Terminal's), and seeds `~/.config/sug/config.toml` once.
- `core/shell_ux.sh` — workspace `CDPATH` (`cd <project>` from anywhere) and first-prompt loading of Zsh autosuggestions/syntax highlighting when the rc did not load them (adds the NEXUS strategy when available).
- `user/aliases.sh` — base aliases plus the custom `cd()` function that special-cases `cd ws` / `cd dl`. Personal shortcuts belong in the untracked `~/.config/ter/aliases.local.sh`, which it sources when present.
- `packages.txt` + `packages/*.txt` — Tier 1 (what TER-made commands need, plus light starters from each bundle; all TER commands ship in core), then the `standard` default and the `ai`, `android`, `network`, `dev`, and `media-ml` bundles. Select with the first-run menu, `install.sh --choose`, `--with`, `--all`, or `--minimal`; choices are saved in `~/.config/ter/bundles.conf` and `packages-skip.conf`. A new runtime dependency of core commands belongs in `packages.txt`.
- `user/optimize.py` + `user/optimize.sh` — background stability engine. `user/z-run.sh` runs the compact one-line status on every interactive startup.
- `user/adb_utils.sh` + `user/adb-audit.py` + `user/adb-manage.py` + `user/adb_common.py` — ADB-over-WiFi tooling. `adb_common.py` is the shared Python helper for the two CLIs.
- `user/tab_title.sh` — `tabname` function; when inside tmux it calls `tmux rename-window` directly (not escape sequences) to avoid races.
- `user/swapacc.py` + `user/swapacc.sh` — Plugin-based multi-CLI account switcher and rotator (`swapacc`, `ter account`).
- `user/airlink.py` + `user/airlink.sh` — Cross-device auth bridge, mobile gateway, callback replay, and URL toolkit (`airlink`, `qr`, `url-heal`, `auth-code`).
- `network/scan.sh` (`scan net`, `scan sniff`) and `network/adb_connect.sh` (`adbcon`).
- `user/net_tools.sh` + `user/mynet.py` — `myip`, `mylan`, `mydata`, `mypub`, and `rsyn`.
- `make_motd.py` — regenerates the `motd` banner file.

## Files outside this repo that this repo writes to

| Path | Written by |
|---|---|
| `~/.shell.d/{core,network,user,docs}/` | `install.sh` (rm -rf then cp) |
| `~/.local/bin/swapacc` | `install.sh` |
| `~/.local/bin/{airlink,qr,url-heal,auth-code}` | `install.sh` |
| `~/.local/bin/sug` | `install.sh` (only when `profile.conf` sets `TER_SUG_REPO`) |
| `~/.config/sug/config.toml` | `install.sh` (seeded once, when missing) |
| `~/.cache/ter/sug.zsh` | `core/sug.sh` |
| `~/.termux/termux.properties` | `install.sh` |
| `~/.termux/colors.properties` | `install.sh` (only when missing: `~/.config/ter/` copy, else repo default) |
| `~/.termux/font.ttf` | `install.sh` (only when missing, from `~/.config/ter/font.ttf`) |
| `~/.termux/shell` | `install.sh` (set to Zsh only when no shell is chosen) |
| `~/.oh-my-zsh/` + autosuggestions, syntax-highlighting | `install.sh` (cloned only when missing) |
| `~/.tmux.conf` (symlink, only when tmux is set up) | `install.sh`, `ter tmux enable` |
| `~/.config/ter/tmux.conf` (only when tmux is set up) | `install.sh --tmux` or `ter tmux enable` (seeded once), `ter theme` |
| `/data/data/com.termux/files/usr/etc/motd` | `install.sh` (only if writable) |
| `$PREFIX/etc/resolv.conf` | `core/net_heal.sh` (only when no nameserver is configured) |
| `$PREFIX/etc/hosts` | `core/net_heal.sh` (managed `TER net-heal` block, refreshed on TTL) |
| `~/.bashrc`, `~/.zshrc` | `install.sh` (appends guarded loader once per file) |
| `~/.zshrc` (Zsh setup block) | `install.sh` (added above the loader only when the file holds nothing else; `--skip-pkg` or `TER_SKIP_OMZ=1` skips the Oh My Zsh download) |

## Conventions worth knowing

- Never hardcode personal values. Names, SSH hosts, and extra protected apps belong in the untracked `~/.config/ter/profile.conf`; a personal keyboard belongs in `~/.config/ter/termux.properties`. This repo is public.
- `manifest.json` is the single command list, rendered by `welcome` and `ter help`. `smoke.sh` fails when a new command is not listed there. The voice assistant runs `<command> -h` for every entry when refreshing its registry, so listed commands must handle `-h` without side effects.
- No build step or linter. "Correct" = `smoke.sh` passes, the code sources cleanly in a fresh Bash and Zsh shell, and the documented command works.
- Python utilities (`optimize.py`, `adb-*.py`, `make_motd.py`) are invoked from shell wrappers, usually through `_ter_py` in `core/01-config.sh`; they target the system `python3` available in Termux.
- When tmux is set up, `~/.tmux.conf` is a symlink to the per-user `~/.config/ter/tmux.conf`. Editing `tmux.conf.template` only affects newly seeded installs and does not change an existing live config; `ter theme` rewrites the symlink's target.
- See `CHANGELOG.md` for version history and `docs/cli_manual.md` for the full user-facing command reference.
