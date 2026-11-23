#!/usr/bin/env python3
"""myip / mylan / mydata / mypub: device addresses using only the stdlib.

`ip` cannot bind netlink on Android, so IPv4 comes from SIOCGIFCONF and IPv6
from /proc/net/if_inet6 when the system allows reading it.
"""
import array
import fcntl
import socket
import struct
import sys
from urllib.request import urlopen

SIOCGIFCONF = 0x8912
IFREQ_SIZE = 40 if struct.calcsize("l") == 8 else 32


def ipv4_addresses():
    found = {}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        buf = array.array("B", b"\0" * (IFREQ_SIZE * 64))
        request = struct.pack("iL", len(buf), buf.buffer_info()[0])
        used = struct.unpack("iL", fcntl.ioctl(sock, SIOCGIFCONF, request))[0]
    data = buf.tobytes()
    for offset in range(0, used, IFREQ_SIZE):
        name = data[offset:offset + 16].split(b"\0", 1)[0].decode()
        found.setdefault(name, []).append(socket.inet_ntoa(data[offset + 20:offset + 24]))
    return found


def ipv6_addresses():
    found = {}
    try:
        with open("/proc/net/if_inet6") as handle:
            for line in handle:
                fields = line.split()
                raw = bytes.fromhex(fields[0])
                found.setdefault(fields[5], []).append(socket.inet_ntop(socket.AF_INET6, raw))
    except (OSError, ValueError, IndexError):
        pass
    return found


def show_all():
    v4 = ipv4_addresses()
    v6 = ipv6_addresses()
    for iface in sorted(set(v4) | set(v6)):
        print(f"\033[1m{iface}\033[0m")
        for ip in v4.get(iface, []):
            print(f"  IPv4  {ip}")
        for ip in v6.get(iface, []):
            print(f"  IPv6  {ip}")


def show_prefix(prefix, label, missing, with_iface=False):
    found = False
    for iface, addresses in ipv4_addresses().items():
        if not iface.startswith(prefix):
            continue
        for ip in addresses:
            print(f"  {label}  {ip}  ({iface})" if with_iface else f"  {label}  {ip}")
            found = True
    if not found:
        print(f"  {missing}")


def show_public():
    try:
        ip = urlopen("https://api.ipify.org", timeout=5).read().decode()
        print(f"  Public  {ip}")
    except OSError:
        print("  No internet / couldn't reach server")


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "all"
    if command == "all":
        show_all()
    elif command == "lan":
        show_prefix("wlan", "LAN", "No hotspot/wifi active")
    elif command == "data":
        show_prefix("rmnet", "DATA", "No mobile data active", with_iface=True)
    elif command == "public":
        show_public()
    else:
        print("Usage: mynet.py [all|lan|data|public]", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
