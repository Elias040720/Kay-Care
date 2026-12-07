#!/bin/bash
# Instala en la VM las herramientas de operacion de Kay Care Farmacia.
#   Uso (lo hace scripts/kcf-vm-manager.ps1 via "az vm run-command"):
#   KCF_STORAGE_ACCOUNT=<cuenta> bash install-tools.sh
# Copia los scripts de infra/vm/bin a /usr/local/bin, la vista SQL a /opt y
# programa el respaldo diario (12:00 hora de Lima = 17:00 UTC; la VM se apaga
# sola a las 23:59 de Lima).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
install -m 0755 "$here"/bin/kcf-* /usr/local/bin/
install -m 0644 "$here/kcf-live.sql" /opt/kcf-live.sql
if [ -n "${KCF_STORAGE_ACCOUNT:-}" ]; then
  printf 'KCF_STORAGE_ACCOUNT=%s\nKCF_BACKUP_CONTAINER=%s\n' "$KCF_STORAGE_ACCOUNT" "${KCF_BACKUP_CONTAINER:-respaldos-bd}" > /etc/kcf.env
  chmod 0644 /etc/kcf.env
fi
printf '0 17 * * * root /usr/local/bin/kcf-backup >> /var/log/kcf-backup.log 2>&1\n' > /etc/cron.d/kcf-backup
chmod 0644 /etc/cron.d/kcf-backup
echo "Herramientas instaladas: $(ls /usr/local/bin | grep '^kcf-' | tr '\n' ' ')"
