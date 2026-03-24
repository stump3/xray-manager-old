# Engineering Document

> Xray Manager v2.1.0 — архитектура, дизайн-решения, протоколы данных.

---

## Обзор

Монолитный bash-скрипт (~2800 строк). Один файл без внешних зависимостей — `wget | bash`.

### Компоненты и стек

| Компонент | Язык | Управление | Конфиг |
|---|---|---|---|
| **Xray-core** | Go | systemd | JSON |
| **telemt** | Rust | systemd / Docker | TOML |
| **Hysteria2** | Go (QUIC) | systemd | YAML |

---

## Архитектура

```
xray-manager.sh
│
├─ UI Layer           box_*, mi, ask, spin_*
│  └─ Псевдографика, адаптивная ширина (tput cols), spinner
│
├─ System Layer       need_root, xray_ok, server_ip
│
├─ Compat Layer       NC, die, header, gen_secret, RUN, PUT
│  └─ Псевдонимы совместимости для MTProto и Hysteria секций
│
├─ ── XRAY ──────────────────────────────────────────────────
│
├─ Config Layer       cfg, cfgw, ib_*, ib_add, ib_del
│  └─ Все изменения: jq → mktemp → mv (атомарность)
│
├─ Keys Layer         kfile, kset, kget
│  └─ .keys.<tag>: privateKey, publicKey, shortId, sni
│
├─ Limits Layer       limit_set/get/del, check_limits
│  └─ .limits.json, автодеактивация через systemd timer
│
├─ Stats Layer        get_user_traffic, fmt_bytes
│  └─ xray api statsquery → 127.0.0.1:10085
│
├─ Link Generator     gen_link, show_link_qr
│  └─ Формат по protocol:network, QR через qrencode
│
├─ Protocols          proto_vless_tcp_reality, ...  × 9
│
├─ User Management    user_add, user_del, user_list, user_stats
│
├─ ── MTPROTO ───────────────────────────────────────────────
│
├─ Telemt Layer       telemt_*
│  ├─ systemd / Docker dual-mode
│  ├─ REST API 127.0.0.1:9091
│  └─ SSH-миграция (sshpass + RUN/PUT)
│
├─ ── HYSTERIA2 ─────────────────────────────────────────────
│
├─ Hysteria Layer     hysteria_*, hy_*
│  ├─ ACME (get.hy2.sh)
│  ├─ userpass YAML management
│  └─ SSH-миграция + Let's Encrypt сертификат
│
└─ Menus              main_menu, menu_protocols, menu_users, ...
   └─ Главный экран: статус всех трёх компонентов
```

---

## Дизайн-решения

### 1. Compat Layer вместо рефакторинга

MTProto и Hysteria секции заимствованы из `server-manager` с другим набором утилит. Вместо переписывания всех функций — тонкий слой совместимости:

```bash
NC="$R"                          # server-manager → NC, xray-manager → R
die()    { printf "${RED}✗ %s${R}\n" "$*" >&2; exit 1; }
header() { clear; printf "\n${BOLD}${WHITE}  %s${R}\n" "$*"; ... }
gen_secret() { openssl rand -hex 16; }
get_public_ip() { server_ip; }   # псевдоним локальной функции
```

**Результат:** код MTProto/Hysteria работает без изменений.

### 2. Атомарные операции с конфигом

Все записи через паттерн `mktemp + mv`:

```bash
local tmp; tmp=$(mktemp)
jq --argjson ib "$inbound_json" '.inbounds += [$ib]' "$XRAY_CONF" > "$tmp" \
  && mv "$tmp" "$XRAY_CONF"
```

`mv` в пределах одного раздела — атомарная операция на уровне ОС. Конфиг никогда не окажется в полузаписанном состоянии.

### 3. Разделение ключей и конфига

Ключи хранятся в `.keys.<tag>`, а не в `config.json`:

```
/usr/local/etc/xray/.keys.vless-reality
  privateKey: <x25519 private>
  publicKey:  <x25519 public>   ← нужен только для генерации ссылок
  shortId:    <hex8>
  sni:        www.microsoft.com
  port:       443
  type:       vless-reality
```

