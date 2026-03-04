#!/usr/bin/env python3
"""Lightweight dnstt panel inspired by 3x-ui core workflows."""

import argparse
import base64
import json
import hashlib
import os
import re
import secrets
import shutil
import socket
import subprocess
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from http.cookies import SimpleCookie
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import parse_qs, quote, unquote, urlparse

APP_VERSION = "0.1.0"
MAX_BODY_BYTES = 1024 * 1024

DEFAULT_CONFIG_FILE = Path(os.getenv("DNSTT_CONFIG_FILE", "/etc/dnstt/dnstt-server.conf"))
DEFAULT_RUNTIME_FILE = Path(os.getenv("DNSTT_RUNTIME_ENV_FILE", "/etc/dnstt/dnstt-runtime.env"))
SERVICE_NAME = os.getenv("DNSTT_SERVICE_NAME", "dnstt-server")
AGENT_SOCKET_PATH = Path(os.getenv("OREYZON_AGENT_SOCKET", "/run/oreyzon-agent.sock"))
AGENT_TOKEN_FILE = Path(os.getenv("OREYZON_AGENT_TOKEN_FILE", "/etc/dnstt/panel/agent.token"))

AUTH_USER = os.getenv("DNSTT_PANEL_AUTH_USER", "")
AUTH_PASS = os.getenv("DNSTT_PANEL_AUTH_PASS", "")
AUTH_ENABLED = bool(AUTH_USER and AUTH_PASS)
AUTH_V2_ENABLED = os.getenv("OREYZON_AUTH_V2", "false").lower() == "true"

SESSION_TTL_SECONDS = 12 * 60 * 60
MAX_FAILED_ATTEMPTS = 5
LOCKOUT_SECONDS = 15 * 60
COOKIE_NAME = "oreyzon_session"
CSRF_HEADER = "X-CSRF-Token"

CONFIG_KEYS = {
    "NS_SUBDOMAIN",
    "NETWORK_PROFILE",
    "MTU_VALUE",
    "ADAPTIVE_MTU",
    "TUNNEL_MODE",
    "VLESS_PORT",
    "VLESS_UUID",
}
RUNTIME_KEYS = {
    "DNSTT_MTU",
    "DNSTT_DOMAIN",
    "DNSTT_UDP_PORT",
    "DNSTT_TARGET_PORT",
}

USERNAME_RE = re.compile(r"^[A-Za-z0-9_.-]{3,32}$")
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$")
SHELL_LINE_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$')
DEFAULT_PASSWORD_ALGO = "scrypt" if hasattr(hashlib, "scrypt") else "pbkdf2_sha256"


def now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def parse_iso(value: str) -> datetime:
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def bytes_from_gb(value: Any) -> int:
    return int(float(value) * 1024 * 1024 * 1024)


def gb_from_bytes(value: int) -> float:
    return round(value / (1024 * 1024 * 1024), 2)


def escape_shell_value(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def decode_shell_value(raw: str) -> str:
    text = raw.strip()
    if len(text) >= 2 and text.startswith('"') and text.endswith('"'):
        text = text[1:-1]
        text = text.replace('\\"', '"').replace("\\\\", "\\")
    return text


def hash_password(password: str, salt: bytes, algo: str) -> str:
    if algo == "scrypt":
        if not hasattr(hashlib, "scrypt"):
            raise ValueError("scrypt unavailable")
        digest = hashlib.scrypt(password.encode("utf-8"), salt=salt, n=2**14, r=8, p=1, dklen=32)
    elif algo == "pbkdf2_sha256":
        digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, 200000, dklen=32)
    else:
        raise ValueError("unsupported password algo")
    return base64.b64encode(digest).decode("ascii")


def read_shell_file(path: Path) -> Dict[str, str]:
    data: Dict[str, str] = {}
    if not path.exists():
        return data
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        match = SHELL_LINE_RE.match(text)
        if not match:
            continue
        key, raw_value = match.group(1), match.group(2)
        data[key] = decode_shell_value(raw_value)
    return data


def write_shell_file(path: Path, updates: Dict[str, str], quoted: bool) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines() if path.exists() else []
    written = set()
    out: List[str] = []

    for line in lines:
        match = SHELL_LINE_RE.match(line.strip())
        if not match:
            out.append(line)
            continue
        key = match.group(1)
        if key not in updates:
            out.append(line)
            continue

        value = updates[key]
        if quoted:
            out.append(f'{key}="{escape_shell_value(value)}"')
        else:
            out.append(f"{key}={value}")
        written.add(key)

    for key, value in updates.items():
        if key in written:
            continue
        if quoted:
            out.append(f'{key}="{escape_shell_value(value)}"')
        else:
            out.append(f"{key}={value}")

    tmp_path = path.with_suffix(path.suffix + ".tmp")
    tmp_path.write_text("\n".join(out).strip() + "\n", encoding="utf-8")
    os.replace(tmp_path, path)


def run_cmd(cmd: List[str], timeout: int = 6) -> Tuple[int, str, str]:
    try:
        process = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return process.returncode, process.stdout.strip(), process.stderr.strip()
    except Exception as exc:  # pragma: no cover
        return 1, "", str(exc)


def read_agent_token() -> Optional[str]:
    if not AGENT_TOKEN_FILE.exists():
        return None
    token = AGENT_TOKEN_FILE.read_text(encoding="utf-8", errors="replace").strip()
    return token or None


