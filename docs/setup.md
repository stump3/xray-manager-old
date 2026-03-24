# Пошаговая установка

## Архитектура

```
Клиент
  │
  ├─ TCP:443  → Nginx (HTTPS)
  │               ├─ /ws           → Xray VLESS+WebSocket  (127.0.0.1:10001)
  │               ├─ /SUB_TOKEN/   → Сервер подписки       (127.0.0.1:8888)
  │               └─ /*            → Заглушка-сайт (маскировка)
  │
  ├─ UDP:443  → Xray Hysteria2 (напрямую, без Nginx)
  │
  └─ TCP:8443 → Xray VLESS+REALITY (напрямую, без Nginx)
```

Nginx — постоянный фронтенд. Любой новый TLS-протокол добавляется одним `location`.  
REALITY и Hysteria2 работают напрямую — Nginx их не касается.

## Требования

| | |
|---|---|
| ОС | Ubuntu 22.04+ / Debian 11+ |
| Права | root |
| Архитектура | x86_64, arm64 |
| RAM | 256 MB+ |
| Домен | Обязателен (нужен для Hysteria2 и Nginx HTTPS) |
| DNS | A-запись домена → IP сервера до запуска |

---

## Шаг 1 — Клонировать репозиторий

```bash
git clone https://github.com/YOUR/xray-mgr.git
cd xray-mgr
```

## Шаг 2 — Запустить install.sh

```bash
sudo bash scripts/install.sh
```

Скрипт интерактивно спросит:

```
? Ваш домен (напр. vpn.example.com): vpn.mydomain.com
? Email для Let's Encrypt: me@gmail.com
? Порт VLESS+WebSocket (внутренний) [10001]:
? Порт VLESS+REALITY (снаружи) [8443]:

→ Всё верно? [Y/n]:
```

После подтверждения скрипт:
1. Установит nginx, certbot, jq, qrencode, python3
2. Откроет порты в UFW (22, 80, 443 TCP, 443 UDP, 8443 TCP)
3. Выпустит TLS-сертификат через Let's Encrypt
4. Настроит Nginx с вашим доменом и сгенерированным SUB_TOKEN
5. Установит Xray-core
6. Установит xray-manager как системную команду
7. Сохранит все параметры в `/root/.xray-mgr-install`

В конце выведет готовые URL подписки:
```
  URL подписки:
    Base64  https://vpn.mydomain.com/abc123.../sub
    Clash   https://vpn.mydomain.com/abc123.../clash
```

## Шаг 3 — Настроить протоколы

```bash
sudo xray-manager
```

### VLESS + WebSocket + TLS (через Nginx)

```
→ 2) Протоколы → 3) VLESS + WebSocket + TLS
  Порт:   10001          ← внутренний, совпадает с WS_PORT из install.sh
  Домен:  vpn.mydomain.com
  Path:   /ws
  Cert:   /etc/letsencrypt/live/vpn.mydomain.com/fullchain.pem
  Key:    /etc/letsencrypt/live/vpn.mydomain.com/privkey.pem
```

### VLESS + REALITY (напрямую на 8443)

```
→ 2) Протоколы → 1) VLESS + TCP + REALITY
  Порт:  8443
  SNI:   www.microsoft.com   ← маскировка, любой крупный сайт с TLS 1.3
```

Домен не нужен. В ссылке будет IP сервера.

### Hysteria2 (UDP:443)

```
→ 2) Протоколы → 10) Hysteria2 (нативный Xray)
  Порт:   443
  Домен:  vpn.mydomain.com
  Cert:   /etc/letsencrypt/live/vpn.mydomain.com/fullchain.pem
  Key:    /etc/letsencrypt/live/vpn.mydomain.com/privkey.pem
  Скорость: BBR (рекомендуется)
```

## Шаг 4 — Добавить пользователей

```
→ 3) Пользователи → 1) Добавить
  Выбрать inbound → ввести имя (формат: user@vpn или просто alice)
```

Повторить для каждого протокола. Имя пользователя — это просто идентификатор, реальный email не нужен.

Пользователь добавляется **без перезапуска** — через gRPC API Xray (`xray api adu`). Существующие соединения не рвутся.

## Шаг 5 — Запустить сервер подписки

```
→ 3) Пользователи → 8) Подписка → 1) Запустить сервер подписки
  Порт:   8888
  Токен:  (введите тот же SUB_TOKEN что показал install.sh)
```