`publicKey` вычисляется из `privateKey`, поэтому он **избыточен в конфиге Xray** — но нужен при генерации ссылок подключения.

### 4. SSH-миграция через динамические функции

```bash
init_ssh_helpers() {
    local mode="${1:-full}"
    local opts="-o StrictHostKeyChecking=no -o ConnectTimeout=10 -p ${_SSH_PORT}"
    [[ "$mode" == "telemt" ]] && opts="-o StrictHostKeyChecking=accept-new ..."

    RUN() { sshpass -p "$_SSH_PASS" ssh  $opts "${_SSH_USER}@${_SSH_IP}" "$@"; }
    PUT() { sshpass -p "$_SSH_PASS" scp -rp $opts "$@"; }
}
```

`RUN` и `PUT` — замыкания, захватывающие `_SSH_*` переменные. Режим `telemt` использует `accept-new` вместо `no` — запоминает ключ хоста при первом подключении.

### 5. telemt: API как единственный способ управления

telemt поддерживает hot reload через REST API. Скрипт **всегда** работает через API, если сервис запущен:

```
Добавить пользователя:
  POST 127.0.0.1:9091/v1/users {"username": "alice", ...}
  → telemt применяет мгновенно, существующие соединения не разрываются

vs. традиционный подход:
  Редактировать TOML → systemctl reload → ~30 сек перебоя
```

### 6. Hysteria2: DNS до ACME

ACME HTTP-01 проваливается если домен не указывает на сервер. Проверка до установки:

```bash
server_ip=$(server_ip)                   # icanhazip.com / ipify.org
domain_ips=$(hy_resolve_a "$domain")     # dig / getent ahostsv4
if ! echo "$domain_ips" | grep -qx "$server_ip"; then
    warn "Домен не указывает на этот сервер!"
    # Предложение продолжить принудительно
fi
```

Самая частая причина ошибок при установке Hysteria2 — несоответствие DNS.

### 7. Hysteria2 — два режима, одна кодовая база

Xray-core содержит **нативную реализацию Hysteria2** (`proxy/hysteria/server.go`). Это полноценный инбаунд, отличающийся от всех остальных одной важной деталью:

```
Нативный Xray:           protocol:"hysteria" + network:"hysteria"
                         settings.users: [{email, password}]

Все остальные протоколы: settings.clients: [{email, id/password}]
```

Из-за этого в скрипте добавлен универсальный хелпер `ib_emails()`:

```bash
ib_emails() {
    # Читает из .settings.clients (все протоколы) ИЛИ .settings.users (hysteria)
    jq -r --arg t "$tag" '
        .inbounds[]|select(.tag==$t)|
        ((.settings.clients//[]) + (.settings.users//[]))[].email
    ' "$XRAY_CONF"
}
```

И `_remove_user_from_tag()` очищает оба поля одновременно:
```bash
jq '(.inbounds[]|select(.tag==$t)|.settings.clients) |= (. // [] | map(select(.email!=$e)))
  | (.inbounds[]|select(.tag==$t)|.settings.users)   |= (. // [] | map(select(.email!=$e)))'
```

**Port Hopping** в нативном варианте — через `hysteriaSettings.udphop`:
```json
"udphop": {"port": "20000-29999", "interval": 30}
```
vs. отдельный бинарник, где это нативная функция транспортного уровня.

| | Нативный Xray | Отдельный бинарник |
|---|:---:|:---:|
| ACME | ✗ | ✅ |
| Masquerade | ✗ | ✅ |
| Stats API | ✅ | ✗ |
| `.limits.json` | ✅ | ✗ |

### 8. Генератор ссылок — матрица protocol:network

```bash
gen_link() {
  case "${proto}:${net}" in
    vless:tcp|vless:raw)  # → vless://...?security=reality&flow=xtls-rprx-vision
    vless:xhttp)          # → vless://...?type=xhttp&mode=auto
    vless:ws)             # → vless://...?security=tls&type=ws
    vless:grpc)           # → vless://...?type=grpc&serviceName=...
    vmess:ws|vmess:tcp)   # → vmess://base64(JSON)
    trojan:tcp)           # → trojan://password@domain:port
    shadowsocks:tcp)      # → ss://base64(method:serverPass:userPass)@ip:port
  esac
}
```

