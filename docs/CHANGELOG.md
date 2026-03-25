# Changelog

> Все значимые изменения документируются здесь.  
> Формат: [Keep a Changelog](https://keepachangelog.com/ru/1.0.0/)

---

## [2.5.0] — 2026-03-25

### 🔒 Безопасность

- **Защита от path traversal в `do_restore()`** — перед распаковкой архива проверяются все пути через `tar -tz`. Пути за пределами `/usr/local/etc/xray/` прерывают восстановление с диагностическим выводом. Закрывает класс атак через специально сформированный `.tar.gz`.
- **Улучшена валидация имени пользователя** — минимальная длина 2 символа, разрешены только `a-zA-Z0-9._@-`. Имена вида `bob`, `alice`, `user1` полностью валидны — поле является идентификатором Xray, а не email-адресом. Предотвращает инъекцию спецсимволов shell в URI и имена файлов.

### ⚡ Производительность

- **`check_limits` — один батч-запрос вместо N×2 форков** — вместо отдельного вызова `xray api statsquery` на каждого пользователя (и отдельно на uplink/downlink) делается один запрос без `-pattern`, результат парсится через `jq` по имени ключа. При 50 пользователях снижает количество форков с 100 до 1 на каждый цикл таймера.
- **`server_ip()` кешируется до цикла генерации ссылок** — в `_sub_links_for_email()` и `_sub_clash_for_email()` IP запрашивается один раз и передаётся в `gen_link()` третьим аргументом. Устраняет N×M HTTP-запросов к `icanhazip.com` при обновлении подписки.

### 🔧 Исправления

- **Переобъявление цветовых переменных в compat-секции** — блок `RED='\e[31m'; GREEN='\e[32m'...` (строки ~3037) с одинарными кавычками переопределял переменные, объявленные в начале скрипта с двойными. Escape-коды не раскрывались — весь UI в блоке Hysteria2 (~1500 строк) получал невалидный вывод. Удалены дублирующие объявления, оставлен только алиас `NC="$R"`.
- **Ротация бэкапов** — `do_backup()` теперь удаляет архивы старше последних 7 после создания нового. Предотвращает бесконтрольный рост `/root/xray-backups/`.
- **`trap _cleanup EXIT`** — временные файлы `mktemp` регистрируются в массиве `_TMPFILES[]` и удаляются при любом выходе из скрипта (нормальном, по ошибке, по Ctrl+C).

### 📝 Запланировано

- Ежемесячный сброс трафика для subscription-модели
- Формат подписки sing-box JSON
- Массовый импорт пользователей из CSV

---

## [2.4.0] — 2026-03-24

### ➕ Подписка — расширенные настройки

**Интервал обновления**
- `sub_set_interval()` — настройка интервала в часах (1–168)
- `_sub_get_interval()` — читает из `.interval`, дефолт 12 ч
- `server.py` читает интервал из файла при каждом запросе — перезапуск не нужен
- Пункт **6) ⏱ Интервал обновления** в меню подписки

**Автообновление файлов при добавлении пользователя**
- `sub_toggle_autoupdate()` — включить/выключить
- `_sub_autoupdate_enabled()` — читает из `.autoupdate` (1/0)
- При включённом флаге `user_add` автоматически вызывает `_sub_update_files`
- Пункт **7) 🔁 Автообновление при добавлении** в меню подписки
- Статус в строке меню: `[вкл]` / `[выкл]`

### 🔧 Горячее добавление/удаление пользователей (без разрыва соединений)

**Проблема:** `systemctl reload xray` не работает — официальный unit не содержит `ExecReload`, Xray не обрабатывает SIGHUP (подтверждено изучением исходников `run.go`).

**Решение:** gRPC API встроенный в Xray-core:

- `xray_api_add_user()` — вызывает `xray api adu` через `127.0.0.1:10085`
- `xray_api_del_user()` — вызывает `xray api rmu` через `127.0.0.1:10085`
- `user_add` — сначала API, при ошибке fallback на `xray_restart`
- `user_del` — аналогично
- `check_limits` — API при деактивации по лимиту/трафику
- Поддержка Hysteria2 (использует `settings.users` вместо `settings.clients`)

### 🏗 Структура репозитория

- `nginx/nginx.conf` — базовый конфиг Nginx
- `nginx/sites/vpn.conf` — vhost: /ws → Xray, /TOKEN/ → подписка, маскировка
- `configs/xray/config.example.json` — аннотированный шаблон конфига
- `scripts/install.sh` — интерактивная установка (спрашивает домен, email, порты, генерирует SUB_TOKEN)
- `scripts/certbot-deploy-hook.sh` — авторестарт после обновления сертификата
- `docs/setup.md` — пошаговое руководство

---

## [2.3.0] — 2026-03-22

### ➕ Расширенные функции (меню 5 → Система)

**Fragment + Noises (Freedom outbound)**
- `menu_freedom_fragment()` — фрагментация TLS ClientHello: режим `tlshello` или `1-3`, настраиваемый размер и интервал
- `menu_freedom_noises()` — UDP шум перед соединением: типы `rand`/`str`/`base64`, задержка

**Fallbacks — защита от зондирования**
- `menu_fallbacks()` — интерактивное управление
- `fallback_add()` — добавить fallback к VLESS+TCP+TLS или Trojan+TCP+TLS: dest, SNI, ALPN, path
- `fallback_show()` — просмотр текущих fallbacks
- `fallback_clear()` — удаление всех fallbacks у протокола