def agent_request(path: str, payload: Optional[Dict[str, Any]] = None, timeout: int = 120) -> Dict[str, Any]:
    payload = payload or {}
    token = read_agent_token()
    if not token:
        return {
            "ok": False,
            "code": "AGENT_TOKEN_MISSING",
            "message": "agent token file not found",
            "data": {},
        }
    if not AGENT_SOCKET_PATH.exists():
        return {
            "ok": False,
            "code": "AGENT_SOCKET_MISSING",
            "message": "agent socket not found",
            "data": {},
        }

    body = json.dumps(payload).encode("utf-8")
    request = (
        f"POST {path} HTTP/1.1\r\n"
        "Host: oreyzon-agent\r\n"
        "Connection: close\r\n"
        "Content-Type: application/json\r\n"
        f"X-Oreyzon-Token: {token}\r\n"
        f"Content-Length: {len(body)}\r\n"
        "\r\n"
    ).encode("utf-8") + body

    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        sock.connect(str(AGENT_SOCKET_PATH))
        sock.sendall(request)
        chunks: List[bytes] = []
        while True:
            part = sock.recv(8192)
            if not part:
                break
            chunks.append(part)
        sock.close()
        raw = b"".join(chunks)
    except Exception as exc:
        return {"ok": False, "code": "AGENT_REQUEST_FAIL", "message": str(exc), "data": {}}

    try:
        _, body_part = raw.split(b"\r\n\r\n", 1)
    except ValueError:
        return {"ok": False, "code": "AGENT_INVALID_HTTP", "message": "invalid agent response", "data": {}}

    try:
        parsed = json.loads(body_part.decode("utf-8"))
    except Exception as exc:
        return {"ok": False, "code": "AGENT_INVALID_JSON", "message": str(exc), "data": {}}

    if not isinstance(parsed, dict):
        return {"ok": False, "code": "AGENT_INVALID_PAYLOAD", "message": "invalid payload", "data": {}}
    parsed.setdefault("ok", False)
    parsed.setdefault("code", "UNKNOWN")
    parsed.setdefault("message", "agent response")
    parsed.setdefault("data", {})
    return parsed


def service_status(name: str) -> Dict[str, Any]:
    if shutil.which("systemctl") is None:
        return {
            "available": False,
            "active": "unknown",
            "enabled": "unknown",
            "ok": False,
            "detail": "systemctl not found",
        }

    code_a, out_a, err_a = run_cmd(["systemctl", "is-active", name])
    code_e, out_e, err_e = run_cmd(["systemctl", "is-enabled", name])
    active = out_a or ("active" if code_a == 0 else "inactive")
    enabled = out_e or ("enabled" if code_e == 0 else "disabled")
    detail = err_a or err_e

    return {
        "available": True,
        "active": active,
        "enabled": enabled,
        "ok": active == "active",
        "detail": detail,
    }


def service_action(name: str, action: str) -> Dict[str, Any]:
    if action not in {"start", "stop", "restart"}:
        raise ValueError("unsupported action")
    if shutil.which("systemctl") is None:
        return {"ok": False, "error": "systemctl not found", "status": service_status(name)}

    code, out, err = run_cmd(["systemctl", action, name], timeout=12)
    return {
        "ok": code == 0,
        "stdout": out,
        "stderr": err,
        "status": service_status(name),
    }


def pick_data_dir() -> Path:
    forced = os.getenv("DNSTT_PANEL_DATA_DIR")
    if forced:
        return Path(forced).expanduser()
    etc_root = Path("/etc/dnstt")
    if etc_root.exists() and os.access(etc_root, os.W_OK):
        return etc_root / "panel"
    return Path(__file__).resolve().parent / ".dnstt-panel-data"


def effective_status(user: Dict[str, Any]) -> str:
    status = user.get("status", "active")
    if status != "active":
        return status
    expires_at = user.get("expires_at")
    if not expires_at:
        return status
    try:
        if parse_iso(expires_at) <= datetime.now(timezone.utc):
            return "expired"
    except Exception:
        return status
    return status


def enrich_user(user: Dict[str, Any]) -> Dict[str, Any]:
    clone = dict(user)
    clone["effective_status"] = effective_status(clone)
    clone["quota_gb"] = gb_from_bytes(int(clone.get("quota_bytes", 0)))
    clone["used_gb"] = gb_from_bytes(int(clone.get("used_bytes", 0)))
    quota = int(clone.get("quota_bytes", 0))
    used = int(clone.get("used_bytes", 0))
    clone["usage_pct"] = round(min(100.0, (used / quota) * 100), 2) if quota > 0 else 0.0
    return clone