### 9. XHTTP: критическое различие target vs dest

```json
// TCP → realitySettings
{ "dest": "github.com:443" }

// XHTTP → realitySettings
{ "target": "github.com:443" }
```

Неправильный ключ → Xray не запускается. Это баг в `simple-xray-core` (использует `dest` для XHTTP).

---

## Расширенные функции — дизайн-решения

### Fragment и Noises

Оба модифицируют **существующий `freedom` outbound** через `settings.fragment` и `settings.noises`:

```bash
# Fragment — добавляется к settings существующего outbound
jq '(.outbounds[]|select(.protocol=="freedom" and .tag=="direct")|.settings) |= (. // {} | .fragment = $frag)'

# Noises — аналогично
jq '(.outbounds[]|select(.protocol=="freedom")|.settings) |= (. // {} | .noises = $noises)'
```

Fragment работает только на TCP-уровне, Noises — только на UDP. Не влияют на проксированный трафик (VLESS/VMess/Trojan используют собственный транспорт).

### Fallbacks

Fallbacks хранятся в `settings.fallbacks[]` внутри inbound. Xray проверяет их последовательно при неудачной аутентификации:

```json
"fallbacks": [
  {"alpn": "h2",         "dest": 8080},   // h2 → nginx
  {"path": "/ws",        "dest": 8081},   // WebSocket → другой сервис
  {"dest": 80}                            // всё остальное → заглушка
]
```

**Ограничение по транспорту:** работает только с `network: "raw"/"tcp"` + `security: "tls"`. При REALITY сервер перехватывает трафик до TLS-рукопожатия — fallbacks не применимы.

### Hysteria2 Outbound vs Inbound

```
Inbound  (сервер): settings.users[].password  — кто к нам
Outbound (клиент): settings.address/port      — куда мы
                   hysteriaSettings.auth       — наш пароль там
```

В `outbound` нет `users` — только адрес сервера и `auth`. `hysteriaSettings` на клиенте содержит только `version`, `auth`, `up`, `down`, `udphop` (опционально).

### Observatory + Balancer

Observatory хранится в корне конфига:
```json
{"observatory": {"subjectSelector": ["out-"], "probeUrl": "...", "probeInterval": "30s"}}
```

Balancer — в `routing.balancers[]`:
```json
{"balancers": [{"tag": "lb", "selector": ["out-"], "strategy": {"type": "leastPing"}}]}
```

Routing rule использует `balancerTag` вместо `outboundTag`:
```json
{"inboundTag": ["main-in"], "balancerTag": "lb"}
```

`leastPing` и `leastLoad` требуют Observatory. `random` и `roundRobin` работают без него.

### Metrics vs Stats API

| Аспект | Stats API | Metrics |
|---|---|---|
| Транспорт | gRPC через `dokodemo-door` inbound | HTTP через `metrics.listen` |
| Запрос | `xray api statsquery --server=:10085` | `curl :11111/debug/vars` |
| Конфиг | `"api": {...}` + inbound + policy | `"metrics": {"listen": "..."}` |
| Дополнительно | Ничего | pprof, expvars |

Metrics добавляется в корень конфига одной строкой — без отдельного inbound.

---

## Протоколы данных

### `.limits.json`

```json
{
  "<inbound-tag>": {
    "<email>": {
      "expire_ts":           "1767225599",
      "expire_date":         "2025-12-31",
      "traffic_limit_bytes": "10737418240",
      "traffic_limit_gb":    "10"
    }
  }
}
```

### `.keys.<tag>`

```
privateKey: <base64>
publicKey:  <base64>
shortId:    <hex8>
sni:        www.microsoft.com
port:       443
type:       vless-reality
```

### Xray `config.json` — минимальная структура

