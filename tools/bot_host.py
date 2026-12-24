"""Hosts a bot on this laptop, for a phone on the same Wi-Fi (PLAN.md section 10.7).

    python tools/bot_host.py                  # shows the code to scan with JOIN A DUEL
    python tools/bot_host.py --skill 0.2      # an easier bot; other options go to odhost
    python tools/bot_host.py 192.168.1.20     # when the laptop has several addresses

Windows may ask whether odhost may use the network. Allow it for the kind of network the
laptop is on; Windows calls most Wi-Fi networks public.
Ctrl+C stops it.
"""

import os
import random
import subprocess
import sys

import qr
from join_qr import REPO_ROOT, lan_address, valid_host

OUT_PATH = REPO_ROOT / "build" / "bot_host.png"


def main():
    args = sys.argv[1:]
    address = args.pop(0) if args and not args[0].startswith("-") else lan_address()
    if not address or not valid_host(address):
        sys.exit(f"No usable LAN address ({address}). Join Wi-Fi, or pass the address of the Wi-Fi adapter.")

    def option(name, default):
        if name in args:
            return args[args.index(name) + 1]
        args.extend([name, str(default)])
        return default

    port = option("--port", 7777)
    match_id = option("--match", random.randint(1, 2**32 - 1))
    core = str(REPO_ROOT / "Core")
    print("Building ...", flush=True)
    if subprocess.run(["swift", "build", "--package-path", core, "--product", "odhost"]).returncode != 0:
        sys.exit("odhost did not build.")
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    qr.write_png(OUT_PATH, f"OD1|{address}|{port}|{match_id}")
    if os.name == "nt":
        os.startfile(OUT_PATH)
    else:
        print(f"Show {OUT_PATH}")
    try:
        subprocess.run(["swift", "run", "--skip-build", "--package-path", core, "odhost", address, *args])
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
