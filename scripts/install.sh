#!/usr/bin/env bash
# install.sh — первичная установка всего стека
# Запускать от root: sudo bash scripts/install.sh

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# ── Цвета ─────────────────────────────────────────────────
R="\e[0m"; BOLD="\e[1m"
GREEN="\e[32m"; YELLOW="\e[33m"; CYAN="\e[36m"; RED="\e[31m"

ok()   { printf "${GREEN}✓${R} %s\n" "$*"; }
err()  { printf "${RED}✗${R} %s\n" "$*" >&2; exit 1; }
info() { printf "${CYAN}→${R} %s\n" "$*"; }
ask()  {
    local label="$1" var="$2" def="${3:-}"
    if [[ -n "$def" ]]; then
        printf "${YELLOW}?${R} %s [${def}]: " "$label"
    else
        printf "${YELLOW}?${R} %s: " "$label"
    fi
    read -r "$var"
    if [[ -z "${!var}" && -n "$def" ]]; then
        printf -v "$var" "%s" "$def"
    fi
}

# ── Проверки ───────────────────────────────────────────────
[[ "$(id -u)" -ne 0 ]] && err "Запускайте от root: sudo bash scripts/install.sh"

printf "\n${BOLD}${CYAN}  Xray Manager — установка стека${R}\n\n"

# ── Интерактивный ввод ─────────────────────────────────────
ask "Ваш домен (напр. vpn.example.com)" DOMAIN ""
[[ -z "$DOMAIN" ]] && err "Домен обязателен."

ask "Email для Let's Encrypt" LE_EMAIL ""
[[ -z "$LE_EMAIL" ]] && err "Email обязателен для выпуска сертификата."

ask "Порт VLESS+WebSocket (внутренний, Nginx проксирует)" WS_PORT "10001"
ask "Порт VLESS+REALITY (снаружи, напрямую)" REALITY_PORT "8443"

echo ""
info "Домен:          $DOMAIN"
info "Email (LE):     $LE_EMAIL"
info "WS порт:        $WS_PORT"
info "REALITY порт:   $REALITY_PORT"
echo ""
printf "${YELLOW}?${R} Всё верно? [Y/n]: "
read -r confirm
[[ "${confirm,,}" == "n" ]] && { echo "Отменено."; exit 0; }

echo ""

# ── 1. Зависимости ────────────────────────────────────────
info "Устанавливаем зависимости..."
apt-get update -qq
apt-get install -y nginx certbot python3-certbot-nginx jq qrencode python3 curl ufw
ok "Зависимости установлены."

# ── 2. UFW ────────────────────────────────────────────────
info "Настраиваем UFW..."
ufw allow 22/tcp                  comment "SSH"            2>/dev/null
ufw allow 80/tcp                  comment "HTTP certbot"   2>/dev/null
ufw allow 443/tcp                 comment "HTTPS Nginx"    2>/dev/null
ufw allow 443/udp                 comment "Hysteria2"      2>/dev/null
ufw allow "${REALITY_PORT}/tcp"   comment "VLESS+REALITY"  2>/dev/null
ufw --force enable
ok "UFW настроен."

# ── 3. TLS-сертификат ─────────────────────────────────────
info "Выпускаем TLS-сертификат для $DOMAIN..."
systemctl stop nginx 2>/dev/null || true

certbot certonly \
    --standalone \
    --non-interactive \
    --agree-tos \
    --email "$LE_EMAIL" \
    -d "$DOMAIN"

install -m 750 "$REPO_DIR/scripts/certbot-deploy-hook.sh" \
    /etc/letsencrypt/renewal-hooks/deploy/reload-services.sh
ok "Сертификат выпущен."

# ── 4. Nginx ──────────────────────────────────────────────
info "Настраиваем Nginx..."

# Генерируем SUB_TOKEN
SUB_TOKEN=$(openssl rand -hex 12)

# Подставляем переменные в шаблон
sed \
    -e "s/DOMAIN/$DOMAIN/g" \
    -e "s/SUB_TOKEN/$SUB_TOKEN/g" \
    -e "s|proxy_pass http://127.0.0.1:10001|proxy_pass http://127.0.0.1:$WS_PORT|g" \
    "$REPO_DIR/nginx/sites/vpn.conf" \
    > /etc/nginx/sites-available/vpn.conf

