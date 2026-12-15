#!/usr/bin/env python3
"""
swapacc: Plugin-based multi-CLI account & session switcher.

Built-in CLI plugins: agy, codex, claude, opencode.
Custom CLI plugins: drop JSON definitions into ~/.config/ter/account-plugins/*.json.
"""

import base64
import concurrent.futures
import contextlib
import datetime
import hashlib
import json
import mmap
import os
import re
import shutil
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tomllib
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

PLUGINS_USER_DIR = Path(
    os.environ.get("SWAPACC_PLUGINS_DIR", Path.home() / ".config" / "ter" / "account-plugins")
)
PLUGINS_REPO_DIR = Path(__file__).resolve().parent / "account-plugins"


BUILTIN_PLUGINS = {
    "agy": {
        "name": "agy",
        "display_name": "Antigravity CLI",
        "base_dir": "~/.gemini/antigravity-cli",
        "env_dir_var": "AGY_DIR",
        "token_file": "antigravity-oauth-token",
        "accounts_dir": "accounts",
        "email_paths": ["id_token_email", "email", "token.email"],
        "jwt_paths": ["id_token"],
        "method_path": "auth_method",
        "refresh_path": "token.refresh_token",
        "expiry_path": "token.expiry",
        "expiry_unit": "iso",
        "process_patterns": ["agy", "agy.va39"],
        "quota": {"kind": "agy", "client_binaries": ["$HOME/.local/bin/agy", "$PREFIX/bin/agy.va39"], "prefer_group": "Gemini"},
    },
    "codex": {
        "name": "codex",
        "display_name": "OpenAI Codex CLI",
        "base_dir": "~/.codex",
        "env_dir_var": "CODEX_HOME",
        "token_file": "auth.json",
        "accounts_dir": "accounts",
        "email_paths": ["email"],
        "jwt_paths": ["tokens.id_token"],
        "method_path": "auth_mode",
        "refresh_path": "tokens.refresh_token",
        "expiry_path": "last_refresh",
        "expiry_unit": "iso",
        "process_patterns": ["codex"],
        "quota": {"kind": "codex"},
    },
    "claude": {
        "name": "claude",
        "display_name": "Claude Code",
        "base_dir": "~/.claude",
        "env_dir_var": "CLAUDE_DIR",
        "token_file": ".credentials.json",
        "accounts_dir": "accounts",
        "email_paths": ["oauthAccount.emailAddress"],
        "jwt_paths": [],
        "method_path": "claudeAiOauth.subscriptionType",
        "refresh_path": "claudeAiOauth.refreshToken",
        "expiry_path": "claudeAiOauth.expiresAt",
        "expiry_unit": "epoch_ms",
        "companion_json": {
            "path": "~/.claude.json",
            "env_var": "CLAUDE_CONFIG_FILE",
            "snapshot_file": "account.json",
            "keys": ["oauthAccount", "userID"],
        },
        "process_patterns": ["claude"],
        "quota": {"kind": "claude"},
    },
    "opencode": {
        "name": "opencode",
        "display_name": "OpenCode",
        "base_dir": "~/.local/share/opencode",
        "env_dir_var": "OPENCODE_DATA_DIR",
        "token_file": "auth.json",
        "accounts_dir": "accounts",
        "email_paths": ["email"],
        "jwt_paths": [],
        "method_path": "type",
        "refresh_path": "",
        "expiry_path": "",
        "expiry_unit": "iso",
        "provider_keys_fallback": True,
        "process_patterns": ["opencode"],
    },
    "clasp": {
        "name": "clasp",
        "display_name": "Google Clasp",
        "base_dir": "~",
        "token_file": ".clasprc.json",
        "accounts_dir": ".config/ter/clasp-accounts",
        "email_paths": [],
        "jwt_paths": ["tokens.default.id_token"],
        "method_path": "tokens.default.type",
        "refresh_path": "tokens.default.refresh_token",
        "expiry_path": "tokens.default.expiry_date",
        "expiry_unit": "epoch_ms",
        "process_patterns": ["clasp"],
    },
    "gh": {
        "name": "gh",
        "display_name": "GitHub CLI",
        "kind": "gh",
        "base_dir": "~/.config/gh",
        "token_file": "hosts.yml",
        "accounts_dir": "accounts",
        "email_paths": [],
        "jwt_paths": [],
        "process_patterns": ["gh"],
    },
    "kaggle": {
        "name": "kaggle",
        "display_name": "Kaggle CLI",
        "base_dir": "~/.kaggle",
        "token_file": "kaggle.json",
        "accounts_dir": "accounts",
        "email_paths": ["username"],
        "jwt_paths": [],
        "process_patterns": ["kaggle"],
    },
    "supabase": {
        "name": "supabase",
        "display_name": "Supabase CLI",
        "token_format": "raw",
        "base_dir": "~/.supabase",
        "token_file": "access-token",
        "accounts_dir": "accounts",
        "email_paths": ["label"],
        "jwt_paths": [],
        "process_patterns": ["supabase"],
    },
    "wrangler": {
        "name": "wrangler",
        "display_name": "Cloudflare Wrangler",
        "token_format": "toml",
        "base_dir": "~/.config/.wrangler/config",
        "token_file": "default.toml",
        "accounts_dir": "accounts",
        "email_paths": ["label"],
        "jwt_paths": [],
        "refresh_path": "refresh_token",
        "expiry_path": "expiration_time",
        "expiry_unit": "iso",
        "process_patterns": ["wrangler"],
    },
}


def ensure_private_dir(path: Path, mode: int = 0o700):
    """Create directory if needed and enforce owner-only permissions."""
    path.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path, mode)
    except OSError:
        pass


def atomic_write_bytes(dst: Path, content: bytes, mode: int = 0o600):
    """Atomically write bytes to dst using a private temp file."""
    dst = dst.resolve()
    ensure_private_dir(dst.parent, 0o700)
    temp_dst = dst.parent / f".tmp_{dst.name}_{os.getpid()}"
    try:
        fd = os.open(temp_dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "wb") as out_f:
            out_f.write(content)
            out_f.flush()
            try:
                os.fsync(out_f.fileno())
            except OSError:
                pass
        os.replace(temp_dst, dst)
    finally:
        if temp_dst.exists():
            try:
                temp_dst.unlink()
            except OSError:
                pass


def atomic_copy(src: Path, dst: Path, mode: int = 0o600):
    """Safely copy a file using a private temporary file in destination dir and atomic rename."""
    dst = dst.resolve()
    ensure_private_dir(dst.parent, 0o700)
    temp_dst = dst.parent / f".tmp_{dst.name}_{os.getpid()}"
    try:
        fd = os.open(temp_dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "wb") as out_f, open(src, "rb") as in_f:
            shutil.copyfileobj(in_f, out_f)
            out_f.flush()
            try:
                os.fsync(out_f.fileno())
            except OSError:
                pass
        try:
            st = os.stat(src)
            os.utime(temp_dst, ns=(st.st_atime_ns, st.st_mtime_ns))
        except OSError:
            pass
        os.replace(temp_dst, dst)
    finally:
        if temp_dst.exists():
            try:
                temp_dst.unlink()
            except OSError:
                pass


def is_valid_alias(name: str) -> bool:
    """Ensure account alias is safe, non-option, and cannot traverse directories."""
    return bool(name and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_\-]*", name))


def is_valid_plugin_name(name: str) -> bool:
    return bool(name and re.fullmatch(r"[a-z0-9][a-z0-9_\-]*", name))


def expand_path(raw: str) -> Path:
    return Path(os.path.expanduser(raw))


def to_remote_path(local_path: Path) -> str:
    """Convert a local Path under $HOME to a portable ~/... remote path."""
    home = Path.home().resolve()
    try:
        rel = local_path.resolve().relative_to(home)
        return f"~/{rel.as_posix()}"
    except ValueError:
        return str(local_path)


def get_nested(data, dotted: str):
    """Read a dotted key path from nested dicts without raising."""
    if not dotted or not isinstance(data, dict):
        return None
    cur = data
    for part in dotted.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return None
        cur = cur[part]
    return cur


def decode_jwt_payload(token_str: str):
    if not isinstance(token_str, str) or "." not in token_str:
        return None
    try:
        parts = token_str.split(".")
        if len(parts) < 2:
            return None
        payload_b64 = parts[1]
        payload_b64 += "=" * (-len(payload_b64) % 4)
        payload = json.loads(base64.urlsafe_b64decode(payload_b64))
        return payload if isinstance(payload, dict) else None
    except Exception:
        return None


def format_expiry(raw_expiry, unit: str = "iso") -> str:
    if raw_expiry is None or raw_expiry == "":
        return "unknown"
    if unit == "epoch_ms" and isinstance(raw_expiry, (int, float)):
        try:
            dt = datetime.datetime.fromtimestamp(raw_expiry / 1000.0, tz=datetime.timezone.utc)
            return dt.strftime("%Y-%m-%dT%H:%M:%SZ")
        except (OSError, OverflowError, ValueError):
            return str(raw_expiry)
    if unit == "epoch_s" and isinstance(raw_expiry, (int, float)):
        try:
            dt = datetime.datetime.fromtimestamp(raw_expiry, tz=datetime.timezone.utc)
            return dt.strftime("%Y-%m-%dT%H:%M:%SZ")
        except (OSError, OverflowError, ValueError):
            return str(raw_expiry)
    return str(raw_expiry)


def normalize_label(label: str) -> str:
    if not isinstance(label, str):
        return ""
    cleaned = label.strip()
    if not cleaned or cleaned.lower() == "unknown":
        return ""
    return cleaned.lower()


def load_plugins() -> dict:
    """Load built-in plugins plus drop-in JSON plugins from repo and ~/.config/ter/account-plugins/."""
    plugins = {k: dict(v) for k, v in BUILTIN_PLUGINS.items()}
    for plugin_dir in (PLUGINS_REPO_DIR, PLUGINS_USER_DIR):
        if not plugin_dir.is_dir():
            continue
        for pfile in sorted(plugin_dir.glob("*.json")):
            try:
                spec = json.loads(pfile.read_text(encoding="utf-8"))
                if not isinstance(spec, dict):
                    continue
                name = str(spec.get("name") or pfile.stem).strip().lower()
                if not is_valid_plugin_name(name):
                    continue
                if not spec.get("base_dir") or not spec.get("token_file"):
                    continue
                spec = dict(spec)
                spec["name"] = name
                spec.setdefault("display_name", name)
                spec.setdefault("accounts_dir", "accounts")
                spec.setdefault("email_paths", ["email"])
                spec.setdefault("jwt_paths", [])
                spec.setdefault("expiry_unit", "iso")
                spec["custom_source"] = str(pfile)
                plugins[name] = spec
            except Exception:
                continue
    return plugins