```json
{
  "stats": {},
  "api":    {"tag": "api", "services": ["StatsService"]},
  "policy": {"levels": {"0": {"statsUserUplink": true, "statsUserDownlink": true}}},
  "inbounds": [
    {"tag": "api", "listen": "127.0.0.1", "port": 10085, "protocol": "dokodemo-door"},
    {"tag": "vless-reality", "port": 443, "protocol": "vless", ...}
  ],
  "outbounds": [{"protocol": "freedom"}, {"protocol": "blackhole"}],
  "routing": {
    "rules": [
      {"inboundTag": ["api"], "outboundTag": "api"},
      {"domain": ["geosite:category-ads-all"], "outboundTag": "block"}
    ]
  }
}
```

### telemt `telemt.toml`

```toml
[general]
use_middle_proxy = true      # официальные серверы Telegram

[server.api]
enabled   = true
listen    = "127.0.0.1:9091"
whitelist = ["127.0.0.1/32"]  # только localhost

[censorship]
tls_domain    = "petrovich.ru"
mask          = true
tls_emulation = true

[access.users]
alice = "hex32secret1"
```

### Hysteria2 `config.yaml`

```yaml
listen: 0.0.0.0:8443          # или 0.0.0.0:20000-29999 (port hopping)

acme:
  type: http
  domains: [cdn.example.com]
  ca: letsencrypt

auth:
  type: userpass
  userpass:
    admin: "password"

masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com
    rewriteHost: true

quic:
  initStreamReceiveWindow: 26843545
  initConnReceiveWindow:   67108864
```

---

## Зависимости

### Автоустанавливаемые пакеты

| Пакет | Назначение |
|---|---|
| `curl` | Загрузка бинарников, определение IP |
| `jq` | Работа с JSON |
| `openssl` | Пароли, ключи, hex |
| `qrencode` | QR в терминале (ANSIUTF8) |
| `python3` | URL-кодирование, парсинг API-ответов |
| `dnsutils` | `dig` для проверки DNS (Hysteria) |
| `sshpass` | SSH-миграция (по запросу) |

### Устанавливаемые бинарники

| Бинарник | Источник | Команды |
|---|---|---|
| `xray` | github.com/XTLS/Xray-core | `uuid`, `x25519`, `api statsquery` |
| `telemt` | github.com/telemt/telemt | `--version`; REST API :9091 |
| `hysteria` | get.hy2.sh | `version`; systemd сервис |

---

## Безопасность

| Аспект | Решение |
|---|---|
| Ключи REALITY | `xray x25519` — встроенный генератор ядра |
| Пароли | `openssl rand -base64 24` или `openssl rand -hex 16` |
| Stats API | `127.0.0.1:10085` — только localhost |
| telemt API | `127.0.0.1:9091` + whitelist `127.0.0.1/32` |
| Атомарность | Все записи: `jq > tmp && mv tmp config` |
| Systemd telemt | `NoNewPrivileges=true`, `CapabilityBoundingSet=CAP_NET_BIND_SERVICE` |

---

## Известные ограничения

| # | Ограничение | Обходной путь |
|---|---|---|
| 1 | Stats API сбрасывает счётчики при перезапуске Xray | Внешняя БД (roadmap) |
| 2 | `systemctl reload hysteria-server` разрывает соединения на ~1-2 сек | HTTP auth режим (roadmap) |
| 3 | telemt миграция — только systemd-режим | Docker: ручная копия docker-compose.yml |
| 4 | `server_ip()` возвращает IPv4 | IPv6-серверы: правка ссылок вручную |
| 5 | BBR требует ядро ≥ 4.9 | Предупреждение в UI, нефатально |
| 6 | Shadowsocks multi-user URI — нестандартный формат | Часть клиентов не поддерживает |

---

## Тестирование

```bash
# Синтаксис
bash -n xray-manager.sh

# shellcheck
shellcheck -x xray-manager.sh
```

### Известные предупреждения shellcheck

| Код | Место | Причина |
|---|---|---|
| SC2034 | Весь скрипт | Динамический `printf -v` — переменные используются |
| SC2086 | jq-фильтры | Намеренно — jq требует нераскрытые переменные |
| SC2046 | SSH opts | Намеренно — opts это список флагов, не одна строка |
