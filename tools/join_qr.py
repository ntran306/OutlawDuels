"""Makes an Outlaw Duels join code on the laptop, to test the phone's QR scanner
(PLAN.md section 6) without a second phone, and later for the laptop host (section 10.5).

    python tools/join_qr.py                       # this laptop's LAN address, port 7777, random match
    python tools/join_qr.py 192.168.1.20 7777 42  # a given address, port and match number
    python tools/join_qr.py --bad                 # a code from a newer version, to see the rejection

Prints the code text. If the optional package `qrcode` is installed (pip install qrcode),
it also writes build/join_qr.png and opens it; otherwise paste the printed text into any QR
generator and show it on the laptop screen.
"""

import os
import random
import socket
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = REPO_ROOT / "build" / "join_qr.png"


def lan_address():
    """The laptop's address on the default route, without sending anything."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))
        return s.getsockname()[0]
    except OSError:
        return None
    finally:
        s.close()


def valid_host(ip):
    parts = ip.split(".")
    if len(parts) != 4 or not all(p.isdigit() and 1 <= len(p) <= 3 and int(p) <= 255 for p in parts):
        return False
    return ip not in ("0.0.0.0", "255.255.255.255") and not ip.startswith(("127.", "169.254."))


def main():
    args = sys.argv[1:]
    if args == ["--bad"]:
        text = "OD2|192.168.1.20|7777|42"
    else:
        ip = args[0] if len(args) >= 1 else lan_address()
        port = int(args[1]) if len(args) >= 2 else 7777
        match_id = int(args[2]) if len(args) >= 3 else random.randint(1, 2**32 - 1)
        if not ip or not valid_host(ip):
            sys.exit(f"No usable LAN address ({ip}). Join Wi-Fi or pass one: python tools/join_qr.py 192.168.1.20")
        if not (1 <= port <= 65535 and 1 <= match_id <= 2**32 - 1):
            sys.exit("Port must be 1-65535 and the match number 1-4294967295.")
        text = f"OD1|{ip}|{port}|{match_id}"

    print(text)
    try:
        import qrcode
    except ImportError:
        print("\n(qrcode not installed: paste the line above into any QR generator,"
              " or run: pip install qrcode)")
        return

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, box_size=12, border=4)
    qr.add_data(text)
    qr.make(fit=True)
    qr.make_image(fill_color="black", back_color="white").save(OUT_PATH)
    print(f"Wrote {OUT_PATH}")
    if os.name == "nt":
        os.startfile(OUT_PATH)


if __name__ == "__main__":
    main()