def plugin_paths(spec: dict):
    """Resolve base_dir, active token_file, accounts_dir, and companion config paths."""
    env_var = spec.get("env_dir_var")
    raw_base = os.environ.get(env_var) if env_var else None
    base_dir = expand_path(raw_base or spec["base_dir"])
    token_file = base_dir / spec["token_file"]
    accounts_dir = base_dir / spec.get("accounts_dir", "accounts")
    companion = spec.get("companion_json")
    companion_path = None
    if isinstance(companion, dict) and companion.get("path"):
        c_env = companion.get("env_var")
        raw_c = os.environ.get(c_env) if c_env else None
        companion_path = expand_path(raw_c or companion["path"])
    return base_dir, token_file, accounts_dir, companion_path


def extract_identity(spec: dict, primary_data: dict, companion_data: dict | None = None):
    """Extract display label, unique identity_key, method, expiry, and refresh status."""
    merged = dict(primary_data)
    if isinstance(companion_data, dict):
        for k, v in companion_data.items():
            merged.setdefault(k, v)

    email = ""
    for path in spec.get("email_paths", []):
        val = get_nested(merged, path)
        if isinstance(val, str) and val.strip():
            email = val.strip()
            break

    if not email:
        for jpath in spec.get("jwt_paths", []):
            payload = decode_jwt_payload(get_nested(merged, jpath))
            if payload:
                val = payload.get("email") or payload.get("preferred_username") or payload.get("sub")
                if isinstance(val, str) and val.strip():
                    email = val.strip()
                    break

    # Fingerprint fallback ensures non-email providers (e.g. opencode API keys) remain uniquely identifiable.
    fp_payload = json.dumps({"primary": primary_data, "companion": companion_data or {}}, sort_keys=True)
    fp = hashlib.sha256(fp_payload.encode("utf-8")).hexdigest()[:12]

    label = email
    if not label and spec.get("provider_keys_fallback"):
        keys = sorted(str(k) for k in primary_data.keys())
        label = ", ".join(keys) if keys else "empty"
    if not label:
        label = "unknown"

    norm_email = normalize_label(email)
    identity_key = f"email:{norm_email}" if norm_email else f"fp:{fp}"

    method_val = get_nested(merged, spec.get("method_path", ""))
    method = str(method_val) if method_val else spec.get("default_method", "default")

    refresh_val = get_nested(merged, spec.get("refresh_path", ""))
    has_refresh = bool(refresh_val)

    raw_expiry = get_nested(merged, spec.get("expiry_path", ""))
    expiry = format_expiry(raw_expiry, spec.get("expiry_unit", "iso"))

    return {
        "label": label,
        "email": email or label,
        "identity_key": identity_key,
        "auth_method": method,
        "expiry": expiry,
        "has_refresh": has_refresh,
    }


def read_profile_info(spec: dict, token_path: Path, companion_snapshot_or_live: Path | None = None, is_live_companion: bool = False):
    if not token_path.is_file():
        return None
    try:
        fmt = spec.get("token_format", "json")
        if fmt == "toml":
            with open(token_path, "rb") as fh:
                primary_data = tomllib.load(fh)
            tok = str(primary_data.get("oauth_token") or "")
            if tok and "label" not in primary_data:
                primary_data["label"] = f"{tok[:6]}…{tok[-4:]}" if len(tok) >= 12 else "oauth"
        elif fmt == "raw":
            raw_tok = token_path.read_text(encoding="utf-8").strip()
            masked = f"{raw_tok[:6]}…{raw_tok[-4:]}" if len(raw_tok) >= 12 else "token"
            primary_data = {"token": raw_tok, "label": masked}
        else:
            primary_data = json.loads(token_path.read_text(encoding="utf-8"))
        if not isinstance(primary_data, dict):
            return {"error": "Token data must be an object"}
        companion_data = None
        companion_spec = spec.get("companion_json")
        if isinstance(companion_spec, dict) and companion_snapshot_or_live and companion_snapshot_or_live.is_file():
            try:
                raw_comp = json.loads(companion_snapshot_or_live.read_text(encoding="utf-8"))
                if isinstance(raw_comp, dict):
                    if is_live_companion:
                        keys = companion_spec.get("keys", [])
                        companion_data = {k: raw_comp[k] for k in keys if k in raw_comp}
                    else:
                        companion_data = raw_comp
            except Exception:
                companion_data = None
        return extract_identity(spec, primary_data, companion_data)
    except Exception as e:
        return {"error": str(e)}


def _gh_accounts() -> tuple[str | None, list[str]]:
    """Return (active_user, all_users) from `gh auth status`."""
    if not shutil.which("gh"):
        return None, []
    try:
        res = subprocess.run(["gh", "auth", "status"], capture_output=True, text=True, timeout=5)
        out = (res.stdout or "") + "\n" + (res.stderr or "")
    except Exception:
        return None, []
    users: list[str] = []
    active: str | None = None
    current_user: str | None = None
    for line in out.splitlines():
        m = re.search(r"Logged in to [^\s]+ account ([^\s(]+)", line)
        if m:
            current_user = m.group(1)
            if current_user not in users:
                users.append(current_user)
            continue
        if current_user and "Active account:" in line:
            if "true" in line.lower():
                active = current_user
            current_user = None
    if active is None and len(users) == 1:
        active = users[0]
    return active, users


def get_active_info(spec: dict):
    if spec.get("kind") == "gh":
        active, _ = _gh_accounts()
        if not active:
            return None
        return {"label": active, "identity_key": active, "method": "gh", "is_expired": False}
    _, token_file, _, companion_path = plugin_paths(spec)
    return read_profile_info(spec, token_file, companion_path, is_live_companion=True)


def list_saved_accounts(spec: dict):
    if spec.get("kind") == "gh":
        _, users = _gh_accounts()
        return [(u, {"label": u, "identity_key": u, "method": "gh", "is_expired": False}) for u in users]
    _, _, accounts_dir, _ = plugin_paths(spec)
    ensure_private_dir(accounts_dir, 0o700)
    token_name = Path(spec["token_file"]).name
    companion_spec = spec.get("companion_json")
    snap_name = companion_spec.get("snapshot_file", "account.json") if isinstance(companion_spec, dict) else None

    accounts = []
    for entry in sorted(accounts_dir.iterdir()):
        if entry.is_dir():
            tfile = entry / token_name
            if tfile.is_file():
                snap_file = (entry / snap_name) if snap_name else None
                info = read_profile_info(spec, tfile, snap_file, is_live_companion=False)
                accounts.append((entry.name, info))
    return accounts


def find_aliases_by_identity(spec: dict, identity_key: str):
    if not identity_key:
        return []
    matches = []
    for name, info in list_saved_accounts(spec):
        if info and "error" not in info and info.get("identity_key") == identity_key:
            matches.append(name)
    return matches


def get_default_alias(label: str) -> str:
    if not label or label == "unknown":
        return "ac"
    prefix = label.split("@")[0].split(",")[0].strip().lower()
    clean = "".join(c for c in prefix if c.isalnum())
    if len(clean) >= 2:
        return clean[:2]
    return clean or "ac"


def pick_unique_default_alias(spec: dict, label: str) -> str:
    _, _, accounts_dir, _ = plugin_paths(spec)
    base = get_default_alias(label)
    candidates = [base]
    if label and label != "unknown":
        prefix = label.split("@")[0].split(",")[0].strip().lower()
        clean = "".join(c for c in prefix if c.isalnum())
        for length in range(3, len(clean) + 1):
            candidates.append(clean[:length])

    for cand in candidates:
        if is_valid_alias(cand) and not (accounts_dir / cand).exists():
            return cand

    idx = 2
    while True:
        cand = f"{base}{idx}"
        if is_valid_alias(cand) and not (accounts_dir / cand).exists():
            return cand
        idx += 1