После запуска клиенты могут получать подписку по URL из шага 2.

### Настройка интервала обновления

```
→ 3) Пользователи → 8) Подписка → 6) Интервал обновления
  Введите часы (1–168), дефолт: 12
```

### Автообновление при добавлении пользователя

```
→ 3) Пользователи → 8) Подписка → 7) Автообновление при добавлении
  → Включить? [Y/n]
```

При включённом флаге — файлы подписки обновляются сразу после добавления пользователя. Клиент получит нового пользователя при следующем обновлении.

## Шаг 6 — Проверить

```bash
# Nginx работает
curl -I https://vpn.mydomain.com

# Подписка отдаётся (должен вернуть base64)
curl https://vpn.mydomain.com/ВАШ_ТОКЕН/sub | head -c 100

# Xray активен
systemctl status xray

# Статистика трафика
sudo xray-manager → 3) Пользователи → 5) Статистика
```

---

## Добавление нового протокола

### TLS-based (VMess, Trojan, gRPC, HTTPUpgrade)

1. `sudo xray-manager → 2) Протоколы → выбрать`, указать порт (напр. 10002)
2. Добавить в `/etc/nginx/sites-available/vpn.conf`:

```nginx
# VMess + WebSocket
location /vmess {
    proxy_pass         http://127.0.0.1:10002;
    proxy_http_version 1.1;
    proxy_set_header   Upgrade $http_upgrade;
    proxy_set_header   Connection "upgrade";
    proxy_read_timeout 86400s;
}

# gRPC — используется grpc_pass, не proxy_pass
location /grpc.service {
    grpc_pass grpc://127.0.0.1:10003;
}
```

3. `sudo nginx -t && sudo systemctl reload nginx`

### REALITY-based (без Nginx)

1. `sudo xray-manager → 2) Протоколы → VLESS+REALITY`, указать новый порт (напр. 8444)
2. Открыть порт: `ufw allow 8444/tcp`
3. Nginx не трогать

---

## Обновление сертификата

Certbot обновляет автоматически через `certbot.timer`.  
После обновления `scripts/certbot-deploy-hook.sh` перезагружает nginx и xray.

Проверить:
```bash
certbot renew --dry-run
systemctl status certbot.timer
```

---

## Структура файлов на сервере

```
/usr/local/bin/
├── xray                              ← Xray-core
└── xray-manager                      ← менеджер

/usr/local/etc/xray/
├── config.json                       ← конфиг Xray
├── .keys.<tag>                       ← ключи протоколов (x25519, SNI, shortId)
├── .limits.json                      ← лимиты пользователей
└── subscriptions/
    ├── server.py                     ← HTTP-сервер подписки
    ├── .token                        ← токен безопасности
    ├── .port                         ← порт сервера
    ├── .interval                     ← интервал обновления (часы)
    ├── .autoupdate                   ← флаг автообновления (0/1)
    ├── all.b64                       ← подписка всех пользователей
    ├── all.clash.yaml                ← Clash конфиг
    ├── user_NAME_at_DOMAIN.b64       ← индивидуальная подписка
    └── user_NAME_at_DOMAIN.clash.yaml

/etc/nginx/sites-available/
└── vpn.conf                          ← vhost конфиг

/etc/systemd/system/
├── xray.service
├── xray-sub.service                  ← сервер подписки
├── xray-limits.service               ← проверка лимитов (oneshot)
└── xray-limits.timer                 ← каждые 5 минут

/root/
├── .xray-mgr-install                 ← параметры установки (домен, токен)
└── xray-backups/                     ← бэкапы конфига

/etc/letsencrypt/renewal-hooks/deploy/
└── reload-services.sh                ← авторестарт после обновления сертификата
```

---

## Удаление

```bash
# Xray
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge
rm -f /usr/local/etc/xray/.keys.* /usr/local/etc/xray/.limits.json
rm -rf /usr/local/etc/xray/subscriptions
rm -f /usr/local/bin/xray-manager
systemctl disable --now xray-limits.timer xray-sub 2>/dev/null || true

# Nginx конфиг
rm -f /etc/nginx/sites-enabled/vpn.conf /etc/nginx/sites-available/vpn.conf
systemctl reload nginx

# Сертификат (опционально)
certbot delete --cert-name ВАШ_ДОМЕН
```
