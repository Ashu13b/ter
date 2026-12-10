#!/usr/bin/env python3
"""airlink: Universal cross-device auth bridge & terminal URL toolkit.

Provides standalone modular tools and unified orchestration:
  airlink [options] [node] <command...>   Run CLI, capture auth URL, serve gateway/relay, inject code or replay 127.0.0.1 callback
  airlink catch <gateway_url>             Phone B companion: catch 127.0.0.1 redirect automatically and relay back to Phone A
  url-heal [options] [text]               Repair and un-mangle soft-wrapped & WhatsApp URLs
  qr [options] [text]                     Generate ASCII QR code (auto-heals URLs & clipboard)
  auth-code [options] [text]              Extract OAuth authorization code from redirect URLs or chat text
"""

import argparse
import atexit
import fcntl
import hmac
import html as html_mod
import http.server
import json
import os
import pty
import re
import secrets
import select
import shlex
import shutil
import signal
import socket
import socketserver
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tty
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


# ─────────────────────────────────────────────────────────────────────────────
# 1. Clipboard & swapacc Plugin Hook Helpers
# ─────────────────────────────────────────────────────────────────────────────

def get_clipboard() -> str:
    """Read text from system/Termux clipboard."""
    if shutil.which("termux-clipboard-get"):
        try:
            res = subprocess.run(["termux-clipboard-get"], capture_output=True, text=True, timeout=3)
            if res.returncode == 0:
                return res.stdout or ""
        except Exception:
            pass
    if shutil.which("xclip"):
        try:
            res = subprocess.run(["xclip", "-selection", "clipboard", "-o"], capture_output=True, text=True, timeout=3)
            if res.returncode == 0:
                return res.stdout or ""
        except Exception:
            pass
    if shutil.which("wl-paste"):
        try:
            res = subprocess.run(["wl-paste"], capture_output=True, text=True, timeout=3)
            if res.returncode == 0:
                return res.stdout or ""
        except Exception:
            pass
    return ""


def set_clipboard(text: str) -> bool:
    """Write text to system/Termux clipboard."""
    if not text:
        return False
    if shutil.which("termux-clipboard-set"):
        try:
            res = subprocess.run(["termux-clipboard-set"], input=text.encode("utf-8"), timeout=3)
            return res.returncode == 0
        except Exception:
            pass
    if shutil.which("xclip"):
        try:
            res = subprocess.run(["xclip", "-selection", "clipboard"], input=text.encode("utf-8"), timeout=3)
            return res.returncode == 0
        except Exception:
            pass
    if shutil.which("wl-copy"):
        try:
            res = subprocess.run(["wl-copy"], input=text.encode("utf-8"), timeout=3)
            return res.returncode == 0
        except Exception:
            pass
    return False


def _find_swapacc_script() -> Path | None:
    for cand in (
        Path(__file__).resolve().parent / "swapacc.py",
        Path.home() / ".local" / "bin" / "swapacc",
        Path.home() / ".shell.d" / "user" / "swapacc.py",
    ):
        if cand.is_file():
            return cand
    return None


