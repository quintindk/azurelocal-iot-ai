#!/usr/bin/env bash
# Validation needs only Python, Bash and a Bicep cache primed for the pinned AVMs.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export BICEP_BIN="${BICEP_BIN:-$HOME/.azure/bin/bicep}"
export PYTHONDONTWRITEBYTECODE=1
[[ -x "$BICEP_BIN" ]] || { printf 'Missing Bicep CLI: %s\n' "$BICEP_BIN" >&2; exit 1; }
expected=$(< .bicep-version)
actual=$("$BICEP_BIN" --version)
[[ "$actual" == "Bicep CLI version $expected "* ]] || { printf 'Expected Bicep %s, got %s\n' "$expected" "$actual" >&2; exit 1; }
printf '%s\n' "$actual"
python3 -m unittest discover -s tests -p 'test_*.py' -v