def write_profile_snapshot(spec: dict, dest_dir: Path):
    _, token_file, _, companion_path = plugin_paths(spec)
    token_name = Path(spec["token_file"]).name
    ensure_private_dir(dest_dir, 0o700)
    atomic_copy(token_file, dest_dir / token_name, mode=0o600)

    companion_spec = spec.get("companion_json")
    if isinstance(companion_spec, dict) and companion_path and companion_path.is_file():
        try:
            raw = json.loads(companion_path.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                snap = {k: raw[k] for k in companion_spec.get("keys", []) if k in raw}
                snap_file = dest_dir / companion_spec.get("snapshot_file", "account.json")
                atomic_write_bytes(snap_file, (json.dumps(snap, indent=2) + "\n").encode("utf-8"), mode=0o600)
        except Exception:
            pass


def restore_profile_snapshot(spec: dict, src_dir: Path):
    _, token_file, _, companion_path = plugin_paths(spec)
    token_name = Path(spec["token_file"]).name
    atomic_copy(src_dir / token_name, token_file, mode=0o600)

    companion_spec = spec.get("companion_json")
    if isinstance(companion_spec, dict) and companion_path:
        snap_file = src_dir / companion_spec.get("snapshot_file", "account.json")
        if snap_file.is_file():
            try:
                snap = json.loads(snap_file.read_text(encoding="utf-8"))
                if isinstance(snap, dict):
                    live = {}
                    if companion_path.is_file():
                        try:
                            parsed = json.loads(companion_path.read_text(encoding="utf-8"))
                            if isinstance(parsed, dict):
                                live = parsed
                        except Exception:
                            live = {}
                    for k in companion_spec.get("keys", []):
                        if k in snap:
                            live[k] = snap[k]
                        else:
                            live.pop(k, None)
                    atomic_write_bytes(
                        companion_path,
                        (json.dumps(live, indent=2) + "\n").encode("utf-8"),
                        mode=0o600,
                    )
            except Exception:
                pass


def save_current(spec: dict, name=None) -> bool:
    _, token_file, accounts_dir, _ = plugin_paths(spec)
    cli = spec["name"]
    if not token_file.is_file():
        print(f"❌ No active auth file found for '{cli}' ({token_file}).")
        return False

    info = get_active_info(spec)
    if not info or "error" in info:
        print(f"❌ Invalid active token for '{cli}': {info}")
        return False

    active_label = info.get("label", "unknown")
    identity_key = info.get("identity_key", "")
    ensure_private_dir(accounts_dir, 0o700)
    accounts_dir_resolved = accounts_dir.resolve()
    existing_for_id = find_aliases_by_identity(spec, identity_key)
    token_name = Path(spec["token_file"]).name

    if name is not None:
        if not is_valid_alias(name):
            print(f"❌ Invalid account alias '{name}'. Start with alphanumeric/underscore and use only [A-Za-z0-9_-].")
            return False

        dest_dir = (accounts_dir / name).resolve()
        if dest_dir.parent != accounts_dir_resolved:
            print(f"❌ Security violation: account path outside {accounts_dir}")
            return False

        dest_token = dest_dir / token_name
        if dest_token.exists():
            companion_spec = spec.get("companion_json")
            snap_file = (dest_dir / companion_spec.get("snapshot_file", "account.json")) if isinstance(companion_spec, dict) else None
            existing_info = read_profile_info(spec, dest_token, snap_file, is_live_companion=False)
            existing_id = existing_info.get("identity_key") if existing_info and "error" not in existing_info else None
            existing_label = existing_info.get("label") if existing_info and "error" not in existing_info else None
            if existing_id and existing_id == identity_key:
                write_profile_snapshot(spec, dest_dir)
                print(f"✅ [{cli}] Updated saved account '{name}' ({active_label}) at {dest_dir}")
                return True
            owner_desc = existing_label or "an unreadable/different account"
            print(f"❌ [{cli}] Refusing to overwrite '{name}' (currently holds {owner_desc}).")
            print(f"   Saved accounts can only be removed with: swapacc {cli} rm {name}")
            return False

        if existing_for_id:
            print(f"❌ [{cli}] Account '{active_label}' is already saved under alias '{existing_for_id[0]}'.")
            print(f"   Run 'swapacc {cli} save {existing_for_id[0]}' to refresh it, or 'swapacc {cli} rm {existing_for_id[0]}' first.")
            return False

        write_profile_snapshot(spec, dest_dir)
        print(f"✅ [{cli}] Saved account '{name}' ({active_label}) to {dest_dir}")
        return True

    # Bare save: refresh existing alias(es) if already saved, else pick non-colliding alias.
    if existing_for_id:
        for alias in existing_for_id:
            if is_valid_alias(alias):
                dest_dir = (accounts_dir / alias).resolve()
                if dest_dir.parent == accounts_dir_resolved:
                    write_profile_snapshot(spec, dest_dir)
        print(f"✅ [{cli}] Updated saved account '{existing_for_id[0]}' ({active_label})")
        return True

    account_name = pick_unique_default_alias(spec, active_label)
    dest_dir = (accounts_dir / account_name).resolve()
    if dest_dir.parent != accounts_dir_resolved:
        print(f"❌ Security violation: account path outside {accounts_dir}")
        return False

    write_profile_snapshot(spec, dest_dir)
    print(f"✅ [{cli}] Saved account '{account_name}' ({active_label}) to {dest_dir}")
    return True


def save_active_back_to_profile(spec: dict):
    """Saves the current active token back to matching saved profile(s) so refreshes aren't lost."""
    _, token_file, accounts_dir, _ = plugin_paths(spec)
    if not token_file.is_file():
        return
    active_info = get_active_info(spec)
    if not active_info or "error" in active_info:
        return
    identity_key = active_info.get("identity_key")
    if not identity_key:
        return
    accounts_dir_resolved = accounts_dir.resolve()
    for alias in find_aliases_by_identity(spec, identity_key):
        if is_valid_alias(alias):
            dest_dir = (accounts_dir / alias).resolve()
            if dest_dir.parent == accounts_dir_resolved:
                write_profile_snapshot(spec, dest_dir)


def warn_running_processes(spec: dict):
    patterns = spec.get("process_patterns") or []
    if not patterns:
        return
    total = 0
    my_pid = str(os.getpid())
    for pat in patterns:
        try:
            res = subprocess.run(["pgrep", "-f", pat], capture_output=True, text=True, timeout=2)
            if res.returncode == 0:
                pids = [p for p in res.stdout.splitlines() if p.strip() and p.strip() != my_pid]
                total += len(pids)
        except Exception:
            pass
    if total > 0:
        print(f"ℹ️  Note: {total} running '{spec['name']}' process(es) detected — restart them to pick up the switched account.")


def switch_to(spec: dict, target_name: str) -> bool:
    cli = spec["name"]
    if not target_name or not target_name.strip():
        print("❌ Please specify an account alias or email.")
        return False

    if spec.get("kind") == "gh":
        if not shutil.which("gh"):
            print("❌ 'gh' CLI is not installed.")
            return False
        res = subprocess.run(["gh", "auth", "switch", "-u", target_name.strip()])
        if res.returncode == 0:
            print(f"✅ Switched {cli} to '{target_name.strip()}'.")
            return True
        return False

    _, _, accounts_dir, _ = plugin_paths(spec)
    accounts_dir_resolved = accounts_dir.resolve()
    token_name = Path(spec["token_file"]).name
    target_dir = None

    if is_valid_alias(target_name):
        candidate = (accounts_dir / target_name).resolve()
        if candidate.parent == accounts_dir_resolved and (candidate / token_name).is_file():
            target_dir = candidate

    if not target_dir:
        saved = list_saved_accounts(spec)
        target_norm = normalize_label(target_name)
        exact_matches = [
            name for name, info in saved
            if info and "error" not in info and target_norm and normalize_label(info.get("label", "")) == target_norm
        ]
        matched = None
        if len(exact_matches) == 1:
            matched = exact_matches[0]
        elif len(exact_matches) > 1:
            print(f"❌ [{cli}] Multiple profiles share '{target_name}': {', '.join(exact_matches)}. Specify an alias.")
            return False
        else:
            prefix_matches = [
                name for name, info in saved
                if info and "error" not in info and target_norm and normalize_label(info.get("label", "")).startswith(target_norm)
            ]
            if len(prefix_matches) == 1:
                matched = prefix_matches[0]
            elif len(prefix_matches) > 1:
                print(f"❌ [{cli}] Ambiguous prefix '{target_name}' matches: {', '.join(prefix_matches)}. Specify an alias.")
                return False

        if matched and is_valid_alias(matched):
            candidate = (accounts_dir / matched).resolve()
            if candidate.parent == accounts_dir_resolved and (candidate / token_name).is_file():
                target_dir = candidate
                target_name = matched

    if not target_dir or not (target_dir / token_name).is_file():
        print(f"❌ [{cli}] Account '{target_name}' not found in {accounts_dir}")
        return False

    save_active_back_to_profile(spec)
    restore_profile_snapshot(spec, target_dir)
    info = get_active_info(spec)
    label = info.get("label", "unknown") if info else "unknown"
    print(f"🔄 [{cli}] Switched to account '{target_name}' ({label})")
    warn_running_processes(spec)
    return True


def rotate(spec: dict, group_arg=None, force: bool = False, mode: str = "next") -> bool:
    cli = spec["name"]
    accounts = list_saved_accounts(spec)
    if not accounts:
        print(f"❌ [{cli}] No saved accounts found to rotate through.")
        return False
    if len(accounts) == 1:
        print(f"ℹ️ [{cli}] Only 1 account saved ('{accounts[0][0]}'). Add more accounts to rotate.")
        return True

    active = get_active_info(spec)
    active_id = active.get("identity_key") if active and "error" not in active else None

    current_idx = -1
    if active_id:
        for i, (_, info) in enumerate(accounts):
            if info and "error" not in info and info.get("identity_key") == active_id:
                current_idx = i
                break

    order = []
    for offset in range(1, len(accounts) + 1):
        cand_idx = (current_idx + offset) % len(accounts)
        cand_info = accounts[cand_idx][1]
        if not (cand_info and "error" not in cand_info and cand_info.get("identity_key") == active_id):
            order.append(cand_idx)
    if not order:
        print(f"ℹ️ [{cli}] No other saved account to rotate to.")
        return True

    prefer = rotation_group(spec, group_arg)
    if mode == "best":
        next_idx = pick_best_target(spec, accounts, order, prefer, force=force)
    else:
        next_idx = pick_rotation_target(spec, accounts, order, prefer, force=force)
    if next_idx is None:
        return False
    next_name, _ = accounts[next_idx]
    origin = f"#{current_idx + 1}" if current_idx >= 0 else "unsaved account"
    verb = "Best" if mode == "best" else "Rotating"
    print(f"[{cli}] {verb} from {origin} to #{next_idx + 1} of {len(accounts)} accounts...")
    return switch_to(spec, next_name)


def rotation_group(spec: dict, group_arg=None):
    """Quota group rotation should land on first: 'swapacc agy n claude' > $SWAPACC_ROTATE_GROUP > plugin default.

    'any' (or no default) means any group with quota will do. Names match by prefix, case-insensitively.
    """
    raw = (group_arg or os.environ.get("SWAPACC_ROTATE_GROUP") or (spec.get("quota") or {}).get("prefer_group") or "").strip()
    if not raw or raw.lower() in ("any", "all"):
        return None
    known = list(AGY_QUOTA_GROUPS.values()) if (spec.get("quota") or {}).get("kind") == "agy" else []
    return next((g for g in known if g.lower().startswith(raw.lower())), raw)


ROTATE_MIN_LEFT = 1.0  # below 1% a limit is used up for rotation: a sliver is gone after a request or two


def empty_until(windows: list, group=None):
    """Earliest future reset among the used-up windows (of one group), or None."""
    resets = [w["resets_at"] for w in windows if w["remaining"] < ROTATE_MIN_LEFT and w.get("resets_at")
              and (group is None or split_window(w["name"])[0] == group)]
    return min(resets) if resets and min(resets) > time.time() else None


def pick_rotation_target(spec: dict, accounts: list, order: list, prefer=None, force: bool = False):
    """First account in round-robin order whose 5h limit (and 7d) still has quota, in the preferred group if set.

    Accounts the cache shows as empty (in that group) until a future reset are skipped without a lookup;
    the rest are checked live one by one, so rotation usually costs a single lookup. With a preferred group
    (agy: Gemini), an account that only has quota in another group is used when no account has the
    preferred one. Accounts that cannot be checked (stale token, offline) are used last.
    """
    cli = spec["name"]
    if os.environ.get("SWAPACC_NO_QUOTA") == "1" or not QUOTA_FETCHERS.get((spec.get("quota") or {}).get("kind")):
        return order[0]
    _, _, accounts_dir, _ = plugin_paths(spec)
    token_name = Path(spec["token_file"]).name
    cache = load_json_file(QUOTA_CACHE)
    now = time.time()
    want = f"{prefer} quota" if prefer else "quota"
    unchecked, fallback, soonest = [], None, None
    for idx in order:
        name, info = accounts[idx]
        if not info or "error" in info:
            continue
        key = info["identity_key"]
        entry = cache.get(quota_cache_key(spec, key))
        if not force and isinstance(entry, dict) and entry.get("windows") and usable_left(entry["windows"], prefer) < ROTATE_MIN_LEFT:
            reset = empty_until(entry["windows"], prefer)
            if reset:  # recheck live once the earliest cap has reset
                soonest = min(soonest or reset, reset)
                if fallback is None and usable_left(entry["windows"]) >= ROTATE_MIN_LEFT:
                    fallback = idx
                print(f"  ⏭  {name}: no {want} (resets in {format_duration(reset - now)})")
                continue
        result = fetch_quotas(spec, [(key, accounts_dir / name / token_name)], force=True).get(key) or {}
        if result.get("windows") and not result.get("cached"):
            left = usable_left(result["windows"], prefer)
            if left >= ROTATE_MIN_LEFT:
                print(f"  ✓  {name}: {left:.0f}% {want} usable now")
                return idx
            reset = empty_until(result["windows"], prefer)
            if reset:
                soonest = min(soonest or reset, reset)
            if fallback is None and usable_left(result["windows"]) >= ROTATE_MIN_LEFT:
                fallback = idx
            print(f"  ⏭  {name}: no {want}")
            continue
        unchecked.append(idx)
        print(f"  ?  {name}: could not check quota ({result.get('error', 'unknown')})")
    if fallback is not None:
        back = f" ({prefer} back in {format_duration(soonest - now)})" if prefer and soonest else ""
        print(f"⚠️ [{cli}] No other account has {want} left; using '{accounts[fallback][0]}' for other models{back}.")
        return fallback
    if unchecked:
        print(f"⚠️ [{cli}] No account with confirmed quota; trying '{accounts[unchecked[0]][0]}' unchecked.")
        return unchecked[0]
    wait = f" Next reset in {format_duration(soonest - now)}." if soonest else ""
    print(f"❌ [{cli}] Every other saved account is out of quota.{wait}")
    return None


def pick_best_target(spec: dict, accounts: list, order: list, prefer=None, force: bool = False):
    """Pick the other saved account with the most usable quota (tie-breaking on soonest reset)."""
    cli = spec["name"]
    if os.environ.get("SWAPACC_NO_QUOTA") == "1" or not QUOTA_FETCHERS.get((spec.get("quota") or {}).get("kind")):
        return order[0]
    _, _, accounts_dir, _ = plugin_paths(spec)
    token_name = Path(spec["token_file"]).name
    targets = [(accounts[i][1]["identity_key"], accounts_dir / accounts[i][0] / token_name)
               for i in order if accounts[i][1] and "error" not in accounts[i][1]]
    with quota_progress(spec):
        quotas = fetch_quotas(spec, targets, force=force)
    now = time.time()
    want = f"{prefer} quota" if prefer else "quota"
    preferred, fallbacks, unchecked, soonest = [], [], [], None
    for idx in order:
        name, info = accounts[idx]
        if not info or "error" in info:
            continue
        result = quotas.get(info["identity_key"]) or {}
        windows = result.get("windows")
        if not windows:
            unchecked.append(idx)
            continue
        left = usable_left(windows, prefer)
        if left >= ROTATE_MIN_LEFT:
            resets = [w["resets_at"] for w in windows if w.get("resets_at") and w["resets_at"] > now
                      and (prefer is None or split_window(w["name"])[0] == prefer)]
            earliest = min(resets) if resets else float("inf")
            preferred.append((left, -earliest, idx))
            continue
        reset = empty_until(windows, prefer)
        if reset:
            soonest = min(soonest or reset, reset)
        any_left = usable_left(windows)
        if prefer and any_left >= ROTATE_MIN_LEFT:
            fallbacks.append((any_left, idx))
    if preferred:
        best_left, _, best_idx = max(preferred, key=lambda x: (x[0], x[1]))
        print(f"  ✓  {accounts[best_idx][0]}: {best_left:.0f}% {want} usable now")
        return best_idx
    if fallbacks:
        _, best_idx = max(fallbacks, key=lambda x: x[0])
        back = f" ({prefer} back in {format_duration(soonest - now)})" if prefer and soonest else ""
        print(f"⚠️ [{cli}] No other account has {want} left; using '{accounts[best_idx][0]}' for other models{back}.")
        return best_idx
    if unchecked:
        print(f"⚠️ [{cli}] No account with confirmed quota; trying '{accounts[unchecked[0]][0]}' unchecked.")
        return unchecked[0]
    wait = f" Next reset in {format_duration(soonest - now)}." if soonest else ""
    print(f"❌ [{cli}] Every other saved account is out of quota.{wait}")
    return None


def delete_account(spec: dict, name: str) -> bool:
    cli = spec["name"]
    if not is_valid_alias(name):
        print(f"❌ Invalid account alias '{name}'.")
        return False
    _, _, accounts_dir, _ = plugin_paths(spec)
    ensure_private_dir(accounts_dir, 0o700)
    target = (accounts_dir / name).resolve()
    if target.parent != accounts_dir.resolve():
        print(f"❌ Security violation: account path outside {accounts_dir}")
        return False
    if target.is_dir():
        shutil.rmtree(target)
        print(f"🗑️ [{cli}] Removed saved account profile '{name}'")
        return True
    print(f"❌ [{cli}] Account '{name}' not found.")
    return False


# ── Quota lookup ──
# Read-only usage queries against each provider's own quota endpoint. Tokens are
# never written back: Claude and Codex rotate refresh tokens, so their saved
# snapshots are only queried while the stored access token is still valid. Google
# does not rotate refresh tokens, so agy accounts are refreshed in memory.

QUOTA_TIMEOUT = 8
CACHE_DIR = expand_path(os.environ.get("XDG_CACHE_HOME") or "~/.cache") / "ter"
QUOTA_CACHE = CACHE_DIR / "swapacc-quota.json"


def quota_cache_key(spec: dict, identity_key) -> str:
    """One email can hold accounts on several CLIs (agy and claude), so cache entries are per CLI."""
    return f"{spec['name']}:{identity_key}"
OAUTH_CLIENT_CACHE = CACHE_DIR / "swapacc-oauth-client.json"
GOOGLE_TOKEN_URL = os.environ.get("SWAPACC_GOOGLE_TOKEN_URL", "https://oauth2.googleapis.com/token")
AGY_API_BASE = os.environ.get("SWAPACC_AGY_API_BASE", "https://cloudcode-pa.googleapis.com")
CLAUDE_API_BASE = os.environ.get("SWAPACC_CLAUDE_API_BASE", "https://api.anthropic.com")
CODEX_API_BASE = os.environ.get("SWAPACC_CODEX_API_BASE", "https://chatgpt.com/backend-api")


class QuotaError(Exception):
    pass


def parse_iso(raw):
    """Parse ISO-8601 timestamps (including Go's nanosecond 'Z' form) to epoch seconds."""
    if not isinstance(raw, str) or not raw:
        return None
    s = raw.strip().replace("Z", "+00:00")
    s = re.sub(r"(\.\d{6})\d+", r"\1", s)
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.timestamp()


def http_json(url: str, headers: dict, data: bytes | None = None):
    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=QUOTA_TIMEOUT) as resp:
            return json.loads(resp.read().decode("utf-8") or "{}")
    except urllib.error.HTTPError as e:
        raise QuotaError(f"HTTP {e.code}") from None
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise QuotaError(f"network: {getattr(e, 'reason', e)}") from None


