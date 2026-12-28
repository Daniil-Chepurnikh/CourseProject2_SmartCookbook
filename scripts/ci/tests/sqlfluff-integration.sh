#!/usr/bin/env bash
#
# Integration test for the real SQLFluff installation.
#
# Verifies that the pinned SQLFluff version, run with the root .sqlfluff
# configuration, accepts valid PostgreSQL SQL and rejects syntactically invalid
# SQL. Temporary SQL files live in a system temporary directory outside the
# repository and are always removed by the EXIT trap.
#
# Usage: bash scripts/ci/tests/sqlfluff-integration.sh

set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$TESTS_DIR/../../.." && pwd)

TMP_DIR=""
# shellcheck disable=SC2317
cleanup() {
  if [ -n "$TMP_DIR" ]; then
    rm -rf -- "$TMP_DIR"
  fi
}
trap cleanup EXIT

write_summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo '### SQLFluff integration'
      echo ''
      printf '%s\n' "$1"
    } >>"$GITHUB_STEP_SUMMARY"
  fi
}

fail() {
  echo "SQLFluff integration failed: $1" >&2
  write_summary "SQLFluff integration failed: $1"
  exit 1
}

if [ ! -f "$REPO_ROOT/.sqlfluff" ]; then
  fail "root configuration .sqlfluff is missing"
fi
if [ ! -f "$REPO_ROOT/requirements-sqlfluff.txt" ]; then
  fail "requirements-sqlfluff.txt is missing"
fi

expected_version=$(sed -n 's/^[[:space:]]*sqlfluff==\([^[:space:]]*\).*/\1/p' \
  "$REPO_ROOT/requirements-sqlfluff.txt" | head -n 1)
if [ -z "$expected_version" ]; then
  fail "requirements-sqlfluff.txt does not pin a sqlfluff version"
fi

if ! command -v sqlfluff >/dev/null 2>&1; then
  fail "sqlfluff is not installed; install requirements-sqlfluff.txt first"
fi
sqlfluff_bin=$(command -v sqlfluff)
installed_version=$("$sqlfluff_bin" --version 2>&1 | head -n 1)
case $installed_version in
  *"$expected_version"*) ;;
  *)
    fail "installed SQLFluff ($installed_version) does not match pinned version $expected_version"
    ;;
esac

TMP_DIR=$(mktemp -d) || fail "cannot create temporary directory"
case $TMP_DIR in
  "$REPO_ROOT" | "$REPO_ROOT"/*)
    fail "temporary directory must be outside the repository: $TMP_DIR"
    ;;
esac

valid_sql="$TMP_DIR/valid query.sql"
invalid_sql="$TMP_DIR/invalid query.sql"
printf 'SELECT 1;\n' >"$valid_sql" || fail "cannot write temporary valid SQL file"
printf 'SELEC 1;\n' >"$invalid_sql" || fail "cannot write temporary invalid SQL file"

# Run from the repository root with the root configuration passed explicitly,
# and keep SQL paths after `--` so spaces and special characters stay safe.
cd -- "$REPO_ROOT" || fail "cannot enter repository root"
if ! "$sqlfluff_bin" lint --config "$REPO_ROOT/.sqlfluff" -- "$valid_sql" \
  >"$TMP_DIR/valid.log" 2>&1; then
  sed -n '1,80p' "$TMP_DIR/valid.log" >&2
  fail "real SQLFluff rejected valid PostgreSQL SQL"
fi

invalid_status=0
"$sqlfluff_bin" lint --config "$REPO_ROOT/.sqlfluff" -- "$invalid_sql" \
  >"$TMP_DIR/invalid.log" 2>&1 || invalid_status=$?
if [ "$invalid_status" -eq 0 ]; then
  sed -n '1,80p' "$TMP_DIR/invalid.log" >&2
  fail "real SQLFluff accepted syntactically invalid SQL"
fi
if ! grep -qiE 'PRS|parsing|syntax|unparsable' "$TMP_DIR/invalid.log"; then
  sed -n '1,80p' "$TMP_DIR/invalid.log" >&2
  fail "SQLFluff failed for an unexpected reason instead of reporting a syntax error"
fi

echo "SQLFluff integration passed: $installed_version accepted valid PostgreSQL SQL and rejected invalid SQL (exit=$invalid_status)."
write_summary "Real SQLFluff \`$expected_version\` with root \`.sqlfluff\` accepted valid PostgreSQL SQL and rejected syntactically invalid SQL (exit=$invalid_status). Temporary files were removed."
exit 0
