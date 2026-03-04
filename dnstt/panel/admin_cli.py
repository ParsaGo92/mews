#!/usr/bin/env python3
"""Admin maintenance CLI for Oreyzon panel."""

import argparse
import base64
import hashlib
import json
import os
import secrets
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict

DEFAULT_PASSWORD_ALGO = "scrypt" if hasattr(hashlib, "scrypt") else "pbkdf2_sha256"


def now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def pick_data_dir() -> Path:
    forced = os.getenv("DNSTT_PANEL_DATA_DIR")
    if forced:
        return Path(forced).expanduser()
    etc_root = Path("/etc/dnstt")
    if etc_root.exists() and os.access(etc_root, os.W_OK):
        return etc_root / "panel"
    return Path(__file__).resolve().parent / ".dnstt-panel-data"


def password_ok(password: str) -> bool:
    if len(password) < 8:
        return False
    if any((not ch.isprintable()) or ch in "\r\n\t" for ch in password):
        return False
    return True


def hash_password(password: str, salt_bytes: bytes, algo: str) -> str:
    if algo == "scrypt":
        if not hasattr(hashlib, "scrypt"):
            raise ValueError("scrypt unavailable")
        digest = hashlib.scrypt(password.encode("utf-8"), salt=salt_bytes, n=2**14, r=8, p=1, dklen=32)
    elif algo == "pbkdf2_sha256":
        digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt_bytes, 200000, dklen=32)
    else:
        raise ValueError("unsupported password algo")
    return base64.b64encode(digest).decode("ascii")


def read_json(path: Path, default: Dict[str, Any]) -> Dict[str, Any]:
    if not path.exists():
        return dict(default)
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(payload, dict):
            return payload
    except Exception:
        pass
    return dict(default)


def write_json(path: Path, payload: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    os.replace(temp, path)


def cmd_reset_password(username: str, password: str) -> int:
    if not password_ok(password):
        print("ERROR: password policy failed (min 8 chars, printable)")
        return 5

    data_dir = pick_data_dir()
    admin_file = data_dir / "admin.json"
    admin = read_json(admin_file, {})
    if not admin:
        admin = {"username": username, "created_at": now_iso()}
    else:
        current_username = str(admin.get("username", ""))
        if not current_username or not secrets.compare_digest(current_username, username):
            print("ERROR: admin username mismatch")
            return 4

    salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
    admin["password_salt"] = salt
    admin["password_algo"] = DEFAULT_PASSWORD_ALGO
    admin["password_hash"] = hash_password(password, base64.b64decode(salt.encode("ascii")), DEFAULT_PASSWORD_ALGO)
    admin["updated_at"] = now_iso()
    admin.setdefault("created_at", now_iso())
    write_json(admin_file, admin)
    print("OK: password reset")
    print(f"admin file: {admin_file}")
    return 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Oreyzon admin maintenance CLI")
    sub = parser.add_subparsers(dest="cmd", required=True)

    reset = sub.add_parser("reset-password", help="reset admin password")
    reset.add_argument("--username", required=True, help="admin username")
    reset.add_argument("--password", required=True, help="new admin password")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.cmd == "reset-password":
        return cmd_reset_password(str(args.username), str(args.password))
    print("ERROR: unknown command")
    return 2


if __name__ == "__main__":
    sys.exit(main())
