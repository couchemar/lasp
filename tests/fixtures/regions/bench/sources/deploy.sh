#!/bin/bash
# Build the report, then summarize it with Python.
set -euo pipefail
export REPORT_DIR="${HOME}/reports"
cd "$REPORT_DIR"

build_report() {
  local name="$1"
  echo "building $name"
  for part in header body footer; do
    echo "part $part"
  done
}

if [ -z "${SKIP:-}" ]; then
  build_report weekly
fi

python3 - <<'PY'
import json
from pathlib import Path

def summarize(path):
    with open(path) as fh:
        data = json.load(fh)
    for key in data:
        print(key)
    return len(data)

class Report:
    def total(self):
        return summarize("report.json")
PY

echo "summary written"
cd -
exit 0
