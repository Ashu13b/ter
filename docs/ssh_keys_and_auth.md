# SSH Keys & Authentication Model

## Core Principle: Generation-Agnostic, Placement-Only

Where an SSH keypair is generated does **not** matter. `ssh-keygen` simply produces a mathematically linked pair:

- **Private key** (no `.pub` suffix) = **the key in your pocket** (client secret).
- **Public key** (`.pub` suffix) = **the door lock** (safe to share).

Only **where each half is placed** determines who can connect to whom:

| Role | What it holds | Where it lives |
|---|---|---|
| **Client** (initiates `ssh` / `git push`) | **Private key** | `~/.ssh/id_ed25519` (or `IdentityFile` in `~/.ssh/config`) |
| **Server** (accepts `ssh` / `git push`) | **Public key** (`.pub`) | `~/.ssh/authorized_keys` (or GitHub → Settings → SSH Keys) |

If two machines both hold the same private key and both have the matching `.pub` in `authorized_keys`, they can both connect to each other using that single pair — regardless of which machine originally ran `ssh-keygen`.

## Why One Keypair Per Device Is Still Preferred

- **Shared private key across devices:** If one device is lost or compromised, removing its `.pub` lock from the server **also locks out every other device** sharing that key, forcing you to regenerate and redistribute keys everywhere.
- **One keypair per device:** Each device generates its own pair (`ssh-keygen -t ed25519`) and adds its `.pub` to the target server's `authorized_keys`. If one device is lost, delete only its single `.pub` line on the server; all other devices keep working untouched.

## Typical Multi-Device Layout (Phone / NT / Cloud VM)

- Each machine keeps its own private key in `~/.ssh/` (`0700` dir, `0600` file).
- Target hosts (like a cloud VM) list each allowed device's `.pub` in `~/.ssh/authorized_keys` (`0600`).
- `~/.ssh/config` maps host aliases (`Host <alias>`) to `HostName`, `User`, `Port`, and `IdentityFile`.
- **Never** store private keys or `~/.ssh/` secrets on shared storage (like `/workspace/` or `/sdcard/`); transfer keys only over encrypted SSH or generate them locally per device.
