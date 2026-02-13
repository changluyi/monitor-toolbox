#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PID_FILE="$SCRIPT_DIR/monitor-logs/pids/monitor.pids"

kill_tree() {
    local pid=$1
    local child

    for child in $(pgrep -P "$pid" 2>/dev/null); do
        kill_tree "$child"
    done

    if kill -0 "$pid" >/dev/null 2>&1; then
        kill "$pid" >/dev/null 2>&1 || true
        sleep 0.2
        if kill -0 "$pid" >/dev/null 2>&1; then
            kill -9 "$pid" >/dev/null 2>&1 || true
        fi
    fi
}

cron_tag="# kube-ovn-monitor rotate"
cron_line="0 * * * * /usr/local/bin/rotate.sh >/dev/null 2>&1"

prune_tag="# kube-ovn-monitor prune"
prune_line="30 2 * * * /usr/local/bin/prune.sh >/dev/null 2>&1"

tmp_cron="$(mktemp)"
if crontab -l > "$tmp_cron" 2>/dev/null; then
    :
fi

awk -v tag="$cron_tag" -v line="$cron_line" -v ptag="$prune_tag" -v pline="$prune_line" '
    $0 == tag { skip_next=1; next }
    skip_next == 1 { skip_next=0; next }
    $0 == line { next }
    $0 == ptag { skip_next2=1; next }
    skip_next2 == 1 { skip_next2=0; next }
    $0 == pline { next }
    { print }
' "$tmp_cron" > "${tmp_cron}.new"

crontab "${tmp_cron}.new"

rm -f "$tmp_cron" "${tmp_cron}.new"

if [ -f "$PID_FILE" ]; then
    while read -r pid name; do
        if [ -n "$pid" ]; then
            kill_tree "$pid"
        fi
    done < "$PID_FILE"
    rm -f "$PID_FILE"
else
    if pgrep -f "/usr/local/bin/monitor.sh" >/dev/null 2>&1; then
        pkill -f "/usr/local/bin/monitor.sh"
    fi

    if pgrep -f "$SCRIPT_DIR/tools/monitor.sh" >/dev/null 2>&1; then
        pkill -f "$SCRIPT_DIR/tools/monitor.sh"
    fi

    if pgrep -f "kubectl-ko.*tcpdump" >/dev/null 2>&1; then
        pkill -f "kubectl-ko.*tcpdump"
    fi

    if pgrep -f "kubectl exec.*tcpdump" >/dev/null 2>&1; then
        pkill -f "kubectl exec.*tcpdump"
    fi

    if pgrep -f "tcpdump -nn -i" >/dev/null 2>&1; then
        pkill -f "tcpdump -nn -i"
    fi
fi

rm -f "/usr/local/bin/monitor.sh" "/usr/local/bin/rotate.sh" "/usr/local/bin/kubectl-ko"
rm -f "/usr/local/bin/prune.sh"

echo "[INFO] cleanup done"