**Hysteria2 Outbound — relay/цепочка**
- `menu_hysteria_outbound()` — добавить Hysteria2 outbound (клиентский режим)
- Полный конфиг: `protocol: hysteria`, `network: hysteria`, `hysteriaSettings.auth`, BBR/Brutal
- Сценарий: VPS1 (принимает VLESS) → VPS2 (Hysteria2) → интернет

**Балансировщик нагрузки + Observatory**
- `menu_balancer()` — главное меню
- `balancer_setup_observatory()` — настроить мониторинг (URL, интервал, prefix тегов)
- `balancer_add()` — добавить балансировщик: стратегии `random`/`roundRobin`/`leastPing`/`leastLoad`
- `balancer_del()`, `balancer_show()` — удаление и просмотр

**Metrics endpoint**
- `menu_metrics()` — включить HTTP JSON статистику на `127.0.0.1:PORT`
- Эндпоинты: `/debug/vars` (статистика) + `/debug/pprof/` (профилировщик Go)

### 🔧 Обновления меню
- `menu_system` — добавлены пункты 8-12 (расширенные функции)
- `menu_manage` — добавлен пункт 7 (Metrics)

---

## [2.2.0] — 2026-03-22

### ➕ Hysteria2 (нативный Xray) — новый протокол

- **`proto_hysteria_xray()`** — установка Hysteria2 через встроенный inbound Xray (`protocol: hysteria`, `network: hysteria`)
- Аутентификация через `settings.users[].password` (не `settings.clients`)
- Поддержка BBR (`up/down: "0"`) и Brutal (задать Mbps)
- **Port Hopping** через `hysteriaSettings.udphop` — диапазон портов, интервал 30 сек
- URI в формате `hy2://password@domain:port?sni=domain&alpn=h3` — совместим со всеми клиентами
- Полная интеграция со Stats API Xray и системой лимитов `.limits.json`

### 🔧 Рефакторинг — поддержка `settings.users`

- **`ib_emails()`** — новый хелпер: возвращает emails из `.settings.clients` ИЛИ `.settings.users` (hysteria)
- **`ib_users_count()`** — обновлён: считает оба поля одновременно
- **`_remove_user_from_tag()`** — обновлён: очищает оба поля при удалении
- **`user_add`** — добавлен кейс `hysteria:hysteria` с `password`-генерацией
- **`gen_link`** — добавлен кейс `hysteria:hysteria` → `hy2://` URI

---

## [2.1.0] — 2026-03-22

### 📡 MTProto (telemt) — новый компонент

- Два режима: **systemd** (бинарник GitHub Releases) и **Docker** (`ghcr.io/telemt/telemt`)
- Управление пользователями через REST API без перезапуска
- Лимиты: `max_tcp_conns`, `max_unique_ips`, `data_quota_bytes`, `expiration_rfc3339`
- SSH-миграция: копирует конфиг с пользователями и секретами

### 🚀 Hysteria2 — отдельный бинарник

- Выбор CA: Let's Encrypt / ZeroSSL / Buypass
- Port Hopping, Masquerade, BBR/Brutal
- Проверка DNS перед установкой
- SSH-миграция с сертификатами

---

## [2.0.0] — 2026-03-22

### ➕ Новые протоколы Xray

| Протокол | Транспорт | Особенность |
|---|---|---|
| VLESS | gRPC + TLS | HTTP/2, `grpc_pass` в Nginx |
| VLESS | HTTPUpgrade + TLS | Без ALPN `http/1.1` fingerprint |
| VMess | WebSocket + TLS | Ссылка `vmess://base64(JSON)` |
| VMess | TCP + TLS | Простейшая конфигурация |
| Shadowsocks | TCP | `2022-blake3-aes-256-gcm`, multi-user |

### ➕ Пользователи и лимиты

- Лимит по дате (`expire_date`, `expire_ts`) — автоудаление при истечении
- Лимит по трафику (ГБ) — Stats API, автодеактивация при превышении
- systemd timer `xray-limits.timer` — автопроверка каждые 5 минут

### ➕ Stats API

- Интеграция с `xray api statsquery` (порт 10085)
- Трафик по пользователям: `↑ uplink / ↓ downlink / = total`

### 🐛 Исправлено

| Баг | Описание | Влияние |
|---|---|---|
| `pbk` в ссылках | Читался `/Password/` вместо `/PublicKey/` | **Критический** — ссылки не работали |
| `tmp` файлы | Создавались в `$PWD` вместо `/tmp` | Безопасность |
| `target` vs `dest` | XHTTP требует `target` в `realitySettings` | Xray не запускался |
| XHTTP `flow` | Должен быть `""` — Vision несовместим с XHTTP | Ошибка подключения |

---

## [1.0.0] — 2026-03-01

### 🎉 Первый релиз

- Xray-core через официальный `install-release.sh`
- Протоколы: VLESS+TCP+REALITY, VLESS+XHTTP+REALITY, VLESS+WebSocket+TLS, Trojan+TCP+TLS
- Добавление/удаление пользователей, QR-коды, обновление геоданных
- Бэкап и восстановление конфигурации
- Псевдографика, ASCII-баннер, адаптивная ширина терминала

---

## Запланировано

- [ ] Xray: ежемесячный сброс счётчика трафика (subscription-модель 30 GB/мес)
- [ ] Xray: формат подписки sing-box JSON (`/{token}/singbox`)
- [ ] Xray: массовый импорт пользователей из CSV
- [ ] Xray: TLS-сертификат через certbot/acme.sh
- [ ] Уведомления в Telegram при истечении лимитов
- [ ] IPv6-поддержка в генерации ссылок
