"""Shared ADB utility functions for TER tools."""
import functools
import os
import subprocess

CORE_PROTECTED = {
    "com.termux", "com.termux.api", "com.termux.widget",
    "com.whatsapp", "org.telegram.messenger",
    "com.android.chrome", "com.heytap.browser",
    "com.google.android.inputmethod.latin", "org.pocketworkstation.pckeyboard",
    "com.google.android.apps.maps", "com.google.android.projection.gearhead",
}


@functools.lru_cache(maxsize=1)
def _profile_protected():
    """Extra protected package names from the per-device profile."""
    path = os.path.expanduser("~/.config/ter/profile.conf")
    try:
        with open(path) as handle:
            for line in handle:
                key, _, value = line.strip().partition("=")
                if key == "TER_PROTECTED_APPS":
                    return frozenset(value.strip('"').split())
    except OSError:
        pass
    return frozenset()


def protected_packages():
    """Packages that must never be restricted, frozen, or purged."""
    return set(CORE_PROTECTED) | set(_profile_protected())


def get_adb_device():
    """Detect the best active ADB device serial."""
    try:
        proc = subprocess.run(
            ["adb", "devices"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, timeout=5
        )
        devices = []
        for line in proc.stdout.splitlines()[1:]:
            if line.strip() and "device" in line and "unauthorized" not in line:
                parts = line.split()
                if parts:
                    devices.append(parts[0])
        if "127.0.0.1:5555" in devices:
            return "127.0.0.1:5555"
        for d in devices:
            if "emulator" in d:
                return d
        return devices[0] if devices else None
    except Exception:
        return None


def run_adb(args, device=None):
    """Run an ADB command, auto-detecting device if not provided. Returns (stdout, stderr, returncode)."""
    if device is None:
        device = get_adb_device()
    if not device:
        return "", "No active ADB device found", -1
    cmd = ["adb", "-s", device] + args
    try:
        proc = subprocess.run(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, timeout=20
        )
        return proc.stdout.replace('\r', ''), proc.stderr.replace('\r', ''), proc.returncode
    except Exception as e:
        return "", str(e), -1