def query_swapacc_hook(cmd_name: str) -> dict | None:
    """Query swapacc for plugin metadata matching cmd_name (returns None if unknown/unavailable)."""
    script = _find_swapacc_script()
    if not script or not cmd_name:
        return None
    try:
        res = subprocess.run(
            [sys.executable, str(script), "--hook-info", cmd_name],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            if isinstance(data, dict) and data.get("plugin"):
                return data
    except Exception:
        pass
    return None


def get_swapacc_summary() -> dict:
    """Fetch active account summary across all swapacc plugins."""
    script = _find_swapacc_script()
    if not script:
        return {}
    try:
        res = subprocess.run(
            [sys.executable, str(script), "--summary-json"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            return data if isinstance(data, dict) else {}
    except Exception:
        pass
    return {}


def trigger_swapacc_save(plugin_name: str):
    """Trigger swapacc <plugin> save when an auth token is created/updated."""
    script = _find_swapacc_script()
    if not script or not plugin_name:
        return
    try:
        print(f"\n💾 Auto-saving {plugin_name} session via swapacc...")
        subprocess.run([sys.executable, str(script), plugin_name, "save"])
        print(f"💡 Tip: Run 'swapacc {plugin_name} sy <host>' (or 'swapacc sy') to sync with your VM.\n")
    except Exception:
        pass


# ─────────────────────────────────────────────────────────────────────────────
# 2. URL Healer, Extractor & Loopback Callback Parser
# ─────────────────────────────────────────────────────────────────────────────

def trim_url_artifacts(url: str) -> str:
    """Strip trailing punctuation, quotes, or box borders attached to a URL."""
    if not url:
        return ""
    m = re.search(r"https?://", url[8:])
    if m:
        url = url[:8 + m.start()]
    url = re.sub(r"[^A-Za-z0-9_\-./~:#@!$&*+,;=%?]+$", "", url)
    while url and url[-1] in ")].'\"`>,;":
        url = url[:-1]
    return url


def validate_oauth_url(url: str) -> str:
    """Deduplicate repeated query parameters in OAuth URLs."""
    if not url or "?" not in url:
        return url
    m_dup = re.search(r"https?://", url[8:])
    if m_dup:
        url = url[:8 + m_dup.start()]
    parsed = urllib.parse.urlparse(url)
    if "accounts.google.com" not in parsed.netloc:
        return url
    seen_keys = set()
    unique_params = []
    for k, v in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True):
        if k not in seen_keys:
            seen_keys.add(k)
            unique_params.append((k, v))
    new_query = urllib.parse.urlencode(unique_params, safe="+")
    return urllib.parse.urlunparse((
        parsed.scheme,
        parsed.netloc,
        parsed.path,
        parsed.params,
        new_query,
        parsed.fragment,
    ))


def is_complete_url(url: str) -> bool:
    """Verify that URL is complete and not a partial stream chunk."""
    if not url:
        return False
    if "accounts.google.com" in url:
        return bool("client_id=" in url and "redirect_uri=" in url and "state=" in url and len(url) > 150)
    return len(url) > 25


def heal_url(raw: str) -> str:
    """Repair soft-wrapped, newline-split, or WhatsApp-damaged URLs."""
    if not raw:
        return ""
    text = raw.strip()
    m = re.search(r"https?://", text)
    if not m:
        return ""
    cand = text[m.start():]
    cleaned = re.sub(r"[\r\n\t]+", "", cand)
    healed = "".join(cleaned.split())
    m_dup = re.search(r"https?://", healed[8:])
    if m_dup:
        healed = healed[:8 + m_dup.start()]
    healed = trim_url_artifacts(healed)
    return validate_oauth_url(healed)


def extract_url_from_stream(text: str) -> str | None:
    """Detect and extract full URLs from live terminal output streams."""
    if not text:
        return None
    ansi_escape = re.compile(r"\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])")
    clean_text = ansi_escape.sub("", text)

    lines = [l.strip() for l in clean_text.splitlines() if l.strip()]
    for i, line in enumerate(lines):
        m = re.search(r"https?://\S+", line)
        if m:
            full_url = m.group(0)
            for next_line in lines[i + 1:]:
                if not next_line:
                    break
                if "https://" in next_line or "http://" in next_line:
                    break
                if any(w in next_line.lower() for w in [
                    "lines)", "navigate", "select", "enter", "shift+", "browser",
                    "code:", "paste", "copy", "press any key", "signing in"
                ]):
                    break
                if " " in next_line:
                    break
                if re.match(r"^[A-Za-z0-9_\-./~:#@!$&*+,;=%?]+$", next_line):
                    full_url += next_line
                    if "accounts.google.com" in full_url and "state=" in full_url:
                        m_state = re.search(r"[?&]state=([A-Za-z0-9_\-=]{16,})", full_url)
                        if m_state:
                            break
                else:
                    break

            full_url = validate_oauth_url(trim_url_artifacts(full_url))
            if is_complete_url(full_url):
                return full_url

    matches = re.findall(r"https?://[A-Za-z0-9_\-./~:#@!$&*+,;=%?]+", clean_text)
    if matches:
        keywords = ["oauth", "login", "auth", "token", "code", "device", "state=", "signin", "authorize"]
        for m in reversed(matches):
            trimmed = validate_oauth_url(trim_url_artifacts(m))
            if any(k in trimmed.lower() for k in keywords) and not trimmed.endswith(("&", "=", "?")) and is_complete_url(trimmed):
                return trimmed

    healed = heal_url(clean_text)
    if is_complete_url(healed):
        return healed
    return None


def extract_loopback_redirect(oauth_url: str) -> dict | None:
    """If oauth_url specifies a localhost/127.0.0.1 redirect_uri with a port, return its details."""
    if not oauth_url or "?" not in oauth_url:
        return None
    try:
        parsed = urllib.parse.urlparse(oauth_url)
        qs = urllib.parse.parse_qs(parsed.query)
        raw_redir = (qs.get("redirect_uri") or [""])[0]
        if not raw_redir:
            return None
        r = urllib.parse.urlparse(raw_redir)
        if r.scheme in ("http", "https") and r.hostname in ("127.0.0.1", "localhost", "::1") and r.port:
            return {"port": r.port, "path": r.path or "/", "redirect_uri": raw_redir}
    except Exception:
        pass
    return None


def extract_loopback_callback_url(text: str) -> str:
    """Return a clean loopback callback URL if text contains http(s)://(127.0.0.1|localhost):port/...?code=..."""
    if not text:
        return ""
    healed = heal_url(text)
    if not healed:
        return ""
    try:
        p = urllib.parse.urlparse(healed)
        if p.scheme not in ("http", "https") or p.hostname not in ("127.0.0.1", "localhost", "::1") or not p.port:
            return ""
        qs = urllib.parse.parse_qs(p.query)
        if "code" in qs or "error" in qs or "access_token" in qs:
            return healed
    except Exception:
        pass
    return ""


def replay_loopback_callback(callback_url: str, expected_port: int | None = None) -> tuple[bool, str]:
    """Replay a browser loopback redirect URL into Phone A's local OAuth listener."""
    try:
        p = urllib.parse.urlparse(callback_url)
        port = expected_port or p.port
        if not port:
            return False, "Missing callback port"
        local_url = urllib.parse.urlunparse(("http", f"127.0.0.1:{port}", p.path or "/", p.params, p.query, ""))
        req = urllib.request.Request(local_url, method="GET")
        with urllib.request.urlopen(req, timeout=10) as resp:
            return (200 <= resp.status < 400), f"HTTP {resp.status}"
    except urllib.error.HTTPError as e:
        return (200 <= e.code < 400), f"HTTP {e.code}"
    except Exception as e:
        return False, str(e)


# ─────────────────────────────────────────────────────────────────────────────
# 3. Auth Code Extractor
# ─────────────────────────────────────────────────────────────────────────────

def extract_auth_code(text: str) -> str:
    """Extract OAuth authorization code from query strings, URLs, or chat text."""
    if not text:
        return ""
    clean = text.strip()

    m = re.search(r"[?&]code=([^&\s\"'>]+)", clean)
    if m:
        val = urllib.parse.unquote(m.group(1)).strip().strip("'\"<>")
        if re.match(r"^[A-Za-z0-9_\-./+=]{10,512}$", val):
            return val

    m = re.search(r"4/[A-Za-z0-9_\-]{10,512}", clean)
    if m:
        return m.group(0).strip().strip("'\"<>")

    raw = clean.strip("'\"<>")
    if not re.search(r"\s", raw):
        if len(raw) >= 10 and re.match(r"^[A-Za-z0-9_\-./+=]{10,512}$", raw):
            return raw

    return ""


def normalize_auth_submission(raw_input: str, allow_callback_url: bool = True) -> tuple[str, str]:
    """Normalize user/browser submission into ('callback', url) or ('code', code) or ('', '')."""
    if not raw_input or "\n" in raw_input.strip() and "http" not in raw_input:
        pass
    if allow_callback_url:
        cb = extract_loopback_callback_url(raw_input)
        if cb and not any(c in cb for c in ("\n", "\r", "\x00")):
            return "callback", cb
    code = extract_auth_code(raw_input)
    if code and re.match(r"^[A-Za-z0-9_\-./+=]{10,512}$", code):
        return "code", code
    return "", ""


def strip_paste_markers(text: str) -> str:
    """Drop bracketed-paste markers and surrounding whitespace from terminal input."""
    return text.replace("\x1b[200~", "").replace("\x1b[201~", "").strip()


def is_pasted_auth(text: str) -> bool:
    """True when a single terminal read looks like a pasted code/redirect URL, not keystrokes."""
    clean = strip_paste_markers(text)
    if len(clean) < 10 or "\x1b" in clean:
        return False
    kind, _ = normalize_auth_submission(clean, allow_callback_url=True)
    return bool(kind)


# ─────────────────────────────────────────────────────────────────────────────
# 4. QR Code Engine
# ─────────────────────────────────────────────────────────────────────────────

def render_qr(data: str, invert: bool = True, border: int = 1) -> bool:
    """Display ASCII QR code in the terminal with newline and column safety."""
    try:
        import qrcode
        import io
        qr = qrcode.QRCode(border=border)
        qr.add_data(data)
        cols = shutil.get_terminal_size((80, 24)).columns
        sio = io.StringIO()
        qr.print_ascii(out=sio, invert=invert)
        lines = sio.getvalue().splitlines()
        max_w = max(len(l) for l in lines) if lines else 0
        if cols < max_w:
            sys.stdout.write(
                f"\r\n\033[1;33m⚠️ Terminal width ({cols} cols) is narrower than QR code ({max_w} cols).\033[0m\r\n"
                "\033[0;33m   Pinch/zoom out font for Phone B to scan cleanly.\033[0m\r\n\r\n"
            )
        for l in lines:
            sys.stdout.write(l + "\r\n")
        sys.stdout.flush()
        return True
    except ImportError:
        if shutil.which("qr"):
            subprocess.run(["qr", data])
            return True
        sys.stderr.write("❌ python 'qrcode' package not installed. Run: pip install qrcode\r\n")
        return False
    except Exception as e:
        sys.stderr.write(f"❌ Failed to render QR: {e}\r\n")
        return False


# ─────────────────────────────────────────────────────────────────────────────
# 5. Network Discovery & Reverse Relay (LAN / Tailscale / cloudflared / SSH VM)
# ─────────────────────────────────────────────────────────────────────────────

EXCLUDE_IFACE_PREFIXES = ("rmnet", "vgate", "tun", "tap", "dummy", "ppp", "p2p", "sit", "ip_vti", "ip6", "lo")


def get_lan_ip() -> str | None:
    """Discover local reachable IP (Wi-Fi, hotspot gateway, or Tailscale route)."""
    try:
        res = subprocess.run(["ifconfig"], capture_output=True, text=True, timeout=2)
        out = res.stdout or ""
        ifaces = {}
        for block in out.split("\n\n"):
            lines = block.strip().splitlines()
            if not lines:
                continue
            name = lines[0].split(":")[0].strip()
            m = re.search(r"inet\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)", block)
            if m:
                ifaces[name] = m.group(1)

        for pref in ["ap0", "wlan0", "swlan0", "rndis0", "wlan1"]:
            if pref in ifaces and not ifaces[pref].startswith("127."):
                return ifaces[pref]

        for name, ip in ifaces.items():
            if any(name.startswith(ex) for ex in EXCLUDE_IFACE_PREFIXES):
                continue
            if ip.startswith("192.168."):
                return ip

        for name, ip in ifaces.items():
            if ip.startswith("100.") or "tailscale" in name:
                return ip

        for name, ip in ifaces.items():
            if any(name.startswith(ex) for ex in EXCLUDE_IFACE_PREFIXES):
                continue
            if ip.startswith("10.") or (ip.startswith("172.") and 16 <= int(ip.split(".")[1]) <= 31 and not ip.startswith("172.30.")):
                return ip
    except Exception:
        pass

    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        if ip and not ip.startswith("127.") and not ip.startswith("172.30.") and (ip.startswith("192.168.") or ip.startswith("10.") or ip.startswith("100.")):
            return ip
    except Exception:
        pass
    return None


class RelayTunnel:
    """Manages an optional public relay tunnel (cloudflared or SSH VM forwarder) to local gateway."""

    def __init__(self, local_port: int, ssh_host: str | None = None):
        self.local_port = local_port
        self.ssh_host = ssh_host
        self.proc = None
        self.public_base_url: str | None = None

    def start(self) -> str | None:
        if self.ssh_host:
            return self._start_ssh_relay(self.ssh_host)
        if shutil.which("cloudflared"):
            url = self._start_cloudflared()
            if url:
                return url
        fallback_host = os.environ.get("TER_REMOTE") or os.environ.get("TNL_REMOTE")
        if fallback_host and shutil.which("ssh"):
            return self._start_ssh_relay(fallback_host)
        return None

    def _start_cloudflared(self) -> str | None:
        try:
            self.proc = subprocess.Popen(
                ["cloudflared", "tunnel", "--no-autoupdate", "--url", f"http://127.0.0.1:{self.local_port}"],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
            deadline = time.time() + 12
            url_found = None
            while time.time() < deadline and self.proc.poll() is None:
                r, _, _ = select.select([self.proc.stdout], [], [], 0.25)
                if self.proc.stdout in r:
                    line = self.proc.stdout.readline()
                    if not line:
                        break
                    m = re.search(r"https://[a-z0-9\-]+\.trycloudflare\.com", line)
                    if m:
                        url_found = m.group(0)
                        break
            if url_found:
                self.public_base_url = url_found
                return url_found
            self.stop()
        except Exception:
            self.stop()
        return None

    def _start_ssh_relay(self, host: str) -> str | None:
        """Open a reverse SSH tunnel + public ephemeral TCP forwarder on remote host (works with GatewayPorts no)."""
        if not host or host.startswith("-") or not re.fullmatch(r"[A-Za-z0-9_.\-@:]+", host):
            return None
        r_loop = secrets.randbelow(10000) + 32000
        r_pub = r_loop + 1
        # Tiny remote forwarder binds 0.0.0.0:r_pub -> 127.0.0.1:r_loop and prints READY:<ip>
        remote_py = (
            "import socket,sys,threading,urllib.request; "
            f"lp,pp={r_loop},{r_pub}; "
            "srv=socket.socket(); srv.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); "
            "srv.bind(('0.0.0.0',pp)); srv.listen(16); "
            "ip=os.environ.get('SSH_CONNECTION','').split()[2] if 'SSH_CONNECTION' in __import__('os').environ else ''; "
            "print('READY:'+ip,flush=True); "
            "def pipe(a,b):\n"
            " try:\n"
            "  while True:\n"
            "   d=a.recv(4096)\n"
            "   if not d: break\n"
            "   b.sendall(d)\n"
            " except Exception: pass\n"
            " finally:\n"
            "  try: a.close()\n"
            "  except Exception: pass\n"
            "  try: b.close()\n"
            "  except Exception: pass\n"
            "while True:\n"
            " c,_=srv.accept(); u=socket.socket(); u.connect(('127.0.0.1',lp)); "
            " threading.Thread(target=pipe,args=(c,u),daemon=True).start(); "
            " threading.Thread(target=pipe,args=(u,c),daemon=True).start()"
        )
        try:
            self.proc = subprocess.Popen(
                [
                    "ssh", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
                    "-R", f"127.0.0.1:{r_loop}:127.0.0.1:{self.local_port}",
                    "--", host, f"python3 -c {shlex.quote(remote_py)}",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
            )
            deadline = time.time() + 10
            while time.time() < deadline and self.proc.poll() is None:
                r, _, _ = select.select([self.proc.stdout], [], [], 0.25)
                if self.proc.stdout in r:
                    line = self.proc.stdout.readline().strip()
                    if line.startswith("READY:"):
                        vm_ip = line.split(":", 1)[1].strip() or host
                        self.public_base_url = f"http://{vm_ip}:{r_pub}"
                        return self.public_base_url
            self.stop()
        except Exception:
            self.stop()
        return None

    def stop(self):
        if self.proc:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=2)
            except Exception:
                try:
                    self.proc.kill()
                except Exception:
                    pass
            self.proc = None


# ─────────────────────────────────────────────────────────────────────────────
# 6. AirLink Mobile Gateway (Web Server)
# ─────────────────────────────────────────────────────────────────────────────

class AirLinkGatewayHandler(http.server.BaseHTTPRequestHandler):
    target_url: str = ""
    command_name: str = "CLI"
    auth_token: str = ""
    loopback_port: int | None = None
    loopback_path: str = "/"
    on_code_callback = None

    def log_message(self, format, *args):
        pass

    def _verify_token(self, supplied_token: str) -> bool:
        return bool(self.auth_token) and hmac.compare_digest(supplied_token or "", self.auth_token)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        supplied_token = qs.get("token", [""])[0]

        if not self._verify_token(supplied_token):
            self.send_response(403)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"403 Forbidden: Invalid or missing AirLink session token.\n")
            return

        if parsed.path == "/meta":
            payload = {
                "oauth_url": self.target_url,
                "command": self.command_name,
                "loopback_port": self.loopback_port,
                "loopback_path": self.loopback_path,
            }
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.end_headers()
            self.wfile.write(json.dumps(payload).encode("utf-8"))
            return

        loopback_note = ""
        if self.loopback_port:
            loopback_note = (
                f'<p style="color:#fbbf24;font-size:12px;">Note: After login, the browser may fail to load '
                f'<code>127.0.0.1:{self.loopback_port}</code>. Copy that address bar URL and paste it below.</p>'
            )

        html = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<title>AirLink Auth Gateway</title>
<style>
  * {{ box-sizing: border-box; margin: 0; padding: 0; }}
  body {{
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
    background: #101216;
    color: #e4e7eb;
    display: flex;
    justify-content: center;
    align-items: center;
    min-height: 100vh;
    padding: 16px;
  }}
  .card {{
    background: #181b21;
    border: 1px solid #282d37;
    border-radius: 16px;
    padding: 24px;
    max-width: 440px;
    width: 100%;
    box-shadow: 0 12px 32px rgba(0,0,0,0.4);
    text-align: center;
  }}
  .badge {{
    display: inline-block;
    padding: 4px 10px;
    background: #1e293b;
    color: #38bdf8;
    border-radius: 12px;
    font-size: 12px;
    font-weight: 600;
    margin-bottom: 12px;
    letter-spacing: 0.5px;
  }}
  h1 {{ font-size: 20px; font-weight: 700; margin-bottom: 8px; color: #f8fafc; }}
  p {{ font-size: 13px; color: #94a3b8; line-height: 1.5; margin-bottom: 14px; }}
  .btn-login {{
    display: block;
    width: 100%;
    padding: 14px 20px;
    background: #2563eb;
    color: #ffffff;
    text-decoration: none;
    border-radius: 10px;
    font-weight: 600;
    font-size: 15px;
    margin-bottom: 20px;
    box-shadow: 0 4px 14px rgba(37,99,235,0.3);
  }}
  .divider {{
    display: flex;
    align-items: center;
    color: #475569;
    font-size: 11px;
    font-weight: 700;
    text-transform: uppercase;
    margin: 16px 0;
  }}
  .divider::before, .divider::after {{
    content: ""; flex: 1; border-bottom: 1px solid #282d37;
  }}
  .divider span {{ padding: 0 10px; }}
  textarea {{
    width: 100%;
    height: 80px;
    background: #0d1117;
    color: #f1f5f9;
    border: 1px solid #334155;
    border-radius: 10px;
    padding: 12px;
    font-size: 13px;
    font-family: monospace;
    resize: none;
    margin-bottom: 14px;
    outline: none;
  }}
  textarea:focus {{ border-color: #38bdf8; }}
  .btn-submit {{
    width: 100%;
    padding: 14px;
    background: #10b981;
    color: #064e3b;
    border: none;
    border-radius: 10px;
    font-size: 15px;
    font-weight: 700;
    cursor: pointer;
    box-shadow: 0 4px 14px rgba(16,185,129,0.25);
  }}
</style>
</head>
<body>
<div class="card">
  <div class="badge">⚡ AIRLINK AUTH GATEWAY</div>
  <h1>{html_mod.escape(self.command_name)} Authentication</h1>
  <p>Step 1: Open authentication in your browser:</p>
  <a class="btn-login" href="{html_mod.escape(self.target_url)}" target="_blank">🔑 Open Sign-In Page</a>
  {loopback_note}
  <div class="divider"><span>Step 2</span></div>
  <p>When sign-in finishes, paste the authorization code or redirect URL below:</p>
  <form method="POST" action="/submit">
    <input type="hidden" name="token" value="{self.auth_token}">
    <textarea name="code" placeholder="Paste authorization code or http://127.0.0.1:... redirect URL..." required></textarea>
    <button class="btn-submit" type="submit">🚀 Deliver Back to Terminal</button>
  </form>
</div>
</body>
</html>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(html.encode("utf-8"))

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path != "/submit":
            self.send_response(404)
            self.end_headers()
            return

        length = int(self.headers.get("Content-Length", 0))
        if length <= 0 or length > 8192:
            self.send_response(400)
            self.end_headers()
            return

        body = self.rfile.read(length).decode("utf-8", errors="ignore")
        params = urllib.parse.parse_qs(body)
        supplied_token = params.get("token", [""])[0] or urllib.parse.parse_qs(parsed.query).get("token", [""])[0]

        if not self._verify_token(supplied_token):
            self.send_response(403)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"403 Forbidden: Invalid or missing AirLink session token.\n")
            return

        raw_input = params.get("code", [""])[0]
        kind, payload = normalize_auth_submission(raw_input, allow_callback_url=True)

        if not kind or not payload:
            self.send_response(400)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(
                b'<html><body style="background:#101216;color:#f87171;padding:30px;font-family:sans-serif;">'
                b"<h2>400 Bad Request</h2><p>Invalid authorization code or callback URL format. Please try again.</p></body></html>"
            )
            return

        if self.on_code_callback:
            self.on_code_callback(payload)

        resp = """<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Delivered</title>
<style>
  body { background: #101216; color: #10b981; font-family: -apple-system, sans-serif; display: flex; justify-content: center; align-items: center; min-height: 100vh; text-align: center; padding: 20px; }
  .box { background: #181b21; border: 1px solid #10b981; border-radius: 16px; padding: 32px; max-width: 380px; }
  h2 { margin-bottom: 10px; }
  p { color: #94a3b8; font-size: 14px; }
</style>
</head>
<body>
<div class="box">
  <h2>✔ Delivered!</h2>
  <p>The primary device received the response and is finishing login. You can close this tab.</p>
</div>
</body>
</html>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(resp.encode("utf-8"))


class AirLinkServer:
    def __init__(self, target_url: str, command_name: str, on_code_received, loopback_info: dict | None = None):
        self.target_url = target_url
        self.command_name = command_name
        self.on_code_received = on_code_received
        self.loopback_info = loopback_info or {}
        self.auth_token = secrets.token_urlsafe(16)
        self.server = None
        self.thread = None
        self.port = 8888
        self.lan_ip = get_lan_ip() or "127.0.0.1"

    def start(self):
        callback_func = staticmethod(self.on_code_received) if self.on_code_received else None
        handler_cls = type(
            "CustomAirLinkHandler",
            (AirLinkGatewayHandler,),
            {
                "target_url": self.target_url,
                "command_name": self.command_name,
                "on_code_callback": callback_func,
                "auth_token": self.auth_token,
                "loopback_port": self.loopback_info.get("port"),
                "loopback_path": self.loopback_info.get("path", "/"),
            },
        )
        for attempt_port in range(8888, 8910):
            try:
                self.server = socketserver.TCPServer(("0.0.0.0", attempt_port), handler_cls)
                self.port = attempt_port
                break
            except OSError:
                continue

        if not self.server:
            return None

        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        return f"http://{self.lan_ip}:{self.port}/?token={self.auth_token}"

    def stop(self):
        if self.server:
            try:
                self.server.shutdown()
                self.server.server_close()
            except Exception:
                pass


# ─────────────────────────────────────────────────────────────────────────────
# 7. Phone B Companion ('airlink catch')
# ─────────────────────────────────────────────────────────────────────────────

def run_catch_cli(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="airlink catch",
        description="Phone B companion: catch 127.0.0.1 OAuth callback and relay back to Phone A's AirLink gateway",
    )
    parser.add_argument("gateway_url", nargs="?", help="AirLink gateway/relay URL (reads clipboard if omitted)")
    parser.add_argument("--no-open", action="store_true", help="Print OAuth URL instead of opening local browser")
    opts = parser.parse_args(argv)

    gw_url = (opts.gateway_url or get_clipboard()).strip()
    if not gw_url or not gw_url.startswith(("http://", "https://")):
        sys.stderr.write("❌ Provide an AirLink gateway URL (or copy it to clipboard first).\n")
        return 1

    parsed = urllib.parse.urlparse(gw_url)
    token = (urllib.parse.parse_qs(parsed.query).get("token") or [""])[0]
    if not token:
        sys.stderr.write("❌ Gateway URL is missing '?token=...'.\n")
        return 1

    base = f"{parsed.scheme}://{parsed.netloc}"
    meta_url = f"{base}/meta?token={urllib.parse.quote(token)}"
    try:
        with urllib.request.urlopen(meta_url, timeout=8) as resp:
            meta = json.loads(resp.read().decode("utf-8"))
    except Exception as e:
        sys.stderr.write(f"❌ Could not contact AirLink gateway ({meta_url}): {e}\n")
        return 1

    oauth_url = meta.get("oauth_url", "")
    loopback_port = meta.get("loopback_port")
    cmd_name = meta.get("command", "CLI")
    if not oauth_url:
        sys.stderr.write("❌ Gateway returned no OAuth URL.\n")
        return 1

    print(f"\033[1;36m⚡ AirLink Catch ({cmd_name}):\033[0m connected to {base}")

    if not loopback_port:
        print("ℹ️ This flow uses a copy-paste code (no 127.0.0.1 callback).")
        if not opts.no_open and shutil.which("termux-open-url"):
            subprocess.Popen(["termux-open-url", oauth_url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        else:
            print(f"Open: {oauth_url}")
        code = input("Paste authorization code: ").strip()
        if not code:
            return 1
        data = urllib.parse.urlencode({"token": token, "code": code}).encode()
        with urllib.request.urlopen(urllib.request.Request(f"{base}/submit", data=data), timeout=10) as r:
            print("✔ Delivered!" if r.status == 200 else f"❌ Gateway returned {r.status}")
        return 0

    captured = threading.Event()
    result = {"url": "", "error": ""}

    class CatchHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def do_GET(self):
            full_cb = f"http://127.0.0.1:{loopback_port}{self.path}"
            result["url"] = full_cb
            try:
                data = urllib.parse.urlencode({"token": token, "code": full_cb}).encode()
                urllib.request.urlopen(urllib.request.Request(f"{base}/submit", data=data), timeout=10)
                body = (
                    b'<html><body style="background:#101216;color:#10b981;font-family:sans-serif;text-align:center;padding:40px;">'
                    b"<h2>&#10004; Sent back to Phone A!</h2><p>You can close this browser tab.</p></body></html>"
                )
                self.send_response(200)
            except Exception as e:
                result["error"] = str(e)
                body = (
                    b'<html><body style="background:#101216;color:#f87171;font-family:sans-serif;text-align:center;padding:40px;">'
                    b"<h2>Relay Error</h2><p>Could not deliver back to Phone A.</p></body></html>"
                )
                self.send_response(502)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(body)
            captured.set()

    try:
        srv = socketserver.TCPServer(("127.0.0.1", int(loopback_port)), CatchHandler)
    except OSError as e:
        sys.stderr.write(f"❌ Could not bind 127.0.0.1:{loopback_port} on Phone B: {e}\n")
        return 1

    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    print(f"📡 Listening on http://127.0.0.1:{loopback_port} for browser callback...")

    if not opts.no_open and shutil.which("termux-open-url"):
        subprocess.Popen(["termux-open-url", oauth_url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    elif not opts.no_open and shutil.which("xdg-open"):
        subprocess.Popen(["xdg-open", oauth_url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        print(f"\nOpen in browser:\n  {oauth_url}\n")

    try:
        captured.wait(timeout=300)
    except KeyboardInterrupt:
        srv.shutdown()
        srv.server_close()
        return 130

    srv.shutdown()
    srv.server_close()
    if result["error"]:
        sys.stderr.write(f"❌ Failed to relay callback: {result['error']}\n")
        return 1
    if result["url"]:
        print("\033[1;32m✔ Callback captured and relayed back to Phone A!\033[0m")
        return 0
    sys.stderr.write("❌ Timed out waiting for browser redirect.\n")
    return 1


# ─────────────────────────────────────────────────────────────────────────────
# 8. Main Generalized Command Runner
# ─────────────────────────────────────────────────────────────────────────────

BROWSER_OPENERS = (
    "xdg-open", "termux-open-url", "termux-open", "sensible-browser", "x-www-browser", "www-browser",
)


def _resolve_ssh_hosts() -> list[str]:
    hosts = []
    ssh_config = Path.home() / ".ssh" / "config"
    if ssh_config.is_file():
        try:
            for line in ssh_config.read_text().splitlines():
                s = line.strip()
                if s.lower().startswith("host "):
                    for h in s.split()[1:]:
                        if "*" not in h and "?" not in h:
                            hosts.append(h)
        except Exception:
            pass
    return hosts


AIRLINK_HELP_EPILOG = """\
Modes (put before the CLI name; they can be combined):
  airlink <cli>                  Show a QR of a portal page; Phone B signs in and sends the code back
  airlink qr <cli>               Show the sign-in URL itself as a QR (no portal; paste code here)
  airlink login <cli>            Sign in with a new account (backs up the current session)
  airlink login qr <cli>         New account + direct sign-in QR
  airlink logout <cli>           Save the current session via swapacc, then sign out
  airlink catch <portal_url>     Phone B companion: auto-catch 127.0.0.1 redirect

Examples:
  airlink agy                    Run agy with cross-device URL & code bridge
  airlink qr agy                 Scan the Google sign-in QR straight from Phone B
  airlink codex                  Run codex with gateway / 127.0.0.1 callback replay
  airlink --relay codex          Expose gateway over cloudflared/VM relay (no LAN needed)
  airlink myserver gh auth login Run on remote node 'myserver'

Codes can be pasted in the portal or straight into this terminal; the portal
shuts down after the first code. The CLI never opens a browser on this phone
unless you pass --open.

Standalone Tools:
  url-heal                       Fix broken URLs in clipboard
  qr                             Render QR code for clipboard/text
  auth-code                      Extract OAuth code from clipboard URL"""


def run_airlink(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="airlink",
        usage="airlink [login] [qr] [options] [host] <cli> [cli-args...]",
        description="AirLink: Universal cross-device auth bridge & terminal URL toolkit",
        epilog=AIRLINK_HELP_EPILOG,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("args", nargs="*", metavar="[host] <cli> [cli-args]",
                        help="CLI to run (agy, codex, claude, gh auth login...), optionally prefixed by an SSH host")
    parser.add_argument("--qr", action="store_true", help="Render captured OAuth URL directly as QR (skip web gateway)")
    parser.add_argument("--open", action="store_true", help="Open captured URL in local phone browser")
    parser.add_argument("--clip", action="store_true", help="Silently copy captured URL to clipboard")
    parser.add_argument("--local", action="store_true", help="Force local execution (do not treat first arg as SSH host)")
    parser.add_argument("--relay", action="store_const", const="__auto__", default=None, help="Expose gateway via public relay (cloudflared or optional SSH VM host: --relay=host)")
    parser.add_argument("--no-save", action="store_true", help="Do not auto-save token via swapacc")
    parser.add_argument("--no-launch", action="store_true", help="Do not re-launch CLI after reauth completes")
    parser.add_argument("--reauth", "--login", "--new", dest="reauth", action="store_true", help="Start fresh login flow for a swapacc-managed CLI (safely backs up current session)")

    remote_hosts = _resolve_ssh_hosts()
    relay_override = None
    filtered_argv = []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--":
            filtered_argv.extend(argv[i:])
            break
        if arg.startswith("--relay="):
            relay_override = arg.split("=", 1)[1] or "__auto__"
            i += 1
            continue
        if arg == "--relay":
            if i + 2 < len(argv) and argv[i + 1] in remote_hosts:
                relay_override = argv[i + 1]
                i += 2
            else:
                relay_override = "__auto__"
                i += 1
            continue
        filtered_argv.append(arg)
        i += 1

    opts, remaining = parser.parse_known_args(filtered_argv)
    if relay_override is not None:
        opts.relay = relay_override
    raw_args = list(opts.args) + list(remaining)

    if not raw_args:
        parser.print_help()
        summary = get_swapacc_summary()
        active_items = [(k, v["label"]) for k, v in summary.items() if isinstance(v, dict) and v.get("label")]
        if active_items:
            print("\n\033[1;32m● Active CLI Sessions (via swapacc):\033[0m")
            for cli, label in active_items:
                print(f"  {cli:<10} \033[1m{label}\033[0m")
        print("\n" + AIRLINK_HELP_EPILOG)
        return 0

    # Leading mode words combine in any order: airlink login qr agy
    while raw_args and raw_args[0] in ("login", "reauth", "qr"):
        if raw_args[0] == "qr":
            opts.qr = True
        else:
            opts.reauth = True
        raw_args = raw_args[1:]

    if not raw_args:
        sys.stderr.write("❌ Specify a command after login/qr (e.g. airlink login codex).\n")
        return 1

    first = raw_args[0]
    is_remote = (not opts.local) and (first in remote_hosts) and len(raw_args) > 1
    target_node = first if is_remote else None
    cmd_tokens = raw_args[1:] if is_remote else raw_args
    cmd_str = " ".join(cmd_tokens)
    cmd_name = Path(cmd_tokens[0]).name

    print(f"\033[1;36m⚡ AirLink Launching:\033[0m \033[1m{cmd_str}\033[0m" + (f" (on @{target_node})" if is_remote else " (local)"))

    # Optional swapacc plugin hook (decoupled: works for agy, codex, claude, opencode, or custom plugins)
    hook = None if is_remote else query_swapacc_hook(cmd_name)
    plugin_name = hook.get("plugin") if hook else None
    token_path = Path(hook["token_file"]) if hook and hook.get("token_file") else None
    token_mtime_before = token_path.stat().st_mtime if token_path and token_path.is_file() else 0
    backup_token_path = None

    if opts.reauth and hook and token_path:
        token_path.parent.mkdir(parents=True, exist_ok=True)
        if token_path.is_file():
            if not opts.no_save:
                trigger_swapacc_save(plugin_name)
            backup_token_path = token_path.parent / f".reauth_backup_{os.getpid()}"
            try:
                shutil.copy2(token_path, backup_token_path)
                token_path.unlink()
                active_label = (hook.get("active") or {}).get("label", "active account")
                print(f"\033[0;32m  ✔ Previous {plugin_name} session ({active_label}) backed up.\033[0m")
            except Exception as e:
                print(f"⚠️ Warning: Could not back up existing token: {e}")

    def restore_backup():
        nonlocal backup_token_path
        if backup_token_path and backup_token_path.is_file() and token_path:
            if not token_path.is_file() or token_path.stat().st_mtime <= token_mtime_before:
                try:
                    shutil.move(str(backup_token_path), str(token_path))
                    print(f"\n\033[0;32mℹ️ Restored previous {plugin_name} session.\033[0m")
                except Exception:
                    pass
            else:
                try:
                    backup_token_path.unlink()
                except OSError:
                    pass
        backup_token_path = None

    if backup_token_path:
        atexit.register(restore_backup)

    if is_remote:
        exec_args = ["ssh", "-tt", target_node, f"export PATH=\"$HOME/.local/bin:$HOME/bin:$PATH\"; cd ~ && {cmd_str}"]
    else:
        exec_args = cmd_tokens

    env = os.environ.copy()
    if not opts.open and not is_remote:
        # Prevent local browser hijack when bridging login to Phone B. Some CLIs
        # (agy) ignore $BROWSER and call xdg-open directly, so shadow the openers.
        env.setdefault("BROWSER", "true")
        shim_dir = tempfile.mkdtemp(prefix="airlink-noopen-")
        atexit.register(shutil.rmtree, shim_dir, True)
        for opener in BROWSER_OPENERS:
            shim = Path(shim_dir) / opener
            shim.write_text("#!/bin/sh\nexit 0\n")
            shim.chmod(0o755)
        env["PATH"] = shim_dir + os.pathsep + env.get("PATH", "")

    is_interactive = sys.stdin.isatty() and sys.stdout.isatty()
    master_fd, slave_fd = pty.openpty()

    if is_interactive:
        try:
            ws = fcntl.ioctl(sys.stdin.fileno(), termios.TIOCGWINSZ, b"\x00" * 8)
            fcntl.ioctl(slave_fd, termios.TIOCSWINSZ, ws)
            fcntl.ioctl(master_fd, termios.TIOCSWINSZ, ws)
        except Exception:
            pass

        def sigwinch_handler(signum, frame):
            try:
                ws = fcntl.ioctl(sys.stdin.fileno(), termios.TIOCGWINSZ, b"\x00" * 8)
                fcntl.ioctl(master_fd, termios.TIOCSWINSZ, ws)
            except Exception:
                pass

        try:
            signal.signal(signal.SIGWINCH, sigwinch_handler)
        except Exception:
            pass

    try:
        proc = subprocess.Popen(
            exec_args,
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            env=env,
            close_fds=True,
        )
    except FileNotFoundError:
        os.close(slave_fd)
        os.close(master_fd)
        sys.stderr.write(f"❌ Command not found: {exec_args[0]}\n")
        return 127
    except OSError as e:
        os.close(slave_fd)
        os.close(master_fd)
        sys.stderr.write(f"❌ Failed to launch {exec_args[0]}: {e}\n")
        return 1
    os.close(slave_fd)

    old_tty = None
    if is_interactive:
        try:
            old_tty = termios.tcgetattr(sys.stdin.fileno())
            new_tty = list(old_tty)
            tty.cfmakeraw(new_tty)
            new_tty[1] |= termios.OPOST
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, new_tty)
        except Exception:
            old_tty = None

    buf = []
    lock = threading.Lock()
    url_captured = threading.Event()
    code_injected = threading.Event()
    gateway_server = None
    relay_tunnel = None
    loopback_info = {}
    url_captured_at = 0.0

    def deliver_payload(payload: str):
        if not payload or code_injected.is_set():
            return
        kind, clean = normalize_auth_submission(payload, allow_callback_url=True)
        if not kind:
            return
        code_injected.set()
        if kind == "callback" and loopback_info.get("port"):
            ok, msg = replay_loopback_callback(clean, expected_port=loopback_info["port"])
            if ok:
                sys.stdout.buffer.write(b"\r\n\033[1;32m\xe2\x9c\x94 Loopback callback replayed to local CLI!\033[0m\r\n")
            else:
                sys.stdout.buffer.write(f"\r\n\033[1;33m⚠️ Callback replay note ({msg})\033[0m\r\n".encode("utf-8"))
            sys.stdout.buffer.flush()
            return
        # Classic stdin code delivery
        final_code = extract_auth_code(clean) if kind == "callback" else clean
        try:
            os.write(master_fd, (final_code + "\r\n").encode("utf-8"))
            sys.stdout.buffer.write(b"\r\n\033[1;32m\xe2\x9c\x94 Code delivered to terminal!\033[0m\r\n")
            sys.stdout.buffer.flush()
        except OSError:
            pass

    def on_url_found(url: str):
        nonlocal gateway_server, relay_tunnel, loopback_info, url_captured_at
        if url_captured.is_set():
            return
        url_captured.set()
        url_captured_at = time.time()
        clean = heal_url(url)
        set_clipboard(clean)
        loopback_info = extract_loopback_redirect(clean) or {}

        if opts.clip:
            sys.stdout.write("\r\n\033[1;32m✔ Clean URL copied to clipboard!\033[0m\r\n")
            sys.stdout.flush()
            return

        if opts.open:
            sys.stdout.write("\r\n\033[1;32m✔ Opening URL on phone browser...\033[0m\r\n")
            sys.stdout.flush()
            if shutil.which("termux-open-url"):
                subprocess.Popen(["termux-open-url", clean], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return

        lan_ip = get_lan_ip()
        want_relay = bool(opts.relay) or (not opts.qr and not lan_ip)

        if not opts.qr and (lan_ip or want_relay):
            gateway_server = AirLinkServer(clean, cmd_name, deliver_payload, loopback_info=loopback_info)
            local_gw_url = gateway_server.start()
            if local_gw_url:
                portal_url = local_gw_url
                if want_relay:
                    ssh_relay_host = None if opts.relay in (None, "__auto__") else opts.relay
                    relay_tunnel = RelayTunnel(gateway_server.port, ssh_host=ssh_relay_host)
                    pub_base = relay_tunnel.start()
                    if pub_base:
                        portal_url = f"{pub_base}/?token={gateway_server.auth_token}"
                    elif not lan_ip:
                        gateway_server.stop()
                        gateway_server = None
                        portal_url = None

                if portal_url:
                    set_clipboard(portal_url)
                    mode_tag = "Relay Active" if relay_tunnel and relay_tunnel.public_base_url else "Gateway Active"
                    sys.stdout.write(f"\r\n\033[1;32m⚡ AirLink {mode_tag}! Scan QR with Phone B:\033[0m\r\n")
                    render_qr(portal_url, invert=True)
                    sys.stdout.write(f"  \033[1;36mPortal Link:\033[0m \033[1m{portal_url}\033[0m\r\n")
                    if loopback_info.get("port"):
                        sys.stdout.write(f"  \033[1;33m• Phone B Termux auto-catch:\033[0m airlink catch '{portal_url}'\r\n")
                        sys.stdout.write("  \033[1;33m• Browser-only Phone B: sign in ➔ copy failed 127.0.0.1 URL ➔ paste in Portal\r\n\r\n")
                    else:
                        sys.stdout.write("  \033[1;33m1. Scan with Phone B ➔ Open Sign-In ➔ Copy Code\r\n")
                        sys.stdout.write("  \033[1;33m2. Paste code/URL in the Portal page (or right here) to deliver back\r\n\r\n")
                    sys.stdout.flush()
                    return

        # Direct terminal QR fallback
        sys.stdout.write("\r\n\033[1;33m📱 Direct Terminal QR Mode (no LAN/relay reachable):\033[0m\r\n")
        render_qr(clean, invert=True)
        sys.stdout.write(f"  \033[1;36m{clean}\033[0m\r\n")
        if loopback_info.get("port"):
            sys.stdout.write(f"\r\n\033[1;33m👉 Paste the redirected 127.0.0.1:{loopback_info['port']} URL below (or run with --relay):\033[0m\r\n")
        else:
            sys.stdout.write("\r\n\033[1;33m👉 When Phone B displays the code, paste it below:\033[0m\r\n")
        sys.stdout.flush()

    # Full-screen CLIs (agy) draw the login page in several chunks. Showing the
    # QR mid-stream splits escape sequences and the rest of the frame paints
    # over it, so hold it until the child has gone quiet.
    QR_SETTLE_SECS = 0.3
    QR_MAX_WAIT_SECS = 3.0
    # Pasted codes are intercepted only while the login is pending, so later
    # pastes into the CLI itself (paths, tokens) are passed through untouched.
    LOGIN_WINDOW_SECS = 600

    def login_pending() -> bool:
        if not url_captured.is_set() or time.time() - url_captured_at > LOGIN_WINDOW_SECS:
            return False
        if token_path and token_path.is_file() and token_path.stat().st_mtime > token_mtime_before:
            return False
        return True

    pending_url = None
    pending_since = 0.0
    last_output = 0.0

    try:
        stdin_active = True
        login_method_selected = False
        while True:
            if code_injected.is_set():
                # One-shot: the portal stops accepting anything once a code is in
                if gateway_server or relay_tunnel:
                    if gateway_server:
                        gateway_server.stop()
                        gateway_server = None
                    if relay_tunnel:
                        relay_tunnel.stop()
                        relay_tunnel = None
                    sys.stdout.write("\r\n\033[0;32mℹ️ Portal closed. If sign-in fails, paste a new code here.\033[0m\r\n")
                    sys.stdout.flush()
                code_injected.clear()  # terminal paste stays available for a retry

            now = time.time()
            if pending_url and (now - last_output >= QR_SETTLE_SECS or now - pending_since >= QR_MAX_WAIT_SECS):
                url, pending_url = pending_url, None
                on_url_found(url)

            rlist = [master_fd]
            if stdin_active:
                rlist.append(sys.stdin.fileno())
            r, _, _ = select.select(rlist, [], [], 0.05)

            if master_fd in r:
                try:
                    data = os.read(master_fd, 4096)
                except OSError:
                    data = b""
                if not data:
                    break
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
                last_output = time.time()

                text = data.decode("utf-8", errors="ignore")
                with lock:
                    buf.append(text)
                    if len(buf) > 50:
                        buf.pop(0)

                if not login_method_selected and "Select login method" in text:
                    login_method_selected = True
                    try:
                        os.write(master_fd, b"\r")
                    except OSError:
                        pass

                if not url_captured.is_set() and not pending_url:
                    cand = extract_url_from_stream("".join(buf))
                    if cand:
                        pending_url = cand
                        pending_since = last_output

            if stdin_active and sys.stdin.fileno() in r:
                try:
                    inp = os.read(sys.stdin.fileno(), 4096)
                    if not inp:
                        stdin_active = False
                    else:
                        text_in = inp.decode("utf-8", errors="ignore")
                        if loopback_info.get("port") and extract_loopback_callback_url(text_in):
                            deliver_payload(text_in)
                        elif not code_injected.is_set() and login_pending() and is_pasted_auth(text_in):
                            # Code or redirect URL pasted here instead of in the portal
                            deliver_payload(strip_paste_markers(text_in))
                        else:
                            os.write(master_fd, inp)
                except OSError:
                    stdin_active = False

            if proc.poll() is not None:
                while True:
                    r_drain, _, _ = select.select([master_fd], [], [], 0.05)
                    if master_fd in r_drain:
                        try:
                            drain_data = os.read(master_fd, 4096)
                            if not drain_data:
                                break
                            sys.stdout.buffer.write(drain_data)
                            sys.stdout.buffer.flush()
                            text = drain_data.decode("utf-8", errors="ignore")
                            with lock:
                                buf.append(text)
                            if not url_captured.is_set():
                                cand = extract_url_from_stream("".join(buf))
                                if cand:
                                    on_url_found(cand)
                        except OSError:
                            break
                    else:
                        break
                if pending_url:
                    on_url_found(pending_url)
                break
    finally:
        if old_tty is not None:
            try:
                termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, old_tty)
            except Exception:
                pass

    rc = proc.wait()
    try:
        os.close(master_fd)
    except OSError:
        pass

    if relay_tunnel:
        relay_tunnel.stop()
    if gateway_server:
        gateway_server.stop()

    # Auto-save updated/new token via swapacc for any matching CLI plugin
    if not opts.no_save and hook and token_path:
        if token_path.is_file() and token_path.stat().st_mtime > token_mtime_before:
            if backup_token_path and backup_token_path.is_file():
                try:
                    backup_token_path.unlink()
                except OSError:
                    pass
            backup_token_path = None
            trigger_swapacc_save(plugin_name)
            if opts.reauth and not opts.no_launch and rc == 0:
                pass
        elif backup_token_path:
            restore_backup()

    return rc


# ─────────────────────────────────────────────────────────────────────────────
# 9. Standalone Subcommands
# ─────────────────────────────────────────────────────────────────────────────

def run_url_heal_cli(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="url-heal",
        description="Repair soft-wrapped, newline-split, or WhatsApp-broken URLs",
    )
    parser.add_argument("url", nargs="?", help="URL text to heal (reads clipboard if omitted)")
    parser.add_argument("-c", "--clip", action="store_true", help="Copy healed URL to clipboard")
    parser.add_argument("-q", "--quiet", action="store_true", help="Do not print, only copy to clipboard")

    opts = parser.parse_args(argv)
    raw = opts.url
    if not raw:
        if not sys.stdin.isatty():
            raw = sys.stdin.read()
        else:
            raw = get_clipboard()
            opts.clip = True

    if not raw:
        sys.stderr.write("❌ No URL provided and clipboard is empty.\n")
        return 1

    healed = heal_url(raw)
    if not healed:
        sys.stderr.write("❌ No valid URL pattern found in input.\n")
        return 1

    if opts.clip:
        set_clipboard(healed)
    if not opts.quiet:
        print(healed)
    return 0


def run_qr_cli(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="qr",
        description="Universal terminal ASCII QR code generator",
    )
    parser.add_argument("text", nargs="?", help="Text or URL to render (reads clipboard if omitted)")
    parser.add_argument("-c", "--clip", action="store_true", help="Copy clean text to clipboard")
    parser.add_argument("--raw", action="store_true", help="Do not auto-heal URLs, render exact text")
    parser.add_argument("-i", "--invert", action="store_true", default=True, help="Invert module colors (default for dark terminals)")
    parser.add_argument("-s", "--small", action="store_true", help="Compact single-character border")

    opts = parser.parse_args(argv)
    raw = opts.text
    if not raw:
        if not sys.stdin.isatty():
            raw = sys.stdin.read()
        else:
            raw = get_clipboard()
            opts.clip = True

    if not raw:
        sys.stderr.write("❌ No text provided and clipboard is empty.\n")
        return 1

    final_data = raw.strip()
    if not opts.raw and ("http://" in final_data or "https://" in final_data):
        healed = heal_url(final_data)
        if healed:
            final_data = healed

    if opts.clip:
        set_clipboard(final_data)

    return 0 if render_qr(final_data, invert=opts.invert, border=1) else 1


def run_auth_code_cli(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="auth-code",
        description="Extract OAuth authorization code from callback URLs or chat text",
    )
    parser.add_argument("text", nargs="?", help="URL or text containing the code (reads clipboard if omitted)")
    parser.add_argument("-c", "--clip", action="store_true", help="Copy clean code to clipboard")
    parser.add_argument("-q", "--quiet", action="store_true", help="Do not print, only copy to clipboard")

    opts = parser.parse_args(argv)
    raw = opts.text
    if not raw:
        if not sys.stdin.isatty():
            raw = sys.stdin.read()
        else:
            raw = get_clipboard()
            opts.clip = True

    if not raw:
        sys.stderr.write("❌ No text provided and clipboard is empty.\n")
        return 1

    code = extract_auth_code(raw)
    if not code:
        sys.stderr.write("❌ Could not extract authorization code from input.\n")
        return 1

    if opts.clip:
        set_clipboard(code)
    if not opts.quiet:
        print(code)
    return 0


# ─────────────────────────────────────────────────────────────────────────────
# 10. Main Dispatcher
# ─────────────────────────────────────────────────────────────────────────────

def main():
    prog = os.path.basename(sys.argv[0])
    args = sys.argv[1:]

    if prog in ("url-heal", "heal"):
        sys.exit(run_url_heal_cli(args))
    elif prog == "qr":
        sys.exit(run_qr_cli(args))
    elif prog in ("auth-code", "code"):
        sys.exit(run_auth_code_cli(args))

    if args and args[0] in ("heal", "url-heal"):
        sys.exit(run_url_heal_cli(args[1:]))
    elif args and args[0] == "qr":
        if len(args) > 1 and not args[1].startswith("http"):
            sys.exit(run_airlink(["--qr"] + args[1:]))
        else:
            sys.exit(run_qr_cli(args[1:]))
    elif args and args[0] in ("code", "auth-code"):
        sys.exit(run_auth_code_cli(args[1:]))
    elif args and args[0] == "catch":
        sys.exit(run_catch_cli(args[1:]))
    elif args and args[0] in ("logout", "signout"):
        target_cli = args[1] if len(args) > 1 else None
        if not target_cli:
            sys.stderr.write("Usage: airlink logout <cli>  (e.g. airlink logout agy | codex | claude)\n")
            sys.exit(1)
        hook = query_swapacc_hook(target_cli)
        if not hook or not hook.get("token_file"):
            sys.stderr.write(f"❌ No swapacc plugin found for '{target_cli}'.\n")
            sys.exit(1)
        tpath = Path(hook["token_file"])
        if tpath.is_file():
            trigger_swapacc_save(hook["plugin"])
            tpath.unlink()
            label = (hook.get("active") or {}).get("label", "active session")
            print(f"\n\033[1;32m✅ Logged out {hook['plugin']} ({label}).\033[0m")
            print(f"💡 Saved via swapacc. Restore anytime with: swapacc {hook['plugin']} sw <alias>\n")
        else:
            print(f"ℹ️ No active {hook['plugin']} session found.")
        sys.exit(0)
    else:
        sys.exit(run_airlink(args))


if __name__ == "__main__":
    main()
