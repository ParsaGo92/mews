#!/usr/bin/env python3
"""Root agent for secure execution of dnstt API commands."""

import argparse
import json
import os
import secrets
import socket
import subprocess
import threading
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from socketserver import UnixStreamServer
from typing import Any, Dict, List, Tuple

SOCKET_PATH = Path(os.getenv("OREYZON_AGENT_SOCKET", "/run/oreyzon-agent.sock"))
TOKEN_PATH = Path(os.getenv("OREYZON_AGENT_TOKEN_FILE", "/etc/dnstt/panel/agent.token"))
CLI_PATH = Path(os.getenv("OREYZON_DN_CLI_PATH", str(Path(__file__).resolve().parents[1] / "dn.sh")))
MAX_BODY_BYTES = 1024 * 1024


def now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def ensure_token() -> str:
    TOKEN_PATH.parent.mkdir(parents=True, exist_ok=True)
    if not TOKEN_PATH.exists():
        token = secrets.token_urlsafe(48)
        TOKEN_PATH.write_text(token + "\n", encoding="utf-8")
        os.chmod(TOKEN_PATH, 0o600)
        return token
    token = TOKEN_PATH.read_text(encoding="utf-8").strip()
    if not token:
        token = secrets.token_urlsafe(48)
        TOKEN_PATH.write_text(token + "\n", encoding="utf-8")
        os.chmod(TOKEN_PATH, 0o600)
    return token


AGENT_TOKEN = ensure_token()


def run_cli(args: List[str], timeout: int = 180) -> Tuple[bool, Dict[str, Any]]:
    cmd = [str(CLI_PATH), "api", *args]
    try:
        process = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except Exception as exc:
        return False, {"ok": False, "code": "AGENT_EXEC_ERROR", "message": str(exc), "data": {}}

    stdout = process.stdout.strip()
    stderr = process.stderr.strip()

    payload: Dict[str, Any]
    try:
        payload = json.loads(stdout) if stdout else {}
    except Exception:
        return False, {
            "ok": False,
            "code": "AGENT_INVALID_JSON",
            "message": "dn.sh api returned non-JSON output",
            "data": {"stdout": stdout, "stderr": stderr, "exit_code": process.returncode},
        }

    if not isinstance(payload, dict):
        return False, {
            "ok": False,
            "code": "AGENT_INVALID_PAYLOAD",
            "message": "dn.sh api returned invalid payload",
            "data": {"stdout": stdout, "stderr": stderr, "exit_code": process.returncode},
        }

    if stderr:
        payload.setdefault("data", {})
        if isinstance(payload["data"], dict):
            payload["data"]["stderr"] = stderr
    payload.setdefault("ok", process.returncode == 0)
    payload.setdefault("code", "OK" if process.returncode == 0 else "CLI_ERROR")
    payload.setdefault("message", "ok" if process.returncode == 0 else "command failed")
    payload.setdefault("data", {})
    return process.returncode == 0 and bool(payload.get("ok")), payload


class ThreadedUnixServer(UnixStreamServer):
    daemon_threads = True
    allow_reuse_address = True


