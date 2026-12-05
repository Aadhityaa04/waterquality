"""Set up a board from the command line (the web flasher in flasher/ does the same in a browser).

What it does
  1. Generates a device id ("wq-" + 8 hex chars), a 256-bit device key and a claim code.
  2. Registers the board on the server with no owner: whoever adds it in the app over
     Bluetooth links it to their account with the claim code. The server keeps only
     SHA-256 hashes of the key and the claim code.
  3. With --port: compiles and uploads the shared firmware with arduino-cli, then sends the
     identity over USB serial; the board stores it in NVS (see WaterQualityMonitorV2/identity.h).
     Nothing secret is written to disk.

Registering (pick one)
  --server-url URL   via the admin API (needs the WQ_ADMIN_TOKEN env var)
  --server-dir DIR   directly, when the server database is reachable from this machine
  --sql              print SQL to run on the database (contains only hashes)

A board that already has an identity keeps it: uploading does not erase NVS. To give such a
board a new identity, use the web flasher (it erases the whole flash first).

Usage
  python tools/provision.py --server-url https://waterquality-api-hr8d.onrender.com --port COM16
  python tools/provision.py --sql --port COM16
  python tools/provision.py --from-header --port COM16   # migrate a board set up with device_secret.h
"""
import argparse
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKETCH = ROOT / "WaterQualityMonitorV2"
OLD_HEADER = SKETCH / "device_secret.h"
FQBN = "esp32:esp32:lilygo_t_display:PartitionScheme=huge_app"


def find_arduino_cli() -> str | None:
    found = shutil.which("arduino-cli")
    if found:
        return found
    ide = Path(os.environ.get("LOCALAPPDATA", "")) / "Programs/Arduino IDE/resources/app/lib/backend/resources/arduino-cli.exe"
    return str(ide) if ide.exists() else None


def find_libraries() -> Path | None:
    """The Arduino sketchbook's libraries folder (OneDrive moves Documents on many PCs)."""
    home = Path.home()
    for docs in (home / "OneDrive/Documents", home / "Documents"):
        libs = docs / "Arduino/libraries"
        if (libs / "ArduinoJson").exists():
            return libs
    return None