def load_json_file(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_json_file(path: Path, data: dict):
    try:
        ensure_private_dir(path.parent, 0o700)
        atomic_write_bytes(path, json.dumps(data, indent=1).encode("utf-8"), 0o600)
    except Exception:
        pass


def discover_google_clients(spec: dict):
    """Yield (client_id, client_secret) candidates: env override, cache, then the installed CLI binary."""
    env_id, env_secret = os.environ.get("AGY_OAUTH_CLIENT_ID"), os.environ.get("AGY_OAUTH_CLIENT_SECRET")
    if env_id and env_secret:
        yield env_id, env_secret
        return
    cached = load_json_file(OAUTH_CLIENT_CACHE).get(spec["name"])
    if isinstance(cached, dict) and cached.get("client_id") and cached.get("client_secret"):
        yield cached["client_id"], cached["client_secret"]
    yield from scan_google_clients(spec)


_client_scan_lock = threading.Lock()
_client_scan_results: dict = {}


def scan_google_clients(spec: dict) -> list:
    """Extract OAuth client pairs from the CLI binary once per process (accounts are queried in parallel)."""
    with _client_scan_lock:
        if spec["name"] in _client_scan_results:
            return _client_scan_results[spec["name"]]
        pairs = []
        for raw in spec.get("quota", {}).get("client_binaries", []):
            binary = Path(os.path.expandvars(os.path.expanduser(raw)))
            if not binary.is_file():
                continue
            try:
                with open(binary, "rb") as fh, mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ) as mm:
                    ids = sorted(set(re.findall(rb"[0-9]{6,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com", mm)))
                    secrets = sorted(set(re.findall(rb"GOCSPX-[A-Za-z0-9_-]{28}", mm)))
            except (OSError, ValueError):
                continue
            pairs += [(cid.decode(), sec.decode()) for cid in ids for sec in secrets]
        _client_scan_results[spec["name"]] = pairs
        return pairs


def google_access_token(spec: dict, token: dict) -> str:
    access, expiry = token.get("access_token"), parse_iso(token.get("expiry"))
    if access and expiry and expiry > time.time() + 60:
        return access
    refresh = token.get("refresh_token")
    if not refresh:
        raise QuotaError("no refresh token")
    for cid, secret in discover_google_clients(spec):
        body = urllib.parse.urlencode({
            "client_id": cid, "client_secret": secret,
            "refresh_token": refresh, "grant_type": "refresh_token",
        }).encode()
        try:
            result = http_json(GOOGLE_TOKEN_URL, {"Content-Type": "application/x-www-form-urlencoded"}, body)
        except QuotaError as e:
            if str(e) == "HTTP 400":
                raise QuotaError("refresh rejected (log in again)") from None
            continue  # 401: wrong client pair, try the next one
        if result.get("access_token"):
            cache = load_json_file(OAUTH_CLIENT_CACHE)
            if cache.get(spec["name"], {}).get("client_id") != cid:
                cache[spec["name"]] = {"client_id": cid, "client_secret": secret}
                save_json_file(OAUTH_CLIENT_CACHE, cache)
            return result["access_token"]
    raise QuotaError("no working OAuth client (set AGY_OAUTH_CLIENT_ID/SECRET)")


AGY_QUOTA_GROUPS = {"Gemini Models": "Gemini", "Claude and GPT models": "Claude/GPT"}


