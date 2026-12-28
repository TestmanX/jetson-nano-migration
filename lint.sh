#!/bin/bash
# Lint the migration kit: bash -n on every script, plus shellcheck when
# installed (CI installs it). Fails on syntax errors or shellcheck errors.
set -u
cd "$(dirname "$0")" || exit 1
fail=0

for f in *.sh; do
    [ -f "$f" ] || continue
    bash -n "$f" || { echo "SYNTAX FAIL: $f"; fail=1; }
done

if command -v shellcheck >/dev/null 2>&1; then
    # -S error: only real errors fail. Tighten to -S warning once the kit is
    # clean (many intentional unquoted $OPTS/$@ calls are SC2086 warnings).
    shellcheck -S error *.sh || fail=1
else
    echo "shellcheck not installed; syntax-only lint passed"
fi

if [ "$fail" -eq 0 ]; then
    echo "LINT OK"
fi
exit "$fail"