class UserStore:
    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.users_file = data_dir / "users.json"
        self.lock = threading.RLock()
        self.data_dir.mkdir(parents=True, exist_ok=True)
        if not self.users_file.exists():
            self.users_file.write_text("[]\n", encoding="utf-8")

    def _read(self) -> List[Dict[str, Any]]:
        payload = json.loads(self.users_file.read_text(encoding="utf-8"))
        if not isinstance(payload, list):
            raise ValueError("users.json is not a list")
        return payload

    def _write(self, users: List[Dict[str, Any]]) -> None:
        temp = self.users_file.with_suffix(".tmp")
        temp.write_text(json.dumps(users, indent=2) + "\n", encoding="utf-8")
        os.replace(temp, self.users_file)

    def list(self) -> List[Dict[str, Any]]:
        with self.lock:
            users = self._read()
            users.sort(key=lambda item: item.get("created_at", ""), reverse=True)
            return [enrich_user(item) for item in users]

    def create(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        username = str(payload.get("username", "")).strip()
        password = str(payload.get("password", "")).strip()
        quota_gb = payload.get("quota_gb", 10)
        expires_at = str(payload.get("expires_at", "")).strip() or None
        ip_limit = int(payload.get("ip_limit", 1))
        notes = str(payload.get("notes", "")).strip()

        if not USERNAME_RE.fullmatch(username):
            raise ValueError("username must be 3-32 chars: letters, numbers, _, ., -")
        if len(password) < 6:
            raise ValueError("password must be at least 6 characters")
        if ip_limit < 1 or ip_limit > 16:
            raise ValueError("ip_limit must be 1..16")
        if len(notes) > 300:
            raise ValueError("notes must be <= 300 chars")

        if expires_at:
            parse_iso(expires_at)

        try:
            quota_bytes = bytes_from_gb(quota_gb)
        except Exception as exc:
            raise ValueError("quota_gb must be numeric") from exc
        if quota_bytes < 0:
            raise ValueError("quota_gb must be >= 0")

        with self.lock:
            users = self._read()
            if any(item.get("username") == username for item in users):
                raise ValueError("username already exists")

            item = {
                "id": uuid.uuid4().hex[:12],
                "username": username,
                "password": password,
                "quota_bytes": quota_bytes,
                "used_bytes": 0,
                "expires_at": expires_at,
                "ip_limit": ip_limit,
                "status": "active",
                "notes": notes,
                "created_at": now_iso(),
                "updated_at": now_iso(),
            }
            users.append(item)
            self._write(users)
            return enrich_user(item)

    def update(self, user_id: str, payload: Dict[str, Any]) -> Dict[str, Any]:
        with self.lock:
            users = self._read()
            index = next((idx for idx, item in enumerate(users) if item.get("id") == user_id), -1)
            if index < 0:
                raise KeyError("user not found")
            user = users[index]

            if "username" in payload:
                username = str(payload["username"]).strip()
                if not USERNAME_RE.fullmatch(username):
                    raise ValueError("invalid username")
                if any(item.get("username") == username and item.get("id") != user_id for item in users):
                    raise ValueError("username already exists")
                user["username"] = username

            if "password" in payload:
                password = str(payload["password"]).strip()
                if len(password) < 6:
                    raise ValueError("password must be at least 6 characters")
                user["password"] = password

            if "status" in payload:
                status = str(payload["status"]).strip().lower()
                if status not in {"active", "disabled"}:
                    raise ValueError("status must be active or disabled")
                user["status"] = status

            if "quota_gb" in payload:
                user["quota_bytes"] = bytes_from_gb(payload["quota_gb"])

            if "used_gb" in payload:
                user["used_bytes"] = max(0, bytes_from_gb(payload["used_gb"]))

            if "add_used_gb" in payload:
                user["used_bytes"] = max(0, int(user.get("used_bytes", 0)) + bytes_from_gb(payload["add_used_gb"]))

            if payload.get("reset_usage"):
                user["used_bytes"] = 0

            if "expires_at" in payload:
                expires_at = payload["expires_at"]
                if expires_at in (None, ""):
                    user["expires_at"] = None
                else:
                    text = str(expires_at).strip()
                    parse_iso(text)
                    user["expires_at"] = text

            if "ip_limit" in payload:
                ip_limit = int(payload["ip_limit"])
                if ip_limit < 1 or ip_limit > 16:
                    raise ValueError("ip_limit must be 1..16")
                user["ip_limit"] = ip_limit

            if "notes" in payload:
                notes = str(payload["notes"]).strip()
                if len(notes) > 300:
                    raise ValueError("notes must be <= 300 chars")
                user["notes"] = notes

            if int(user.get("quota_bytes", 0)) < 0:
                raise ValueError("quota must be >= 0")
            if int(user.get("used_bytes", 0)) < 0:
                raise ValueError("used must be >= 0")

            user["updated_at"] = now_iso()
            users[index] = user
            self._write(users)
            return enrich_user(user)

    def delete(self, user_id: str) -> bool:
        with self.lock:
            users = self._read()
            next_users = [item for item in users if item.get("id") != user_id]
            if len(next_users) == len(users):
                return False
            self._write(next_users)
            return True


STORE = UserStore(pick_data_dir())


class AuthManager:
    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.admin_file = data_dir / "admin.json"
        self.state_file = data_dir / "auth_state.json"
        self.lock = threading.RLock()
        self.sessions: Dict[str, Dict[str, Any]] = {}
        self.bootstrap_imported = False
        self.data_dir.mkdir(parents=True, exist_ok=True)
        if not self.state_file.exists():
            self._write_json(self.state_file, {"attempts": {}})
        self._bootstrap_admin_from_env()
        self._reaper_thread = threading.Thread(target=self._reaper_loop, daemon=True)
        self._reaper_thread.start()

    def _read_json(self, path: Path, default: Dict[str, Any]) -> Dict[str, Any]:
        if not path.exists():
            return dict(default)
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(payload, dict):
                return payload
        except Exception:
            pass
        return dict(default)

    def _write_json(self, path: Path, payload: Dict[str, Any]) -> None:
        temp = path.with_suffix(path.suffix + ".tmp")
        temp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
        os.replace(temp, path)

    def _hash_password(self, password: str, salt: bytes, algo: str) -> str:
        return hash_password(password, salt, algo)

    def _new_salt(self) -> str:
        return base64.b64encode(secrets.token_bytes(16)).decode("ascii")

    def _password_ok(self, password: str) -> bool:
        if len(password) < 8:
            return False
        if any((not ch.isprintable()) or ch in "\r\n\t" for ch in password):
            return False
        return True

    def admin_exists(self) -> bool:
        admin = self._read_json(self.admin_file, {})
        return bool(admin.get("username") and admin.get("password_hash") and admin.get("password_salt"))

    def _bootstrap_admin_from_env(self) -> None:
        with self.lock:
            if self.admin_exists():
                return
            if not AUTH_ENABLED:
                return
            self._set_admin_credentials(AUTH_USER, AUTH_PASS, created=True)
            self.bootstrap_imported = True

    def _set_admin_credentials(self, username: str, password: str, created: bool = False) -> None:
        now = now_iso()
        algo = DEFAULT_PASSWORD_ALGO
        salt = self._new_salt()
        password_hash = self._hash_password(password, base64.b64decode(salt.encode("ascii")), algo)
        admin: Dict[str, Any] = {
            "username": username,
            "password_hash": password_hash,
            "password_salt": salt,
            "password_algo": algo,
            "updated_at": now,
        }
        if created:
            admin["created_at"] = now
        else:
            prev = self._read_json(self.admin_file, {})
            admin["created_at"] = prev.get("created_at", now)
        self._write_json(self.admin_file, admin)

    def verify_admin_password(self, username: str, password: str) -> bool:
        admin = self._read_json(self.admin_file, {})
        if not admin:
            return False
        saved_username = str(admin.get("username", ""))
        if not secrets.compare_digest(saved_username, username):
            return False
        try:
            salt = base64.b64decode(str(admin.get("password_salt", "")).encode("ascii"))
        except Exception:
            return False
        algo = str(admin.get("password_algo", "scrypt"))
        try:
            check_hash = self._hash_password(password, salt, algo)
        except Exception:
            return False
        return secrets.compare_digest(check_hash, str(admin.get("password_hash", "")))

    def _attempt_key(self, username: str, client_ip: str) -> str:
        return f"{username}|{client_ip}"

    def _load_state(self) -> Dict[str, Any]:
        state = self._read_json(self.state_file, {"attempts": {}})
        if not isinstance(state.get("attempts"), dict):
            state["attempts"] = {}
        return state

    def _save_state(self, state: Dict[str, Any]) -> None:
        self._write_json(self.state_file, state)

    def _is_locked(self, record: Dict[str, Any]) -> bool:
        lock_until = str(record.get("lock_until", "")).strip()
        if not lock_until:
            return False
        try:
            return parse_iso(lock_until) > datetime.now(timezone.utc)
        except Exception:
            return False

    def register_failed_attempt(self, username: str, client_ip: str) -> None:
        with self.lock:
            key = self._attempt_key(username, client_ip)
            state = self._load_state()
            attempts = state["attempts"]
            rec = attempts.get(key, {"count": 0})
            rec["count"] = int(rec.get("count", 0)) + 1
            rec["last_failed_at"] = now_iso()
            if rec["count"] >= MAX_FAILED_ATTEMPTS:
                lock_until = datetime.now(timezone.utc).timestamp() + LOCKOUT_SECONDS
                rec["lock_until"] = datetime.fromtimestamp(lock_until, tz=timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
            attempts[key] = rec
            self._save_state(state)

    def clear_failed_attempts(self, username: str, client_ip: str) -> None:
        with self.lock:
            key = self._attempt_key(username, client_ip)
            state = self._load_state()
            attempts = state["attempts"]
            if key in attempts:
                del attempts[key]
                self._save_state(state)

    def lock_status(self, username: str, client_ip: str) -> Dict[str, Any]:
        key = self._attempt_key(username, client_ip)
        state = self._load_state()
        rec = state.get("attempts", {}).get(key, {"count": 0})
        locked = self._is_locked(rec)
        remaining = 0
        if locked:
            try:
                remaining = max(0, int((parse_iso(str(rec.get("lock_until"))).timestamp() - datetime.now(timezone.utc).timestamp())))
            except Exception:
                remaining = LOCKOUT_SECONDS
        else:
            lock_until = str(rec.get("lock_until", "")).strip()
            if lock_until:
                rec["count"] = 0
                rec.pop("lock_until", None)
                attempts = state.get("attempts", {})
                attempts[key] = rec
                self._save_state(state)
        return {"locked": locked, "remaining_seconds": remaining, "count": int(rec.get("count", 0))}

    def _cleanup_sessions(self) -> None:
        now_ts = time.time()
        expired = [sid for sid, rec in self.sessions.items() if now_ts - float(rec.get("last_activity", now_ts)) > SESSION_TTL_SECONDS]
        for sid in expired:
            self.sessions.pop(sid, None)

    def _cleanup_attempts(self) -> None:
        with self.lock:
            state = self._load_state()
            attempts = state.get("attempts", {})
            changed = False
            cutoff = datetime.now(timezone.utc) - timedelta(seconds=LOCKOUT_SECONDS)
            for key, rec in list(attempts.items()):
                if self._is_locked(rec):
                    continue
                last_failed_raw = str(rec.get("last_failed_at", "")).strip()
                if not last_failed_raw:
                    attempts.pop(key, None)
                    changed = True
                    continue
                try:
                    if parse_iso(last_failed_raw) <= cutoff:
                        attempts.pop(key, None)
                        changed = True
                except Exception:
                    attempts.pop(key, None)
                    changed = True
            if changed:
                self._save_state(state)

    def _reaper_loop(self) -> None:
        while True:
            time.sleep(300)
            with self.lock:
                self._cleanup_sessions()
            self._cleanup_attempts()

    def lock_summary(self) -> Dict[str, int]:
        state = self._load_state()
        attempts = state.get("attempts", {})
        active_locks = sum(1 for rec in attempts.values() if self._is_locked(rec))
        return {"active_locks": active_locks, "attempt_records": len(attempts)}

    def create_session(self, username: str) -> Dict[str, str]:
        with self.lock:
            self._cleanup_sessions()
            session_id = secrets.token_urlsafe(48)
            csrf_token = secrets.token_urlsafe(32)
            self.sessions[session_id] = {
                "username": username,
                "csrf_token": csrf_token,
                "created_at": now_iso(),
                "last_activity": time.time(),
            }
            return {"session_id": session_id, "csrf_token": csrf_token}

    def get_session(self, session_id: str, touch: bool = True) -> Optional[Dict[str, Any]]:
        with self.lock:
            self._cleanup_sessions()
            rec = self.sessions.get(session_id)
            if not rec:
                return None
            if touch:
                rec["last_activity"] = time.time()
            return dict(rec)

    def delete_session(self, session_id: str) -> None:
        with self.lock:
            self.sessions.pop(session_id, None)

    def delete_other_sessions(self, username: str, keep_session_id: str) -> None:
        with self.lock:
            drop = [sid for sid, rec in self.sessions.items() if sid != keep_session_id and rec.get("username") == username]
            for sid in drop:
                self.sessions.pop(sid, None)

    def rotate_csrf(self, session_id: str) -> Optional[str]:
        with self.lock:
            rec = self.sessions.get(session_id)
            if not rec:
                return None
            token = secrets.token_urlsafe(32)
            rec["csrf_token"] = token
            rec["last_activity"] = time.time()
            return token

    def login(self, username: str, password: str, client_ip: str) -> Dict[str, Any]:
        if not self.admin_exists():
            return {"ok": False, "code": "ADMIN_NOT_INITIALIZED", "message": "admin is not initialized", "data": {}}
        status = self.lock_status(username, client_ip)
        if status["locked"]:
            return {
                "ok": False,
                "code": "AUTH_LOCKED",
                "message": "too many failed attempts",
                "data": {"remaining_seconds": status["remaining_seconds"]},
            }
        if not self.verify_admin_password(username, password):
            self.register_failed_attempt(username, client_ip)
            post_fail = self.lock_status(username, client_ip)
            if post_fail["locked"]:
                return {
                    "ok": False,
                    "code": "AUTH_LOCKED",
                    "message": "too many failed attempts",
                    "data": {"remaining_seconds": post_fail["remaining_seconds"]},
                }
            return {"ok": False, "code": "AUTH_INVALID_CREDENTIALS", "message": "invalid username or password", "data": {}}
        self.clear_failed_attempts(username, client_ip)
        sess = self.create_session(username)
        return {
            "ok": True,
            "code": "OK",
            "message": "login successful",
            "data": {"username": username, "csrf_token": sess["csrf_token"], "session_ttl_seconds": SESSION_TTL_SECONDS, "session_id": sess["session_id"]},
        }

    def change_password(self, username: str, current_password: str, new_password: str, session_id: str) -> Dict[str, Any]:
        if not self.verify_admin_password(username, current_password):
            return {"ok": False, "code": "AUTH_INVALID_CREDENTIALS", "message": "current password is invalid", "data": {}}
        if not self._password_ok(new_password):
            return {"ok": False, "code": "INVALID_PASSWORD_POLICY", "message": "new password does not meet policy", "data": {}}
        with self.lock:
            self._set_admin_credentials(username, new_password, created=False)
            self.delete_other_sessions(username, session_id)
            csrf = self.rotate_csrf(session_id) or ""
        return {"ok": True, "code": "OK", "message": "password changed", "data": {"csrf_token": csrf}}

    def bootstrap_status(self, is_https: bool) -> Dict[str, Any]:
        lock_info = self.lock_summary()
        return {
            "ok": True,
            "code": "OK",
            "message": "bootstrap status",
            "data": {
                "auth_v2_enabled": AUTH_V2_ENABLED,
                "admin_exists": self.admin_exists(),
                "session_ttl_seconds": SESSION_TTL_SECONDS,
                "max_failed_attempts": MAX_FAILED_ATTEMPTS,
                "lockout_seconds": LOCKOUT_SECONDS,
                "insecure_transport_warning": not is_https,
                "bootstrap_imported_from_env": self.bootstrap_imported,
                "active_locks": lock_info["active_locks"],
                "attempt_records": lock_info["attempt_records"],
            },
        }

    def reset_password(self, username: str, new_password: str) -> Dict[str, Any]:
        if not self.admin_exists():
            return {"ok": False, "code": "ADMIN_NOT_INITIALIZED", "message": "admin is not initialized", "data": {}}
        if not self._password_ok(new_password):
            return {"ok": False, "code": "INVALID_PASSWORD_POLICY", "message": "password does not meet policy", "data": {}}
        admin = self._read_json(self.admin_file, {})
        current = str(admin.get("username", ""))
        if not secrets.compare_digest(current, username):
            return {"ok": False, "code": "AUTH_INVALID_CREDENTIALS", "message": "invalid admin username", "data": {}}
        self._set_admin_credentials(username, new_password, created=False)
        with self.lock:
            self.sessions = {}
        return {"ok": True, "code": "OK", "message": "password reset", "data": {}}


AUTH_MANAGER = AuthManager(STORE.data_dir)


def current_settings() -> Dict[str, Any]:
    config = read_shell_file(DEFAULT_CONFIG_FILE)
    runtime = read_shell_file(DEFAULT_RUNTIME_FILE)
    return {
        "paths": {
            "config_file": str(DEFAULT_CONFIG_FILE),
            "runtime_file": str(DEFAULT_RUNTIME_FILE),
            "data_dir": str(STORE.data_dir),
        },
        "config": {key: config.get(key, "") for key in sorted(CONFIG_KEYS)},
        "runtime": {key: runtime.get(key, "") for key in sorted(RUNTIME_KEYS)},
    }


def update_settings(payload: Dict[str, Any]) -> Dict[str, Any]:
    cfg_updates: Dict[str, str] = {}
    run_updates: Dict[str, str] = {}

    for key in CONFIG_KEYS:
        if key in payload and payload[key] is not None:
            cfg_updates[key] = str(payload[key]).strip()

    for key in RUNTIME_KEYS:
        if key in payload and payload[key] is not None:
            run_updates[key] = str(payload[key]).strip()

    if "MTU_VALUE" in cfg_updates and "DNSTT_MTU" not in run_updates:
        run_updates["DNSTT_MTU"] = cfg_updates["MTU_VALUE"]
    if "NS_SUBDOMAIN" in cfg_updates and "DNSTT_DOMAIN" not in run_updates:
        run_updates["DNSTT_DOMAIN"] = cfg_updates["NS_SUBDOMAIN"]

    if cfg_updates:
        write_shell_file(DEFAULT_CONFIG_FILE, cfg_updates, quoted=True)
    if run_updates:
        write_shell_file(DEFAULT_RUNTIME_FILE, run_updates, quoted=False)

    return current_settings()


def dashboard_payload() -> Dict[str, Any]:
    setup_result = agent_request("/v1/setup/state", {}, timeout=20)
    setup_data = setup_result.get("data", {}) if setup_result.get("ok") else {}

    service_result = agent_request("/v1/service/status", {}, timeout=20)
    if service_result.get("ok"):
        svc_data = service_result.get("data", {})
        service = {
            "available": True,
            "active": svc_data.get("active", "unknown"),
            "enabled": svc_data.get("enabled", "unknown"),
            "ok": svc_data.get("active", "unknown") == "active",
            "detail": "",
        }
    else:
        service = service_status(SERVICE_NAME)

    users = STORE.list()
    total_quota = sum(int(item.get("quota_bytes", 0)) for item in users)
    total_used = sum(int(item.get("used_bytes", 0)) for item in users)
    return {
        "service": service,
        "users": {
            "total": len(users),
            "active": sum(1 for item in users if item.get("effective_status") == "active"),
            "disabled": sum(1 for item in users if item.get("effective_status") == "disabled"),
            "expired": sum(1 for item in users if item.get("effective_status") == "expired"),
            "quota_bytes": total_quota,
            "used_bytes": total_used,
            "remaining_bytes": max(0, total_quota - total_used),
            "usage_pct": round(min(100.0, (total_used / total_quota) * 100), 2) if total_quota > 0 else 0.0,
        },
        "setup": setup_data,
        "settings": current_settings(),
    }


def diagnostics_payload() -> Dict[str, Any]:
    preflight_result = agent_request("/v1/setup/preflight", {}, timeout=30)
    setup_result = agent_request("/v1/setup/state", {}, timeout=20)
    service_result = agent_request("/v1/service/status", {}, timeout=20)
    lb_result = agent_request("/v1/lb/list", {}, timeout=20)

    settings = current_settings()
    runtime = settings.get("runtime", {})
    config = settings.get("config", {})
    fallback_service = service_status(SERVICE_NAME)
    service_data = (
        {
            "available": True,
            "active": (service_result.get("data", {}) or {}).get("active", "unknown"),
            "enabled": (service_result.get("data", {}) or {}).get("enabled", "unknown"),
            "ok": ((service_result.get("data", {}) or {}).get("active", "unknown") == "active"),
            "detail": "",
        }
        if service_result.get("ok")
        else fallback_service
    )
    agent_token_available = bool(read_agent_token())
    return {
        "timestamp": now_iso(),
        "agent": {
            "socket_path": str(AGENT_SOCKET_PATH),
            "socket_exists": AGENT_SOCKET_PATH.exists(),
            "token_file": str(AGENT_TOKEN_FILE),
            "token_available": agent_token_available,
        },
        "auth": {
            "v2_enabled": AUTH_V2_ENABLED,
            "admin_exists": AUTH_MANAGER.admin_exists() if AUTH_V2_ENABLED else bool(AUTH_ENABLED),
            "session_ttl_seconds": SESSION_TTL_SECONDS if AUTH_V2_ENABLED else 0,
        },
        "setup": {
            "ok": bool(setup_result.get("ok")),
            "data": setup_result.get("data", {}),
        },
        "preflight": {
            "ok": bool(preflight_result.get("ok")),
            "data": preflight_result.get("data", {}),
        },
        "service": service_data,
        "loadbalancer": {
            "ok": bool(lb_result.get("ok")),
            "data": lb_result.get("data", {}),
        },
        "runtime": {
            "ns_subdomain": config.get("NS_SUBDOMAIN", ""),
            "network_profile": config.get("NETWORK_PROFILE", ""),
            "tunnel_mode": config.get("TUNNEL_MODE", ""),
            "mtu": config.get("MTU_VALUE", ""),
            "adaptive_mtu": config.get("ADAPTIVE_MTU", ""),
            "vless_port": config.get("VLESS_PORT", ""),
            "vless_uuid": config.get("VLESS_UUID", ""),
            "target_port": runtime.get("DNSTT_TARGET_PORT", ""),
            "udp_port": runtime.get("DNSTT_UDP_PORT", ""),
        },
    }


def validate_setup_payload(payload: Dict[str, Any]) -> Tuple[bool, Dict[str, Any], str, str]:
    if not isinstance(payload, dict):
        return False, {}, "INVALID_BODY", "json body must be object"
    cleaned = dict(payload)
    tunnel_mode = str(cleaned.get("tunnel_mode", "")).strip().lower()
    if tunnel_mode and tunnel_mode not in {"socks", "ssh", "vless"}:
        return False, {}, "INVALID_TUNNEL_MODE", "tunnel-mode must be socks|ssh|vless"
    if tunnel_mode == "vless":
        raw_port = str(cleaned.get("vless_port", "")).strip() or "21080"
        if not raw_port.isdigit():
            return False, {}, "INVALID_VLESS_PORT", "vless-port must be numeric"
        port = int(raw_port)
        if port < 1 or port > 65535:
            return False, {}, "INVALID_VLESS_PORT", "vless-port must be 1..65535"
        cleaned["vless_port"] = port
        raw_uuid = str(cleaned.get("vless_uuid", "")).strip()
        if raw_uuid and not UUID_RE.fullmatch(raw_uuid):
            return False, {}, "INVALID_VLESS_UUID", "vless-uuid is invalid"
        if raw_uuid:
            cleaned["vless_uuid"] = raw_uuid
        else:
            cleaned.pop("vless_uuid", None)
    return True, cleaned, "OK", "ok"


def build_vless_profile(local_port_raw: str) -> Dict[str, Any]:
    local_port = 1081
    if local_port_raw.strip().isdigit():
        candidate = int(local_port_raw.strip())
        if 1 <= candidate <= 65535:
            local_port = candidate

    settings = current_settings()
    config = settings.get("config", {})
    tunnel_mode = str(config.get("TUNNEL_MODE", "")).strip().lower()
    uuid = str(config.get("VLESS_UUID", "")).strip()
    server_port_text = str(config.get("VLESS_PORT", "")).strip() or "21080"
    server_port = int(server_port_text) if server_port_text.isdigit() else 21080
    enabled = tunnel_mode == "vless" and bool(uuid) and bool(UUID_RE.fullmatch(uuid))

    local_link = ""
    if enabled:
        local_link = f"vless://{uuid}@127.0.0.1:{local_port}?type=tcp&security=none#{quote('Oreyzon-dnstt')}"

    return {
        "ok": True,
        "code": "OK",
        "message": "vless profile ready",
        "data": {
            "enabled": enabled,
            "uuid": uuid if enabled else "",
            "server_port": server_port if enabled else None,
            "local_default_port": local_port,
            "local_link": local_link,
        },
    }


class PanelHandler(BaseHTTPRequestHandler):
    static_dir = Path(__file__).resolve().parent / "web"

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(HTTPStatus.NO_CONTENT)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET,POST,PATCH,PUT,DELETE,OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization, X-CSRF-Token")
        self._send_security_headers()
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path.startswith("/api/"):
            if not self._authorize_api(parsed.path, "GET"):
                return
            self._handle_api_get(parsed.path, parsed.query)
            return
        if not AUTH_V2_ENABLED and AUTH_ENABLED:
            if not self._authorize_legacy_basic():
                return
        self._serve_static(parsed.path)

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path.startswith("/api/"):
            if not self._authorize_api(parsed.path, "POST"):
                return
            self._handle_api_post(parsed.path)
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_PATCH(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path.startswith("/api/"):
            if not self._authorize_api(parsed.path, "PATCH"):
                return
            self._handle_api_patch(parsed.path)
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_PUT(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path.startswith("/api/"):
            if not self._authorize_api(parsed.path, "PUT"):
                return
            self._handle_api_put(parsed.path)
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_DELETE(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path.startswith("/api/"):
            if not self._authorize_api(parsed.path, "DELETE"):
                return
            self._handle_api_delete(parsed.path)
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def _authorize_legacy_basic(self) -> bool:
        if not AUTH_ENABLED:
            return True
        raw = self.headers.get("Authorization", "")
        if not raw.startswith("Basic "):
            self._auth_required()
            return False
        token = raw.split(" ", 1)[1].strip()
        try:
            decoded = base64.b64decode(token).decode("utf-8")
            username, password = decoded.split(":", 1)
        except Exception:
            self._auth_required()
            return False
        if secrets.compare_digest(username, AUTH_USER) and secrets.compare_digest(password, AUTH_PASS):
            return True
        self._auth_required()
        return False

    def _authorize_api(self, path: str, method: str) -> bool:
        self._session_id: Optional[str] = None
        self._session: Optional[Dict[str, Any]] = None
        if not AUTH_V2_ENABLED:
            return self._authorize_legacy_basic()

        public_paths = {
            "/api/health",
            "/api/auth/login",
            "/api/auth/bootstrap-status",
        }
        if path in public_paths:
            return True

        session_id = self._get_session_cookie()
        if not session_id:
            self._json(HTTPStatus.UNAUTHORIZED, {"ok": False, "code": "UNAUTHORIZED", "message": "login required", "data": {}})
            return False
        session = AUTH_MANAGER.get_session(session_id, touch=True)
        if not session:
            self._json(HTTPStatus.UNAUTHORIZED, {"ok": False, "code": "UNAUTHORIZED", "message": "session expired", "data": {}})
            return False

        self._session_id = session_id
        self._session = session

        if method in {"POST", "PUT", "PATCH", "DELETE"}:
            csrf = self.headers.get(CSRF_HEADER, "")
            expected = str(session.get("csrf_token", ""))
            if not csrf or not expected or not secrets.compare_digest(csrf, expected):
                self._json(HTTPStatus.FORBIDDEN, {"ok": False, "code": "CSRF_INVALID", "message": "invalid csrf token", "data": {}})
                return False
        return True

    def _auth_required(self) -> None:
        self.send_response(HTTPStatus.UNAUTHORIZED)
        self.send_header("WWW-Authenticate", 'Basic realm="dnstt-panel"')
        self.send_header("Content-Type", "application/json")
        self._send_security_headers()
        self.end_headers()
        self.wfile.write(json.dumps({"error": "authentication required"}).encode("utf-8"))

    def _get_client_ip(self) -> str:
        forwarded = self.headers.get("X-Forwarded-For", "").strip()
        if forwarded:
            return forwarded.split(",")[0].strip()
        return str(self.client_address[0]) if self.client_address else "unknown"

    def _is_https(self) -> bool:
        proto = self.headers.get("X-Forwarded-Proto", "").strip().lower()
        return proto == "https"

    def _build_session_cookie(self, session_id: str, clear: bool = False) -> str:
        cookie = SimpleCookie()
        cookie[COOKIE_NAME] = "" if clear else session_id
        morsel = cookie[COOKIE_NAME]
        morsel["path"] = "/"
        morsel["httponly"] = True
        morsel["samesite"] = "Strict"
        if self._is_https():
            morsel["secure"] = True
        if clear:
            morsel["max-age"] = 0
            morsel["expires"] = "Thu, 01 Jan 1970 00:00:00 GMT"
        else:
            morsel["max-age"] = SESSION_TTL_SECONDS
        return morsel.OutputString()

    def _get_session_cookie(self) -> Optional[str]:
        raw = self.headers.get("Cookie", "")
        if not raw:
            return None
        jar = SimpleCookie()
        try:
            jar.load(raw)
        except Exception:
            return None
        token = jar.get(COOKIE_NAME)
        if not token:
            return None
        value = str(token.value).strip()
        return value or None

    def _send_security_headers(self) -> None:
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")

    def _read_json_body(self) -> Dict[str, Any]:
        raw_len = self.headers.get("Content-Length", "0").strip()
        if not raw_len.isdigit():
            raise ValueError("invalid content-length")
        content_length = int(raw_len)
        if content_length > MAX_BODY_BYTES:
            raise ValueError("body too large")
        body = self.rfile.read(content_length) if content_length else b"{}"
        if not body:
            return {}
        data = json.loads(body.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("json body must be an object")
        return data

    def _json(self, status: HTTPStatus, payload: Dict[str, Any], extra_headers: Optional[Dict[str, str]] = None) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for key, value in extra_headers.items():
                self.send_header(key, value)
        self._send_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def _handle_api_get(self, path: str, query: str = "") -> None:
        if path == "/api/health":
            self._json(
                HTTPStatus.OK,
                {
                    "ok": True,
                    "version": APP_VERSION,
                    "timestamp": now_iso(),
                },
            )
            return
        if path == "/api/auth/bootstrap-status":
            self._json(HTTPStatus.OK, AUTH_MANAGER.bootstrap_status(self._is_https()))
            return
        if path == "/api/auth/me":
            if AUTH_V2_ENABLED:
                username = str((self._session or {}).get("username", ""))
                csrf_token = str((self._session or {}).get("csrf_token", ""))
                self._json(
                    HTTPStatus.OK,
                    {"ok": True, "code": "OK", "message": "authenticated", "data": {"username": username, "csrf_token": csrf_token, "auth_v2_enabled": True}},
                )
            else:
                self._json(
                    HTTPStatus.OK,
                    {"ok": True, "code": "OK", "message": "legacy auth mode", "data": {"username": AUTH_USER if AUTH_ENABLED else "", "csrf_token": "", "auth_v2_enabled": False}},
                )
            return
        if path == "/api/dashboard":
            self._json(HTTPStatus.OK, dashboard_payload())
            return
        if path == "/api/users":
            self._json(HTTPStatus.OK, {"users": STORE.list()})
            return
        if path == "/api/settings":
            self._json(HTTPStatus.OK, current_settings())
            return
        if path == "/api/system/diagnostics":
            self._json(HTTPStatus.OK, diagnostics_payload())
            return
        if path == "/api/setup/state":
            result = agent_request("/v1/setup/state", {}, timeout=20)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_GATEWAY
            self._json(status, result)
            return
        if path == "/api/loadbalancer":
            result = agent_request("/v1/lb/list", {}, timeout=20)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_GATEWAY
            self._json(status, result)
            return
        if path == "/api/vless/profile":
            params = parse_qs(query)
            local_port = str((params.get("local_port") or ["1081"])[0])
            self._json(HTTPStatus.OK, build_vless_profile(local_port))
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "unknown endpoint"})

    def _handle_api_post(self, path: str) -> None:
        if path == "/api/auth/login":
            if not AUTH_V2_ENABLED:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "AUTH_V2_DISABLED", "message": "auth v2 is disabled", "data": {}})
                return
            try:
                payload = self._read_json_body()
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
                return
            username = str(payload.get("username", "")).strip()
            password = str(payload.get("password", "")).strip()
            if not username or not password:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_CREDENTIALS", "message": "username and password are required", "data": {}})
                return
            result = AUTH_MANAGER.login(username, password, self._get_client_ip())
            if not result.get("ok"):
                status = HTTPStatus.TOO_MANY_REQUESTS if result.get("code") == "AUTH_LOCKED" else HTTPStatus.UNAUTHORIZED
                self._json(status, result)
                return
            data = dict(result.get("data", {}))
            session_id = str(data.pop("session_id", "")).strip()
            headers: Dict[str, str] = {}
            if session_id:
                headers["Set-Cookie"] = self._build_session_cookie(session_id, clear=False)
            result["data"] = data
            self._json(HTTPStatus.OK, result, extra_headers=headers)
            return

        if path == "/api/auth/logout":
            if AUTH_V2_ENABLED:
                if self._session_id:
                    AUTH_MANAGER.delete_session(self._session_id)
                self._json(
                    HTTPStatus.OK,
                    {"ok": True, "code": "OK", "message": "logged out", "data": {}},
                    extra_headers={"Set-Cookie": self._build_session_cookie("", clear=True)},
                )
            else:
                self._json(HTTPStatus.OK, {"ok": True, "code": "OK", "message": "legacy mode", "data": {}})
            return

        if path == "/api/auth/change-password":
            if not AUTH_V2_ENABLED:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "AUTH_V2_DISABLED", "message": "auth v2 is disabled", "data": {}})
                return
            try:
                payload = self._read_json_body()
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
                return
            current_password = str(payload.get("current_password", ""))
            new_password = str(payload.get("new_password", ""))
            username = str((self._session or {}).get("username", ""))
            session_id = str(self._session_id or "")
            result = AUTH_MANAGER.change_password(username, current_password, new_password, session_id)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
            self._json(status, result)
            return

        if path == "/api/users":
            try:
                payload = self._read_json_body()
                user = STORE.create(payload)
                self._json(HTTPStatus.CREATED, {"user": user})
            except ValueError as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            except Exception as exc:  # pragma: no cover
                self._json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})
            return

        if path.startswith("/api/service/"):
            action = path.split("/")[-1]
            result = agent_request("/v1/service/action", {"action": action}, timeout=45)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
            self._json(status, result)
            return

        if path == "/api/setup/preflight":
            result = agent_request("/v1/setup/preflight", {}, timeout=30)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
            self._json(status, result)
            return

        if path == "/api/setup/install":
            try:
                payload = self._read_json_body()
                ok, cleaned, code, message = validate_setup_payload(payload)
                if not ok:
                    self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": code, "message": message, "data": {}})
                    return
                result = agent_request("/v1/setup/install", cleaned, timeout=700)
                status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
                self._json(status, result)
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
            return

        if path == "/api/setup/reconfigure":
            try:
                payload = self._read_json_body()
                ok, cleaned, code, message = validate_setup_payload(payload)
                if not ok:
                    self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": code, "message": message, "data": {}})
                    return
                result = agent_request("/v1/setup/reconfigure", cleaned, timeout=700)
                status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
                self._json(status, result)
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
            return

        if path == "/api/loadbalancer/disable":
            result = agent_request("/v1/lb/disable", {}, timeout=50)
            status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
            self._json(status, result)
            return

        self._json(HTTPStatus.NOT_FOUND, {"error": "unknown endpoint"})

    def _handle_api_patch(self, path: str) -> None:
        if path.startswith("/api/users/"):
            user_id = path.rsplit("/", 1)[-1]
            try:
                payload = self._read_json_body()
                user = STORE.update(user_id, payload)
                self._json(HTTPStatus.OK, {"user": user})
            except KeyError:
                self._json(HTTPStatus.NOT_FOUND, {"error": "user not found"})
            except ValueError as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            except Exception as exc:  # pragma: no cover
                self._json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})
            return

        self._json(HTTPStatus.NOT_FOUND, {"error": "unknown endpoint"})

    def _handle_api_put(self, path: str) -> None:
        if path == "/api/settings":
            try:
                payload = self._read_json_body()
                settings = update_settings(payload)
                self._json(HTTPStatus.OK, settings)
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            return

        if path == "/api/loadbalancer":
            try:
                payload = self._read_json_body()
                result = agent_request("/v1/lb/apply", payload, timeout=150)
                status = HTTPStatus.OK if result.get("ok") else HTTPStatus.BAD_REQUEST
                self._json(status, result)
            except Exception as exc:
                self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "unknown endpoint"})

    def _handle_api_delete(self, path: str) -> None:
        if path.startswith("/api/users/"):
            user_id = path.rsplit("/", 1)[-1]
            removed = STORE.delete(user_id)
            if not removed:
                self._json(HTTPStatus.NOT_FOUND, {"error": "user not found"})
                return
            self._json(HTTPStatus.OK, {"ok": True})
            return
        self._json(HTTPStatus.NOT_FOUND, {"error": "unknown endpoint"})

    def _serve_static(self, raw_path: str) -> None:
        rel_path = unquote(raw_path or "/")
        if rel_path == "/":
            rel_path = "/index.html"
        candidate = (self.static_dir / rel_path.lstrip("/")).resolve()
        try:
            candidate.relative_to(self.static_dir.resolve())
        except ValueError:
            self._json(HTTPStatus.BAD_REQUEST, {"error": "invalid path"})
            return
        if not candidate.exists() or not candidate.is_file():
            self._json(HTTPStatus.NOT_FOUND, {"error": "not found"})
            return

        body = candidate.read_bytes()
        mime = "application/octet-stream"
        if candidate.suffix == ".html":
            mime = "text/html; charset=utf-8"
        elif candidate.suffix == ".css":
            mime = "text/css; charset=utf-8"
        elif candidate.suffix == ".js":
            mime = "application/javascript; charset=utf-8"

        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self._send_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A003
        return


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="dnstt lightweight panel")
    parser.add_argument("--host", default="0.0.0.0", help="bind address")
    parser.add_argument("--port", default=9090, type=int, help="bind port")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    server = ThreadingHTTPServer((args.host, args.port), PanelHandler)
    print(f"dnstt-panel listening on http://{args.host}:{args.port}")
    print(f"data dir: {STORE.data_dir}")
    print(f"config: {DEFAULT_CONFIG_FILE}")
    print(f"runtime: {DEFAULT_RUNTIME_FILE}")
    print(f"agent socket: {AGENT_SOCKET_PATH}")
    if AUTH_V2_ENABLED:
        print("auth: v2 session mode")
    elif AUTH_ENABLED:
        print("auth: basic mode")
    else:
        print("auth: disabled")
    server.serve_forever()


if __name__ == "__main__":
    main()
