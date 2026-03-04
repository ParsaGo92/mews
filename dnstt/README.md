# Oreyzon (GitHub Ready)

پنل سبک مدیریت `dnstt` با:

- Setup Wizard اجباری
- مدیریت کاربر/حجم
- کنترل سرویس
- Load Balancer
- لاگین ادمین با Session (Auth V2)
- Tunnel mode: `socks` / `ssh` / `vless`

## نصب خودکار (بدون مراحل دستی)

حالت تعاملی (خودش یوزر/پس/کانفیگ را می‌پرسد):

```bash
sudo bash scripts/install_oreyzon.sh
```

غیرفعال کردن promptها (برای CI):

```bash
sudo bash scripts/install_oreyzon.sh --non-interactive \
  --admin-pass 'StrongPass123!' \
  --ns-subdomain t.example.com
```

حالت تعاملی اجباری:

```bash
sudo bash scripts/install_oreyzon.sh --interactive
```

اجرای مستقیم با پارامتر:

```bash
sudo bash scripts/install_oreyzon.sh \
  --admin-pass 'StrongPass123!' \
  --ns-subdomain t.example.com
```

نصب مستقیم از GitHub (بدون clone دستی):

```bash
sudo bash <(curl -fsSL https://raw.githubusercontent.com/<YOUR_USER>/<YOUR_REPO>/main/scripts/install_oreyzon.sh) \
  --repo-url https://github.com/<YOUR_USER>/<YOUR_REPO>.git \
  --repo-ref main \
  --admin-pass 'StrongPass123!' \
  --ns-subdomain t.example.com
```

اختیاری:

```bash
sudo bash scripts/install_oreyzon.sh \
  --admin-user admin \
  --admin-pass 'StrongPass123!' \
  --repo-url https://github.com/<YOUR_USER>/<YOUR_REPO>.git \
  --repo-ref main \
  --ns-subdomain t.example.com \
  --network-profile balanced \
  --tunnel-mode socks \
  --adaptive-mtu true \
  --mtu 1100 \
  --panel-port 9090 \
  --panel-host 0.0.0.0 \
  --install-dir /opt/oreyzon \
  --auth-v2 true
```

نمونه نصب VLESS روی dnstt:

```bash
sudo bash scripts/install_oreyzon.sh \
  --admin-pass 'StrongPass123!' \
  --ns-subdomain t.example.com \
  --tunnel-mode vless \
  --vless-port 21080
```

در پنل، لینک آماده VLESS over dnstt با حالت local نمایش داده می‌شود (پیش‌فرض local port = `1081`).

فقط نصب پنل بدون نصب dnstt:

```bash
sudo bash scripts/install_oreyzon.sh \
  --admin-pass 'StrongPass123!' \
  --skip-dnstt-install
```

## انتشار روی GitHub

1. همین ریپو را push کن.
2. روی سرور فقط clone بگیر و دستور نصب بالا را اجرا کن.
3. پنل بالا می‌آید و ادمین هم خودکار ساخته می‌شود.

## آدرس پنل

`http://SERVER_IP:9090`

## ریست رمز ادمین

```bash
sudo DNSTT_PANEL_DATA_DIR=/etc/dnstt/panel \
python3 /opt/oreyzon/panel/admin_cli.py reset-password --username admin --password 'NewPass123!'
```

## لاگ‌ها

```bash
sudo journalctl -u oreyzon-agent -n 200 --no-pager
sudo journalctl -u oreyzon-panel -n 200 --no-pager
sudo journalctl -u dnstt-server -n 200 --no-pager
```