ln -sf /etc/nginx/sites-available/vpn.conf /etc/nginx/sites-enabled/vpn.conf
rm -f /etc/nginx/sites-enabled/default

mkdir -p /var/www/html
cat > /var/www/html/index.html << 'HTML'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="UTF-8"><title>Welcome</title></head>
<body><h1>Welcome</h1></body>
</html>
HTML

nginx -t && systemctl enable --now nginx
ok "Nginx запущен."

# ── 5. Xray ───────────────────────────────────────────────
info "Устанавливаем Xray-core..."
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
ok "Xray установлен."

# ── 6. xray-manager ───────────────────────────────────────
info "Устанавливаем xray-manager..."
install -m 755 "$REPO_DIR/xray-manager.sh" /usr/local/bin/xray-manager

# На некоторых сборках в скрипт может попадать NUL-байт (\x00),
# из-за чего ломаются команды tr во время ввода (например, при выборе порта).
# Удаляем NUL-байты из установленного скрипта.
LC_ALL=C tr -d '\000' < /usr/local/bin/xray-manager > /usr/local/bin/.xray-manager.tmp
install -m 755 /usr/local/bin/.xray-manager.tmp /usr/local/bin/xray-manager
rm -f /usr/local/bin/.xray-manager.tmp

# Совместимость: некоторые сборки могут содержать небезопасный вызов
# tr '+/' '-_' (на части систем это парсится как опции tr).
# Нормализуем установленный скрипт независимо от способа сборки.
sed -i "s|tr '+/' '-_'|tr -- '+/' '-_'|g" /usr/local/bin/xray-manager
ok "xray-manager доступен как системная команда."

# ── 7. Сохраняем параметры ────────────────────────────────
INSTALL_INFO="/root/.xray-mgr-install"
cat > "$INSTALL_INFO" << EOF
# Параметры установки xray-mgr — $(date)
DOMAIN=$DOMAIN
LE_EMAIL=$LE_EMAIL
WS_PORT=$WS_PORT
REALITY_PORT=$REALITY_PORT
SUB_TOKEN=$SUB_TOKEN
CERT=/etc/letsencrypt/live/$DOMAIN/fullchain.pem
KEY=/etc/letsencrypt/live/$DOMAIN/privkey.pem
EOF
chmod 600 "$INSTALL_INFO"

# ── Итог ──────────────────────────────────────────────────
echo ""
printf "${BOLD}${GREEN}  ════ Установка завершена ════${R}\n\n"
printf "  ${BOLD}Домен:${R}       %s\n"       "$DOMAIN"
printf "  ${BOLD}SUB_TOKEN:${R}   ${CYAN}%s${R}\n"  "$SUB_TOKEN"
printf "  ${BOLD}URL подписки:${R}\n"
printf "    Base64  ${CYAN}https://%s/%s/sub${R}\n"   "$DOMAIN" "$SUB_TOKEN"
printf "    Clash   ${CYAN}https://%s/%s/clash${R}\n" "$DOMAIN" "$SUB_TOKEN"
echo ""
printf "  Параметры сохранены в %s\n" "$INSTALL_INFO"
echo ""
printf "${BOLD}  Следующие шаги:${R}\n\n"
printf "  ${YELLOW}1)${R} sudo xray-manager\n"
printf "     → 2) Протоколы → VLESS+WebSocket+TLS  (внутренний порт %s)\n" "$WS_PORT"
printf "     → 2) Протоколы → VLESS+REALITY         (порт %s)\n" "$REALITY_PORT"
printf "     → 2) Протоколы → Hysteria2              (порт 443 UDP)\n"
printf "     Для Hysteria2 и WS — сертификат: /etc/letsencrypt/live/%s/\n" "$DOMAIN"
echo ""
printf "  ${YELLOW}2)${R} Добавьте пользователей:\n"
printf "     → 3) Пользователи → Добавить\n"
echo ""
printf "  ${YELLOW}3)${R} Запустите сервер подписки:\n"
printf "     → 3) Пользователи → 8) Подписка → Запустить\n"
printf "     ${YELLOW}Важно:${R} укажите токен: ${CYAN}%s${R}\n" "$SUB_TOKEN"
echo ""