def quota_agy_cli(data: dict):
    """Ask agy itself (`/usage` in print mode) for the weekly and 5h buckets, inside a throwaway HOME.

    The API pools (fetchAvailableModels) only report the per-model fraction, which stays at 100%
    while the weekly cap drains; agy's /usage shows both caps. Returns None when agy is unavailable.
    """
    cmd = os.environ.get("SWAPACC_AGY_CMD", "agy")
    binary = shutil.which(cmd) if cmd else None
    if not binary:
        return None
    with tempfile.TemporaryDirectory(prefix="swapacc-agy.") as tmp:
        cfg = Path(tmp) / ".gemini" / "antigravity-cli"
        cfg.mkdir(parents=True, mode=0o700)
        atomic_write_bytes(cfg / "antigravity-oauth-token", json.dumps(data).encode())
        env = {**os.environ, "HOME": tmp}
        env.pop("AGY_AUTO_UPDATE", None)
        try:
            # A new session has no controlling terminal: agy otherwise opens /dev/tty, probes it and
            # flips it to raw mode, and parallel lookups can leave the user's shell raw.
            proc = subprocess.run([binary, "-p", "/usage", "--output-format", "json"], cwd=tmp, env=env,
                                  capture_output=True, text=True, timeout=90, stdin=subprocess.DEVNULL,
                                  start_new_session=True)
            resp = json.loads(proc.stdout.strip().splitlines()[-1])
        except (subprocess.TimeoutExpired, OSError, ValueError, IndexError):
            return None
    groups = ((resp.get("command") or {}).get("data") or {}).get("groups")
    if resp.get("status") != "SUCCESS" or not isinstance(groups, list):
        return None
    windows = []
    for group in groups:
        label = AGY_QUOTA_GROUPS.get(group.get("name"), group.get("name") or "?")
        for bucket in group.get("buckets") or []:
            if bucket.get("disabled") or bucket.get("remaining_fraction") is None:
                continue  # the 5h cap is disabled while the group's weekly cap is used up
            window = {"weekly": "7d"}.get(bucket.get("window"), bucket.get("window") or "")
            windows.append({"name": f"{label} {window}".strip(),
                            "remaining": max(0.0, float(bucket["remaining_fraction"]) * 100),
                            "resets_at": parse_iso(bucket.get("reset_time"))})
    return windows or None


def quota_agy(spec: dict, data: dict):
    windows = quota_agy_cli(data)
    if windows:
        return windows
    token = data.get("token") if isinstance(data.get("token"), dict) else {}
    access = google_access_token(spec, token)
    resp = http_json(
        f"{AGY_API_BASE}/v1internal:fetchAvailableModels",
        {"Authorization": f"Bearer {access}", "Content-Type": "application/json", "User-Agent": "antigravity"},
        b"{}",
    )
    # agy meters Gemini models and third-party models (Claude, GPT-OSS) as two pools.
    # A model with no remainingFraction has used up its pool.
    groups = {}
    for model_id, model in (resp.get("models") or {}).items():
        info = model.get("quotaInfo") if isinstance(model, dict) else None
        if not isinstance(info, dict) or model.get("isInternal") or not info.get("resetTime"):
            continue
        group = "Gemini" if model_id.startswith("gemini") else "Claude/GPT"
        remaining = float(info.get("remainingFraction") or 0) * 100
        cur = groups.get(group)
        if cur is None or remaining < cur["remaining"]:
            groups[group] = {"name": group, "remaining": remaining, "resets_at": parse_iso(info["resetTime"])}
    if not groups:
        raise QuotaError("no quota data")
    return [groups[g] for g in ("Gemini", "Claude/GPT") if g in groups]


def quota_claude(spec: dict, data: dict):
    oauth = data.get("claudeAiOauth") if isinstance(data.get("claudeAiOauth"), dict) else {}
    access, expires_ms = oauth.get("accessToken"), oauth.get("expiresAt")
    if not access or not isinstance(expires_ms, (int, float)) or expires_ms / 1000 < time.time() + 60:
        raise QuotaError("stale token (switch to refresh)")
    resp = http_json(
        f"{CLAUDE_API_BASE}/api/oauth/usage",
        {"Authorization": f"Bearer {access}", "anthropic-beta": "oauth-2025-04-20", "User-Agent": "swapacc"},
    )
    windows = []
    for key, name in (("five_hour", "5h"), ("seven_day", "7d")):
        win = resp.get(key)
        if isinstance(win, dict) and win.get("utilization") is not None:
            windows.append({"name": name, "remaining": max(0.0, 100 - float(win["utilization"])),
                            "resets_at": parse_iso(win.get("resets_at"))})
    if not windows:
        raise QuotaError("no quota data")
    return windows


def quota_codex(spec: dict, data: dict):
    tokens = data.get("tokens") if isinstance(data.get("tokens"), dict) else {}
    access = tokens.get("access_token")
    exp = (decode_jwt_payload(access) or {}).get("exp")
    if not access or not isinstance(exp, (int, float)) or exp < time.time() + 60:
        raise QuotaError("stale token (switch to refresh)")
    headers = {"Authorization": f"Bearer {access}", "User-Agent": "codex_cli_rs"}
    if tokens.get("account_id"):
        headers["ChatGPT-Account-Id"] = tokens["account_id"]
    resp = http_json(f"{CODEX_API_BASE}/wham/usage", headers)
    rate = resp.get("rate_limit") if isinstance(resp.get("rate_limit"), dict) else {}
    windows = []
    for key in ("primary_window", "secondary_window"):
        win = rate.get(key)
        if not isinstance(win, dict) or win.get("used_percent") is None:
            continue
        secs = win.get("limit_window_seconds") or 0
        name = f"{round(secs / 86400)}d" if secs >= 86400 else f"{round(secs / 3600)}h" if secs else key.split("_")[0]
        reset = win.get("reset_at")
        if not isinstance(reset, (int, float)) and isinstance(win.get("reset_after_seconds"), (int, float)):
            reset = time.time() + win["reset_after_seconds"]
        windows.append({"name": name, "remaining": max(0.0, 100 - float(win["used_percent"])),
                        "resets_at": reset if isinstance(reset, (int, float)) else None})
    if not windows:
        raise QuotaError("no quota data")
    return windows


QUOTA_FETCHERS = {"agy": quota_agy, "claude": quota_claude, "codex": quota_codex}


def fetch_quota(spec: dict, token_path: Path, identity_key: str):
    """Return {"windows": [...], "at": ts} live, else the cached entry marked stale, else {"error": ...}."""
    fetcher = QUOTA_FETCHERS.get((spec.get("quota") or {}).get("kind"))
    if not fetcher:
        return None
    try:
        data = json.loads(token_path.read_text(encoding="utf-8"))
        return {"windows": fetcher(spec, data if isinstance(data, dict) else {}), "at": time.time()}
    except QuotaError as e:
        err = str(e)
    except Exception as e:
        err = type(e).__name__
    cached = load_json_file(QUOTA_CACHE).get(quota_cache_key(spec, identity_key))
    if isinstance(cached, dict) and cached.get("windows"):
        return {**cached, "cached": True, "error": err}
    return {"error": err}


def cached_exhausted(entry):
    """Return the cached quota entry if all groups are exhausted until a known future reset, else None."""
    if not isinstance(entry, dict) or not entry.get("windows"):
        return None
    if usable_left(entry["windows"]) < ROTATE_MIN_LEFT and empty_until(entry["windows"]):
        return {**entry, "cached": True}
    return None


def fetch_quotas(spec: dict, targets: list[tuple[str, Path]], force: bool = False) -> dict:
    """Fetch quota for (identity_key, token_path) pairs in parallel and refresh the cache.

    Accounts whose cached quota is already exhausted until a future reset are served from cache
    without a live lookup unless force=True.
    """
    if os.environ.get("SWAPACC_NO_QUOTA") == "1" or not QUOTA_FETCHERS.get((spec.get("quota") or {}).get("kind")):
        return {}
    unique = dict(targets)
    results = {}
    if not force:
        cache = load_json_file(QUOTA_CACHE)
        for key in list(unique):
            hit = cached_exhausted(cache.get(quota_cache_key(spec, key)))
            if hit:
                results[key] = hit
                del unique[key]
    if unique:
        workers = 3 if spec["quota"]["kind"] == "agy" else 8
        with concurrent.futures.ThreadPoolExecutor(max_workers=min(workers, len(unique))) as pool:
            futures = {key: pool.submit(fetch_quota, spec, path, key) for key, path in unique.items()}
            results.update({key: fut.result() for key, fut in futures.items()})
        fresh = {quota_cache_key(spec, k): {"windows": v["windows"], "at": v["at"]} for k, v in results.items()
                 if v and v.get("windows") and not v.get("cached")}
        if fresh:
            with _quota_cache_lock:  # the summary fetches several CLIs at once
                cache = load_json_file(QUOTA_CACHE)
                cache.update(fresh)
                save_json_file(QUOTA_CACHE, cache)
    return results


_quota_cache_lock = threading.Lock()


@contextlib.contextmanager
def quota_progress(spec=None):
    """A dim 'checking quota…' line while lookups run (agy takes ~15s per account)."""
    show = sys.stdout.isatty() and os.environ.get("SWAPACC_NO_QUOTA") != "1" and (
        spec is None or QUOTA_FETCHERS.get((spec.get("quota") or {}).get("kind")))
    tty_state = None
    if show:
        print(f"{DIM}  checking quota…{RESET}", end="\r", flush=True)
        try:  # put the terminal back even if a lookup tool changed its mode
            tty_state = termios.tcgetattr(sys.stdout.fileno())
        except (termios.error, OSError):
            pass
    try:
        yield
    finally:
        if tty_state:
            try:
                termios.tcsetattr(sys.stdout.fileno(), termios.TCSADRAIN, tty_state)
            except (termios.error, OSError):
                pass
        if show:
            print("\033[2K", end="", flush=True)


def format_duration(seconds: float) -> str:
    seconds = max(0, int(seconds))
    days, rem = divmod(seconds, 86400)
    hours, rem = divmod(rem, 3600)
    if days:
        return f"{days}d{hours}h"
    if hours:
        return f"{hours}h{rem // 60}m"
    return f"{rem // 60}m"


ANSI_RE = re.compile(r"\033\[[0-9;]*m")
WINDOW_RE = re.compile(r"^(?:(.*?) )?(\d+)([hd])$")
DIM, RESET = "\033[0;90m", "\033[0m"


def vis_len(text: str) -> int:
    return len(ANSI_RE.sub("", text))


def split_window(name: str):
    """'Gemini 7d' -> ('Gemini', '7d', 604800); '5h' -> ('', '5h', 18000); 'Gemini' -> ('Gemini', '', 0)."""
    m = WINDOW_RE.match(name)
    if not m:
        return name, "", 0
    return m.group(1) or "", m.group(2) + m.group(3), int(m.group(2)) * (86400 if m.group(3) == "d" else 3600)


def quota_bar(pct: float, cells: int = 5) -> str:
    filled = min(cells, max(0, round(pct / 100 * cells)))
    if pct > 0 and not filled:
        filled = 1  # a sliver left still shows as one cell
    return "▰" * filled + DIM + "▱" * (cells - filled)


