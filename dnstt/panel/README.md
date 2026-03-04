# Oreyzon Panel

Provisioning + management panel for `dnstt`:

- hard setup wizard gate (install/reconfigure from panel)
- users and quota management
- service state and service controls
- load balancer management (HAProxy WRR targets)
- runtime + config settings from dnstt files
- tunnel mode support: `socks`, `ssh`, `vless` (single UUID v1)

## Components

1. `panel/server.py` (web panel, non-root)
2. `panel/agent.py` (root agent, unix socket)
3. `dn.sh api ...` (non-interactive JSON CLI)
4. `panel/admin_cli.py` (offline admin password reset/bootstrap)
5. `scripts/install_oreyzon.sh` (automated install for GitHub deployment)

## Run Agent (root)

```bash
sudo python3 panel/agent.py
```

Defaults:

- socket: `/run/oreyzon-agent.sock`
- token: `/etc/dnstt/panel/agent.token`
- cli path: `./dn.sh`

## Run Panel

```bash
python3 panel/server.py --host 0.0.0.0 --port 9090
```

Open:

```text
http://YOUR_SERVER_IP:9090
```

## Data and Config Paths

- Users DB: `/etc/dnstt/panel/users.json` if writable, otherwise `panel/.dnstt-panel-data/users.json`
- dnstt config: `/etc/dnstt/dnstt-server.conf`
- dnstt runtime env: `/etc/dnstt/dnstt-runtime.env`
- LB targets: `/etc/dnstt/lb/targets.json`
- LB state: `/etc/dnstt/lb/state.env`
- HAProxy config managed by Oreyzon: `/etc/haproxy/haproxy.cfg`

Override with env vars:

- `DNSTT_PANEL_DATA_DIR`
- `DNSTT_CONFIG_FILE`
- `DNSTT_RUNTIME_ENV_FILE`
- `DNSTT_SERVICE_NAME` (default: `dnstt-server`)
- `OREYZON_AGENT_SOCKET`
- `OREYZON_AGENT_TOKEN_FILE`
- `OREYZON_DN_CLI_PATH`

## Auth V2 (Session + Login Page)

Enable new auth mode:

```bash
export OREYZON_AUTH_V2=true
python3 panel/server.py --host 0.0.0.0 --port 9090
```

Behavior:

- dedicated login page (no browser basic-auth popup)
- secure session cookie (`HttpOnly`, `SameSite=Strict`, `Secure` on HTTPS)
- CSRF required for `POST/PUT/PATCH/DELETE`
- brute-force guard: 5 failures -> 15 minute lock
- session idle timeout: 12 hours
- password hash: `scrypt` (fallback: `pbkdf2_sha256` if `scrypt` is unavailable in Python build)

Admin bootstrap source:

- one-time import from `DNSTT_PANEL_AUTH_USER` + `DNSTT_PANEL_AUTH_PASS` if `admin.json` does not exist
- after import, local admin DB is source of truth

## Legacy Basic Auth (deprecated)

```bash
export DNSTT_PANEL_AUTH_USER=admin
export DNSTT_PANEL_AUTH_PASS='strong-password'
python3 panel/server.py --host 0.0.0.0 --port 9090
```

Notes:

- Basic auth is used only when `OREYZON_AUTH_V2` is not enabled.
- Env auth values are kept only for one-time bootstrap in Auth V2 mode.

## Admin Password Reset / Bootstrap

Reset (or initialize if missing) admin password:

```bash
python3 panel/admin_cli.py reset-password --username admin --password 'StrongPass123!'
```

Exit codes:

- `0` success
- `2` invalid command
- `4` username mismatch with existing admin record
- `5` password policy failure

## API Summary

- `GET /api/auth/bootstrap-status`
- `POST /api/auth/login`
- `POST /api/auth/logout`
- `GET /api/auth/me`
- `POST /api/auth/change-password`
- `GET /api/setup/state`
- `POST /api/setup/preflight`
- `POST /api/setup/install`
- `POST /api/setup/reconfigure`
- `GET /api/vless/profile`
- `GET /api/dashboard`
- `GET /api/users`
- `POST /api/users`
- `PATCH /api/users/{id}`
- `DELETE /api/users/{id}`
- `GET /api/settings`
- `PUT /api/settings`
- `POST /api/service/{start|stop|restart}`
- `GET /api/loadbalancer`
- `PUT /api/loadbalancer`
- `POST /api/loadbalancer/disable`
- `GET /api/system/diagnostics`

## Notes

- Agent and `dn.sh api` perform privileged operations.
- Panel expects linux + systemd on target host.
- If running over HTTP, panel shows security warning; use HTTPS in production.
- VLESS profile endpoint returns local link for dnstt clients (`127.0.0.1`, default local port `1081`).
