#!/bin/bash
# Nightly pg_dump of Fabric Russia's Synapse DB at 23:40 UTC, 20 min before the 00:00 UTC disk snapshot.
# Dumps are sealed as inf512-v1 XTS+HMAC envelopes ("INF5" magic); restore needs INF512_MASTER_KEY
# from /opt/fabric/.env (see README "Restore" and SECURITY-ENCRYPTION.md).
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib-inf512.sh
source "$HERE/scripts/lib-inf512.sh"

if [ "${SUDO_USER:-}" = "" ] && [ "$(id -u)" != 0 ]; then
  echo "run with sudo or as root (writes /usr/local/sbin and /etc/systemd/system)"; exit 77
fi

install -d -m 0700 /var/backups/fabric
# Root-run service sources the lib by absolute repo path recorded at setup time.
LIB_ABS="$HERE/scripts/lib-inf512.sh"
FABRIC_DIR_ENV="${FABRIC_DIR:-/opt/fabric}"

# The master key must exist before the timer is installed; restoring without it is impossible.
INF512_MASTER_KEY="${INF512_MASTER_KEY:-}" FABRIC_DIR="$FABRIC_DIR_ENV" \
  bash -c '. '"$LIB_ABS"'; inf512_require_master' >/dev/null

sudo tee /usr/local/sbin/fabric-pgdump >/dev/null <<EOF
#!/bin/bash
set -euo pipefail
source "$LIB_ABS"
export FABRIC_DIR="$FABRIC_DIR_ENV"
stamp=\$(date -u +%Y%m%d)
out=/var/backups/fabric/synapse-\$stamp.dump
env5=/var/backups/fabric/synapse-\$stamp.dump.inf5
docker compose -f "\$FABRIC_DIR/docker-compose.yml" exec -T db pg_dump -U synapse -Fc synapse > "\$out.tmp"
# Seal the plaintext dump into an inf512-v1 envelope; inf512_seal_file verifies the round-trip
# before renaming over today's previous envelope. The plaintext temp file is shredded.
inf512_seal_file "\$out.tmp" "\$env5" fabric-ru dbdump "\$stamp"
shred -u "\$out.tmp" 2>/dev/null || rm -f "\$out.tmp"
ls -1t /var/backups/fabric/synapse-*.dump.inf5 | tail -n +8 | xargs -r rm -f
echo "sealed \$env5 (\$(stat -c %s "\$env5") bytes)"
EOF
sudo chmod 0750 /usr/local/sbin/fabric-pgdump

sudo tee /etc/systemd/system/fabric-pgdump.service >/dev/null <<'EOF'
[Unit]
Description=Fabric Russia Synapse database dump (sealed with inf512-v1)
After=docker.service
[Service]
Type=oneshot
UMask=0077
ExecStart=/usr/local/sbin/fabric-pgdump
EOF
sudo tee /etc/systemd/system/fabric-pgdump.timer >/dev/null <<'EOF'
[Unit]
Description=Nightly Fabric Russia database dump (before the 00:00 UTC snapshot)
[Timer]
OnCalendar=*-*-* 23:40:00 UTC
Persistent=true
[Install]
WantedBy=timers.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now fabric-pgdump.timer >/dev/null 2>&1
sudo systemctl start fabric-pgdump.service
sudo journalctl -u fabric-pgdump.service -n 3 --no-pager | tail -2
sudo ls -l /var/backups/fabric
latest="/var/backups/fabric/synapse-$(date -u +%Y%m%d).dump.inf5"
if sudo test -f "$latest"; then
  echo "envelope header: $(sudo head -c8 "$latest" | od -An -tx1 | tr -d ' \n')  (494e46350102... = INF5 alg2 XTS+HMAC)"
else
  echo "WARNING: no envelope for today yet; check journalctl -u fabric-pgdump" >&2
fi
systemctl list-timers fabric-pgdump.timer --no-pager | sed -n 2p
