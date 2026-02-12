#!/bin/bash

set -euo pipefail

LOG_DIR="${LOG_DIR:-./monitor-logs}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"

if [ ! -d "$LOG_DIR" ]; then
    echo "[WARN] LOG_DIR not found: $LOG_DIR" >&2
    exit 0
fi

find "$LOG_DIR" -type f -name "*.log.*" -mtime "+$RETENTION_DAYS" -print0 | while IFS= read -r -d '' file; do
    rm -f "$file"
    echo "[INFO] pruned: $file" >&2
done