def quota_grid(result, indent: str) -> list[str]:
    """Quota windows as a grid: one column per group (Gemini | Claude/GPT), one row per window (7d over 5h).

    Columns stack vertically when they do not fit the terminal width.
    """
    now = time.time()
    groups, rows, cells = [], [], {}
    for win in result["windows"]:
        group, window, secs = split_window(win["name"])
        if group not in groups:
            groups.append(group)
        if (secs, window) not in rows:
            rows.append((secs, window))
        cells[(group, window)] = win
    if any(w for _, w in rows):  # always show both caps, so every card has the same 7d-over-5h shape
        for secs, window in ((604800, "7d"), (18000, "5h")):
            if window not in {w for _, w in rows}:
                rows.append((secs, window))
    rows.sort(reverse=True)
    bodies = {}  # (group, window) -> bar, percent and reset, without the label
    for group in groups:
        for _, window in rows:
            win = cells.get((group, window))
            if not win:  # e.g. agy disables the 5h cap once the weekly one is used up
                bodies[(group, window)] = f"{DIM}{'▱' * 5}  off{' ' * 7}{RESET}"
                continue
            pct = win["remaining"]
            color = "\033[0;32m" if pct > 20 else "\033[0;33m" if pct > 0 else "\033[0;31m"
            shown = "<1" if 0 < pct < 0.5 else f"{pct:.0f}"  # a sliver must not read as 0%
            reset = ""
            if pct < 100 and win.get("resets_at") and win["resets_at"] > now:
                reset = f"↻{format_duration(win['resets_at'] - now)}"
            # fixed width keeps columns aligned across cards
            bodies[(group, window)] = f"{color}{quota_bar(pct)}{RESET} {color}{shown:>3}%{RESET} {DIM}{reset:<6}{RESET}"
    columns = []
    for group in groups:
        label_width = max(len(f"{group} {w}".strip()) for _, w in rows)
        columns.append([f"{f'{group} {window}'.strip().ljust(label_width)} {bodies[(group, window)]}"
                        for _, window in rows])
    widths = [max(vis_len(c) for c in col) for col in columns]
    gap = "   "
    if len(indent) + sum(widths) + len(gap) * (len(widths) - 1) <= shutil.get_terminal_size((80, 24)).columns:
        lines = [indent + gap.join(col[i] + " " * (widths[j] - vis_len(col[i])) for j, col in enumerate(columns))
                 for i in range(len(rows))]
    else:
        # Narrow terminal: one group per block, its name only on the first row, so the bars still line up
        group_width = max(len(g) for g in groups)
        window_width = max(len(w) for _, w in rows)
        lines = []
        for group in groups:
            for i, (_, window) in enumerate(rows):
                name = (group if i == 0 else "").ljust(group_width)
                head = f"{name}  " if group_width else ""
                lines.append(f"{indent}{head}{window.ljust(window_width)} {bodies[(group, window)]}")
    return [re.sub(r"(?: |\033\[[0-9;]*m)+$", "", line) + RESET for line in lines]


def account_card(alias: str, label: str, result, is_active: bool, lead: str = "", note: str = "") -> list[str]:
    """Header (nickname + email) and the quota grid underneath."""
    marker = "👉 " if is_active else "   "
    name = f"\033[1;32m{alias}{RESET}" if is_active else f"\033[1m{alias}{RESET}"
    head = f" {lead}{marker}{name}  {label}"
    if result and result.get("cached"):
        note = (note + " " if note else "") + f"(cached {format_duration(time.time() - result.get('at', time.time()))} ago)"
    if note:
        head += f"  {DIM}{note}{RESET}"
    lines = [head]
    indent = " " * (len(lead) + 4)
    if result and result.get("windows"):
        lines += quota_grid(result, indent)
    elif result:
        lines.append(f"{indent}{DIM}quota: {result.get('error', 'unknown')}{RESET}")
    return lines


def cmd_list(spec: dict, force: bool = False):
    cli = spec["name"]
    display = spec.get("display_name", cli)
    active = get_active_info(spec)
    active_id = active.get("identity_key") if active and "error" not in active else None
    _, token_file, accounts_dir, _ = plugin_paths(spec)
    token_name = Path(spec["token_file"]).name
    accounts = list_saved_accounts(spec)

    # The live token goes last so it wins for its identity: it is the freshest copy.
    targets = [(info["identity_key"], accounts_dir / name / token_name)
               for name, info in accounts if info and "error" not in info]
    if active_id:
        targets.append((active_id, token_file))
    with quota_progress(spec):
        quotas = fetch_quotas(spec, targets, force=force)

    print(f"\n=== {display} ({cli}) · {len(accounts)} saved ===")
    if not active:
        print(f"  {DIM}No active token found (not logged in).{RESET}")
    elif "error" in active:
        print(f"  \033[0;31mError reading active token: {active['error']}{RESET}")
    saved_ids = {info.get("identity_key") for _, info in accounts if info and "error" not in info}
    if active_id and active_id not in saved_ids:
        for line in account_card("(unsaved)", active["label"], quotas.get(active_id), True,
                                 note=f"run 'swapacc {cli} s' to save"):
            print(line)
    for name, info in accounts:
        if not info or "error" in info:
            err = info.get("error", "unreadable") if info else "missing"
            print(f"    \033[1m{name}{RESET}  <invalid token>  \033[0;31m[Error: {err}]{RESET}")
            continue
        note = "" if info.get("has_refresh") else f"expires {str(info.get('expiry', 'unknown'))[:19]}"
        for line in account_card(name, info.get("label", "unknown"), quotas.get(info["identity_key"]),
                                 info["identity_key"] == active_id, note=note):
            print(line)
    if not accounts:
        print(f"  {DIM}No saved accounts yet. Run 'swapacc {cli} s [alias]' to save current session.{RESET}")
    print()


def usable_left(windows: list, group=None) -> float:
    """Percent usable now: per group the tightest of its windows (a missing 5h counts as 0), best group wins.

    So an account is usable only while some group has both its 5h and 7d limits left. With group set,
    only that group counts.
    """
    keys = {split_window(w["name"])[1] for w in windows}
    if keys - {""}:
        keys.add("5h")  # agy drops the 5h cap entirely when it is off: that means no 5h quota
    by_group = {}
    for w in windows:
        name_group, window, _ = split_window(w["name"])
        by_group.setdefault(name_group, {})[window] = w["remaining"]
    if group is not None:
        by_group = {g: found for g, found in by_group.items() if g == group}
        if not by_group:
            return 0.0
    return max(min(found.get(k, 0.0) for k in keys) for found in by_group.values())


def saved_readiness(spec: dict, saved: list, active_id):
    """From the quota cache (no network): counts of saved accounts usable now or empty, and the best spare."""
    cache = load_json_file(QUOTA_CACHE)
    ready = empty = 0
    best, oldest = None, None
    for alias, info in saved:
        if not info or "error" in info:
            continue
        entry = cache.get(quota_cache_key(spec, info["identity_key"]))
        if not isinstance(entry, dict) or not entry.get("windows"):
            continue
        left = usable_left(entry["windows"])
        at = entry.get("at") or 0
        oldest = min(oldest or at, at)
        if left <= 0:
            empty += 1
            continue
        ready += 1
        if info["identity_key"] != active_id and (not best or left > best[1]):
            best = (alias, left)
    return ready, empty, best, oldest


def cmd_summary(plugins: dict, force: bool = False):
    rows = {name: (get_active_info(plugins[name]), list_saved_accounts(plugins[name])) for name in plugins}

    # Live quota for each active account, all CLIs at once; saved accounts come from the cache.
    def active_quota(name):
        active = rows[name][0]
        if not active or "error" in active:
            return None
        _, token_file, _, _ = plugin_paths(plugins[name])
        return fetch_quotas(plugins[name], [(active["identity_key"], token_file)], force=force).get(active["identity_key"])

    with quota_progress(), concurrent.futures.ThreadPoolExecutor(max_workers=len(plugins) or 1) as pool:
        quotas = dict(zip(plugins, pool.map(active_quota, plugins)))

    print("\n=== swapacc — Active Accounts Across CLIs ===")
    for name in sorted(plugins):
        active, saved = rows[name]
        active_id = active.get("identity_key") if active and "error" not in active else None
        ready, empty, best, oldest = saved_readiness(plugins[name], saved, active_id)
        counts = f"{len(saved)} saved"
        if ready or empty:
            counts += f" · {ready} ready" + (f" · {empty} empty" if empty else "")
            if oldest and time.time() - oldest > 3600:
                counts += f" (checked {format_duration(time.time() - oldest)} ago)"
        print(f"\n \033[1;36m{name}{RESET}  {DIM}{counts}{RESET}")
        if not active:
            print(f"    {DIM}not logged in{RESET}")
            continue
        if "error" in active:
            print(f"    \033[0;31merror: {active['error']}{RESET}")
            continue

        alias = next((a for a, info in saved if info and info.get("identity_key") == active_id), "(unsaved)")
        result = quotas.get(name)
        if result and str(result.get("error", "")).startswith("stale token") and not result.get("windows"):
            result = {**result, "error": f"stale token (run {name} once to refresh)"}
        for line in account_card(alias, active["label"], result, True):
            print(line)
        if result and result.get("windows") and usable_left(result["windows"]) <= 20 and best:
            print(f"    \033[0;33m→ low: 'swapacc {name} n' or 'swapacc {name} {best[0]}' ({best[1]:.0f}% left){RESET}")
    print()


def cmd_list_all(plugins: dict, force: bool = False):
    """Full list (every saved account with quota) for each CLI that has an active or saved account."""
    shown = 0
    for name in sorted(plugins):
        spec = plugins[name]
        if not get_active_info(spec) and not list_saved_accounts(spec):
            continue
        cmd_list(spec, force=force)
        shown += 1
    if not shown:
        print("\nNo CLI accounts found. Log in to a CLI, then run 'swapacc <cli> s [alias]'.\n")


def cmd_plugins(plugins: dict):
    print("\n=== swapacc — Account Plugins ===")
    for name in sorted(plugins):
        spec = plugins[name]
        _, token_file, _, _ = plugin_paths(spec)
        saved = list_saved_accounts(spec)
        origin = "custom" if spec.get("custom_source") else "built-in"
        state = "active" if token_file.is_file() else "no token"
        print(f"  \033[1m{name:<10}\033[0m {spec.get('display_name', name):<20} [{origin}] ({state}, {len(saved)} saved)")
        print(f"             auth: {token_file}")
    print(f"\n  Add custom plugins in: {PLUGINS_USER_DIR}/*.json")
    print("  Scaffold one with:     swapacc plugin init <cli_name>\n")


def init_custom_plugin(name: str) -> bool:
    name = name.strip().lower()
    if not is_valid_plugin_name(name):
        print(f"❌ Invalid plugin name '{name}'. Use lowercase [a-z0-9_-].")
        return False
    ensure_private_dir(PLUGINS_USER_DIR, 0o700)
    dest = PLUGINS_USER_DIR / f"{name}.json"
    if dest.exists():
        print(f"❌ Plugin file already exists: {dest}")
        return False
    template = {
        "name": name,
        "display_name": f"{name.capitalize()} CLI",
        "base_dir": f"~/.{name}",
        "token_file": "auth.json",
        "accounts_dir": "accounts",
        "email_paths": ["email", "user.email"],
        "jwt_paths": ["id_token"],
        "method_path": "auth_method",
        "refresh_path": "refresh_token",
        "expiry_path": "expiry",
        "expiry_unit": "iso",
    }
    atomic_write_bytes(dest, (json.dumps(template, indent=2) + "\n").encode("utf-8"), mode=0o600)
    print(f"✅ Created plugin template at {dest}")
    print("   Edit base_dir / token_file / JSON paths to match your CLI.")
    return True


