#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="/usr/local/bin"

if [ ! -f "$SCRIPT_DIR/tools/bin/kubectl-ko" ]; then
    echo "[ERROR] kubectl-ko not found: $SCRIPT_DIR/tools/bin/kubectl-ko" >&2
    exit 1
fi

if [ ! -f "$SCRIPT_DIR/tools/monitor.sh" ]; then
    echo "[ERROR] monitor.sh not found: $SCRIPT_DIR/tools/monitor.sh" >&2
    exit 1
fi

if [ ! -f "$SCRIPT_DIR/tools/rotate.sh" ]; then
    echo "[ERROR] rotate.sh not found: $SCRIPT_DIR/tools/rotate.sh" >&2
    exit 1
fi
if [ ! -f "$SCRIPT_DIR/tools/prune.sh" ]; then
    echo "[ERROR] prune.sh not found: $SCRIPT_DIR/tools/prune.sh" >&2
    exit 1
fi

echo "[INFO] installing to $TARGET_DIR"

cp "$SCRIPT_DIR/tools/bin/kubectl-ko" "$TARGET_DIR/kubectl-ko"
monitor_wrapper="$TARGET_DIR/monitor.sh"
cat > "$monitor_wrapper" <<EOF
#!/bin/bash

LOG_DIR="$SCRIPT_DIR/monitor-logs"
export LOG_DIR
exec "$SCRIPT_DIR/tools/monitor.sh" "\$@"
EOF

rotate_wrapper="$TARGET_DIR/rotate.sh"
cat > "$rotate_wrapper" <<EOF
#!/bin/bash

LOG_DIR="$SCRIPT_DIR/monitor-logs"
export LOG_DIR
exec "$SCRIPT_DIR/tools/rotate.sh" "\$@"
EOF

prune_wrapper="$TARGET_DIR/prune.sh"
cat > "$prune_wrapper" <<EOF
#!/bin/bash

LOG_DIR="$SCRIPT_DIR/monitor-logs"
export LOG_DIR
exec "$SCRIPT_DIR/tools/prune.sh" "\$@"
EOF

chmod +x "$TARGET_DIR/kubectl-ko" "$monitor_wrapper" "$rotate_wrapper" "$prune_wrapper"

echo "[INFO] install done"

ROTATE_MODE="${ROTATE_MODE:-hourly}"

case "$ROTATE_MODE" in
    15min)
        ROTATE_CRON="*/15 * * * *"
        ;;
    30min)
        ROTATE_CRON="*/30 * * * *"
        ;;
    hourly)
        ROTATE_CRON="0 * * * *"
        ;;
    *)
        echo "[ERROR] invalid ROTATE_MODE: $ROTATE_MODE (use 15min|30min|hourly)" >&2
        exit 1
        ;;
esac

cat <<CRON
[INFO] cron example (set ROTATE_MODE=15min|30min|hourly, ROTATE_SIZE_MB to override size):
ROTATE_MODE=${ROTATE_MODE} ROTATE_SIZE_MB=${ROTATE_SIZE_MB:-500}
${ROTATE_CRON} ROTATE_SIZE_MB=${ROTATE_SIZE_MB:-500} /usr/local/bin/rotate.sh >/dev/null 2>&1
CRON

cron_tag="# kube-ovn-monitor rotate"
ROTATE_SIZE_MB="${ROTATE_SIZE_MB:-500}"
cron_line="${ROTATE_CRON} ROTATE_SIZE_MB=${ROTATE_SIZE_MB} /usr/local/bin/rotate.sh >/dev/null 2>&1"

tmp_cron="$(mktemp)"
if crontab -l > "$tmp_cron" 2>/dev/null; then
    :
fi

if ! grep -q "$cron_tag" "$tmp_cron"; then
    {
        echo "$cron_tag"
        echo "$cron_line"
    } >> "$tmp_cron"
    crontab "$tmp_cron"
    echo "[INFO] cron installed: $cron_line"
else
    echo "[INFO] cron already installed"
fi

prune_tag="# kube-ovn-monitor prune"
PRUNE_CRON="30 2 * * *"
prune_line="${PRUNE_CRON} /usr/local/bin/prune.sh >/dev/null 2>&1"

if ! grep -q "$prune_tag" "$tmp_cron"; then
    {
        echo "$prune_tag"
        echo "$prune_line"
    } >> "$tmp_cron"
    crontab "$tmp_cron"
    echo "[INFO] cron installed: $prune_line"
else
    echo "[INFO] cron already installed"
fi

rm -f "$tmp_cron"

echo "[INFO] current crontab:"
crontab -l

if pgrep -f "/usr/local/bin/monitor.sh" >/dev/null 2>&1; then
    echo "[INFO] stop existing monitor process"
    pkill -f "/usr/local/bin/monitor.sh"
fi

echo "[INFO] starting monitor in background"
nohup "$TARGET_DIR/monitor.sh" >/tmp/monitor.out 2>&1 &
echo "[INFO] monitor started, log: /tmp/monitor.out"
