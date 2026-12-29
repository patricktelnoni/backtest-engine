#!/usr/bin/env bash
# Server-side deploy step, run by the GitHub Actions deploy job (or by hand) as the deploy user, after the
# repository has been checked out at the wanted commit and the frontend build was rsync'ed to web/dist.new/.
#
#   cd /opt/backtest-platform && git pull && bash deploy/deploy.sh
#
# The sudo commands below are the only ones the deploy user needs; see deploy/sudoers-backtest-deploy.
set -euo pipefail
cd "$(dirname "$0")/.."
APP_DIR=$(pwd)

echo "==> python dependencies"
if [ ! -x .venv/bin/python ]; then python3 -m venv .venv; fi
.venv/bin/pip install --quiet --upgrade pip
.venv/bin/pip install --quiet -e engine -r api/requirements.txt

if [ -d web/dist.new ]; then
  echo "==> frontend: swapping in new build"
  rm -rf web/dist.old
  [ -d web/dist ] && mv web/dist web/dist.old
  mv web/dist.new web/dist
  rm -rf web/dist.old
fi
chmod -R o+rX "$APP_DIR/web/dist" "$APP_DIR/api" "$APP_DIR/engine" "$APP_DIR/.venv"  # service user + nginx read

echo "==> system config"
sudo /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-api.service" /etc/systemd/system/backtest-api.service
sudo /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-screener.service" /etc/systemd/system/backtest-screener.service
sudo /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-screener.timer" /etc/systemd/system/backtest-screener.timer
sudo /usr/bin/install -m 644 "$APP_DIR/deploy/nginx/backtest.conf" /etc/nginx/sites-available/backtest.conf
sudo /usr/bin/systemctl daemon-reload
sudo /usr/bin/systemctl enable --now backtest-screener.timer
# Manual-run trigger (newer than the original sudoers file: warn instead of failing the deploy if it is not allowed yet)
if sudo -n /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-screener.path" /etc/systemd/system/backtest-screener.path \
   && sudo -n /usr/bin/systemctl daemon-reload && sudo -n /usr/bin/systemctl enable --now backtest-screener.path; then
  :
else
  echo "WARNING: backtest-screener.path not installed; the UI's manual screening button will not start runs." >&2
  echo "         Update /etc/sudoers.d/backtest-deploy from deploy/sudoers-backtest-deploy (see README)." >&2
fi
# Broker summary job (does nothing without INDEX_ALPHA_API_KEY in .env); same sudoers caveat as above
if sudo -n /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-broker.service" /etc/systemd/system/backtest-broker.service \
   && sudo -n /usr/bin/install -m 644 "$APP_DIR/deploy/systemd/backtest-broker.timer" /etc/systemd/system/backtest-broker.timer \
   && sudo -n /usr/bin/systemctl daemon-reload && sudo -n /usr/bin/systemctl enable --now backtest-broker.timer; then
  sudo -n /usr/bin/systemctl start --no-block backtest-broker.service || true   # downloads only what is missing
else
  echo "WARNING: backtest-broker.timer not installed; broker summary will not be updated." >&2
  echo "         Update /etc/sudoers.d/backtest-deploy from deploy/sudoers-backtest-deploy (see README)." >&2
fi

echo "==> restart api"
sudo /usr/bin/systemctl restart backtest-api
# Start at boot too: without this nginx answers 502 on /api after a VPS reboot. Same sudoers caveat as above.
sudo -n /usr/bin/systemctl enable backtest-api || {
  echo "WARNING: backtest-api is not enabled at boot by this deploy; run once: sudo systemctl enable backtest-api" >&2
  echo "         or update /etc/sudoers.d/backtest-deploy from deploy/sudoers-backtest-deploy (see README)." >&2
}
for i in $(seq 1 20); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8001/api/strategies || true)
  [ "$code" = "401" ] && break   # up: unauthenticated requests are rejected, as designed
  sleep 0.5
done
if [ "${code:-}" != "401" ]; then
  echo "API did not come up (last status: ${code:-none})" >&2
  sudo /usr/bin/systemctl status backtest-api --no-pager || true
  exit 1
fi

# Rebuild the screener result with the code just deployed (incremental data fetch, ~1 min, lowest priority),
# so the UI never reads a result file written by an older version.
echo "==> screener run (in the background; check: journalctl -u backtest-screener)"
sudo /usr/bin/systemctl start --no-block backtest-screener.service

echo "==> reload nginx"
sudo /usr/sbin/nginx -t
sudo /usr/bin/systemctl reload nginx
echo "deployed $(git rev-parse --short HEAD)"
