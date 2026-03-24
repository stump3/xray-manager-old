#!/usr/bin/env bash
# /etc/letsencrypt/renewal-hooks/deploy/reload-services.sh
#
# Автоматически вызывается certbot после успешного обновления сертификата.
# Перезагружает сервисы которые используют TLS-сертификат.

set -euo pipefail

echo "[certbot-hook] Сертификат обновлён, перезагружаем сервисы..."

# Nginx — reload (без остановки соединений)
if systemctl is-active --quiet nginx; then
    systemctl reload nginx
    echo "[certbot-hook] nginx — reload OK"
fi

# Xray — reload (Hysteria2 использует сертификат)
if systemctl is-active --quiet xray; then
    systemctl reload xray
    echo "[certbot-hook] xray — reload OK"
fi

echo "[certbot-hook] Готово."
