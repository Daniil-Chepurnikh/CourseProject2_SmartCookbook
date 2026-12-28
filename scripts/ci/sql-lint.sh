#!/usr/bin/env bash
#
# Lints every tracked SQL file with SQLFluff.
#
# Usage: bash scripts/ci/sql-lint.sh
#
# Files are discovered through `git ls-files -z`, so untracked files are not
# linted and paths containing spaces or shell metacharacters are passed to
# SQLFluff as separate, quoted arguments. A repository without tracked .sql
# files is not an error: the run is logged and reported in the Actions summary.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT="${AUDIT_REPO_ROOT:-$(cd -- "$SCRIPT_DIR/../.." && pwd)}"

write_summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo '### SQLFluff'
      echo ''
      printf '%s\n' "$1"
    } >>"$GITHUB_STEP_SUMMARY"
  fi
}

if ! git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "error: SQLFluff requires a Git working tree: $REPO_ROOT" >&2
  write_summary 'SQLFluff lint failed: the repository is not a Git working tree.'
  exit 1
fi

cd -- "$REPO_ROOT" || {
  echo "error: cannot enter repository root: $REPO_ROOT" >&2
  exit 1
}

sql_files=()
while IFS= read -r -d '' file; do
  sql_files+=("$file")
done < <(git ls-files -z -- '*.sql')

if [ "${#sql_files[@]}" -eq 0 ]; then
  echo 'SQLFluff: no tracked .sql files found; skipping lint.'
  # shellcheck disable=SC2016
  write_summary 'No tracked `.sql` files found — SQLFluff lint was skipped.'
  exit 0
fi

if ! command -v sqlfluff >/dev/null 2>&1; then
  echo 'error: sqlfluff is not installed; run: python -m pip install -r requirements-sqlfluff.txt' >&2
  # shellcheck disable=SC2016
  write_summary 'SQLFluff lint failed: `sqlfluff` is not installed.'
  exit 1
fi

if sqlfluff lint -- "${sql_files[@]}"; then
  echo "SQLFluff lint passed for ${#sql_files[@]} tracked .sql file(s)."
  write_summary "SQLFluff lint passed for ${#sql_files[@]} tracked \`.sql\` file(s)."
  exit 0
else
  status=$?
  echo "SQLFluff lint failed for tracked .sql files (exit=$status)." >&2
  write_summary "SQLFluff lint failed for tracked \`.sql\` files (exit=$status). See the job logs for details."
  exit "$status"
fi