def parse_host_port(target=None, port_override=None):
    default_host = os.environ.get("AGY_SYNC_HOST") or os.environ.get("TER_REMOTE") or os.environ.get("TNL_REMOTE") or ""
    raw_target = target or default_host
    if any(c in raw_target for c in ("\n", "\r", "\x00")):
        raise ValueError("Invalid control character in host")
    target_str = raw_target.strip()
    if not target_str:
        raise ValueError("No remote host. Pass one, or set TER_REMOTE in ~/.config/ter/profile.conf")

    host = target_str
    port = port_override

    m_bracket = re.fullmatch(r"(?:([^@:\s]+)@)?\[([^\]]+)\](?::([^:]+))?", target_str)
    if m_bracket:
        user_part, addr_part, port_part = m_bracket.groups()
        host = f"{user_part}@{addr_part}" if user_part else addr_part
        if port is None:
            port = port_part
    elif target_str.count(":") == 1:
        host, port_part = target_str.split(":", 1)
        if port is None:
            port = port_part

    if port is not None:
        try:
            port_num = int(port)
            if not (1 <= port_num <= 65535):
                raise ValueError(f"Port number out of range: {port}")
            port = str(port_num)
        except ValueError:
            raise ValueError(f"Invalid port: {port}")

    if not host or host.startswith("-") or not re.fullmatch(r"[A-Za-z0-9_.\-@:]+", host):
        raise ValueError(f"Invalid host address or alias: {host}")

    return host, port


def format_scp_target(host: str, remote_path: str) -> str:
    if ":" in host:
        if "@" in host:
            user, addr = host.split("@", 1)
            return f"{user}@[{addr}]:{remote_path}"
        return f"[{host}]:{remote_path}"
    return f"{host}:{remote_path}"


def sync_plugins(plugins: dict, selected_names: list[str], target=None, port=None) -> bool:
    try:
        host, port = parse_host_port(target, port_override=port)
    except ValueError as e:
        print(f"❌ {e}")
        return False

    port_label = f" (port {port})" if port else ""
    print(f"📡 Syncing [{', '.join(selected_names)}] to {host}{port_label}...")

    ssh_base = ["ssh"]
    scp_base = ["scp"]
    if port:
        ssh_base.extend(["-p", str(port)])
        scp_base.extend(["-P", str(port)])

    # Prepare remote directories first
    remote_dirs = ["~/.local/bin", "~/.config/ter/account-plugins"]
    for pname in selected_names:
        spec = plugins[pname]
        save_active_back_to_profile(spec)
        _, token_file, accounts_dir, _ = plugin_paths(spec)
        saved = list_saved_accounts(spec)
        if saved or token_file.is_file():
            remote_dirs.append(to_remote_path(accounts_dir))
            remote_dirs.append(to_remote_path(token_file.parent))

    mkdir_cmd = "mkdir -p " + " ".join(remote_dirs)
    if subprocess.run(ssh_base + ["--", host, mkdir_cmd]).returncode != 0:
        print(f"❌ Could not reach {host} via SSH.")
        return False

    chmod_dirs = []
    chmod_files = []
    for pname in selected_names:
        spec = plugins[pname]
        _, token_file, accounts_dir, _ = plugin_paths(spec)
        ensure_private_dir(accounts_dir, 0o700)
        saved = list_saved_accounts(spec)
        account_dirs = [str(accounts_dir / name) for name, _ in saved if is_valid_alias(name)]
        if account_dirs:
            r_acct = to_remote_path(accounts_dir) + "/"
            if subprocess.run(scp_base + ["-r"] + account_dirs + [format_scp_target(host, r_acct)]).returncode != 0:
                print(f"❌ [{pname}] Failed to sync saved accounts to {host}.")
                return False
            chmod_dirs.append(to_remote_path(accounts_dir))

        if token_file.is_file():
            r_tok = to_remote_path(token_file)
            if subprocess.run(scp_base + [str(token_file), format_scp_target(host, r_tok)]).returncode != 0:
                print(f"❌ [{pname}] Failed to sync active token to {host}.")
                return False
            chmod_files.append(r_tok)

    # Sync custom JSON plugins if present
    if PLUGINS_USER_DIR.is_dir():
        custom_jsons = [str(p) for p in sorted(PLUGINS_USER_DIR.glob("*.json"))]
        if custom_jsons:
            if subprocess.run(scp_base + custom_jsons + [format_scp_target(host, "~/.config/ter/account-plugins/")]).returncode != 0:
                print(f"❌ Failed to sync custom plugins to {host}.")
                return False

    # Sync swapacc and airlink if present
    script_path = Path(__file__).resolve()
    if subprocess.run(scp_base + [str(script_path), format_scp_target(host, "~/.local/bin/swapacc")]).returncode != 0:
        print(f"❌ Failed to sync swapacc to {host}.")
        return False

    airlink_candidates = [
        script_path.parent / "airlink.py",
        script_path.parent / "airlink",
        Path.home() / ".local" / "bin" / "airlink",
    ]
    airlink_path = next((p for p in airlink_candidates if p.is_file()), None)
    if airlink_path:
        cmd_scp_airlink = scp_base + [str(airlink_path), format_scp_target(host, "~/.local/bin/airlink")]
        if subprocess.run(cmd_scp_airlink).returncode != 0:
            print(f"❌ Failed to sync airlink to {host}.")
            return False

    dir_fix = " ".join(
        f"find {d} -type d -exec chmod 700 {{}} + 2>/dev/null || true; "
        f"find {d} -type f -exec chmod 600 {{}} + 2>/dev/null || true;"
        for d in chmod_dirs
    )
    file_fix = " ".join(f"chmod 600 {f} 2>/dev/null || true;" for f in chmod_files)
    remote_setup = (
        "chmod +x ~/.local/bin/swapacc 2>/dev/null || true; "
        "if [ -f ~/.local/bin/airlink ]; then "
        "  chmod +x ~/.local/bin/airlink; "
        "  ln -sf ~/.local/bin/airlink ~/.local/bin/url-heal; "
        "  ln -sf ~/.local/bin/airlink ~/.local/bin/qr; "
        "  ln -sf ~/.local/bin/airlink ~/.local/bin/auth-code; "
        "fi; "
        f"{file_fix} {dir_fix} "
        "if command -v termux-fix-shebang >/dev/null 2>&1; then "
        "  termux-fix-shebang ~/.local/bin/swapacc ~/.local/bin/airlink 2>/dev/null || true; "
        "else "
        "  for f in ~/.local/bin/swapacc ~/.local/bin/airlink; do "
        "    [ -f \"$f\" ] && python3 -c 'import pathlib,re,sys; p=pathlib.Path(sys.argv[1]); t=p.read_text(); p.write_text(re.sub(r\"^#!.*python.*\", \"#!/usr/bin/env python3\", t, count=1))' \"$f\" 2>/dev/null || true; "
        "  done; "
        "fi"
    )
    if subprocess.run(ssh_base + ["--", host, remote_setup]).returncode != 0:
        print(f"❌ Remote post-sync setup failed on {host}.")
        return False

    print(f"✅ Synced accounts and tools to {host}!")
    return True


def parse_sync_args(args: list[str], cmd_label: str):
    target = None
    port = None
    i = 0
    while i < len(args):
        arg = args[i]
        if arg in ["-p", "-P", "--port"]:
            if i + 1 >= len(args):
                print(f"❌ Missing port value after {arg}")
                return None, None, False
            port = args[i + 1]
            i += 2
            continue
        elif arg.startswith("--port="):
            port = arg.split("=", 1)[1]
        elif arg.startswith("-p") and len(arg) > 2:
            port = arg[2:]
        elif arg.startswith("-P") and len(arg) > 2:
            port = arg[2:]
        elif arg.startswith("-"):
            print(f"❌ Unknown option for '{cmd_label}': {arg}")
            return None, None, False
        elif not target:
            target = arg
        else:
            print(f"❌ Unexpected extra argument for '{cmd_label}': {arg}")
            return None, None, False
        i += 1
    return target, port, True


def print_help(plugins: dict):
    default_host = os.environ.get("AGY_SYNC_HOST") or os.environ.get("TER_REMOTE") or os.environ.get("TNL_REMOTE") or ""
    cli_list = "|".join(sorted(plugins))
    print("Usage:")
    print("  swapacc                               Active account per CLI with live quota left")
    print("  swapacc list|l|ls                     List every account with quota left, across all CLIs")
    print(f"  swapacc <{cli_list}> [l|list]       List active & saved accounts with quota left")
    print("  swapacc <cli> <alias|email>           Quick-switch directly to a saved account")
    print("  swapacc <cli> save|s [alias]          Save current session (never overwrites other accounts)")
    print("  swapacc save|s|save-all               Save all unsaved active accounts (and refresh saved ones)")
    print("  swapacc <cli> switch|sw|u <alias>     Switch active session")
    print("  swapacc <cli> next|n|r [group|any]    Rotate to the next saved account with 5h quota left")
    print("                                        (agy prefers Gemini; 'n claude' or 'n any' to change)")
    print("  swapacc <cli> best|b [group|any]      Switch to the saved account with the most quota left")
    print("  swapacc <cli> rm|d <alias>            Remove a saved account profile")
    print(f"  swapacc [<cli>] sync|sy [host] [-p N] Sync accounts & swapacc to remote host (default: {default_host or 'none set'})")
    print("  swapacc cache clear [<cli>]           Clear cached quota data (all CLIs or one CLI)")
    print("  swapacc doctor                        Audit saved tokens, duplicates, and cache health")
    print("  swapacc --statusline [<cli>]          Compact zero-network readout for prompts/tmux")
    print("  swapacc plugins                       List built-in and custom CLI plugins")
    print("  swapacc plugin init <name>            Create a custom JSON plugin template")
    print("  -f, --force                           Force live quota check for all accounts (ignore exhausted cache)")