def sha256(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def new_identity() -> dict:
    return {"device_id": "wq-" + secrets.token_hex(4),
            "key": secrets.token_urlsafe(32),
            "claim_code": secrets.token_urlsafe(16)}


def identity_from_header() -> dict:
    """Reads the identity of a board provisioned before identities moved to NVS."""
    text = OLD_HEADER.read_text(encoding="utf-8")
    get = lambda name: re.search(rf'#define\s+{name}\s+"([^"]+)"', text).group(1)
    return {"device_id": get("DEVICE_ID"), "key": get("DEVICE_KEY"), "claim_code": get("CLAIM_CODE")}


def register(args, ident: dict):
    name = args.name or ident["device_id"]
    if args.sql:
        q = lambda v: "'" + v.replace("'", "''") + "'"
        print("\nRegister it by running this SQL on the server database:")
        print("INSERT INTO devices (id, name, key_hash, claim_code_hash, frequency_count, created_at) "
              f"VALUES ({q(ident['device_id'])}, {q(name)}, {q(sha256(ident['key']))}, "
              f"{q(sha256(ident['claim_code']))}, 24, now());")
        if args.owner:
            print("INSERT INTO user_devices (user_id, device_id) "
                  f"SELECT id, {q(ident['device_id'])} FROM users WHERE username = {q(args.owner)};")
    elif args.server_url:
        token = os.environ.get("WQ_ADMIN_TOKEN")
        if not token:
            sys.exit("Set the WQ_ADMIN_TOKEN environment variable (copy it from the Render dashboard).")
        payload = json.dumps({**ident, "name": args.name, "owner": args.owner}).encode()
        req = urllib.request.Request(args.server_url.rstrip("/") + "/api/v1/admin/devices", data=payload,
                                     headers={"Content-Type": "application/json", "X-Admin-Token": token},
                                     method="POST")
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:   # free Render instances take ~50 s to wake
                print(f"Registered on server: {resp.read().decode()}")
        except urllib.error.HTTPError as e:
            sys.exit(f"Server refused registration ({e.code}): {e.read().decode()}")
    elif args.server_dir:
        cmd = ["add-device", ident["device_id"], ident["key"], "--claim-code", ident["claim_code"]]
        if args.name:
            cmd += ["--name", args.name]
        if args.owner:
            cmd += ["--owner", args.owner]
        subprocess.run([sys.executable, "manage.py", *cmd], cwd=Path(args.server_dir).resolve(), check=True)
    else:
        print("\nNot registered: pass --server-url, --server-dir or --sql.")


def flash(port: str):
    cli = find_arduino_cli()
    if not cli:
        sys.exit("arduino-cli not found; use the web flasher (flasher/) instead.")
    cmd = [cli, "compile", "--fqbn", FQBN, "--upload", "-p", port]
    libs = find_libraries()
    if libs:
        cmd += ["--libraries", str(libs)]
    subprocess.run(cmd + [str(SKETCH)], check=True)
    print(f"Flashed {SKETCH.name} to {port}")


def send_identity(port: str, ident: dict):
    """Talks the IDENT protocol from identity.h: wait for IDENT READY, send, expect IDENT OK."""
    try:
        import serial  # pyserial
    except ImportError:
        sys.exit("pyserial is needed to send the identity: pip install pyserial")
    with serial.Serial(port, 115200, timeout=0.5) as ser:
        deadline = time.time() + 25
        sent = False
        while time.time() < deadline:
            line = ser.readline().decode(errors="replace").strip()
            if not line:
                continue
            if line.startswith("IDENT OK"):
                print(f"Board saved its identity: {line[9:]} (Bluetooth name WQ-Setup-{ident['device_id'][3:]})")
                return
            if line.startswith("IDENT ERR"):
                sys.exit(f"Board refused the identity: {line[10:]}")
            if line == "IDENT READY" and not sent:
                ser.write(("IDENT " + json.dumps(ident, separators=(",", ":")) + "\n").encode())
                sent = True
            elif "Water Quality Monitor v" in line and "(no identity yet)" not in line:
                sys.exit("This board already has an identity. Use the web flasher to erase it and start over.")
    sys.exit("No answer from the board. Is it running firmware 2.2.0 or newer, and the serial monitor closed?")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--name", default="", help="default name (the app asks for one when adding the board)")
    p.add_argument("--owner", help="optional: link to this user now instead of claiming from the app")
    p.add_argument("--server-url", help="e.g. https://waterquality-api-hr8d.onrender.com (needs WQ_ADMIN_TOKEN env var)")
    p.add_argument("--server-dir", help="path to the server folder, to register the device directly")
    p.add_argument("--sql", action="store_true", help="print SQL that registers the board (hashes only)")
    p.add_argument("--port", help="serial port, e.g. COM16 (required)")
    p.add_argument("--no-upload", action="store_true", help="with --port: only send the identity (firmware already on)")
    p.add_argument("--from-header", action="store_true",
                   help=f"reuse the identity in {OLD_HEADER.name} (already registered) instead of a new one")
    args = p.parse_args()
    if not args.port:
        sys.exit("--port is required: the identity is sent to the board over USB and kept nowhere else.")

    if args.from_header:
        if not OLD_HEADER.exists():
            sys.exit(f"{OLD_HEADER} does not exist.")
        ident = identity_from_header()
        print(f"Using the existing identity {ident['device_id']} (already registered on the server)")
    else:
        ident = new_identity()
        print(f"Device id:      {ident['device_id']}")
        print(f"Bluetooth name: WQ-Setup-{ident['device_id'][3:]}")
        register(args, ident)

    if not args.no_upload:
        flash(args.port)
        time.sleep(1.5)
    send_identity(args.port, ident)


if __name__ == "__main__":
    main()