class AgentHandler(BaseHTTPRequestHandler):
    server_version = "OreyzonAgent/1.0"

    def do_POST(self) -> None:  # noqa: N802
        if not self._authorized():
            self._json(HTTPStatus.UNAUTHORIZED, {"ok": False, "code": "UNAUTHORIZED", "message": "invalid token", "data": {}})
            return

        try:
            body = self._read_json_body()
        except ValueError as exc:
            self._json(HTTPStatus.BAD_REQUEST, {"ok": False, "code": "INVALID_BODY", "message": str(exc), "data": {}})
            return

        ok, payload, status = self._dispatch(self.path, body)
        self._json(status, payload)

    def _dispatch(self, path: str, body: Dict[str, Any]) -> Tuple[bool, Dict[str, Any], HTTPStatus]:
        if path == "/v1/setup/state":
            ok, payload = run_cli(["setup-state"], timeout=20)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/setup/preflight":
            ok, payload = run_cli(["preflight"], timeout=30)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/setup/install":
            args = self._build_install_args(body)
            ok, payload = run_cli(["install", *args], timeout=600)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/setup/reconfigure":
            args = self._build_install_args(body)
            ok, payload = run_cli(["reconfigure", *args], timeout=600)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/service/status":
            ok, payload = run_cli(["service-status"], timeout=20)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/service/action":
            action = str(body.get("action", "")).strip()
            ok, payload = run_cli(["service-action", "--action", action], timeout=45)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/lb/list":
            ok, payload = run_cli(["lb-list"], timeout=20)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/lb/apply":
            lb_config = body.get("config", body)
            args, err = self._build_lb_apply_args(lb_config)
            if err:
                return False, {"ok": False, "code": "INVALID_LB_CONFIG", "message": err, "data": {}}, HTTPStatus.BAD_REQUEST
            ok, payload = run_cli(["lb-apply", *args], timeout=120)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        if path == "/v1/lb/disable":
            ok, payload = run_cli(["lb-disable"], timeout=30)
            return ok, payload, HTTPStatus.OK if ok else HTTPStatus.BAD_REQUEST

        return False, {"ok": False, "code": "NOT_FOUND", "message": "unknown endpoint", "data": {}}, HTTPStatus.NOT_FOUND

    def _build_install_args(self, body: Dict[str, Any]) -> List[str]:
        keys = [
            ("ns_subdomain", "--ns-subdomain"),
            ("network_profile", "--network-profile"),
            ("tunnel_mode", "--tunnel-mode"),
            ("mtu", "--mtu"),
            ("adaptive_mtu", "--adaptive-mtu"),
            ("vless_port", "--vless-port"),
            ("vless_uuid", "--vless-uuid"),
        ]
        args: List[str] = []
        for src, flag in keys:
            value = body.get(src)
            if value is None or value == "":
                continue
            args.extend([flag, str(value)])
        return args

    def _build_lb_apply_args(self, config: Any) -> Tuple[List[str], str]:
        if not isinstance(config, dict):
            return [], "config must be object"
        listen_port = config.get("listen_port")
        targets = config.get("targets")
        if listen_port in (None, ""):
            return [], "listen_port is required"
        if not isinstance(targets, list) or not targets:
            return [], "targets must be non-empty array"
        algorithm = str(config.get("algorithm", "weighted_round_robin")).strip().lower()
        if algorithm not in {"weighted_round_robin", "wrr"}:
            return [], "algorithm must be weighted_round_robin"
        targets_json = json.dumps(targets, separators=(",", ":"))
        return [
            "--listen-port",
            str(listen_port),
            "--algorithm",
            "wrr",
            "--targets-json",
            targets_json,
        ], ""

    def _authorized(self) -> bool:
        token = self.headers.get("X-Oreyzon-Token", "")
        return bool(token) and secrets.compare_digest(token, AGENT_TOKEN)

    def _read_json_body(self) -> Dict[str, Any]:
        raw_len = self.headers.get("Content-Length", "0").strip()
        if not raw_len.isdigit():
            raise ValueError("invalid content length")
        size = int(raw_len)
        if size > MAX_BODY_BYTES:
            raise ValueError("body too large")
        raw = self.rfile.read(size) if size else b"{}"
        try:
            data = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            raise ValueError(f"invalid json: {exc}") from exc
        if not isinstance(data, dict):
            raise ValueError("json body must be object")
        return data

    def _json(self, status: HTTPStatus, payload: Dict[str, Any]) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A003
        return


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Oreyzon root agent")
    parser.add_argument("--socket", default=str(SOCKET_PATH), help="unix socket path")
    parser.add_argument("--token-file", default=str(TOKEN_PATH), help="token file path")
    parser.add_argument("--cli", default=str(CLI_PATH), help="dn.sh path")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    global SOCKET_PATH, TOKEN_PATH, CLI_PATH, AGENT_TOKEN
    SOCKET_PATH = Path(args.socket)
    TOKEN_PATH = Path(args.token_file)
    CLI_PATH = Path(args.cli)
    AGENT_TOKEN = ensure_token()

    SOCKET_PATH.parent.mkdir(parents=True, exist_ok=True)
    if SOCKET_PATH.exists():
        SOCKET_PATH.unlink()

    server = ThreadedUnixServer(str(SOCKET_PATH), AgentHandler)
    os.chmod(SOCKET_PATH, 0o660)
    print(f"oreyzon-agent listening on {SOCKET_PATH}")
    print(f"token file: {TOKEN_PATH}")
    print(f"cli path: {CLI_PATH}")
    server.serve_forever()


if __name__ == "__main__":
    main()