def run_cli_subcommand(plugins: dict, spec: dict, args: list[str], force: bool = False) -> int:
    cli = spec["name"]
    if not args:
        cmd_list(spec, force=force)
        return 0

    raw_sub = args[0]
    sub = raw_sub.lower()
    rest = args[1:]

    if sub in ["list", "status", "ls", "l"]:
        if rest:
            print(f"❌ Unexpected arguments for '{sub}': {' '.join(rest)}")
            return 1
        cmd_list(spec, force=force)
        return 0
    elif sub in ["save", "add", "s"]:
        if len(rest) > 1:
            print(f"❌ Too many arguments for '{sub}'. Usage: swapacc {cli} save [alias]")
            return 1
        return 0 if save_current(spec, rest[0] if rest else None) else 1
    elif sub in ["switch", "use", "sw", "u"]:
        if len(rest) != 1:
            print(f"❌ Specify one account alias or email: swapacc {cli} sw <alias>")
            return 1
        return 0 if switch_to(spec, rest[0]) else 1
    elif sub in ["next", "rotate", "n", "r"]:
        if len(rest) > 1:
            print(f"❌ Unexpected arguments for '{sub}': {' '.join(rest)}. Usage: swapacc {cli} n [group|any]")
            return 1
        return 0 if rotate(spec, rest[0] if rest else None, force=force) else 1
    elif sub in ["best", "b"]:
        if len(rest) > 1:
            print(f"❌ Unexpected arguments for '{sub}': {' '.join(rest)}. Usage: swapacc {cli} best [group|any]")
            return 1
        return 0 if rotate(spec, rest[0] if rest else None, force=force, mode="best") else 1
    elif sub in ["rm", "remove", "delete", "d"]:
        if len(rest) != 1:
            print(f"❌ Specify one account alias: swapacc {cli} rm <alias>")
            return 1
        return 0 if delete_account(spec, rest[0]) else 1
    elif sub in ["sync", "sync-phone", "sy"]:
        target, port, ok = parse_sync_args(rest, sub)
        if not ok:
            return 1
        return 0 if sync_plugins(plugins, [cli], target=target, port=port) else 1
    elif not rest and not raw_sub.startswith("-"):
        return 0 if switch_to(spec, raw_sub) else 1
    else:
        print(f"Unknown subcommand for '{cli}': {raw_sub}")
        print_help(plugins)
        return 1


def resolve_plugin_for_command(plugins: dict, cmd_name: str):
    """Match a CLI executable name (e.g. 'agy', 'codext'->'codex', 'claude') to a plugin."""
    base = Path(cmd_name).name.lower()
    if base in plugins:
        return plugins[base]
    aliases = {"antigravity": "agy", "codext": "codex"}
    if base in aliases and aliases[base] in plugins:
        return plugins[aliases[base]]
    for spec in plugins.values():
        bins = [Path(b).name.lower() for b in (spec.get("cli_bins") or [])]
        if base in bins:
            return spec
    return None


def cmd_hook_info(plugins: dict, cmd_name: str) -> int:
    """Machine-readable hook metadata for external runners like airlink."""
    spec = resolve_plugin_for_command(plugins, cmd_name)
    if not spec:
        print("{}")
        return 1
    _, token_file, accounts_dir, companion_path = plugin_paths(spec)
    active = get_active_info(spec)
    payload = {
        "plugin": spec["name"],
        "display_name": spec.get("display_name", spec["name"]),
        "token_file": str(token_file),
        "accounts_dir": str(accounts_dir),
        "companion_file": str(companion_path) if companion_path else None,
        "active": active if (active and "error" not in active) else None,
    }
    print(json.dumps(payload))
    return 0


def cmd_summary_json(plugins: dict) -> int:
    out = {}
    for name in sorted(plugins):
        spec = plugins[name]
        active = get_active_info(spec)
        out[name] = active if (active and "error" not in active) else None
    print(json.dumps(out))
    return 0


def cmd_cache_clear(plugins: dict, cli_name: str | None = None) -> int:
    if cli_name is not None:
        cli = cli_name.lower()
        if cli not in plugins:
            print(f"❌ Unknown CLI plugin: {cli_name}")
            return 1
        with _quota_cache_lock:
            cache = load_json_file(QUOTA_CACHE)
            prefix = f"{cli}:"
            trimmed = {k: v for k, v in cache.items() if not k.startswith(prefix)}
            if trimmed:
                save_json_file(QUOTA_CACHE, trimmed)
            elif QUOTA_CACHE.exists():
                QUOTA_CACHE.unlink()
        print(f"🗑️ [{cli}] Cleared quota cache.")
        return 0
    with _quota_cache_lock:
        if QUOTA_CACHE.exists():
            QUOTA_CACHE.unlink()
    print("🗑️ Cleared quota cache.")
    return 0


def cmd_save_all(plugins: dict) -> int:
    saved_new = 0
    refreshed = 0
    failed = 0
    for name in sorted(plugins):
        spec = plugins[name]
        active = get_active_info(spec)
        if not active:
            continue
        if "error" in active:
            print(f"❌ [{name}] active token unreadable: {active['error']}")
            failed += 1
            continue
        identity_key = active.get("identity_key", "")
        already_saved = bool(identity_key and find_aliases_by_identity(spec, identity_key))
        if save_current(spec):
            if already_saved:
                refreshed += 1
            else:
                saved_new += 1
        else:
            failed += 1
    if saved_new == 0 and refreshed == 0 and failed == 0:
        print("No active accounts detected.")
        return 0
    parts = []
    if saved_new:
        parts.append(f"{saved_new} new saved")
    if refreshed:
        parts.append(f"{refreshed} refreshed")
    if failed:
        parts.append(f"{failed} failed")
    icon = "⚠️" if failed else "✅"
    print(f"\n{icon} swapacc save: {', '.join(parts)}.")
    return 1 if failed else 0


def cmd_doctor(plugins: dict) -> int:
    issues = []
    total_saved = 0
    now = time.time()
    for name in sorted(plugins):
        spec = plugins[name]
        _, _, accounts_dir, _ = plugin_paths(spec)
        active = get_active_info(spec)
        saved = list_saved_accounts(spec)
        total_saved += len(saved)
        saved_ids = {info["identity_key"] for _, info in saved if info and "error" not in info}
        if active and "error" in active:
            issues.append(f"❌ [{name}] active token unreadable: {active['error']}")
        elif active:
            if active["identity_key"] not in saved_ids:
                issues.append(f"⚠️ [{name}] active account ({active['label']}) is unsaved — run 'swapacc {name} s'")
            if not active.get("has_refresh"):
                exp = parse_iso(active.get("expiry"))
                if exp and exp < now:
                    issues.append(f"⚠️ [{name}] active token expired — run '{name}' or 'airlink login {name}' to refresh")
        seen_ids = {}
        comp = spec.get("companion_json")
        snap_name = comp.get("snapshot_file", "account.json") if isinstance(comp, dict) else None
        for alias, info in saved:
            if not info or "error" in info:
                issues.append(f"❌ [{name}] {alias}: {(info or {}).get('error', 'missing')}")
                continue
            seen_ids.setdefault(info["identity_key"], []).append((alias, info["label"]))
            if snap_name and not (accounts_dir / alias / snap_name).is_file():
                issues.append(f"⚠️ [{name}] {alias}: missing companion file ({snap_name})")
            if not info.get("has_refresh"):
                exp = parse_iso(info.get("expiry"))
                if exp and exp < now:
                    issues.append(f"⚠️ [{name}] {alias}: token expired (switch & run '{name}' or 'airlink login {name}')")
        for _, entries in seen_ids.items():
            if len(entries) > 1:
                aliases = ", ".join(a for a, _ in entries)
                issues.append(f"⚠️ [{name}] duplicate identity ({entries[0][1]}) saved as: {aliases}")
    if QUOTA_CACHE.exists() and (QUOTA_CACHE.stat().st_mode & 0o777) != 0o600:
        issues.append(f"⚠️ quota cache permissions are {oct(QUOTA_CACHE.stat().st_mode & 0o777)} (expected 0o600)")
    if not issues:
        print(f"✅ swapacc doctor: all {total_saved} saved account(s) across {len(plugins)} plugins look healthy.")
        return 0
    for issue in issues:
        print(f"  {issue}")
    print(f"⚠️ swapacc doctor: found {len(issues)} issue(s).")
    return 1


def cmd_statusline(plugins: dict, cli_name: str | None = None) -> int:
    if cli_name is not None:
        cli = cli_name.lower()
        if cli not in plugins:
            return 1
        targets = [cli]
    else:
        targets = sorted(plugins)
    cache = load_json_file(QUOTA_CACHE)
    parts = []
    for name in targets:
        spec = plugins[name]
        active = get_active_info(spec)
        if not active or "error" in active:
            continue
        saved = list_saved_accounts(spec)
        alias = next((a for a, info in saved if info and info.get("identity_key") == active["identity_key"]), active.get("label", "?"))
        entry = cache.get(quota_cache_key(spec, active["identity_key"]))
        if isinstance(entry, dict) and entry.get("windows"):
            parts.append(f"{name}:{alias} {usable_left(entry['windows']):.0f}%")
        else:
            parts.append(f"{name}:{alias}")
    if parts:
        print(" · ".join(parts))
    return 0


def run_cli(argv: list[str]) -> int:
    plugins = load_plugins()
    if argv == ["--hook-info", argv[1]] if len(argv) == 2 else False:
        return cmd_hook_info(plugins, argv[1])
    if argv == ["--summary-json"]:
        return cmd_summary_json(plugins)
    if argv and argv[0] == "--statusline" and len(argv) <= 2:
        return cmd_statusline(plugins, argv[1] if len(argv) == 2 else None)

    if any(a in ["-h", "--help"] for a in argv):
        print_help(plugins)
        return 0

    force = any(a in ("-f", "--force") for a in argv)
    argv = [a for a in argv if a not in ("-f", "--force")]

    if not argv:
        cmd_summary(plugins, force=force)
        print("  \033[0;90mswapacc l · every account    swapacc <cli> n · rotate    swapacc -h · help\033[0m\n")
        return 0

    first = argv[0].lower()
    rest = argv[1:]

    if first == "help":
        print_help(plugins)
        return 0
    elif first in ["list", "l", "ls"] and not rest:
        cmd_list_all(plugins, force=force)
        return 0
    elif first in ["save", "s", "save-all"]:
        if rest:
            print(f"Usage: swapacc {first}")
            return 1
        return cmd_save_all(plugins)
    elif first == "doctor" and not rest:
        return cmd_doctor(plugins)
    elif first == "cache":
        if rest and rest[0] == "clear" and len(rest) <= 2:
            return cmd_cache_clear(plugins, rest[1] if len(rest) == 2 else None)
        print("Usage: swapacc cache clear [<cli>]")
        return 1
    elif first in ["plugins", "plugin"]:
        if not rest or rest == ["list"]:
            cmd_plugins(plugins)
            return 0
        if len(rest) == 2 and rest[0] == "init":
            return 0 if init_custom_plugin(rest[1]) else 1
        print("Usage: swapacc plugins | swapacc plugin init <name>")
        return 1
    elif first in ["sync", "sync-phone", "sy"]:
        target, port, ok = parse_sync_args(rest, first)
        if not ok:
            return 1
        return 0 if sync_plugins(plugins, sorted(plugins), target=target, port=port) else 1
    elif first in plugins:
        return run_cli_subcommand(plugins, plugins[first], rest, force=force)
    else:
        print(f"Unknown CLI plugin or command: {argv[0]}")
        print_help(plugins)
        return 1


def main():
    sys.exit(run_cli(sys.argv[1:]))


if __name__ == "__main__":
    main()
