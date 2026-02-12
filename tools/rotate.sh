#!/bin/bash

# Rotate monitor.sh logs by size threshold.
# Cron example (hourly):
# 0 * * * * /usr/local/bin/rotate.sh >/dev/null 2>&1

set -euo pipefail

LOG_DIR="${LOG_DIR:-./monitor-logs}"
MAX_SIZE_KB="${MAX_SIZE_KB:-}"
MAX_SIZE_MB="${MAX_SIZE_MB:-500}"
ROTATE_SIZE_MB="${ROTATE_SIZE_MB:-}"

if [ -n "$MAX_SIZE_KB" ]; then
    max_size_bytes=$((MAX_SIZE_KB * 1024))
elif [ -n "$ROTATE_SIZE_MB" ]; then
    max_size_bytes=$((ROTATE_SIZE_MB * 1024 * 1024))
else
    max_size_bytes=$((MAX_SIZE_MB * 1024 * 1024))
fi

if [ ! -d "$LOG_DIR" ]; then
    echo "[WARN] LOG_DIR not found: $LOG_DIR" >&2
    exit 0
fi

timestamp=$(date '+%Y-%m-%d-%H-%M-%S')

find "$LOG_DIR" -type f -name "*.log" -print0 | while IFS= read -r -d '' file; do
    size_bytes=$(stat -c "%s" "$file" 2>/dev/null || echo 0)
    if [ "$size_bytes" -ge "$max_size_bytes" ]; then
        rotated="${file}.${timestamp}"
        cp -p "$file" "$rotated"
        : > "$file"
        echo "[INFO] rotated: $file -> $rotated" >&2
    fi
done
