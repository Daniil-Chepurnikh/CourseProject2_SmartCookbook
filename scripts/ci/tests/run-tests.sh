#!/usr/bin/env bash
#
# Regression tests for scripts/ci/*.sh.
#
# Runs entirely against temporary fixture repositories and fake dotnet/npm/
# yarn/pnpm/corepack executables, so it needs no network access and never
# touches the real repository or its untracked files.
#
# Usage: bash scripts/ci/tests/run-tests.sh

# Functions are invoked dynamically by run_test and through the EXIT trap.
# shellcheck disable=SC2317

set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPTS_DIR=$(cd -- "$TESTS_DIR/.." && pwd)
REPO_ROOT=$(cd -- "$SCRIPTS_DIR/../.." && pwd)

# shellcheck source=../../scripts/ci/lib.sh
. "$SCRIPTS_DIR/lib.sh"

if ! command -v node >/dev/null 2>&1; then
  echo "error: node is required to run these tests" >&2
  exit 1
fi
if ! command -v bash >/dev/null 2>&1; then
  echo "error: bash is required to run these tests" >&2
  exit 1
fi

TMP_ROOT=$(mktemp -d)
FAKEBIN="$TMP_ROOT/bin"
mkdir -p "$FAKEBIN"
ORIGINAL_PATH=$PATH

cleanup() {
  rm -rf -- "$TMP_ROOT"
}
trap cleanup EXIT

cat >"$FAKEBIN/fake-coverage.sh" <<'EOF'
#!/usr/bin/env bash
# Shared helper for fake package managers: simulates a test:coverage run.
fake_handle_test_coverage() {
  case "$*" in
    *"run test:coverage"*) ;;
    *) return 0 ;;
  esac
  if [ -n "${FAIL_TEST_COVERAGE_ROOT:-}" ] &&
    [ "$(basename -- "$(pwd)")" = "$FAIL_TEST_COVERAGE_ROOT" ]; then
    echo "fake test:coverage failure" >&2
    return 1
  fi
  if [ -f ./.fake-coverage.env ]; then
    # shellcheck disable=SC1091
    . ./.fake-coverage.env
  fi
  if [ "${FAKE_SKIP_COVERAGE_DIR:-0}" = "1" ]; then
    return 0
  fi
  mkdir -p coverage
  if [ "${FAKE_BAD_COVERAGE_MARKER:-0}" = "1" ]; then
    mkdir -p coverage/.smartcookbook-ci-output
  fi
  if [ "${FAKE_SKIP_COVERAGE_HTML:-0}" != "1" ]; then
    printf '<!doctype html><html><body>coverage</body></html>\n' >coverage/index.html
  fi
  if [ "${FAKE_SKIP_EXTRA_HTML:-0}" != "1" ]; then
    mkdir -p coverage/src
    printf '<!doctype html><html><body>file report</body></html>\n' >coverage/src/foo.html
  fi
  if [ "${FAKE_SKIP_COVERAGE_JSON:-0}" != "1" ]; then
    if [ "${FAKE_BAD_COVERAGE_JSON:-0}" = "1" ]; then
      printf '{not valid json\n' >coverage/coverage-summary.json
    elif [ "${FAKE_OMIT_COVERAGE_BRANCHES:-0}" = "1" ]; then
      cat >coverage/coverage-summary.json <<JSON
{
  "total": {
    "lines": {"total": ${FAKE_COVERAGE_LINES_TOTAL:-10}, "covered": ${FAKE_COVERAGE_LINES_COVERED:-8}, "skipped": 0, "pct": ${FAKE_COVERAGE_LINES_PCT:-80}},
    "statements": {"total": ${FAKE_COVERAGE_LINES_TOTAL:-10}, "covered": ${FAKE_COVERAGE_LINES_COVERED:-8}, "skipped": 0, "pct": ${FAKE_COVERAGE_LINES_PCT:-80}},
    "functions": {"total": 2, "covered": 2, "skipped": 0, "pct": 100}
  }
}
JSON
    else
      cat >coverage/coverage-summary.json <<JSON
{
  "total": {
    "lines": {"total": ${FAKE_COVERAGE_LINES_TOTAL:-10}, "covered": ${FAKE_COVERAGE_LINES_COVERED:-8}, "skipped": 0, "pct": ${FAKE_COVERAGE_LINES_PCT:-80}},
    "statements": {"total": ${FAKE_COVERAGE_LINES_TOTAL:-10}, "covered": ${FAKE_COVERAGE_LINES_COVERED:-8}, "skipped": 0, "pct": ${FAKE_COVERAGE_LINES_PCT:-80}},
    "functions": {"total": 2, "covered": 2, "skipped": 0, "pct": 100},
    "branches": {"total": ${FAKE_COVERAGE_BRANCHES_TOTAL:-4}, "covered": ${FAKE_COVERAGE_BRANCHES_COVERED:-2}, "skipped": 0, "pct": ${FAKE_COVERAGE_BRANCHES_PCT:-50}}
  }
}
JSON
    fi
  fi
  if [ "${FAKE_SKIP_LCOV:-0}" != "1" ]; then
    printf 'TN:\nSF:src/math.js\nLF:10\nLH:8\nend_of_record\n' >coverage/lcov.info
  fi
  return 0
}
EOF

cat >"$FAKEBIN/dotnet" <<'EOF'
#!/usr/bin/env bash
printf 'dotnet|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "--version" ]; then
  echo "${FAKE_DOTNET_VERSION:-10.0.100}"
  exit 0
fi
if [ -n "${FAIL_DOTNET:-}" ] && [[ "$*" == *"$FAIL_DOTNET"* ]]; then
  echo "fake dotnet failure: $*" >&2
  exit 1
fi
if [ "${1:-}" = "test" ] && [ "${FAKE_SKIP_COBERTURA:-0}" != "1" ]; then
  results_dir=""
  previous=""
  for arg in "$@"; do
    if [ "$previous" = "--results-directory" ]; then
      results_dir=$arg
    fi
    previous=$arg
  done
  if [ -n "$results_dir" ]; then
    mkdir -p "$results_dir/fake-coverage-id"
    cat >"$results_dir/fake-coverage-id/coverage.cobertura.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<coverage line-rate="0.8" branch-rate="0.5" version="1.9" timestamp="1" lines-covered="8" lines-valid="10" branches-covered="2" branches-valid="4">
  <packages />
</coverage>
XML
  fi
fi
if [ "${1:-}" = "tool" ] && [ "${2:-}" = "run" ] && [ "${3:-}" = "reportgenerator" ]; then
  target_dir=""
  for arg in "$@"; do
    case $arg in
      -targetdir:*) target_dir=${arg#-targetdir:} ;;
    esac
  done
  if [ -n "$target_dir" ]; then
    mkdir -p "$target_dir"
    printf '<!doctype html><title>Coverage</title>\n' >"$target_dir/index.html"
    printf 'fake text summary\n' >"$target_dir/Summary.txt"
    cat >"$target_dir/Cobertura.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<coverage line-rate="0.8" branch-rate="0.5" version="1.5" timestamp="1" lines-covered="${FAKE_COVERAGE_LINES_COVERED:-8}" lines-valid="${FAKE_COVERAGE_LINES_VALID:-10}" branches-covered="${FAKE_COVERAGE_BRANCHES_COVERED:-2}" branches-valid="${FAKE_COVERAGE_BRANCHES_VALID:-4}">
</coverage>
XML
  fi
fi
exit 0
EOF

cat >"$FAKEBIN/sqlfluff" <<'EOF'
#!/usr/bin/env bash
{
  printf 'sqlfluff|%s|argc=%s\n' "$(pwd)" "$#"
  for arg in "$@"; do
    printf 'sqlfluff-arg|%s\n' "$arg"
  done
} >>"${FAKE_LOG:-/dev/null}"
if [ -n "${FAIL_SQLFLUFF:-}" ]; then
  echo "fake sqlfluff failure" >&2
  exit 1
fi
echo "All Finished!"
exit 0
EOF

cat >"$FAKEBIN/npm" <<'EOF'
#!/usr/bin/env bash
printf 'npm|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "--version" ]; then
  echo "${FAKE_NPM_VERSION:-11.0.0}"
  exit 0
fi
if { [ "${1:-}" = "ci" ] || [ "${1:-}" = "install" ]; } &&
  [ -n "${FAIL_INSTALL_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_INSTALL_ROOT" ]; then
  echo "fake npm install failure" >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$(dirname -- "$0")/fake-coverage.sh"
fake_handle_test_coverage "$@"
exit $?
EOF

cat >"$FAKEBIN/yarn" <<'EOF'
#!/usr/bin/env bash
printf 'yarn|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "--version" ]; then
  echo "${FAKE_YARN_VERSION:-1.22.22}"
  exit 0
fi
if [ "${1:-}" = "install" ] &&
  [ -n "${FAIL_INSTALL_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_INSTALL_ROOT" ]; then
  echo "fake yarn install failure" >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$(dirname -- "$0")/fake-coverage.sh"
fake_handle_test_coverage "$@"
exit $?
EOF

cat >"$FAKEBIN/pnpm" <<'EOF'
#!/usr/bin/env bash
printf 'pnpm|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "--version" ]; then
  echo "${FAKE_PNPM_VERSION:-9.0.0}"
  exit 0
fi
if [ "${1:-}" = "install" ] &&
  [ -n "${FAIL_INSTALL_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_INSTALL_ROOT" ]; then
  echo "fake pnpm install failure" >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$(dirname -- "$0")/fake-coverage.sh"
fake_handle_test_coverage "$@"
exit $?
EOF

cat >"$FAKEBIN/corepack" <<'EOF'
#!/usr/bin/env bash
printf 'corepack|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${FAKE_COREPACK_ENABLED:-0}" != "1" ]; then
  echo "fake corepack is disabled" >&2
  exit 1
fi
case "${1:-}:${2:-}" in
  yarn:--version)
    echo "${FAKE_COREPACK_YARN_VERSION:-4.5.0}"
    exit 0
    ;;
  pnpm:--version)
    echo "${FAKE_COREPACK_PNPM_VERSION:-9.0.0}"
    exit 0
    ;;
esac
case "${1:-}:${2:-}:${3:-}" in
  yarn:run:test:coverage | pnpm:run:test:coverage)
    shift
    # shellcheck disable=SC1091
    . "$(dirname -- "$0")/fake-coverage.sh"
    fake_handle_test_coverage "$@"
    exit $?
    ;;
esac
exit 0
EOF

chmod +x "$FAKEBIN/dotnet" "$FAKEBIN/sqlfluff" "$FAKEBIN/npm" "$FAKEBIN/yarn" "$FAKEBIN/pnpm" "$FAKEBIN/corepack"

PASSED=0
FAILED=0
CASE_DIR=""
GITHUB_OUTPUT_FILE=""
RUN_RC=0

new_case() {
  local name=$1
  CASE_DIR="$TMP_ROOT/$name"
  mkdir -p "$CASE_DIR/.audit/logs"
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_RESULTS_FILE="$CASE_DIR/.audit/results.tsv"
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/coverage"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage"
  export FAKE_LOG="$CASE_DIR/fake.log"
  export GITHUB_STEP_SUMMARY="$CASE_DIR/github-summary.md"
  : >"$AUDIT_RESULTS_FILE"
  : >"$FAKE_LOG"
  : >"$GITHUB_STEP_SUMMARY"
  export PATH="$FAKEBIN:$ORIGINAL_PATH"
  export FAKE_YARN_VERSION="1.22.22"
  export FAKE_NPM_VERSION="11.0.0"
  export FAKE_PNPM_VERSION="9.0.0"
  export FAKE_DOTNET_VERSION="10.0.100"
  export FAKE_COREPACK_ENABLED="0"
  export FAKE_COREPACK_YARN_VERSION="4.5.0"
  export FAKE_COREPACK_PNPM_VERSION="9.0.0"
  export FAKE_COVERAGE_LINES_COVERED="8"
  export FAKE_COVERAGE_LINES_VALID="10"
  export FAKE_COVERAGE_BRANCHES_COVERED="2"
  export FAKE_COVERAGE_BRANCHES_VALID="4"
  export FAKE_COVERAGE_LINES_TOTAL="10"
  export FAKE_COVERAGE_LINES_PCT="80"
  export FAKE_COVERAGE_BRANCHES_TOTAL="4"
  export FAKE_COVERAGE_BRANCHES_PCT="50"
  unset FAIL_DOTNET FAIL_INSTALL_ROOT GITHUB_OUTPUT FAIL_SQLFLUFF FAKE_SKIP_COBERTURA
  unset FAIL_TEST_COVERAGE_ROOT FAKE_SKIP_COVERAGE_DIR FAKE_SKIP_COVERAGE_HTML
  unset FAKE_SKIP_COVERAGE_JSON FAKE_BAD_COVERAGE_JSON FAKE_OMIT_COVERAGE_BRANCHES
  unset FAKE_SKIP_EXTRA_HTML FAKE_SKIP_LCOV FAKE_BAD_COVERAGE_MARKER
  GITHUB_OUTPUT_FILE="$CASE_DIR/github-output.txt"
  : >"$GITHUB_OUTPUT_FILE"
}

run_script() {
  local out=$1
  shift
  RUN_RC=0
  "$@" >"$out" 2>&1 || RUN_RC=$?
  return 0
}

run_detect() {
  export GITHUB_OUTPUT="$GITHUB_OUTPUT_FILE"
  : >"$GITHUB_OUTPUT"
  RUN_RC=0
  bash "$SCRIPTS_DIR/detect.sh" >"$CASE_DIR/detect.out" 2>&1 || RUN_RC=$?
  return 0
}

run_backend() {
  RUN_RC=0
  bash "$SCRIPTS_DIR/backend.sh" >"$CASE_DIR/backend.out" 2>&1 || RUN_RC=$?
  return 0
}

run_frontend() {
  RUN_RC=0
  bash "$SCRIPTS_DIR/frontend.sh" >"$CASE_DIR/frontend.out" 2>&1 || RUN_RC=$?
  return 0
}

run_backend_summary() {
  RUN_RC=0
  bash -c '
    . "$1"
    render_markdown "$AUDIT_RESULTS_FILE"
    echo
    render_coverage_summary "$AUDIT_RESULTS_FILE" "$AUDIT_COVERAGE_DIR"
  ' _ "$SCRIPTS_DIR/lib.sh" >"$CASE_DIR/summary.out" 2>&1 || RUN_RC=$?
  return 0
}

run_frontend_summary() {
  RUN_RC=0
  bash -c '
    . "$1"
    render_markdown "$AUDIT_RESULTS_FILE"
    echo
    render_frontend_coverage_summary "$AUDIT_RESULTS_FILE"
  ' _ "$SCRIPTS_DIR/lib.sh" >"$CASE_DIR/summary.out" 2>&1 || RUN_RC=$?
  return 0
}

run_sql_lint() {
  RUN_RC=0
  bash "$SCRIPTS_DIR/sql-lint.sh" >"$CASE_DIR/sql-lint.out" 2>&1 || RUN_RC=$?
  return 0
}

assert_eq() {
  local label=$1 expected=$2 actual=$3
  if [ "$expected" != "$actual" ]; then
    echo "  FAIL: $label: expected [$expected], got [$actual]" >&2
    return 1
  fi
}

assert_output() {
  local key=$1 expected=$2
  if ! grep -qxF -- "$key=$expected" "$GITHUB_OUTPUT_FILE"; then
    echo "  FAIL: missing GITHUB_OUTPUT line: $key=$expected" >&2
    sed -n '1,40p' "$GITHUB_OUTPUT_FILE" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_result() {
  local section=$1 check=$2 status=$3
  if ! awk -F'\t' -v s="$section" -v c="$check" -v st="$status" \
    '$1 == s && $2 == c && $3 == st { found = 1 } END { exit !found }' "$AUDIT_RESULTS_FILE"; then
    echo "  FAIL: missing result row: $section | $check | $status" >&2
    sed -n '1,60p' "$AUDIT_RESULTS_FILE" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_no_result() {
  local section=$1 check=$2 status=$3
  if awk -F'\t' -v s="$section" -v c="$check" -v st="$status" \
    '$1 == s && $2 == c && $3 == st { found = 1 } END { exit !found }' "$AUDIT_RESULTS_FILE"; then
    echo "  FAIL: unexpected result row: $section | $check | $status" >&2
    sed -n '1,60p' "$AUDIT_RESULTS_FILE" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_log_contains() {
  local text=$1
  if ! grep -qF -- "$text" "$FAKE_LOG"; then
    echo "  FAIL: fake command log does not contain: $text" >&2
    sed -n '1,60p' "$FAKE_LOG" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_log_not_contains() {
  local text=$1
  if grep -qF -- "$text" "$FAKE_LOG"; then
    echo "  FAIL: fake command log unexpectedly contains: $text" >&2
    sed -n '1,60p' "$FAKE_LOG" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_log_not_matches() {
  local label=$1 pattern=$2
  if grep -qE -- "$pattern" "$FAKE_LOG"; then
    echo "  FAIL: $label (unexpected fake log match: $pattern)" >&2
    sed -n '1,60p' "$FAKE_LOG" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_file_not_contains() {
  local label=$1 file=$2 text=$3
  if grep -qF -- "$text" "$file" 2>/dev/null; then
    echo "  FAIL: $label unexpectedly contains: $text" >&2
    sed -n '1,80p' "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_file_contains() {
  local label=$1 file=$2 text=$3
  if ! grep -qF -- "$text" "$file" 2>/dev/null; then
    echo "  FAIL: $label does not contain: $text" >&2
    if [ -f "$file" ]; then
      sed -n '1,80p' "$file" | sed 's/^/    /' >&2
    else
      echo "    (file does not exist: $file)" >&2
    fi
    return 1
  fi
}

write_csproj() {
  local rel=$1
  mkdir -p "$CASE_DIR/$(dirname -- "$rel")"
  cat >"$CASE_DIR/$rel" <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>
</Project>
EOF
}

write_test_csproj() {
  local rel=$1 marker=${2:-sdk}
  mkdir -p "$CASE_DIR/$(dirname -- "$rel")"
  if [ "$marker" = "property" ]; then
    cat >"$CASE_DIR/$rel" <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <IsTestProject>true</IsTestProject>
  </PropertyGroup>
</Project>
EOF
  else
    cat >"$CASE_DIR/$rel" <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="17.0.0" />
  </ItemGroup>
</Project>
EOF
  fi
}

# Creates a directory symbolic link (or a Windows directory junction on Git
# Bash when native symlinks are unavailable). Returns non-zero when the
# filesystem supports neither, which callers must report as a failure: a
# scenario that could not be exercised is never a passed check.
make_dir_symlink() {
  local target=$1 link=$2
  ln -s "$target" "$link" 2>/dev/null || true
  if [ -L "$link" ]; then
    return 0
  fi
  rm -rf -- "$link" 2>/dev/null || true
  if command -v powershell.exe >/dev/null 2>&1 &&
    command -v cygpath >/dev/null 2>&1; then
    powershell.exe -NoProfile -Command \
      "New-Item -ItemType Junction -Path '$(cygpath -w "$link")' -Target '$(cygpath -w "$target")' | Out-Null" \
      >/dev/null 2>&1 || true
  fi
  [ -L "$link" ]
}

# Ownership marker name that scripts/ci/lib.sh writes inside a coverage directory.
OUTPUT_MARKER_NAME=".smartcookbook-ci-output"

# Marks a directory as owned by the CI scripts the way an earlier run of them
# would, so that a test can exercise a pre-existing coverage directory. The
# marker is stored inside the directory and its content is the canonical path
# of the directory.
mark_output_dir() {
  local dir=$1 real
  real=$(cd -- "$dir" 2>/dev/null && pwd -P) || return 1
  printf '%s\n' "$real" >"$dir/$OUTPUT_MARKER_NAME" || return 1
}

# Fails the test when directory symbolic links cannot be created, so a scenario
# that could not be run is never reported as passed.
require_dir_symlink() {
  if make_dir_symlink "$1" "$2"; then
    return 0
  fi
  echo "  FAIL: symbolic links are unavailable on this platform; the scenario cannot be verified" >&2
  return 1
}

# Creates a file symbolic link, falling back to PowerShell on Windows.
make_file_symlink() {
  local target=$1 link=$2
  ln -s "$target" "$link" 2>/dev/null || true
  if [ -L "$link" ]; then
    return 0
  fi
  rm -rf -- "$link" 2>/dev/null || true
  if command -v powershell.exe >/dev/null 2>&1 &&
    command -v cygpath >/dev/null 2>&1; then
    powershell.exe -NoProfile -Command \
      "New-Item -ItemType SymbolicLink -Path '$(cygpath -w "$link")' -Target '$(cygpath -w "$target")' -Force | Out-Null" \
      >/dev/null 2>&1 || true
  fi
  [ -L "$link" ]
}

# Requires a file symbolic link; returns non-zero with a note when file
# symlinks are unavailable on the platform (callers skip that scenario).
require_file_symlink() {
  if make_file_symlink "$1" "$2"; then
    return 0
  fi
  echo "  NOTE: file symbolic links are unavailable on this platform; skipping scenario" >&2
  return 1
}

# Creates a dangling symbolic link. On Windows file symlinks may require
# privileges, so a dangling directory junction is used as a fallback: removing
# the target leaves a link that exists ([ -L ]) but points nowhere ([ ! -e ]).
make_dangling_symlink() {
  local link=$1
  make_file_symlink "$TMP_ROOT/dangling-target-$RANDOM" "$link" && return 0
  local target="$TMP_ROOT/dangling-dir-$RANDOM"
  mkdir -p "$target" || return 1
  if make_dir_symlink "$target" "$link"; then
    if rmdir -- "$target"; then
      [ -L "$link" ] && [ ! -e "$link" ] && return 0
    fi
  fi
  rmdir -- "$target" 2>/dev/null || true
  rm -rf -- "$link" 2>/dev/null || true
  return 1
}

# Fails the test when a dangling link cannot be created, so the scenario is
# never reported as passed without actually exercising it.
require_dangling_symlink() {
  if make_dangling_symlink "$1"; then
    return 0
  fi
  echo "  FAIL: dangling symbolic links are unavailable on this platform; the scenario cannot be verified" >&2
  return 1
}

# Appends frontend.sh coverage report validation helpers to a test function
# file so extracted frontend functions can call them.
extract_frontend_report_helpers() {
  local func=$1
  sed -n '/^FRONTEND_REPORT_MANIFEST_NAME=/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_static_file_is_known() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_dir_name_is_forbidden() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_tree_is_valid() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_source_tree_is_valid() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_list_files() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_manifest_line_is_valid() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_manifest_is_valid() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_dirs_match_manifest() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_manifest_matches_tree() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^write_coverage_manifest() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_dir_has_only_known_entries() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^coverage_report_dir_is_complete() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
}

# Prints the state of the known coverage outputs of a directory, so that a
# test can prove a rejected path left them exactly as they were.
coverage_output_state() {
  local entry
  for entry in TestResults report coverage-summary.md; do
    if [ -e "$1/$entry" ]; then
      printf 'present:%s
' "$entry"
    else
      printf 'absent:%s
' "$entry"
    fi
  done
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

test_shell_syntax() {
  local script
  for script in "$SCRIPTS_DIR"/*.sh "$TESTS_DIR"/*.sh; do
    [ -f "$script" ] || continue
    if ! bash -n "$script"; then
      echo "  FAIL: syntax error in $script" >&2
      return 1
    fi
  done
}

test_global_json_is_valid() {
  if ! node -e '
    const fs = require("fs");
    const path = process.argv[1];
    const data = JSON.parse(fs.readFileSync(path, "utf8"));
    if (!data.sdk || !/^[0-9]+\.[0-9]+\.[0-9]+$/.test(data.sdk.version)) process.exit(1);
    if (data.sdk.rollForward !== "latestMajor") process.exit(1);
  ' "$REPO_ROOT/global.json"; then
    echo "  FAIL: global.json must pin an exact SDK version with latestMajor roll-forward" >&2
    return 1
  fi
}

test_backend_stale_result_does_not_fail_current_run() {
  new_case backend_stale
  printf 'Microsoft Visual Studio Solution File, Format Version 12.00\n' >"$CASE_DIR/App.sln"
  write_csproj "App.csproj"
  printf 'Other\tOld check\tFailed\tstale row from an earlier run\n' >"$AUDIT_RESULTS_FILE"
  run_backend
  assert_eq "backend exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "restore" "Passed" || return 1
  assert_result "Backend" "build (Release)" "Passed" || return 1
  assert_result "Backend" "format" "Passed" || return 1
  assert_result "Backend" "Tests" "Not Configured" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  assert_result "Other" "Old check" "Failed" || return 1
  assert_log_not_contains "--collect:XPlat Code Coverage" || return 1
}

test_backend_build_failure_without_tests_exits_nonzero() {
  new_case backend_failure
  printf 'Microsoft Visual Studio Solution File, Format Version 12.00\n' >"$CASE_DIR/App.sln"
  write_csproj "App.csproj"
  export FAIL_DOTNET="build"
  run_backend
  assert_eq "backend exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "build (Release)" "Failed" || return 1
  assert_result "Backend" "Tests" "Not Configured" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
}

test_backend_project_fallback_and_suffixes() {
  new_case backend_projects
  write_csproj "src/App.csproj"
  write_test_csproj "tests/App.Tests.csproj" "sdk"
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "has_backend" "true" || return 1
  assert_output "backend_solutions" "" || return 1
  assert_output "backend_projects" "src/App.csproj tests/App.Tests.csproj" || return 1
  assert_output "backend_test_projects" "tests/App.Tests.csproj" || return 1
  run_backend
  assert_eq "backend exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Solution" "Not Configured" || return 1
  assert_result "Backend" "restore (src/App.csproj)" "Passed" || return 1
  assert_result "Backend" "restore (tests/App.Tests.csproj)" "Passed" || return 1
  assert_result "Backend" "test" "Passed" || return 1
  assert_result "Backend" "Coverage" "Passed" || return 1
  assert_log_contains "restore src/App.csproj" || return 1
  assert_log_contains "test tests/App.Tests.csproj --configuration Release --verbosity normal --collect:XPlat Code Coverage --results-directory" || return 1
  assert_log_contains "tool restore" || return 1
  assert_log_contains "tool run reportgenerator -reports:" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/TestResults/01-tests-App-Tests-csproj/fake-coverage-id/coverage.cobertura.xml" ] || {
    echo "  FAIL: per-project Cobertura result missing" >&2
    return 1
  }
  [ -f "$AUDIT_COVERAGE_DIR/report/index.html" ] || {
    echo "  FAIL: generated HTML report missing" >&2
    return 1
  }
  [ -f "$AUDIT_COVERAGE_DIR/report/Cobertura.xml" ] || {
    echo "  FAIL: merged Cobertura report missing" >&2
    return 1
  }
  [ -f "$AUDIT_COVERAGE_DIR/report/Summary.txt" ] || {
    echo "  FAIL: Summary.txt missing" >&2
    return 1
  }
  run_backend_summary
  assert_eq "summary exit code" "0" "$RUN_RC" || return 1
  assert_file_contains "backend summary" "$CASE_DIR/summary.out" "- **Line coverage:** 80.00% (8/10)" || return 1
  assert_file_contains "backend summary" "$CASE_DIR/summary.out" "- **Branch coverage:** 50.00% (2/4)" || return 1
  assert_file_contains "backend summary" "$CASE_DIR/summary.out" "backend-coverage" || return 1
}

test_backend_detects_sln_slnx_and_both_test_markers() {
  new_case backend_mixed
  printf 'Microsoft Visual Studio Solution File, Format Version 12.00\n' >"$CASE_DIR/Legacy.sln"
  mkdir -p "$CASE_DIR/nested"
  printf '<Solution />\n' >"$CASE_DIR/nested/Modern.slnx"
  write_csproj "src/App.csproj"
  write_test_csproj "src/App.Tests.csproj" "sdk"
  write_test_csproj "tests/Integration.csproj" "property"
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "backend_solutions" "Legacy.sln nested/Modern.slnx" || return 1
  assert_output "backend_test_projects" "src/App.Tests.csproj tests/Integration.csproj" || return 1
  run_backend
  assert_eq "backend exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "restore (Legacy.sln)" "Passed" || return 1
  assert_result "Backend" "restore (nested/Modern.slnx)" "Passed" || return 1
  assert_result "Backend" "test (src/App.Tests.csproj)" "Passed" || return 1
  assert_result "Backend" "test (tests/Integration.csproj)" "Passed" || return 1
  assert_result "Backend" "Coverage" "Passed" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/TestResults/01-src-App-Tests-csproj/fake-coverage-id/coverage.cobertura.xml" ] || {
    echo "  FAIL: first project Cobertura result missing" >&2
    return 1
  }
  [ -f "$AUDIT_COVERAGE_DIR/TestResults/02-tests-Integration-csproj/fake-coverage-id/coverage.cobertura.xml" ] || {
    echo "  FAIL: second project Cobertura result missing" >&2
    return 1
  }
  local reports_arg
  reports_arg=$(grep -F "tool run reportgenerator -reports:" "$FAKE_LOG" | head -n 1)
  case $reports_arg in
    *01-src-App-Tests-csproj*fake-coverage-id/coverage.cobertura.xml*02-tests-Integration-csproj*fake-coverage-id/coverage.cobertura.xml*) ;;
    *)
      echo "  FAIL: ReportGenerator did not receive both independent Cobertura reports" >&2
      return 1
      ;;
  esac
}

test_detect_contacts_compatibility_and_yarn_classic() {
  new_case contacts
  cat >"$CASE_DIR/package.json" <<'EOF'
{
  "name": "smartcookbook-contacts",
  "private": true,
  "scripts": {
    "dev": "vite",
    "build": "vite build"
  },
  "devDependencies": {
    "sass": "^1.77.0",
    "typescript": "^5.5.0",
    "vite": "^5.4.0"
  }
}
EOF
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/yarn.lock"
  printf 'export default {}\n' >"$CASE_DIR/vite.config.ts"
  printf '{}\n' >"$CASE_DIR/tsconfig.json"
  mkdir -p "$CASE_DIR/Contacts"
  printf '<!doctype html><div id="app"></div>\n' >"$CASE_DIR/Contacts/index.html"
  printf 'export const contacts = [];\n' >"$CASE_DIR/Contacts/script.ts"
  printf '.contacts { color: inherit; }\n' >"$CASE_DIR/Contacts/style.scss"

  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "has_backend" "false" || return 1
  assert_output "has_frontend" "true" || return 1
  assert_output "frontend_roots" "." || return 1
  assert_output "frontend_package_manager" "yarn" || return 1
  assert_output "node_version" "24" || return 1

  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "package manager" "Passed" || return 1
  assert_result "Frontend" "Node.js" "Passed" || return 1
  assert_result "Frontend" "install" "Passed" || return 1
  assert_result "Frontend" "build" "Passed" || return 1
  assert_result "Frontend" "lint" "Not Configured" || return 1
  assert_log_contains "|install --frozen-lockfile" || return 1
  assert_log_contains "|run build" || return 1
  assert_log_not_contains "install --immutable" || return 1
}

test_frontend_multi_root_labels() {
  new_case frontend_multi
  mkdir -p "$CASE_DIR/web" "$CASE_DIR/api"
  printf '{"name":"web","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/web/package.json"
  printf '{}\n' >"$CASE_DIR/web/package-lock.json"
  printf '{"name":"api","scripts":{"build":"tsc -p ."}}\n' >"$CASE_DIR/api/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/api/yarn.lock"

  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "frontend_roots" "api web" || return 1
  assert_output "frontend_package_manager" "api: yarn; web: npm" || return 1

  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "install (api)" "Passed" || return 1
  assert_result "Frontend" "install (web)" "Passed" || return 1
  assert_result "Frontend" "build (api)" "Passed" || return 1
  assert_result "Frontend" "build (web)" "Passed" || return 1
  assert_log_contains "api|install --frozen-lockfile" || return 1
  assert_log_contains "web|ci" || return 1
  [ -f "$AUDIT_LOG_DIR/Frontend-install-api.log" ] || {
    echo "  FAIL: missing api install log" >&2
    return 1
  }
  [ -f "$AUDIT_LOG_DIR/Frontend-install-web.log" ] || {
    echo "  FAIL: missing web install log" >&2
    return 1
  }
}

test_frontend_multi_root_failure_isolated() {
  new_case frontend_multi_fail
  mkdir -p "$CASE_DIR/web" "$CASE_DIR/api"
  printf '{"name":"web","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/web/package.json"
  printf '{}\n' >"$CASE_DIR/web/package-lock.json"
  printf '{"name":"api","scripts":{"build":"tsc -p ."}}\n' >"$CASE_DIR/api/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/api/yarn.lock"
  export FAIL_INSTALL_ROOT="web"
  run_frontend
  assert_eq "frontend exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "install (web)" "Failed" || return 1
  assert_result "Frontend" "install (api)" "Passed" || return 1
  assert_result "Frontend" "build (web)" "Not Verified" || return 1
  assert_result "Frontend" "build (api)" "Passed" || return 1
  assert_log_not_contains "web|run build" || return 1
}

test_detect_workspaces_and_excluded_packages() {
  new_case workspaces_yarn
  cat >"$CASE_DIR/package.json" <<'EOF'
{
  "name": "monorepo",
  "private": true,
  "workspaces": ["packages/*"],
  "packageManager": "yarn@1.22.22"
}
EOF
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/yarn.lock"
  mkdir -p "$CASE_DIR/packages/app" "$CASE_DIR/other"
  printf '{"name":"app","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/packages/app/package.json"
  printf '{"name":"other","scripts":{"build":"tsc -p ."}}\n' >"$CASE_DIR/other/package.json"
  printf '{}\n' >"$CASE_DIR/other/package-lock.json"

  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "frontend_roots" "other ." || return 1
  assert_output "frontend_package_manager" "other: npm; .: yarn" || return 1

  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "install (other)" "Passed" || return 1
  assert_result "Frontend" "install (.)" "Passed" || return 1
  assert_log_not_contains "/packages/app|" || return 1

  new_case workspaces_pnpm
  printf '{"name":"pnpm-root","private":true}\n' >"$CASE_DIR/package.json"
  cat >"$CASE_DIR/pnpm-workspace.yaml" <<'EOF'
packages:
  - 'apps/*'
EOF
  printf "lockfileVersion: '9.0'\n" >"$CASE_DIR/pnpm-lock.yaml"
  mkdir -p "$CASE_DIR/apps/site"
  printf '{"name":"site","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/apps/site/package.json"
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "frontend_roots" "." || return 1
  assert_output "frontend_package_manager" "pnpm" || return 1
  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "install" "Passed" || return 1
  assert_log_contains "|install --frozen-lockfile" || return 1
}

test_frontend_lockfile_and_package_manager_errors() {
  new_case frontend_ambiguous
  printf '{"name":"ambiguous","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/yarn.lock"
  run_detect
  assert_output "frontend_package_manager" "ambiguous" || return 1
  run_frontend
  assert_eq "frontend exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "package manager" "Failed" || return 1
  assert_result "Frontend" "build" "Not Verified" || return 1

  new_case frontend_missing_lock
  printf '{"name":"nolock","packageManager":"npm@10.0.0","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/package.json"
  run_frontend
  assert_eq "frontend exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "package manager" "Passed" || return 1
  assert_result "Frontend" "install" "Failed" || return 1
  assert_result "Frontend" "build" "Not Verified" || return 1
  assert_log_not_contains "npm|" || return 1

  new_case frontend_unsupported
  printf '{"name":"bunny","packageManager":"bun@1.1.0","scripts":{"build":"bun build"}}\n' >"$CASE_DIR/package.json"
  run_detect
  assert_output "frontend_package_manager" "bun" || return 1
  run_frontend
  assert_eq "frontend exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "package manager" "Failed" || return 1
  assert_result "Frontend" "build" "Not Verified" || return 1
}

test_frontend_yarn_modern_and_corepack() {
  new_case yarn_corepack
  printf '{"name":"modern","packageManager":"yarn@4.5.0","scripts":{"build":"echo built"}}\n' >"$CASE_DIR/package.json"
  printf '__metadata:\n  version: 8\n' >"$CASE_DIR/yarn.lock"
  export FAKE_COREPACK_ENABLED="1"
  export FAKE_COREPACK_YARN_VERSION="4.5.0"
  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "install" "Passed" || return 1
  assert_result "Frontend" "build" "Passed" || return 1
  assert_log_contains "|yarn --version" || return 1
  assert_log_contains "|yarn install --immutable" || return 1
  assert_log_contains "|yarn run build" || return 1
  assert_log_not_contains "install --frozen-lockfile" || return 1

  new_case yarn_yarnrc
  printf '{"name":"berry","scripts":{}}\n' >"$CASE_DIR/package.json"
  printf 'nodeLinker: node-modules\n' >"$CASE_DIR/.yarnrc.yml"
  printf '__metadata:\n  version: 8\n' >"$CASE_DIR/yarn.lock"
  export FAKE_YARN_VERSION="4.5.0"
  run_detect
  assert_output "frontend_package_manager" "yarn" || return 1
  run_frontend
  assert_eq "frontend exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "install" "Passed" || return 1
  assert_log_contains "|install --immutable" || return 1
  assert_log_not_contains "install --frozen-lockfile" || return 1
}

test_node_version_detection() {
  new_case node_versions
  node_case() {
    local expected=$1
    run_detect
    if [ "$RUN_RC" -ne 0 ]; then
      echo "  FAIL: detect.sh failed for node case expecting $expected" >&2
      return 1
    fi
    assert_output "node_version" "$expected" || return 1
  }
  printf '{"name":"n"}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"

  printf 'v20.11.1\n' >"$CASE_DIR/.nvmrc"
  node_case 20 || return 1

  printf 'lts/iron\n' >"$CASE_DIR/.nvmrc"
  node_case 20 || return 1

  rm -f "$CASE_DIR/.nvmrc"
  printf '22.1.0\n' >"$CASE_DIR/.node-version"
  node_case 22 || return 1

  rm -f "$CASE_DIR/.node-version"
  printf '{"name":"n","engines":{"node":"^20.11.0 || >=22"}}\n' >"$CASE_DIR/package.json"
  node_case 20 || return 1

  printf '{"name":"n","engines":{"node":">=18 <21"}}\n' >"$CASE_DIR/package.json"
  node_case 18 || return 1

  printf 'lts/*\n' >"$CASE_DIR/.nvmrc"
  printf '{"name":"n","engines":{"node":">=20 <23"}}\n' >"$CASE_DIR/package.json"
  node_case 20 || return 1

  printf 'not-a-version\n' >"$CASE_DIR/.nvmrc"
  printf '{"name":"n"}\n' >"$CASE_DIR/package.json"
  node_case 24 || return 1

  printf '24\n' >"$CASE_DIR/.nvmrc"
  node_case 24 || return 1
}

test_detect_empty_repository() {
  new_case empty
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "has_backend" "false" || return 1
  assert_output "backend_solutions" "" || return 1
  assert_output "backend_projects" "" || return 1
  assert_output "backend_test_projects" "" || return 1
  assert_output "has_frontend" "false" || return 1
  assert_output "frontend_roots" "" || return 1
  assert_output "frontend_package_manager" "" || return 1
  assert_output "node_version" "24" || return 1
}

test_detect_sanitizes_metadata_and_never_evaluates_paths() {
  new_case metadata
  mkdir -p "$CASE_DIR/weird"
  touch "$CASE_DIR/weird/evil\$(touch pwned).sln"
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  # The literal $(...) text must stay unexpanded in the expected value.
  # shellcheck disable=SC2016
  assert_output "backend_solutions" 'weird/evil$(touch pwned).sln' || return 1
  if [ -e "$CASE_DIR/pwned" ]; then
    echo "  FAIL: path content was executed by detect.sh" >&2
    return 1
  fi

  local ci_yml="$REPO_ROOT/.github/workflows/ci.yml"
  if grep -nE '(echo|printf|if \[).*steps\.detect\.outputs' "$ci_yml" >/dev/null 2>&1; then
    echo "  FAIL: ci.yml interpolates detection outputs directly into shell code" >&2
    return 1
  fi
}

test_coverage_not_configured_and_summary() {
  new_case coverage_no_tests
  write_csproj "src/App.csproj"
  run_backend
  assert_eq "backend exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Tests" "Not Configured" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  assert_log_not_contains "--collect:XPlat Code Coverage" || return 1
  assert_log_not_contains "tool restore" || return 1
  if [ -e "$AUDIT_COVERAGE_DIR/coverage-summary.md" ] || [ -e "$AUDIT_COVERAGE_DIR/report" ]; then
    echo "  FAIL: coverage report generated without test projects" >&2
    return 1
  fi

  run_backend_summary
  assert_eq "summary exit code" "0" "$RUN_RC" || return 1
  assert_file_contains "backend summary" "$CASE_DIR/summary.out" \
    "Coverage: Not Configured — .NET test projects not found." || return 1
  assert_file_contains "backend summary" "$CASE_DIR/summary.out" \
    "| Backend | Coverage | Not Configured |" || return 1

  new_case coverage_no_projects
  run_backend
  assert_eq "backend without projects exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Tests" "Not Configured" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  run_backend_summary
  assert_file_contains "backend summary without projects" "$CASE_DIR/summary.out" \
    "Coverage: Not Configured — .NET test projects not found." || return 1
}

test_coverage_failures_are_visible_after_passing_tests() {
  new_case coverage_no_cobertura
  write_test_csproj "tests/App.Tests.csproj" "sdk"
  export FAKE_SKIP_COBERTURA="1"
  run_backend
  assert_eq "missing Cobertura exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "test" "Passed" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_log_contains "test tests/App.Tests.csproj" || return 1
  assert_log_not_contains "tool restore" || return 1
  assert_log_not_contains "tool run reportgenerator" || return 1
  run_backend_summary
  assert_file_contains "missing Cobertura summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — dotnet test produced no Cobertura XML" || return 1

  new_case coverage_tool_restore_failure
  write_test_csproj "tests/App.Tests.csproj" "sdk"
  export FAIL_DOTNET="tool restore"
  run_backend
  assert_eq "tool restore failure exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "test" "Passed" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_log_not_contains "tool run reportgenerator" || return 1
  assert_file_contains "tool restore log" "$AUDIT_LOG_DIR/Backend-coverage-tool-restore.log" \
    "fake dotnet failure: tool restore" || return 1
  run_backend_summary
  assert_file_contains "tool restore failure summary" "$CASE_DIR/summary.out" \
    "dotnet tool restore failed for pinned ReportGenerator" || return 1

  new_case coverage_reportgenerator_failure
  write_test_csproj "tests/App.Tests.csproj" "sdk"
  export FAIL_DOTNET="tool run reportgenerator"
  run_backend
  assert_eq "ReportGenerator failure exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "test" "Passed" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "report generation log" "$AUDIT_LOG_DIR/Backend-coverage-report.log" \
    "fake dotnet failure: tool run reportgenerator" || return 1
  run_backend_summary
  assert_file_contains "ReportGenerator failure summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — ReportGenerator failed after tests" || return 1
}

test_sql_lint_skips_without_tracked_sql() {
  new_case sql_lint_empty
  git -C "$CASE_DIR" init -q
  printf 'select 1;\n' >"$CASE_DIR/untracked.sql"
  run_sql_lint
  assert_eq "sql-lint exit code without tracked SQL" "0" "$RUN_RC" || return 1
  assert_file_contains "sql-lint output" "$CASE_DIR/sql-lint.out" \
    "SQLFluff: no tracked .sql files found; skipping lint." || return 1
  # shellcheck disable=SC2016
  assert_file_contains "sql-lint summary" "$GITHUB_STEP_SUMMARY" \
    'No tracked `.sql` files found — SQLFluff lint was skipped.' || return 1
  assert_log_not_contains "sqlfluff|" || return 1
}

test_sql_lint_passes_tracked_paths_safely() {
  new_case sql_lint_paths
  git -C "$CASE_DIR" init -q
  mkdir -p "$CASE_DIR/migrations"
  printf 'select 1;\n' >"$CASE_DIR/migrations/001 create table.sql"
  printf 'select 1;\n' >"$CASE_DIR/migrations/weird \$(touch pwned) & [x].sql"
  printf 'select 1;\n' >"$CASE_DIR/migrations/quote ' and ;.sql"
  printf 'select 1;\n' >"$CASE_DIR/untracked.sql"
  # shellcheck disable=SC2016
  git -C "$CASE_DIR" add -- \
    'migrations/001 create table.sql' \
    'migrations/weird $(touch pwned) & [x].sql' \
    "migrations/quote ' and ;.sql"

  run_sql_lint
  assert_eq "sql-lint exit code with tracked SQL" "0" "$RUN_RC" || return 1
  if ! grep -qE '^sqlfluff\|.*\|argc=5$' "$FAKE_LOG"; then
    echo "  FAIL: SQLFluff did not receive the expected argument list" >&2
    sed -n '1,80p' "$FAKE_LOG" | sed 's/^/    /' >&2
    return 1
  fi
  assert_log_contains "sqlfluff-arg|lint" || return 1
  assert_log_contains "sqlfluff-arg|--" || return 1
  assert_log_contains "sqlfluff-arg|migrations/001 create table.sql" || return 1
  # shellcheck disable=SC2016
  assert_log_contains 'sqlfluff-arg|migrations/weird $(touch pwned) & [x].sql' || return 1
  assert_log_contains "sqlfluff-arg|migrations/quote ' and ;.sql" || return 1
  assert_log_not_contains "untracked.sql" || return 1
  if [ -e "$CASE_DIR/pwned" ]; then
    echo "  FAIL: SQL filename was executed by sql-lint.sh" >&2
    return 1
  fi
  # shellcheck disable=SC2016
  assert_file_contains "sql-lint summary" "$GITHUB_STEP_SUMMARY" \
    'SQLFluff lint passed for 3 tracked `.sql` file(s).' || return 1
}

test_sql_lint_failure_is_reported() {
  new_case sql_lint_failure
  git -C "$CASE_DIR" init -q
  mkdir -p "$CASE_DIR/migrations"
  printf 'select 1;\n' >"$CASE_DIR/migrations/bad file.sql"
  git -C "$CASE_DIR" add -- "migrations/bad file.sql"
  export FAIL_SQLFLUFF="1"
  run_sql_lint
  assert_eq "sql-lint failure exit code" "1" "$RUN_RC" || return 1
  assert_file_contains "sql-lint output" "$CASE_DIR/sql-lint.out" \
    "SQLFluff lint failed for tracked .sql files (exit=1)." || return 1
  assert_file_contains "sql-lint summary" "$GITHUB_STEP_SUMMARY" \
    "SQLFluff lint failed for tracked \`.sql\` files (exit=1)." || return 1
}

test_frontend_coverage_not_configured() {
  new_case frontend_no_projects
  run_frontend
  assert_eq "frontend without projects exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Project detection" "Not Configured" || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR" ]; then
    echo "  FAIL: coverage directory created without frontend projects" >&2
    return 1
  fi
  run_frontend_summary
  assert_file_not_contains "summary without frontend projects" \
    "$CASE_DIR/summary.out" "Frontend coverage" || return 1

  new_case frontend_no_test_scripts
  printf '{"name":"notests","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  run_detect
  assert_eq "detect exit code" "0" "$RUN_RC" || return 1
  assert_output "has_frontend" "true" || return 1
  run_frontend
  assert_eq "frontend without tests exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test" "Not Configured" || return 1
  assert_result "Frontend" "Coverage" "Not Configured" || return 1
  assert_log_not_contains "|run test" || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR" ]; then
    echo "  FAIL: empty coverage directory kept without test:coverage" >&2
    return 1
  fi
  run_frontend_summary
  assert_file_contains "summary without test:coverage" "$CASE_DIR/summary.out" \
    "Coverage: Not Configured — package.json does not define test:coverage." || return 1

  new_case frontend_only_test_script
  printf '{"name":"onlytest","scripts":{"test":"echo ok"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  run_frontend
  assert_eq "frontend only test script exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Not Configured" || return 1
  assert_log_contains "|run test" || return 1
  assert_log_not_matches "test:coverage not run when absent" '\|run test:coverage' || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR" ]; then
    echo "  FAIL: empty coverage directory kept for a project without test:coverage" >&2
    return 1
  fi
  run_frontend_summary
  assert_file_contains "summary for test-only project" "$CASE_DIR/summary.out" \
    "Coverage: Not Configured — package.json does not define test:coverage." || return 1
}

assert_frontend_coverage_artifact() {
  local dir="$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01"
  local label=$1
  [ -s "$dir/index.html" ] || {
    echo "  FAIL: $label: HTML coverage report missing: $dir/index.html" >&2
    return 1
  }
  [ -s "$dir/coverage-summary.json" ] || {
    echo "  FAIL: $label: JSON summary missing: $dir/coverage-summary.json" >&2
    return 1
  }
  [ -s "$dir/src/foo.html" ] || {
    echo "  FAIL: $label: additional HTML report file missing" >&2
    return 1
  }
  [ -s "$dir/lcov.info" ] || {
    echo "  FAIL: $label: lcov.info missing" >&2
    return 1
  }
  if [ -e "$AUDIT_REPO_ROOT/coverage" ]; then
    echo "  FAIL: $label: generated coverage directory was left in the project" >&2
    return 1
  fi
}

test_frontend_coverage_package_managers() {
  new_case frontend_cov_npm
  printf '{"name":"npm-app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  run_frontend
  assert_eq "npm test:coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  assert_log_contains "|run test:coverage" || return 1
  assert_log_not_matches "npm plain test not run next to test:coverage" '\|run test$' || return 1
  assert_frontend_coverage_artifact "npm" || return 1
  assert_file_contains "npm results detail" "$AUDIT_RESULTS_FILE" \
    "lines 80.00% (8/10), branches 50.00% (2/4)" || return 1
  run_frontend_summary
  assert_file_contains "npm summary heading" "$CASE_DIR/summary.out" \
    "### Frontend coverage" || return 1
  assert_file_contains "npm summary project" "$CASE_DIR/summary.out" \
    "- **.** — lines 80.00% (8/10), branches 50.00% (2/4); artifact: frontend-coverage (projects/project-01/index.html)" || return 1

  new_case frontend_cov_yarn_classic
  printf '{"name":"yarn-classic","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/yarn.lock"
  run_frontend
  assert_eq "yarn classic test:coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  assert_log_contains "yarn|" || return 1
  assert_log_contains "|run test:coverage" || return 1
  assert_log_contains "|install --frozen-lockfile" || return 1
  assert_frontend_coverage_artifact "yarn classic" || return 1

  new_case frontend_cov_yarn_modern
  printf '{"name":"yarn-modern","packageManager":"yarn@4.5.0","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '__metadata:\n  version: 8\n' >"$CASE_DIR/yarn.lock"
  export FAKE_COREPACK_ENABLED="1"
  export FAKE_COREPACK_YARN_VERSION="4.5.0"
  run_frontend
  assert_eq "yarn modern test:coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  assert_log_contains "corepack|" || return 1
  assert_log_contains "|yarn run test:coverage" || return 1
  assert_log_contains "|yarn install --immutable" || return 1
  assert_frontend_coverage_artifact "yarn modern" || return 1

  new_case frontend_cov_pnpm
  printf '{"name":"pnpm-app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf "lockfileVersion: '9.0'\n" >"$CASE_DIR/pnpm-lock.yaml"
  run_frontend
  assert_eq "pnpm test:coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  assert_log_contains "pnpm|" || return 1
  assert_log_contains "|run test:coverage" || return 1
  assert_log_contains "|install --frozen-lockfile" || return 1
  assert_frontend_coverage_artifact "pnpm" || return 1
}

test_frontend_coverage_validation_and_errors() {
  new_case frontend_cov_stale_and_no_html
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  mkdir -p "$CASE_DIR/coverage"
  printf 'stale html\n' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"total":1,"covered":1,"pct":100}}}\n' >"$CASE_DIR/coverage/coverage-summary.json"
  # Simulate CI-owned output from an earlier successful run so the stale
  # report is allowed to be removed before test:coverage starts.
  mark_output_dir "$CASE_DIR/coverage"
  export FAKE_SKIP_COVERAGE_HTML="1"
  run_frontend
  assert_eq "missing HTML exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  run_frontend_summary
  assert_file_contains "missing HTML summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — test:coverage did not produce HTML report" || return 1
  assert_file_not_contains "stale coverage report not reused" "$CASE_DIR/summary.out" "100.00%" || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR" ]; then
    echo "  FAIL: empty coverage directory or artifact kept when HTML report was missing" >&2
    return 1
  fi

  # A stale coverage directory without a CI ownership marker must not be
  # deleted or reused, even if it contains only familiar report files.
  new_case frontend_cov_foreign_stale
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  mkdir -p "$CASE_DIR/coverage"
  printf 'foreign html\n' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"total":1,"covered":1,"pct":100}}}\n' >"$CASE_DIR/coverage/coverage-summary.json"
  printf 'user data\n' >"$CASE_DIR/coverage/user-notes.txt"
  run_frontend
  assert_eq "foreign stale coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Failed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  assert_log_not_contains "|run test:coverage" || return 1
  assert_file_contains "foreign stale coverage diagnostic" "$CASE_DIR/frontend.out" \
    "refusing to delete coverage directory without a valid CI ownership marker" || return 1
  if ! [ -f "$CASE_DIR/coverage/index.html" ] ||
    ! [ -f "$CASE_DIR/coverage/coverage-summary.json" ] ||
    ! [ -f "$CASE_DIR/coverage/user-notes.txt" ]; then
    echo "  FAIL: foreign stale coverage directory was modified" >&2
    return 1
  fi
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01" ]; then
    echo "  FAIL: artifact created from foreign stale coverage directory" >&2
    return 1
  fi

  # A generated coverage directory whose ownership marker cannot be created
  # safely is reported as a failure and is not copied into an artifact.
  new_case frontend_cov_bad_marker
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_BAD_COVERAGE_MARKER="1"
  run_frontend
  assert_eq "bad coverage marker exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  assert_file_contains "bad coverage marker diagnostic" "$CASE_DIR/frontend.out" \
    "cannot mark generated coverage directory as CI-owned" || return 1
  [ -d "$CASE_DIR/coverage/.smartcookbook-ci-output" ] || {
    echo "  FAIL: unsafe generated coverage marker was removed" >&2
    return 1
  }
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01" ]; then
    echo "  FAIL: artifact created when coverage marker creation failed" >&2
    return 1
  fi

  new_case frontend_cov_no_dir
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_SKIP_COVERAGE_DIR="1"
  run_frontend
  assert_eq "missing coverage directory exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  run_frontend_summary
  assert_file_contains "missing coverage directory summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — test:coverage did not create coverage directory" || return 1

  new_case frontend_cov_no_json
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_SKIP_COVERAGE_JSON="1"
  run_frontend
  assert_eq "missing JSON summary exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  run_frontend_summary
  assert_file_contains "missing JSON summary message" "$CASE_DIR/summary.out" \
    "Coverage: Failed — test:coverage did not produce machine-readable report" || return 1

  new_case frontend_cov_bad_json
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_BAD_COVERAGE_JSON="1"
  run_frontend
  assert_eq "invalid JSON summary exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Passed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  run_frontend_summary
  assert_file_contains "invalid JSON summary message" "$CASE_DIR/summary.out" \
    "Coverage: Failed — cannot parse machine-readable coverage report" || return 1

  new_case frontend_cov_no_branches
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_OMIT_COVERAGE_BRANCHES="1"
  run_frontend
  assert_eq "missing branch metrics exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  run_frontend_summary
  assert_file_contains "missing branch metrics summary" "$CASE_DIR/summary.out" \
    "lines 80.00% (8/10), branches n/a" || return 1
  assert_file_not_contains "missing branch metrics not displayed as zero" \
    "$CASE_DIR/summary.out" "branches n/a (0/0)" || return 1

  new_case frontend_cov_no_lcov
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  export FAKE_SKIP_LCOV="1"
  run_frontend
  assert_eq "optional lcov exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  [ -s "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01/index.html" ] || {
    echo "  FAIL: HTML report missing without lcov.info" >&2
    return 1
  }
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01/lcov.info" ]; then
    echo "  FAIL: lcov.info existed although the tool did not create it" >&2
    return 1
  fi

  new_case frontend_cov_command_failure
  mkdir -p "$CASE_DIR/app"
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage","build":"vite build"}}\n' >"$CASE_DIR/app/package.json"
  printf '{}\n' >"$CASE_DIR/app/package-lock.json"
  export FAIL_TEST_COVERAGE_ROOT="app"
  run_frontend
  assert_eq "failing test:coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage" "Failed" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  assert_result "Frontend" "build" "Passed" || return 1
  assert_log_contains "|run test:coverage" || return 1
  assert_log_contains "|run build" || return 1
  run_frontend_summary
  assert_file_contains "failing test:coverage summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — test:coverage failed (exit=1)" || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR/projects" ]; then
    echo "  FAIL: artifact created after test:coverage failure" >&2
    return 1
  fi
}

test_frontend_coverage_directory_safety() {
  new_case frontend_cov_unsafe_dir
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  mkdir -p "$CASE_DIR/artifacts"
  printf 'keep\n' >"$CASE_DIR/artifacts/keep.txt"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/artifacts"
  run_frontend
  assert_eq "unsafe frontend coverage dir exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  assert_file_contains "unsafe frontend coverage dir reason" "$CASE_DIR/frontend.out" \
    "inside the repository outside .audit" || return 1
  [ -f "$CASE_DIR/artifacts/keep.txt" ] || {
    echo "  FAIL: unrelated file removed on rejected frontend coverage directory" >&2
    return 1
  }

  new_case frontend_cov_symlink_dir
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  mkdir -p "$CASE_DIR/victim"
  printf 'keep\n' >"$CASE_DIR/victim/keep.txt"
  require_dir_symlink "$CASE_DIR/victim" "$CASE_DIR/link" || return 1
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/link"
  run_frontend
  assert_eq "symlink frontend coverage dir exit code" "1" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Failed" || return 1
  assert_file_contains "symlink frontend coverage dir reason" "$CASE_DIR/frontend.out" \
    "must not be a symbolic link" || return 1
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: symlink target was modified by frontend coverage cleanup" >&2
    return 1
  }
  if [ -e "$CASE_DIR/victim/projects" ] || [ -e "$CASE_DIR/victim/projects/project-01" ]; then
    echo "  FAIL: coverage report written through a symbolic link" >&2
    return 1
  fi
}

# Tests clear_frontend_coverage_output: missing directory, generated report,
# tracked Git file, arbitrary user content, symbolic link and partial report
# are handled safely and user data is never deleted on refusal.
test_frontend_clear_coverage_output() {
  # Extract clear_frontend_coverage_output and its helper coverage_dir_is_generated_only,
  # without running frontend.sh main().
  local func="$TMP_ROOT/frontend-clear-func.sh"
  sed -n '/^clear_frontend_coverage_output() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  new_case frontend_clear_missing
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: missing coverage directory should be accepted" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: coverage directory was created for a missing one" >&2
    return 1
  fi

  new_case frontend_clear_generated_report
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real_generated
  cov_real_generated=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real_generated" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: generated coverage directory should be cleared" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: generated coverage directory was not removed" >&2
    return 1
  fi

  new_case frontend_clear_tracked_git_file
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  git -C "$CASE_DIR" config user.email "test@example.com"
  git -C "$CASE_DIR" config user.name "Test"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  printf 'tracked user file
' >"$CASE_DIR/coverage/user-tracked.txt"
  git -C "$CASE_DIR" add coverage/user-tracked.txt >/dev/null 2>&1
  git -C "$CASE_DIR" commit -q -m "track user file" >/dev/null 2>&1
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage directory with a tracked Git file should be refused" >&2
    return 1
  fi
  if [ ! -f "$CASE_DIR/coverage/user-tracked.txt" ]; then
    echo "  FAIL: tracked Git file was deleted" >&2
    return 1
  fi
  if [ ! -f "$CASE_DIR/coverage/index.html" ]; then
    echo "  FAIL: coverage directory was partially deleted" >&2
    return 1
  fi

  new_case frontend_clear_user_content
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf 'user data
' >"$CASE_DIR/coverage/random-file.txt"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage directory without a generated report should be refused" >&2
    return 1
  fi
  if [ ! -f "$CASE_DIR/coverage/random-file.txt" ]; then
    echo "  FAIL: user content was deleted" >&2
    return 1
  fi

  new_case frontend_clear_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/victim"
  printf 'keep
' >"$CASE_DIR/victim/keep.txt"
  require_dir_symlink "$CASE_DIR/victim" "$CASE_DIR/coverage" || return 1
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: symbolic link coverage directory should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: symlink target was modified" >&2
    return 1
  }

  new_case frontend_clear_partial_report
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: partial coverage directory (no JSON) should be refused" >&2
    return 1
  fi
  if [ ! -f "$CASE_DIR/coverage/index.html" ]; then
    echo "  FAIL: partial report was deleted" >&2
    return 1
  fi

  new_case frontend_clear_repeat
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real_repeat
  cov_real_repeat=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real_repeat" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: first generated coverage clear should succeed" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: coverage directory was not removed on first clear" >&2
    return 1
  fi
  # Repeating on a now-missing directory is accepted.
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: repeated clear on missing directory should be accepted" >&2
    return 1
  fi
}

# Tests clear_frontend_coverage_output with unsafe directory structures where
# index.html, coverage-summary.json or src/ entries are directories, symlinks,
# or contain dangling symlinks. Such structures must not be treated as
# generated coverage reports.
test_frontend_clear_coverage_output_unsafe_structures() {
  # Extract clear_frontend_coverage_output and its helper, without running
  # frontend.sh main().
  local func="$TMP_ROOT/frontend-clear-func.sh"
  sed -n '/^clear_frontend_coverage_output() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  # index.html is a directory containing user data.
  new_case frontend_clear_index_html_is_dir
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage/index.html"
  printf 'important-user-data
' >"$CASE_DIR/coverage/index.html/important.txt"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real
  cov_real=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with index.html as directory should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/index.html/important.txt" ] || {
    echo "  FAIL: user data inside index.html directory was deleted" >&2
    return 1
  }
  [ -f "$CASE_DIR/coverage/coverage-summary.json" ] || {
    echo "  FAIL: coverage-summary.json was deleted" >&2
    return 1
  }

  # coverage-summary.json is a symlink to a user file.
  new_case frontend_clear_json_is_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage" "$CASE_DIR/victim"
  printf 'keep
' >"$CASE_DIR/victim/keep.txt"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  if require_file_symlink "$CASE_DIR/victim/keep.txt" "$CASE_DIR/coverage/coverage-summary.json"; then
    local cov_real2
    cov_real2=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
    printf '%s\n' "$cov_real2" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
    if clear_frontend_coverage_output "$CASE_DIR"; then
      echo "  FAIL: coverage/ with coverage-summary.json as symlink should be refused" >&2
      return 1
    fi
    [ -f "$CASE_DIR/victim/keep.txt" ] || {
      echo "  FAIL: symlink target was modified" >&2
      return 1
    }
  else
    echo "  NOTE: symlinks unavailable, skipping json symlink scenario" >&2
  fi

  # Nested coverage/ directory inside coverage/.
  new_case frontend_clear_nested_coverage_dir
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage/coverage"
  printf 'nested-user-data
' >"$CASE_DIR/coverage/coverage/data.txt"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real3
  cov_real3=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real3" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with nested coverage/ directory should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/coverage/data.txt" ] || {
    echo "  FAIL: nested coverage directory content was deleted" >&2
    return 1
  }

  # src/personal.html/ is a directory inside src/.
  new_case frontend_clear_src_html_is_dir
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage/src/personal.html"
  printf 'private-data
' >"$CASE_DIR/coverage/src/personal.html/secret.txt"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real4
  cov_real4=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real4" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with src/*.html/ as directory should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/src/personal.html/secret.txt" ] || {
    echo "  FAIL: user data inside src/personal.html/ was deleted" >&2
    return 1
  }

  # Dangling symlink inside coverage/.
  new_case frontend_clear_dangling_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real5
  cov_real5=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real5" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  require_dangling_symlink "$CASE_DIR/coverage/dangling-link" || return 1
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with dangling symlink should be refused" >&2
    return 1
  fi
  [ -L "$CASE_DIR/coverage/dangling-link" ] || {
    echo "  FAIL: dangling symlink was removed" >&2
    return 1
  }
  if ! [ -f "$CASE_DIR/coverage/index.html" ] ||
    ! [ -f "$CASE_DIR/coverage/coverage-summary.json" ]; then
    echo "  FAIL: report files were removed despite dangling symlink" >&2
    return 1
  fi

  # Valid marker + standard report files + extra user-data.txt -> refuse.
  new_case frontend_clear_marker_with_user_data
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  printf 'user data
' >"$CASE_DIR/coverage/user-data.txt"
  local cov_real6
  cov_real6=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real6" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with valid marker + user-data.txt should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/user-data.txt" ] || {
    echo "  FAIL: user-data.txt was deleted despite valid marker" >&2
    return 1
  }
  [ -f "$CASE_DIR/coverage/index.html" ] || {
    echo "  FAIL: index.html was deleted" >&2
    return 1
  }
  [ -f "$CASE_DIR/coverage/coverage-summary.json" ] || {
    echo "  FAIL: coverage-summary.json was deleted" >&2
    return 1
  }
}

# Tests prepare_frontend_coverage(): projects/ cleanup must not delete user data.
test_frontend_prepare_projects_safety() {
  # Extract prepare_frontend_coverage (lib.sh is already sourced globally).
  local func="$TMP_ROOT/frontend-prepare-func.sh"
  sed -n '/^prepare_frontend_coverage() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  # User-data.txt inside projects/ must be preserved.
  new_case frontend_prepare_projects_user_data
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage/projects"
  local root_real proj_real
  root_real=$(cd -- "$CASE_DIR/.audit/frontend-coverage" && pwd -P) || return 1
  proj_real=$(cd -- "$CASE_DIR/.audit/frontend-coverage/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real" >"$CASE_DIR/.audit/frontend-coverage/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real" >"$CASE_DIR/.audit/frontend-coverage/projects/$OUTPUT_MARKER_NAME"
  printf 'user data
' >"$CASE_DIR/.audit/frontend-coverage/projects/user-data.txt"
  if ! prepare_frontend_coverage; then
    echo "  FAIL: prepare_frontend_coverage should accept marked projects dir" >&2
    return 1
  fi
  [ -f "$CASE_DIR/.audit/frontend-coverage/projects/user-data.txt" ] || {
    echo "  FAIL: user-data.txt inside projects/ was deleted" >&2
    return 1
  }

  # Correctly marked projects/ and project-* directories with valid artifacts:
  # the owned child directory is cleaned.
  new_case frontend_prepare_projects_marked_clean
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage2"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage2/projects/project-01"
  local root_real2 proj_real2 child_real2
  root_real2=$(cd -- "$CASE_DIR/.audit/frontend-coverage2" && pwd -P) || return 1
  proj_real2=$(cd -- "$CASE_DIR/.audit/frontend-coverage2/projects" && pwd -P) || return 1
  child_real2=$(cd -- "$CASE_DIR/.audit/frontend-coverage2/projects/project-01" && pwd -P) || return 1
  printf '%s\n' "$root_real2" >"$CASE_DIR/.audit/frontend-coverage2/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real2" >"$CASE_DIR/.audit/frontend-coverage2/projects/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$child_real2" >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/coverage-summary.json"
  if ! prepare_frontend_coverage; then
    echo "  FAIL: prepare_frontend_coverage should clean marked projects" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/.audit/frontend-coverage2/projects/project-01" ]; then
    echo "  FAIL: project-01 was not cleaned" >&2
    return 1
  fi

  # projects/ with wrong marker: refused.
  new_case frontend_prepare_projects_wrong_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage3"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage3/projects"
  local root_real3
  root_real3=$(cd -- "$CASE_DIR/.audit/frontend-coverage3" && pwd -P) || return 1
  printf '%s\n' "$root_real3" >"$CASE_DIR/.audit/frontend-coverage3/$OUTPUT_MARKER_NAME"
  printf 'not-a-real-path
' >"$CASE_DIR/.audit/frontend-coverage3/projects/$OUTPUT_MARKER_NAME"
  if prepare_frontend_coverage; then
    echo "  FAIL: projects/ with wrong marker should be refused" >&2
    return 1
  fi

  # projects/ with marker symlink: refused.
  new_case frontend_prepare_projects_marker_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage4"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage4/projects" "$CASE_DIR/victim-proj"
  local root_real4
  root_real4=$(cd -- "$CASE_DIR/.audit/frontend-coverage4" && pwd -P) || return 1
  printf '%s\n' "$root_real4" >"$CASE_DIR/.audit/frontend-coverage4/$OUTPUT_MARKER_NAME"
  printf 'keep
' >"$CASE_DIR/victim-proj/keep.txt"
  if require_file_symlink "$CASE_DIR/victim-proj/keep.txt" "$CASE_DIR/.audit/frontend-coverage4/projects/$OUTPUT_MARKER_NAME"; then
    if prepare_frontend_coverage; then
      echo "  FAIL: projects/ with marker symlink should be refused" >&2
      return 1
    fi
    [ -f "$CASE_DIR/victim-proj/keep.txt" ] || {
      echo "  FAIL: symlink target modified" >&2
      return 1
    }
  else
    echo "  NOTE: symlinks unavailable, skipping marker symlink scenario" >&2
  fi

  # projects/ with unknown file entry: file is preserved, run succeeds.
  new_case frontend_prepare_projects_unknown_file
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage5"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage5/projects"
  local root_real5 proj_real5
  root_real5=$(cd -- "$CASE_DIR/.audit/frontend-coverage5" && pwd -P) || return 1
  proj_real5=$(cd -- "$CASE_DIR/.audit/frontend-coverage5/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real5" >"$CASE_DIR/.audit/frontend-coverage5/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real5" >"$CASE_DIR/.audit/frontend-coverage5/projects/$OUTPUT_MARKER_NAME"
  printf 'unknown
' >"$CASE_DIR/.audit/frontend-coverage5/projects/random-file.txt"
  if ! prepare_frontend_coverage; then
    echo "  FAIL: projects/ with unknown file should be accepted (file preserved)" >&2
    return 1
  fi
  [ -f "$CASE_DIR/.audit/frontend-coverage5/projects/random-file.txt" ] || {
    echo "  FAIL: unknown file in projects/ was deleted" >&2
    return 1
  }

  # Repeat run: accepted.
  new_case frontend_prepare_projects_repeat
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage6"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage6/projects"
  local root_real6 proj_real6
  root_real6=$(cd -- "$CASE_DIR/.audit/frontend-coverage6" && pwd -P) || return 1
  proj_real6=$(cd -- "$CASE_DIR/.audit/frontend-coverage6/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real6" >"$CASE_DIR/.audit/frontend-coverage6/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real6" >"$CASE_DIR/.audit/frontend-coverage6/projects/$OUTPUT_MARKER_NAME"
  if ! prepare_frontend_coverage; then
    echo "  FAIL: first prepare_frontend_coverage run should succeed" >&2
    return 1
  fi
  if ! prepare_frontend_coverage; then
    echo "  FAIL: repeated prepare_frontend_coverage run should succeed" >&2
    return 1
  fi
}

# Tests clear_frontend_coverage_output(): stale coverage report with a valid
# ownership marker and valid artifacts (index.html + coverage-summary.json) is
# deleted. A report without a marker is never treated as CI-owned, even when
# it contains only familiar report files: it is refused and preserved.
test_frontend_clear_coverage_output_stale_report() {
  local func="$TMP_ROOT/frontend-clear-func.sh"
  sed -n '/^clear_frontend_coverage_output() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  # Stale report WITH valid marker: deleted.
  new_case frontend_clear_stale_with_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real
  cov_real=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: stale coverage with valid marker should be deleted" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: stale coverage directory was not removed" >&2
    return 1
  fi

  # Stale report WITHOUT marker but with valid artifacts: refused and
  # preserved. Familiar file names alone do not prove CI ownership.
  new_case frontend_clear_stale_without_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: stale coverage without marker should be refused" >&2
    return 1
  fi
  if ! [ -f "$CASE_DIR/coverage/index.html" ] ||
    ! [ -f "$CASE_DIR/coverage/coverage-summary.json" ]; then
    echo "  FAIL: unmarked stale coverage files were deleted" >&2
    return 1
  fi

  # Partial stale report (only index.html, no JSON) without marker: refused.
  new_case frontend_clear_partial_stale_no_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: partial stale report without marker should be refused" >&2
    return 1
  fi
  if [ ! -f "$CASE_DIR/coverage/index.html" ]; then
    echo "  FAIL: partial report was deleted" >&2
    return 1
  fi
}

# Tests prepare_frontend_coverage(): child project-* directory with user data
# is preserved, not deleted just by name matching.
test_frontend_prepare_projects_child_ownership() {
  # Extract prepare_frontend_coverage (lib.sh is already sourced globally).
  local func="$TMP_ROOT/frontend-prepare-func.sh"
  sed -n '/^prepare_frontend_coverage() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  # Child project-* directory with CI-owned marker + user data: refused and
  # preserved in full because the directory contains unknown content, even
  # though it carries a valid ownership marker.
  new_case frontend_prepare_child_user_data
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage/projects/project-01"
  local root_real proj_real child_real
  root_real=$(cd -- "$CASE_DIR/.audit/frontend-coverage" && pwd -P) || return 1
  proj_real=$(cd -- "$CASE_DIR/.audit/frontend-coverage/projects" && pwd -P) || return 1
  child_real=$(cd -- "$CASE_DIR/.audit/frontend-coverage/projects/project-01" && pwd -P) || return 1
  printf '%s\n' "$root_real" >"$CASE_DIR/.audit/frontend-coverage/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real" >"$CASE_DIR/.audit/frontend-coverage/projects/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$child_real" >"$CASE_DIR/.audit/frontend-coverage/projects/project-01/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$CASE_DIR/.audit/frontend-coverage/projects/project-01/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/.audit/frontend-coverage/projects/project-01/coverage-summary.json"
  printf 'user data
' >"$CASE_DIR/.audit/frontend-coverage/projects/project-01/user-data.txt"
  if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-user-data.err"; then
    echo "  FAIL: prepare_frontend_coverage should refuse project with user data" >&2
    return 1
  fi
  assert_file_contains "child user-data refusal diagnostic" \
    "$CASE_DIR/prepare-child-user-data.err" \
    "refusing to clean CI-owned project directory with unknown or unsafe content" || return 1
  [ -f "$CASE_DIR/.audit/frontend-coverage/projects/project-01/user-data.txt" ] || {
    echo "  FAIL: user-data.txt inside project-01 was deleted" >&2
    return 1
  }
  [ -f "$CASE_DIR/.audit/frontend-coverage/projects/project-01/index.html" ] || {
    echo "  FAIL: index.html inside project-01 was deleted" >&2
    return 1
  }

  # Scenario D: a marked project-* directory with a user HTML file that is
  # not in a confirmed CI report manifest must be refused in full. The .html
  # extension alone does not prove this file was generated by Vitest.
  new_case frontend_prepare_child_marked_user_html
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage-user-html"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03"
  local root_real_user proj_real_user child_real_user
  root_real_user=$(cd -- "$CASE_DIR/.audit/frontend-coverage-user-html" && pwd -P) || return 1
  proj_real_user=$(cd -- "$CASE_DIR/.audit/frontend-coverage-user-html/projects" && pwd -P) || return 1
  child_real_user=$(cd -- "$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03" && pwd -P) || return 1
  printf '%s\n' "$root_real_user" >"$CASE_DIR/.audit/frontend-coverage-user-html/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real_user" >"$CASE_DIR/.audit/frontend-coverage-user-html/projects/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$child_real_user" >"$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/coverage-summary.json"
  printf 'my notes
' >"$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/my-notes.html"
  if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-user-html.err"; then
    echo "  FAIL: marked project with user HTML must be refused" >&2
    return 1
  fi
  assert_file_contains "marked user HTML refusal diagnostic" \
    "$CASE_DIR/prepare-child-user-html.err" \
    "refusing to clean CI-owned project directory with unknown or unsafe content" || return 1
  if ! [ -f "$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/index.html" ] ||
    ! [ -f "$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/coverage-summary.json" ] ||
    ! [ -f "$CASE_DIR/.audit/frontend-coverage-user-html/projects/project-03/my-notes.html" ]; then
    echo "  FAIL: marked project files were deleted when user HTML was present" >&2
    return 1
  fi

  # A CI-created artifact with a valid manifest plus a newly added user HTML
  # file is refused: the manifest detects files that are not part of the
  # recorded report, even when they have the .html extension.
  new_case frontend_prepare_child_manifest_new_file
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage-manifest"
  git init -q "$CASE_DIR"
  local manifest_project="$CASE_DIR/.audit/frontend-coverage-manifest/projects/project-06"
  mkdir -p "$manifest_project"
  local root_real_manifest proj_real_manifest child_real_manifest
  root_real_manifest=$(cd -- "$CASE_DIR/.audit/frontend-coverage-manifest" && pwd -P) || return 1
  proj_real_manifest=$(cd -- "$CASE_DIR/.audit/frontend-coverage-manifest/projects" && pwd -P) || return 1
  child_real_manifest=$(cd -- "$manifest_project" && pwd -P) || return 1
  printf '%s\n' "$root_real_manifest" >"$CASE_DIR/.audit/frontend-coverage-manifest/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real_manifest" >"$CASE_DIR/.audit/frontend-coverage-manifest/projects/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$child_real_manifest" >"$manifest_project/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$manifest_project/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$manifest_project/coverage-summary.json"
  if ! write_coverage_manifest "$manifest_project"; then
    echo "  FAIL: cannot create report manifest fixture" >&2
    return 1
  fi
  printf 'my notes
' >"$manifest_project/my-notes.html"
  if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-manifest.err"; then
    echo "  FAIL: new user file not listed in the manifest must block cleanup" >&2
    return 1
  fi
  assert_file_contains "manifest unknown file refusal diagnostic" \
    "$CASE_DIR/prepare-child-manifest.err" \
    "refusing to clean CI-owned project directory with unknown or unsafe content" || return 1
  if ! [ -f "$manifest_project/index.html" ] ||
    ! [ -f "$manifest_project/coverage-summary.json" ] ||
    ! [ -f "$manifest_project/my-notes.html" ] ||
    ! [ -f "$manifest_project/.smartcookbook-ci-manifest" ] ||
    ! [ -f "$manifest_project/$OUTPUT_MARKER_NAME" ]; then
    echo "  FAIL: manifest-owned project was modified although cleanup was refused" >&2
    return 1
  fi

  # Scenario A: an unmarked project-* directory with familiar report files plus
  # a user HTML file is refused and every file is preserved.
  new_case frontend_prepare_child_unmarked_user_html
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage2"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage2/projects/project-01"
  local root_real2 proj_real2
  root_real2=$(cd -- "$CASE_DIR/.audit/frontend-coverage2" && pwd -P) || return 1
  proj_real2=$(cd -- "$CASE_DIR/.audit/frontend-coverage2/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real2" >"$CASE_DIR/.audit/frontend-coverage2/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real2" >"$CASE_DIR/.audit/frontend-coverage2/projects/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/coverage-summary.json"
  printf 'my notes
' >"$CASE_DIR/.audit/frontend-coverage2/projects/project-01/my-notes.html"
  if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-unmarked-user-html.err"; then
    echo "  FAIL: unmarked project with user HTML should be refused" >&2
    return 1
  fi
  assert_file_contains "unmarked user HTML refusal diagnostic" \
    "$CASE_DIR/prepare-child-unmarked-user-html.err" \
    "without a valid CI ownership marker" || return 1
  if ! [ -f "$CASE_DIR/.audit/frontend-coverage2/projects/project-01/index.html" ] ||
    ! [ -f "$CASE_DIR/.audit/frontend-coverage2/projects/project-01/coverage-summary.json" ] ||
    ! [ -f "$CASE_DIR/.audit/frontend-coverage2/projects/project-01/my-notes.html" ]; then
    echo "  FAIL: unmarked project files were deleted" >&2
    return 1
  fi

  # Scenario B: an unmarked project-* directory with only the usual report
  # files (index.html + coverage-summary.json) is still refused: ownership is
  # not proven by familiar filenames.
  new_case frontend_prepare_child_unmarked_known_artifacts
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage-known"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage-known/projects/project-02"
  local root_real_known proj_real_known
  root_real_known=$(cd -- "$CASE_DIR/.audit/frontend-coverage-known" && pwd -P) || return 1
  proj_real_known=$(cd -- "$CASE_DIR/.audit/frontend-coverage-known/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real_known" >"$CASE_DIR/.audit/frontend-coverage-known/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real_known" >"$CASE_DIR/.audit/frontend-coverage-known/projects/$OUTPUT_MARKER_NAME"
  printf '<html></html>
' >"$CASE_DIR/.audit/frontend-coverage-known/projects/project-02/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/.audit/frontend-coverage-known/projects/project-02/coverage-summary.json"
  if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-known.err"; then
    echo "  FAIL: unmarked project with familiar report files should be refused" >&2
    return 1
  fi
  if ! [ -f "$CASE_DIR/.audit/frontend-coverage-known/projects/project-02/index.html" ] ||
    ! [ -f "$CASE_DIR/.audit/frontend-coverage-known/projects/project-02/coverage-summary.json" ]; then
    echo "  FAIL: unmarked project with familiar report files was deleted" >&2
    return 1
  fi

  # A dangling symlink project-* entry blocks cleanup before anything is
  # deleted (and is left in place).
  new_case frontend_prepare_child_dangling_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage-dangling"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage-dangling/projects"
  local root_real_dangling proj_real_dangling
  root_real_dangling=$(cd -- "$CASE_DIR/.audit/frontend-coverage-dangling" && pwd -P) || return 1
  proj_real_dangling=$(cd -- "$CASE_DIR/.audit/frontend-coverage-dangling/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real_dangling" >"$CASE_DIR/.audit/frontend-coverage-dangling/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real_dangling" >"$CASE_DIR/.audit/frontend-coverage-dangling/projects/$OUTPUT_MARKER_NAME"
  if require_dangling_symlink "$CASE_DIR/.audit/frontend-coverage-dangling/projects/project-04"; then
    if prepare_frontend_coverage 2>"$CASE_DIR/prepare-child-dangling.err"; then
      echo "  FAIL: dangling project symlink should be refused" >&2
      return 1
    fi
    assert_file_contains "dangling project diagnostic" \
      "$CASE_DIR/prepare-child-dangling.err" "symbolic link" || return 1
    [ -L "$CASE_DIR/.audit/frontend-coverage-dangling/projects/project-04" ] || {
      echo "  FAIL: dangling project symlink was removed" >&2
      return 1
    }
  fi

  # Child project-* directory that is a symlink: refused.
  new_case frontend_prepare_child_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage3"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage3/projects" "$CASE_DIR/victim-child"
  printf 'keep
' >"$CASE_DIR/victim-child/keep.txt"
  local root_real3 proj_real3
  root_real3=$(cd -- "$CASE_DIR/.audit/frontend-coverage3" && pwd -P) || return 1
  proj_real3=$(cd -- "$CASE_DIR/.audit/frontend-coverage3/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real3" >"$CASE_DIR/.audit/frontend-coverage3/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real3" >"$CASE_DIR/.audit/frontend-coverage3/projects/$OUTPUT_MARKER_NAME"
  if require_dir_symlink "$CASE_DIR/victim-child" "$CASE_DIR/.audit/frontend-coverage3/projects/project-03"; then
    if prepare_frontend_coverage; then
      echo "  FAIL: projects/ with project-* symlink should be refused" >&2
      return 1
    fi
    [ -f "$CASE_DIR/victim-child/keep.txt" ] || {
      echo "  FAIL: symlink target modified" >&2
      return 1
    }
  else
    echo "  NOTE: symlinks unavailable, skipping child symlink scenario" >&2
  fi

  # Repeat run: accepted.
  new_case frontend_prepare_child_repeat
  export AUDIT_REPO_ROOT="$CASE_DIR"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage4"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage4/projects"
  local root_real4 proj_real4
  root_real4=$(cd -- "$CASE_DIR/.audit/frontend-coverage4" && pwd -P) || return 1
  proj_real4=$(cd -- "$CASE_DIR/.audit/frontend-coverage4/projects" && pwd -P) || return 1
  printf '%s\n' "$root_real4" >"$CASE_DIR/.audit/frontend-coverage4/$OUTPUT_MARKER_NAME"
  printf '%s\n' "$proj_real4" >"$CASE_DIR/.audit/frontend-coverage4/projects/$OUTPUT_MARKER_NAME"
  if ! prepare_frontend_coverage; then
    echo "  FAIL: first prepare_frontend_coverage run should succeed" >&2
    return 1
  fi
  if ! prepare_frontend_coverage; then
    echo "  FAIL: repeated prepare_frontend_coverage run should succeed" >&2
    return 1
  fi
}

# Tests collect_frontend_coverage(): the artifact directory receives its own
# hidden ownership marker and manifest for safe repeat runs, while the
# published HTML report payload contains only report files (service files are
# hidden and excluded by include-hidden-files: false).
test_frontend_collect_coverage_excludes_marker() {
  # Extract collect_frontend_coverage and its helpers.
  local func="$TMP_ROOT/frontend-collect-func.sh"
  sed -n '/^collect_frontend_coverage() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  sed -n '/^frontend_coverage_metrics() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  sed -n '/^frontend_artifact_failed() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >>"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  new_case frontend_collect_no_marker
  export AUDIT_FRONTEND_COVERAGE_DIR="$CASE_DIR/.audit/frontend-coverage"
  export AUDIT_LOG_DIR="$CASE_DIR/.audit/logs"
  mkdir -p "$CASE_DIR/.audit/frontend-coverage/projects"
  mkdir -p "$CASE_DIR/source/coverage/src"
  printf '<html></html>
' >"$CASE_DIR/source/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/source/coverage/coverage-summary.json"
  printf '<html></html>
' >"$CASE_DIR/source/coverage/src/foo.html"
  local source_real
  source_real=$(cd -- "$CASE_DIR/source/coverage" && pwd -P) || return 1
  printf '%s\n' "$source_real" >"$CASE_DIR/source/coverage/$OUTPUT_MARKER_NAME"

  export PROJECT_INDEX=1
  export LABEL_SUFFIX=""
  export SECTION="Frontend"
  export FRONTEND_COVERAGE_READY=1
  # shellcheck disable=SC2153
  AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"

  if ! collect_frontend_coverage "$CASE_DIR/source"; then
    echo "  FAIL: collect_frontend_coverage should succeed" >&2
    return 1
  fi
  local project_dir="$CASE_DIR/.audit/frontend-coverage/projects/project-01"
  [ -s "$project_dir/index.html" ] || {
    echo "  FAIL: index.html not in published artifact" >&2
    return 1
  }
  [ -s "$project_dir/coverage-summary.json" ] || {
    echo "  FAIL: coverage-summary.json not in published artifact" >&2
    return 1
  }
  [ -s "$project_dir/src/foo.html" ] || {
    echo "  FAIL: nested HTML report page not in artifact" >&2
    return 1
  }
  [ -f "$project_dir/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: artifact directory has no ownership marker for repeat runs" >&2
    return 1
  }
  audit_dir_is_owned "$project_dir" || {
    echo "  FAIL: artifact ownership marker is not valid" >&2
    return 1
  }
  [ -f "$project_dir/.smartcookbook-ci-manifest" ] || {
    echo "  FAIL: artifact directory has no report manifest" >&2
    return 1
  }
  # The marker and manifest are hidden and excluded by the workflow setting;
  # report content must not reference the service marker.
  if grep -qF -- "$OUTPUT_MARKER_NAME" "$project_dir/index.html" ||
    grep -qF -- ".smartcookbook-ci-manifest" "$project_dir/index.html"; then
    echo "  FAIL: service file names leaked into report content" >&2
    return 1
  fi
  if ! grep -qF 'include-hidden-files: false' "$REPO_ROOT/.github/workflows/ci.yml"; then
    echo "  FAIL: workflow does not exclude hidden service files from artifacts" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/source/coverage" ]; then
    echo "  FAIL: generated coverage directory was not removed after collection" >&2
    return 1
  fi
}

# Tests end-to-end that coverage reports are preserved after the actual
# frontend.sh process exits (before GitHub Actions upload), that repeat runs
# clean old CI-owned artifacts via their marker/manifest, and that user files
# in the service directory are preserved. Also covers two Frontend projects.
test_frontend_reports_preserved_after_main() {
  new_case frontend_reports_preserved_single
  printf '{"name":"app","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/package.json"
  printf '{}\n' >"$CASE_DIR/package-lock.json"
  run_frontend
  assert_eq "single project coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  local project_dir="$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01"
  [ -s "$project_dir/index.html" ] || {
    echo "  FAIL: index.html report missing after frontend.sh completed" >&2
    return 1
  }
  [ -s "$project_dir/coverage-summary.json" ] || {
    echo "  FAIL: coverage-summary.json missing after frontend.sh completed" >&2
    return 1
  }
  [ -s "$project_dir/src/foo.html" ] || {
    echo "  FAIL: additional HTML report file missing after frontend.sh completed" >&2
    return 1
  }
  [ -f "$project_dir/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: collected artifact lacks its ownership marker" >&2
    return 1
  }
  audit_dir_is_owned "$project_dir" || {
    echo "  FAIL: collected artifact marker is invalid" >&2
    return 1
  }
  [ -f "$project_dir/.smartcookbook-ci-manifest" ] || {
    echo "  FAIL: collected artifact lacks its report manifest" >&2
    return 1
  }
  assert_file_contains "single project report content" "$project_dir/coverage-summary.json" \
    '"pct": 80' || return 1
  # The report directory is still present on disk for the next upload step.
  [ -d "$AUDIT_FRONTEND_COVERAGE_DIR/projects" ] || {
    echo "  FAIL: projects directory was removed before artifact upload" >&2
    return 1
  }

  # Add user data at the top level of projects/ and change metrics for the
  # second run. The old CI-owned project-01 must be removed and recreated, the
  # user file must survive, and a fresh report must be produced.
  printf 'user note\n' >"$AUDIT_FRONTEND_COVERAGE_DIR/projects/user-note.txt"
  cat >"$CASE_DIR/.fake-coverage.env" <<'EOF'
export FAKE_COVERAGE_LINES_TOTAL="20"
export FAKE_COVERAGE_LINES_COVERED="19"
export FAKE_COVERAGE_LINES_PCT="95"
EOF
  run_frontend
  assert_eq "repeat coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage" "Passed" || return 1
  assert_file_contains "repeat project report content" "$project_dir/coverage-summary.json" \
    '"pct": 95' || return 1
  [ -f "$AUDIT_FRONTEND_COVERAGE_DIR/projects/user-note.txt" ] || {
    echo "  FAIL: user file in projects/ was deleted by a repeat run" >&2
    return 1
  }
  audit_dir_is_owned "$project_dir" || {
    echo "  FAIL: recreated artifact marker is invalid" >&2
    return 1
  }

  new_case frontend_reports_preserved_multi
  mkdir -p "$CASE_DIR/api" "$CASE_DIR/web"
  printf '{"name":"api","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/api/package.json"
  printf '{}\n' >"$CASE_DIR/api/package-lock.json"
  printf '{"name":"web","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/web/package.json"
  printf '{}\n' >"$CASE_DIR/web/package-lock.json"
  run_frontend
  assert_eq "multi project coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage (api)" "Passed" || return 1
  assert_result "Frontend" "Coverage (web)" "Passed" || return 1
  local project_one="$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01"
  local project_two="$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-02"
  [ -s "$project_one/index.html" ] && [ -s "$project_one/coverage-summary.json" ] || {
    echo "  FAIL: first project report missing after frontend.sh completed" >&2
    return 1
  }
  [ -s "$project_two/index.html" ] && [ -s "$project_two/coverage-summary.json" ] || {
    echo "  FAIL: second project report missing after frontend.sh completed" >&2
    return 1
  }
  audit_dir_is_owned "$project_one" && audit_dir_is_owned "$project_two" || {
    echo "  FAIL: multi-project artifacts lack valid ownership markers" >&2
    return 1
  }
  [ -f "$project_one/.smartcookbook-ci-manifest" ] &&
    [ -f "$project_two/.smartcookbook-ci-manifest" ] || {
    echo "  FAIL: multi-project artifacts lack report manifests" >&2
    return 1
  }
}

# Tests audit_mark_output_dir() directly: normal marker creation, idempotent
# reuse, unsafe marker contents/types, symbolic links including dangling ones,
# and failures to create the marker.
test_audit_mark_output_dir() {
  # A new directory receives a regular marker with its canonical path.
  new_case audit_mark_create
  local dir="$CASE_DIR/owned" real marker
  mkdir -p "$dir"
  if ! audit_mark_output_dir "$dir"; then
    echo "  FAIL: audit_mark_output_dir should create a marker for a new directory" >&2
    return 1
  fi
  marker="$dir/$OUTPUT_MARKER_NAME"
  real=$(cd -- "$dir" && pwd -P) || return 1
  [ -f "$marker" ] && [ ! -L "$marker" ] || {
    echo "  FAIL: ownership marker was not created as a regular file" >&2
    return 1
  }
  assert_file_contains "created marker content" "$marker" "$real" || return 1
  if ! audit_mark_output_dir "$dir"; then
    echo "  FAIL: existing correct marker should be accepted idempotently" >&2
    return 1
  fi
  assert_file_contains "marker content stable after repeat" "$marker" "$real" || return 1

  # An existing marker with different content is never overwritten.
  new_case audit_mark_wrong_content
  dir="$CASE_DIR/owned"
  mkdir -p "$dir"
  printf 'different-path\n' >"$dir/$OUTPUT_MARKER_NAME"
  if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
    echo "  FAIL: marker with wrong content should be rejected" >&2
    return 1
  fi
  assert_file_contains "wrong marker content preserved" "$dir/$OUTPUT_MARKER_NAME" \
    "different-path" || return 1
  assert_file_contains "wrong marker diagnostic" "$CASE_DIR/mark.err" \
    "different directory" || return 1

  # A directory with the marker name is rejected and left untouched.
  new_case audit_mark_is_directory
  dir="$CASE_DIR/owned"
  mkdir -p "$dir/$OUTPUT_MARKER_NAME"
  printf 'keep\n' >"$dir/$OUTPUT_MARKER_NAME/keep.txt"
  if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
    echo "  FAIL: marker-as-directory should be rejected" >&2
    return 1
  fi
  [ -f "$dir/$OUTPUT_MARKER_NAME/keep.txt" ] || {
    echo "  FAIL: marker-as-directory content was removed" >&2
    return 1
  }

  # A regular symbolic link marker is rejected even when its target contains
  # the expected canonical path; the target is never modified. On Windows file
  # symlinks may be unavailable, so a directory junction is used as fallback.
  new_case audit_mark_symlink
  dir="$CASE_DIR/owned"
  mkdir -p "$dir" "$CASE_DIR/victim"
  real=$(cd -- "$dir" && pwd -P) || return 1
  printf '%s\n' "$real" >"$CASE_DIR/victim/target.txt"
  local marker_link_ready=0
  if make_file_symlink "$CASE_DIR/victim/target.txt" "$dir/$OUTPUT_MARKER_NAME"; then
    marker_link_ready=1
    if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
      echo "  FAIL: symbolic link marker should be rejected" >&2
      return 1
    fi
    [ -L "$dir/$OUTPUT_MARKER_NAME" ] || {
      echo "  FAIL: symbolic link marker was replaced" >&2
      return 1
    }
    assert_file_contains "symlink marker diagnostic" "$CASE_DIR/mark.err" \
      "symbolic link" || return 1
    assert_file_contains "symlink marker target preserved" \
      "$CASE_DIR/victim/target.txt" "$real" || return 1
  elif make_dir_symlink "$CASE_DIR/victim" "$dir/$OUTPUT_MARKER_NAME"; then
    marker_link_ready=1
    if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
      echo "  FAIL: directory link marker should be rejected" >&2
      return 1
    fi
    [ -L "$dir/$OUTPUT_MARKER_NAME" ] || {
      echo "  FAIL: directory link marker was replaced" >&2
      return 1
    }
    assert_file_contains "directory link marker diagnostic" "$CASE_DIR/mark.err" \
      "symbolic link" || return 1
    assert_file_contains "directory link marker target preserved" \
      "$CASE_DIR/victim/target.txt" "$real" || return 1
  fi
  if [ "$marker_link_ready" -ne 1 ]; then
    echo "  NOTE: symbolic links are unavailable on this platform; skipping marker symlink scenario" >&2
  fi

  # A dangling symbolic link marker must be rejected without creating the
  # external target file or modifying the link itself. On Windows, where file
  # symlinks may require privileges, a dangling directory junction is used.
  new_case audit_mark_dangling_symlink
  dir="$CASE_DIR/owned"
  mkdir -p "$dir"
  local external="$CASE_DIR/outside-target.txt"
  local marker_path="$dir/$OUTPUT_MARKER_NAME"
  if make_file_symlink "$external" "$marker_path"; then
    if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
      echo "  FAIL: dangling symbolic link marker should be rejected" >&2
      return 1
    fi
    [ -L "$marker_path" ] || {
      echo "  FAIL: dangling marker symbolic link was removed or replaced" >&2
      return 1
    }
    if [ -e "$external" ]; then
      echo "  FAIL: audit_mark_output_dir created a file through a dangling symlink" >&2
      return 1
    fi
    assert_file_contains "dangling marker diagnostic" "$CASE_DIR/mark.err" \
      "symbolic link" || return 1
  elif make_dangling_symlink "$marker_path"; then
    if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
      echo "  FAIL: dangling directory link marker should be rejected" >&2
      return 1
    fi
    [ -L "$marker_path" ] && [ ! -e "$marker_path" ] || {
      echo "  FAIL: dangling marker link was removed, replaced, or followed" >&2
      return 1
    }
    assert_file_contains "dangling marker diagnostic" "$CASE_DIR/mark.err" \
      "symbolic link" || return 1
    echo "  NOTE: file symbolic links are unavailable on this platform; verified dangling directory link instead" >&2
  else
    echo "  NOTE: dangling symbolic links are unavailable on this platform; skipping marker dangling scenario" >&2
  fi

  # Missing directory and unwritable directory failures return non-zero.
  new_case audit_mark_missing_dir
  if audit_mark_output_dir "$CASE_DIR/missing-dir" 2>"$CASE_DIR/mark.err"; then
    echo "  FAIL: marker creation in a missing directory should fail" >&2
    return 1
  fi

  new_case audit_mark_unwritable_dir
  dir="$CASE_DIR/readonly"
  mkdir -p "$dir"
  chmod a-w -- "$dir" 2>/dev/null || true
  if audit_mark_output_dir "$dir" 2>"$CASE_DIR/mark.err"; then
    chmod u+w -- "$dir" 2>/dev/null || true
    echo "  NOTE: directory permissions do not prevent marker creation on this platform; skipping write failure scenario" >&2
  else
    chmod u+w -- "$dir" 2>/dev/null || true
    if [ -e "$dir/$OUTPUT_MARKER_NAME" ]; then
      echo "  FAIL: marker was created in an unwritable directory" >&2
      return 1
    fi
  fi
}

# Tests audit_cleanup_owned_dir(): dangling symlink in directory must prevent cleanup.
test_audit_cleanup_dangling_symlink() {
  local func="$TMP_ROOT/audit-cleanup-func.sh"
  sed -n '/^audit_cleanup_owned_dir() {/,/^}/p' \
    "$SCRIPTS_DIR/lib.sh" >"$func"
  # shellcheck disable=SC1090
  . "$func"

  new_case audit_cleanup_dangling
  local cleanup_dir="$CASE_DIR/cleanup-dir"
  mkdir -p "$cleanup_dir"
  local dir_real
  dir_real=$(cd -- "$cleanup_dir" && pwd -P) || return 1
  printf '%s\n' "$dir_real" >"$cleanup_dir/$OUTPUT_MARKER_NAME"
  # Create a dangling symlink inside the directory.
  require_dangling_symlink "$cleanup_dir/dangling-link" || return 1
  if audit_cleanup_owned_dir "$cleanup_dir" 2>"$CASE_DIR/cleanup.err"; then
    echo "  FAIL: cleanup with dangling symlink should be refused" >&2
    return 1
  fi
  assert_file_contains "dangling symlink refusal diagnostic" "$CASE_DIR/cleanup.err" \
    "dangling symlink" || return 1
  [ -d "$cleanup_dir" ] || {
    echo "  FAIL: cleanup directory was removed despite dangling symlink" >&2
    return 1
  }
  [ -f "$cleanup_dir/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: marker was removed despite dangling symlink" >&2
    return 1
  }
  [ -L "$cleanup_dir/dangling-link" ] || {
    echo "  FAIL: dangling symlink was removed" >&2
    return 1
  }
}

# Tests clear_frontend_coverage_output with ownership marker requirements:
# a foreign coverage/ with report files but no marker is never deleted;
# a valid marker allows deletion; wrong/symlink/directory markers are refused.
test_frontend_clear_coverage_output_marker() {
  # Extract clear_frontend_coverage_output and its helper coverage_dir_is_generated_only,
  # without running frontend.sh main().
  local func="$TMP_ROOT/frontend-clear-func.sh"
  sed -n '/^clear_frontend_coverage_output() {/,/^}/p' \
    "$SCRIPTS_DIR/frontend.sh" >"$func"
  extract_frontend_report_helpers "$func"
  # shellcheck disable=SC1090
  . "$func"

  # Foreign coverage/ with index.html, coverage-summary.json AND a user file,
  # but NO ownership marker: all three files must be preserved.
  new_case frontend_clear_foreign_three_files
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  printf 'user data
' >"$CASE_DIR/coverage/user-file.txt"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: foreign coverage/ without marker should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/index.html" ] || {
    echo "  FAIL: index.html was deleted" >&2
    return 1
  }
  [ -f "$CASE_DIR/coverage/coverage-summary.json" ] || {
    echo "  FAIL: coverage-summary.json was deleted" >&2
    return 1
  }
  [ -f "$CASE_DIR/coverage/user-file.txt" ] || {
    echo "  FAIL: user file was deleted" >&2
    return 1
  }

  # Same foreign coverage/ with a valid ownership marker: deletion succeeds.
  new_case frontend_clear_foreign_with_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real
  cov_real=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with valid marker should be deleted" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: coverage/ with valid marker was not removed" >&2
    return 1
  fi

  # Marker with wrong content: deletion refused, files preserved.
  new_case frontend_clear_wrong_marker
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  printf 'not-a-real-path
' >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with wrong marker content should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/coverage/index.html" ] || {
    echo "  FAIL: index.html was deleted with wrong marker" >&2
    return 1
  }

  # Marker that is a symlink: deletion refused.
  new_case frontend_clear_marker_symlink
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage" "$CASE_DIR/victim"
  printf 'keep
' >"$CASE_DIR/victim/keep.txt"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  require_dir_symlink "$CASE_DIR/victim" "$CASE_DIR/coverage/$OUTPUT_MARKER_NAME" || return 1
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with symlink marker should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: symlink target modified" >&2
    return 1
  }

  # Marker that is a directory: deletion refused.
  new_case frontend_clear_marker_dir
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage/$OUTPUT_MARKER_NAME" "$CASE_DIR/victim-dir"
  printf 'keep
' >"$CASE_DIR/victim-dir/keep.txt"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  if clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: coverage/ with directory marker should be refused" >&2
    return 1
  fi
  [ -f "$CASE_DIR/victim-dir/keep.txt" ] || {
    echo "  FAIL: marker-as-directory content modified" >&2
    return 1
  }

  # Repeated run on already-removed directory is accepted.
  new_case frontend_clear_marker_repeat
  export AUDIT_REPO_ROOT="$CASE_DIR"
  git init -q "$CASE_DIR"
  mkdir -p "$CASE_DIR/coverage"
  printf '<html></html>
' >"$CASE_DIR/coverage/index.html"
  printf '{"total":{"lines":{"covered":1,"total":2,"pct":50}}}
' >"$CASE_DIR/coverage/coverage-summary.json"
  local cov_real2
  cov_real2=$(cd -- "$CASE_DIR/coverage" && pwd -P) || return 1
  printf '%s\n' "$cov_real2" >"$CASE_DIR/coverage/$OUTPUT_MARKER_NAME"
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: first clear with marker should succeed" >&2
    return 1
  fi
  if [ -e "$CASE_DIR/coverage" ]; then
    echo "  FAIL: coverage/ was not removed" >&2
    return 1
  fi
  if ! clear_frontend_coverage_output "$CASE_DIR"; then
    echo "  FAIL: repeated clear on missing directory should be accepted" >&2
    return 1
  fi
}

# Tests path_has_symlink_component with relative paths and special characters.
test_path_has_symlink_component_special() {
  local symlink_dir="$TMP_ROOT/symlink-special"
  rm -rf -- "$symlink_dir"
  mkdir -p "$symlink_dir/target"
  mkdir -p "$symlink_dir/'dir with space'"
  mkdir -p "$symlink_dir/'dir*with*glob'"
  mkdir -p "$symlink_dir/'dir?with?q'"
  printf 'keep
' >"$symlink_dir/target/keep.txt"

  # Helper: assert path_has_symlink_component reports the given symlink.
  expect_symlink() {
    local case_name=$1 input_path=$2 expected_prefix=$3
    local actual
    actual=$(cd -- "$TMP_ROOT" && path_has_symlink_component "$input_path" 2>/dev/null) || true
    [ "$actual" = "$expected_prefix" ] || {
      echo "  FAIL: path_has_symlink_component($case_name) expected [$expected_prefix], got [$actual]" >&2
      return 1
    }
  }

  # Helper: assert path_has_symlink_component finds no symlink.
  expect_no_symlink() {
    local case_name=$1 input_path=$2
    local actual
    actual=$(cd -- "$TMP_ROOT" && path_has_symlink_component "$input_path" 2>/dev/null) || true
    [ -z "$actual" ] || {
      echo "  FAIL: path_has_symlink_component($case_name) expected no symlink, got [$actual]" >&2
      return 1
    }
  }

  # Absolute path with symlink in last component.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-last" || return 1
  expect_symlink "absolute-last" "$symlink_dir/link-last" "$symlink_dir/link-last"

  # Absolute path with symlink in parent component.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-parent" || return 1
  expect_symlink "absolute-parent" "$symlink_dir/link-parent/x" "$symlink_dir/link-parent"

  # Relative path with symlink component (converted to absolute internally).
  expect_symlink "relative-parent" "symlink-special/link-parent/x" "$symlink_dir/link-parent"

  # Path with spaces - no symlink expected.
  expect_no_symlink "space-path" "$symlink_dir/'dir with space'/file"

  # Path with glob characters - no symlink expected, no glob expansion.
  expect_no_symlink "glob-path" "$symlink_dir/'dir*with*glob'/file"
  expect_no_symlink "question-path" "$symlink_dir/'dir?with?q'/file"

  # Path with brackets - no symlink expected.
  expect_no_symlink "bracket-path" "$symlink_dir/'dir[with]brackets'/file"

  # Nested components: symlink deep in the path.
  mkdir -p "$symlink_dir/a/b"
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/a/b/link-deep" || return 1
  expect_symlink "nested-deep" "$symlink_dir/a/b/link-deep/x" "$symlink_dir/a/b/link-deep"

  # No symlink in a clean path.
  expect_no_symlink "clean-path" "$symlink_dir/a/b/file"
}

# Tests frontend service directory cleanup: when no project produces a report,
# the empty service directory (with ownership marker) is removed; when foreign
# files remain, they are preserved together with a valid marker.
test_frontend_service_dir_cleanup() {
  # No project produced a report: service directory removed entirely.
  new_case frontend_service_empty_cleanup
  local service_dir="$CASE_DIR/.audit/frontend-coverage"
  mkdir -p "$service_dir"
  local svc_real
  svc_real=$(cd -- "$service_dir" && pwd -P) || return 1
  printf '%s\n' "$svc_real" >"$service_dir/$OUTPUT_MARKER_NAME"
  # Simulate end-of-main cleanup for an empty service directory.
  rmdir -- "$service_dir/projects" 2>/dev/null || true
  audit_cleanup_owned_dir "$service_dir" >/dev/null 2>&1 || true
  if [ -e "$service_dir" ]; then
    echo "  FAIL: empty service directory with marker was not removed" >&2
    return 1
  fi

  # Foreign files in service directory: they are preserved with the marker.
  new_case frontend_service_foreign_files_kept
  local service_dir2="$CASE_DIR/.audit/frontend-coverage2"
  mkdir -p "$service_dir2"
  local svc_real2
  svc_real2=$(cd -- "$service_dir2" && pwd -P) || return 1
  printf '%s\n' "$svc_real2" >"$service_dir2/$OUTPUT_MARKER_NAME"
  printf 'foreign
' >"$service_dir2/foreign.txt"
  rmdir -- "$service_dir2/projects" 2>/dev/null || true
  audit_cleanup_owned_dir "$service_dir2" >/dev/null 2>&1 || true
  if [ -e "$service_dir2" ]; then
    echo "  NOTE: service directory not empty (foreign file + marker), rmdir did not remove it" >&2
  fi
  [ -f "$service_dir2/foreign.txt" ] || {
    echo "  FAIL: foreign file in service directory was removed" >&2
    return 1
  }
  [ -f "$service_dir2/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: marker was removed although foreign files remain" >&2
    return 1
  }

  # Wrong marker: cleanup refuses, directory and contents preserved.
  new_case frontend_service_wrong_marker
  local service_dir3="$CASE_DIR/.audit/frontend-coverage3"
  mkdir -p "$service_dir3"
  printf 'wrong-path
' >"$service_dir3/$OUTPUT_MARKER_NAME"
  printf 'keep
' >"$service_dir3/keep.txt"
  if audit_cleanup_owned_dir "$service_dir3"; then
    echo "  FAIL: cleanup with wrong marker should refuse" >&2
    return 1
  fi
  [ -f "$service_dir3/keep.txt" ] || {
    echo "  FAIL: directory content removed on wrong marker" >&2
    return 1
  }
  [ -f "$service_dir3/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: marker removed on wrong marker" >&2
    return 1
  }
}

test_frontend_coverage_multi_project_no_overwrite() {
  new_case frontend_cov_multi
  mkdir -p "$CASE_DIR/api" "$CASE_DIR/web"
  printf '{"name":"api","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/api/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_DIR/api/yarn.lock"
  cat >"$CASE_DIR/api/.fake-coverage.env" <<'EOF'
export FAKE_COVERAGE_LINES_TOTAL="10"
export FAKE_COVERAGE_LINES_COVERED="1"
export FAKE_COVERAGE_LINES_PCT="10"
export FAKE_OMIT_COVERAGE_BRANCHES="1"
EOF
  printf '{"name":"web","scripts":{"test:coverage":"vitest run --coverage"}}\n' >"$CASE_DIR/web/package.json"
  printf '{}\n' >"$CASE_DIR/web/package-lock.json"
  cat >"$CASE_DIR/web/.fake-coverage.env" <<'EOF'
export FAKE_COVERAGE_LINES_TOTAL="10"
export FAKE_COVERAGE_LINES_COVERED="9"
export FAKE_COVERAGE_LINES_PCT="90"
export FAKE_COVERAGE_BRANCHES_TOTAL="4"
export FAKE_COVERAGE_BRANCHES_COVERED="3"
export FAKE_COVERAGE_BRANCHES_PCT="75"
EOF

  run_detect
  assert_eq "multi project detect exit code" "0" "$RUN_RC" || return 1
  assert_output "frontend_roots" "api web" || return 1
  run_frontend
  assert_eq "multi project coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "test:coverage (api)" "Passed" || return 1
  assert_result "Frontend" "test:coverage (web)" "Passed" || return 1
  assert_result "Frontend" "Coverage (api)" "Passed" || return 1
  assert_result "Frontend" "Coverage (web)" "Passed" || return 1
  [ -s "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01/index.html" ] || {
    echo "  FAIL: first project coverage artifact missing" >&2
    return 1
  }
  [ -s "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-02/index.html" ] || {
    echo "  FAIL: second project coverage artifact missing" >&2
    return 1
  }
  assert_file_contains "first project report" \
    "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01/coverage-summary.json" '"pct": 10' || return 1
  assert_file_contains "second project report" \
    "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-02/coverage-summary.json" '"pct": 90' || return 1
  run_frontend_summary
  assert_file_contains "multi project summary api" "$CASE_DIR/summary.out" \
    "- **api** — lines 10.00% (1/10), branches n/a; artifact: frontend-coverage (projects/project-01/index.html)" || return 1
  assert_file_contains "multi project summary web" "$CASE_DIR/summary.out" \
    "- **web** — lines 90.00% (9/10), branches 75.00% (3/4); artifact: frontend-coverage (projects/project-02/index.html)" || return 1

  # A second run must not keep stale artifacts from the first run or overwrite
  # one project's report with another's.
  printf '{"name":"api","scripts":{"build":"vite build"}}\n' >"$CASE_DIR/api/package.json"
  : >"$FAKE_LOG"
  run_frontend
  assert_eq "multi project rerun exit code" "0" "$RUN_RC" || return 1
  assert_result "Frontend" "Coverage (api)" "Not Configured" || return 1
  assert_result "Frontend" "Coverage (web)" "Passed" || return 1
  if [ -e "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-01" ]; then
    echo "  FAIL: stale coverage artifact from an earlier run was kept" >&2
    return 1
  fi
  assert_file_contains "surviving project report after rerun" \
    "$AUDIT_FRONTEND_COVERAGE_DIR/projects/project-02/coverage-summary.json" '"pct": 90' || return 1
  assert_log_not_matches "api without test:coverage must not run coverage" \
    'frontend_cov_multi/api\|run test:coverage' || return 1
  assert_log_contains 'frontend_cov_multi/web|run test:coverage' || return 1
  run_frontend_summary
  assert_file_contains "rerun summary not configured project" "$CASE_DIR/summary.out" \
    "- **api**: Not Configured — package.json does not define test:coverage." || return 1
  assert_file_contains "rerun summary coverage project" "$CASE_DIR/summary.out" \
    "- **web** — lines 90.00% (9/10)" || return 1
}

test_backend_coverage_directory_safety() {
  new_case backend_cov_keep_unrelated
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/custom-coverage"
  mkdir -p "$AUDIT_COVERAGE_DIR/report" "$AUDIT_COVERAGE_DIR/TestResults/old"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  printf 'keep\n' >"$AUDIT_COVERAGE_DIR/keep.txt"
  printf 'stale\n' >"$AUDIT_COVERAGE_DIR/report/stale.html"
  printf 'stale\n' >"$AUDIT_COVERAGE_DIR/TestResults/old/old.cobertura.xml"
  run_backend
  assert_eq "custom coverage directory exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/keep.txt" ] || {
    echo "  FAIL: unrelated file in coverage directory was removed" >&2
    return 1
  }
  [ -d "$AUDIT_COVERAGE_DIR/TestResults" ] || {
    echo "  FAIL: coverage results directory was not recreated" >&2
    return 1
  }
  if [ -e "$AUDIT_COVERAGE_DIR/TestResults/old" ] || [ -e "$AUDIT_COVERAGE_DIR/report" ]; then
    echo "  FAIL: stale backend coverage outputs were not cleaned" >&2
    return 1
  fi

  new_case backend_cov_external_dir
  export AUDIT_COVERAGE_DIR="$TMP_ROOT/backend_external_coverage"
  rm -rf -- "${AUDIT_COVERAGE_DIR:?}" "${AUDIT_COVERAGE_DIR:?}/$OUTPUT_MARKER_NAME"
  mkdir -p "$AUDIT_COVERAGE_DIR/report" "$AUDIT_COVERAGE_DIR/TestResults/old"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  printf 'keep\n' >"$AUDIT_COVERAGE_DIR/keep.txt"
  printf 'stale\n' >"$AUDIT_COVERAGE_DIR/report/stale.html"
  printf 'stale\n' >"$AUDIT_COVERAGE_DIR/TestResults/old/old.cobertura.xml"
  run_backend
  assert_eq "external coverage directory exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/keep.txt" ] || {
    echo "  FAIL: unrelated file in external coverage directory was removed" >&2
    return 1
  }
  [ -d "$AUDIT_COVERAGE_DIR/TestResults" ] || {
    echo "  FAIL: external coverage results directory was not recreated" >&2
    return 1
  }
  if [ -e "$AUDIT_COVERAGE_DIR/report" ] || [ -e "$AUDIT_COVERAGE_DIR/TestResults/old" ]; then
    echo "  FAIL: stale outputs in external coverage directory were not cleaned" >&2
    return 1
  fi

  new_case backend_cov_stale_results_not_used
  write_test_csproj "tests/App.Tests.csproj" "sdk"
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/custom-coverage"
  mkdir -p "$AUDIT_COVERAGE_DIR/TestResults/old" "$AUDIT_COVERAGE_DIR/report"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  cat >"$AUDIT_COVERAGE_DIR/TestResults/old/coverage.cobertura.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<coverage line-rate="1" branch-rate="1" version="1.9" timestamp="0" lines-covered="10" lines-valid="10" branches-covered="4" branches-valid="4">
</coverage>
XML
  printf 'stale\n' >"$AUDIT_COVERAGE_DIR/report/index.html"
  export FAKE_SKIP_COBERTURA="1"
  run_backend
  assert_eq "stale backend coverage results exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "test" "Passed" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  if [ -e "$AUDIT_COVERAGE_DIR/TestResults/old" ]; then
    echo "  FAIL: stale Cobertura result survived coverage preparation" >&2
    return 1
  fi
  run_backend_summary
  assert_file_contains "stale backend results summary" "$CASE_DIR/summary.out" \
    "Coverage: Failed — dotnet test produced no Cobertura XML" || return 1

  new_case backend_cov_root
  export AUDIT_COVERAGE_DIR="/"
  run_backend
  assert_eq "coverage directory root exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory root reason" "$CASE_DIR/backend.out" \
    "filesystem root" || return 1

  new_case backend_cov_repo_root
  printf 'keep\n' >"$CASE_DIR/keep.txt"
  export AUDIT_COVERAGE_DIR="$CASE_DIR"
  run_backend
  assert_eq "coverage directory repo root exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory repo root reason" "$CASE_DIR/backend.out" \
    "repository root" || return 1
  [ -f "$CASE_DIR/keep.txt" ] || {
    echo "  FAIL: repository file removed on rejected coverage directory" >&2
    return 1
  }
  if [ -e "$CASE_DIR/TestResults" ]; then
    echo "  FAIL: TestResults created in repository root" >&2
    return 1
  fi

  new_case backend_cov_parent
  mkdir -p "$TMP_ROOT/parent-guard/repo" "$TMP_ROOT/parent-guard"
  export AUDIT_REPO_ROOT="$TMP_ROOT/parent-guard/repo"
  export AUDIT_LOG_DIR="$AUDIT_REPO_ROOT/.audit/logs"
  export AUDIT_RESULTS_FILE="$AUDIT_REPO_ROOT/.audit/results.tsv"
  export AUDIT_COVERAGE_DIR="$TMP_ROOT/parent-guard"
  printf 'keep\n' >"$TMP_ROOT/parent-guard/keep.txt"
  run_backend
  assert_eq "coverage directory parent exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory parent reason" "$CASE_DIR/backend.out" \
    "parent of the repository" || return 1
  [ -f "$TMP_ROOT/parent-guard/keep.txt" ] || {
    echo "  FAIL: parent directory file removed on rejected coverage directory" >&2
    return 1
  }
  if [ -e "$TMP_ROOT/parent-guard/TestResults" ]; then
    echo "  FAIL: TestResults created in parent of repository" >&2
    return 1
  fi

  new_case backend_cov_git
  mkdir -p "$CASE_DIR/.git"
  printf 'keep\n' >"$CASE_DIR/.git/keep.txt"
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.git"
  run_backend
  assert_eq "coverage directory .git exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory .git reason" "$CASE_DIR/backend.out" \
    "inside .git" || return 1
  [ -f "$CASE_DIR/.git/keep.txt" ] || {
    echo "  FAIL: .git file removed on rejected coverage directory" >&2
    return 1
  }

  new_case backend_cov_inside_repo
  mkdir -p "$CASE_DIR/artifacts"
  printf 'keep\n' >"$CASE_DIR/artifacts/keep.txt"
  export AUDIT_COVERAGE_DIR="$CASE_DIR/artifacts/cov"
  run_backend
  assert_eq "coverage directory inside repo exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory inside repo reason" "$CASE_DIR/backend.out" \
    "inside the repository outside .audit" || return 1
  [ -f "$CASE_DIR/artifacts/keep.txt" ] || {
    echo "  FAIL: unrelated file inside repository removed on rejection" >&2
    return 1
  }
  if [ -e "$CASE_DIR/artifacts/cov" ]; then
    echo "  FAIL: rejected coverage directory was left behind inside repository" >&2
    return 1
  fi

  new_case backend_cov_local_audit
  mkdir -p "$CASE_DIR/.audit"
  printf 'keep\n' >"$CASE_DIR/.audit/keep.txt"
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/coverage-local"
  run_backend
  assert_eq "local .audit coverage directory exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  [ -d "$AUDIT_COVERAGE_DIR/TestResults" ] || {
    echo "  FAIL: local .audit coverage directory was not prepared" >&2
    return 1
  }
  [ -f "$CASE_DIR/.audit/keep.txt" ] || {
    echo "  FAIL: unrelated .audit file removed" >&2
    return 1
  }

  new_case backend_cov_symlink
  mkdir -p "$CASE_DIR/victim"
  printf 'keep\n' >"$CASE_DIR/victim/keep.txt"
  require_dir_symlink "$CASE_DIR/victim" "$CASE_DIR/link" || return 1
  export AUDIT_COVERAGE_DIR="$CASE_DIR/link"
  run_backend
  assert_eq "symlink coverage directory exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "symlink coverage directory reason" "$CASE_DIR/backend.out" \
    "must not be a symbolic link" || return 1
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: symlink target was modified by backend coverage cleanup" >&2
    return 1
  }
  if [ -e "$CASE_DIR/victim/TestResults" ] || [ -e "$CASE_DIR/victim/report" ]; then
    echo "  FAIL: coverage output was prepared through a symbolic link" >&2
    return 1
  fi

  new_case backend_cov_output_symlink
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/custom-coverage"
  mkdir -p "$AUDIT_COVERAGE_DIR" "$CASE_DIR/victim"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  printf 'keep\n' >"$CASE_DIR/victim/keep.txt"
  require_dir_symlink "$CASE_DIR/victim" "$AUDIT_COVERAGE_DIR/TestResults" || return 1
  run_backend
  assert_eq "symlink coverage output exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "symlink coverage output reason" "$CASE_DIR/backend.out" \
    "refusing to clean symbolic link" || return 1
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: symlink output target was modified" >&2
    return 1
  }

  new_case backend_cov_report_file
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/custom-coverage"
  mkdir -p "$AUDIT_COVERAGE_DIR"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  printf 'keep\n' >"$AUDIT_COVERAGE_DIR/report"
  run_backend
  assert_eq "non-directory coverage output exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "non-directory coverage output reason" "$CASE_DIR/backend.out" \
    "coverage output path is not a directory" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/report" ] || {
    echo "  FAIL: unrelated file at report path was removed" >&2
    return 1
  }

  new_case backend_cov_home
  mkdir -p "$CASE_DIR/fake-home"
  printf 'keep\n' >"$CASE_DIR/fake-home/keep.txt"
  export HOME="$CASE_DIR/fake-home"
  export AUDIT_COVERAGE_DIR="$HOME"
  run_backend
  assert_eq "coverage directory home exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "coverage directory home reason" "$CASE_DIR/backend.out" \
    "home directory" || return 1
  [ -f "$CASE_DIR/fake-home/keep.txt" ] || {
    echo "  FAIL: home directory file removed on rejected coverage directory" >&2
    return 1
  }
  if [ -e "$CASE_DIR/fake-home/TestResults" ]; then
    echo "  FAIL: TestResults created in home directory" >&2
    return 1
  fi
}

# Verifies that prepare_safe_output_dir rejects symbolic links in every path
# component, not only the final component, before creating anything.
test_prepare_safe_output_dir_path_symlinks() {
  local symlink_dir="$TMP_ROOT/symlink-components"
  rm -rf -- "$symlink_dir"
  mkdir -p "$symlink_dir/target" "$symlink_dir/real-dir"
  printf 'keep
' >"$symlink_dir/target/keep.txt"
  printf 'keep
' >"$symlink_dir/real-dir/keep.txt"

  # Helper: run backend with a given coverage dir and assert rejection leaves
  # the target untouched.
  expect_reject() {
    local case_name=$1 requested=$2 reason=$3
    new_case "symlink_component_$case_name"
    export AUDIT_COVERAGE_DIR="$requested"
    run_backend
    assert_eq "symlink component $case_name exit code" "1" "$RUN_RC" || return 1
    assert_result "Backend" "Coverage" "Failed" || return 1
    assert_file_contains "symlink component $case_name reason" "$CASE_DIR/backend.out" "$reason" || return 1
    [ -f "$symlink_dir/target/keep.txt" ] || {
      echo "  FAIL: symlink target modified for $case_name" >&2
      return 1
    }
    [ -f "$symlink_dir/real-dir/keep.txt" ] || {
      echo "  FAIL: real dir modified for $case_name" >&2
      return 1
    }
  }

  # Normal physical path (inside .audit) is accepted.
  new_case symlink_component_normal
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/normal-coverage"
  run_backend
  assert_eq "normal path exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1

  # Symbolic link in the last component is refused.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-last" || return 1
  expect_reject last "$symlink_dir/link-last" "must not be a symbolic link"

  # Symbolic link in a parent component is refused before anything is created.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-parent" || return 1
  expect_reject parent "$symlink_dir/link-parent/coverage" "symbolic link"

  # Symbolic link to an external /tmp-style directory is refused.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-tmp" || return 1
  expect_reject external "$symlink_dir/link-tmp/coverage" "symbolic link"

  # Symbolic link to a home directory is refused.
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/link-home" || return 1
  expect_reject homedir "$symlink_dir/link-home/coverage" "symbolic link"

  # Symbolic link to .git is refused.
  mkdir -p "$symlink_dir/.git-fixture"
  require_dir_symlink "$symlink_dir/.git-fixture" "$symlink_dir/link-git" || return 1
  expect_reject gitdir "$symlink_dir/link-git/coverage" "symbolic link"

  # Nested combination: nested-link -> nested-real, nested-real/inner-link -> target.
  # Both links must really exist; symlink creation errors are not hidden.
  mkdir -p "$symlink_dir/nested-real/inner"
  mkdir -p "$symlink_dir/target"
  require_dir_symlink "$symlink_dir/nested-real" "$symlink_dir/nested-link" || return 1
  require_dir_symlink "$symlink_dir/target" "$symlink_dir/nested-real/inner-link" || return 1
  expect_reject nested "$symlink_dir/nested-link/inner-link/coverage" "symbolic link"

  # No leftover directories were created by rejected runs.
  if [ -e "$symlink_dir/link-last/coverage" ] || \
     [ -e "$symlink_dir/link-parent/coverage" ] || \
     [ -e "$symlink_dir/link-tmp/coverage" ] || \
     [ -e "$symlink_dir/link-home/coverage" ] || \
     [ -e "$symlink_dir/link-git/coverage" ] || \
     [ -e "$symlink_dir/nested-link/inner/coverage" ]; then
    echo "  FAIL: rejected symlink component runs left coverage directories behind" >&2
    return 1
  fi
}

# Verifies that a directory the CI scripts did not create is never cleaned,
# that an owned directory survives repeated runs, and that every rejected
# path leaves the directory exactly as it was.
test_coverage_directory_ownership() {
  # A directory created by the script itself is accepted and marked.
  new_case ownership_created
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/owned-coverage"
  run_backend
  assert_eq "created coverage directory exit code" "0" "$RUN_RC" || return 1
  [ -f "$AUDIT_COVERAGE_DIR/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: ownership marker was not created for a new coverage directory" >&2
    return 1
  }
  [ -d "$AUDIT_COVERAGE_DIR/TestResults" ] || {
    echo "  FAIL: coverage results directory was not prepared" >&2
    return 1
  }

  # A repeated run keeps working and never reuses stale output.
  new_case ownership_rerun
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/rerun-coverage"
  run_backend
  assert_eq "first coverage run exit code" "0" "$RUN_RC" || return 1
  mkdir -p "$AUDIT_COVERAGE_DIR/report" "$AUDIT_COVERAGE_DIR/TestResults/old"
  printf 'stale
' >"$AUDIT_COVERAGE_DIR/report/stale.html"
  printf 'stale
' >"$AUDIT_COVERAGE_DIR/TestResults/old/old.cobertura.xml"
  run_backend
  assert_eq "second coverage run exit code" "0" "$RUN_RC" || return 1
  if [ -e "$AUDIT_COVERAGE_DIR/report" ] || [ -e "$AUDIT_COVERAGE_DIR/TestResults/old" ]; then
    echo "  FAIL: stale coverage output survived a repeated run" >&2
    return 1
  fi
  [ -f "$AUDIT_COVERAGE_DIR/$OUTPUT_MARKER_NAME" ] || {
    echo "  FAIL: ownership marker was lost on a repeated run" >&2
    return 1
  }

  # System temporary directories are shared and must never be cleaned.
  local system_dir name before after saved_home=${HOME-}
  for system_dir in /tmp /var/tmp; do
    if [ ! -d "$system_dir" ]; then
      echo "  note: $system_dir is absent on this platform; the scenario cannot be verified here" >&2
      continue
    fi
    name=$(printf '%s' "$system_dir" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/^-//; s/-$//')
    new_case "ownership_system$name"
    before=$(coverage_output_state "$system_dir")
    export AUDIT_COVERAGE_DIR="$system_dir"
    run_backend
    assert_eq "system coverage directory exit code" "1" "$RUN_RC" || return 1
    assert_result "Backend" "Coverage" "Failed" || return 1
    if ! grep -qF -e "not owned by the CI scripts" -e "parent of the repository" "$CASE_DIR/backend.out"; then
      echo "  FAIL: $system_dir was not rejected as a coverage directory" >&2
      sed -n '1,40p' "$CASE_DIR/backend.out" >&2
      return 1
    fi
    after=$(coverage_output_state "$system_dir")
    if [ "$before" != "$after" ]; then
      echo "  FAIL: $system_dir changed after a rejected coverage directory" >&2
      printf '    before: %s
    after: %s
' "$before" "$after" >&2
      return 1
    fi
  done

  # A folder inside the home directory that the scripts did not create. The
  # fixture lives outside the repository fixture, so the rejection has to come
  # from the ownership marker and not from the repository guards.
  new_case ownership_home_folder
  local home_fixture="$TMP_ROOT/ownership-home-fixture"
  rm -rf -- "$home_fixture"
  mkdir -p "$home_fixture/fake-home/important/report" "$home_fixture/fake-home/important/TestResults"
  printf 'keep
' >"$home_fixture/fake-home/important/report/keep.html"
  printf 'keep
' >"$home_fixture/fake-home/important/TestResults/keep.xml"
  export HOME="$home_fixture/fake-home"
  export AUDIT_COVERAGE_DIR="$HOME/important"
  run_backend
  assert_eq "home subfolder coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "home subfolder coverage reason" "$CASE_DIR/backend.out" "not owned by the CI scripts" || return 1
  [ -f "$home_fixture/fake-home/important/report/keep.html" ] || {
    echo "  FAIL: user file removed inside a home subfolder" >&2
    return 1
  }
  [ -f "$home_fixture/fake-home/important/TestResults/keep.xml" ] || {
    echo "  FAIL: user file removed inside a home subfolder" >&2
    return 1
  }
  if [ -e "$home_fixture/fake-home/important/coverage-summary.md" ]; then
    echo "  FAIL: coverage summary created inside a home subfolder" >&2
    return 1
  fi
  HOME="$saved_home"
  export HOME

  # A symbolic link in a parent component must not bypass the .git guard.
  new_case ownership_symlink_parent
  mkdir -p "$CASE_DIR/.git" "$CASE_DIR/links"
  printf 'keep
' >"$CASE_DIR/.git/keep.txt"
  require_dir_symlink "$CASE_DIR/.git" "$CASE_DIR/links/git-link" || return 1
  export AUDIT_COVERAGE_DIR="$CASE_DIR/links/git-link/coverage"
  run_backend
  assert_eq "symlink parent coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "symlink parent coverage reason" "$CASE_DIR/backend.out" "symbolic link" || return 1
  [ -f "$CASE_DIR/.git/keep.txt" ] || {
    echo "  FAIL: .git file removed through a symbolic link parent" >&2
    return 1
  }
  if [ -e "$CASE_DIR/.git/coverage" ]; then
    echo "  FAIL: coverage directory created inside .git through a symbolic link" >&2
    return 1
  fi

  # A marker that is not a plain file cannot prove ownership.
  new_case ownership_marker_symlink
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/marker-symlink"
  mkdir -p "$CASE_DIR/.audit/marker-symlink" "$CASE_DIR/victim"
  printf 'keep
' >"$CASE_DIR/victim/keep.txt"
  require_dir_symlink "$CASE_DIR/victim" "$CASE_DIR/.audit/marker-symlink/$OUTPUT_MARKER_NAME" || return 1
  run_backend
  assert_eq "marker symlink coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "marker symlink coverage reason" "$CASE_DIR/backend.out" "not owned by the CI scripts" || return 1
  [ -f "$CASE_DIR/victim/keep.txt" ] || {
    echo "  FAIL: marker symlink target was modified" >&2
    return 1
  }

  # A marker with arbitrary content cannot prove ownership.
  new_case ownership_marker_bad_content
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/marker-bad-content"
  mkdir -p "$AUDIT_COVERAGE_DIR" "$CASE_DIR/victim-bad"
  printf 'keep
' >"$CASE_DIR/victim-bad/keep.txt"
  printf 'not a canonical path
' >"$AUDIT_COVERAGE_DIR/$OUTPUT_MARKER_NAME"
  run_backend
  assert_eq "marker bad content coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "marker bad content coverage reason" "$CASE_DIR/backend.out" "not owned by the CI scripts" || return 1
  [ -f "$CASE_DIR/victim-bad/keep.txt" ] || {
    echo "  FAIL: bad-marker directory content was modified" >&2
    return 1
  }

  # A marker that is a directory cannot prove ownership.
  new_case ownership_marker_dir
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/marker-is-dir"
  mkdir -p "$AUDIT_COVERAGE_DIR/$OUTPUT_MARKER_NAME" "$CASE_DIR/victim-dir"
  printf 'keep
' >"$CASE_DIR/victim-dir/keep.txt"
  run_backend
  assert_eq "marker dir coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "marker dir coverage reason" "$CASE_DIR/backend.out" "not owned by the CI scripts" || return 1
  [ -f "$CASE_DIR/victim-dir/keep.txt" ] || {
    echo "  FAIL: marker-as-directory content was modified" >&2
    return 1
  }

  # A marker with the correct content proves ownership.
  new_case ownership_marker_good_content
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/marker-good-content"
  mkdir -p "$AUDIT_COVERAGE_DIR" "$CASE_DIR/victim-good"
  printf 'keep
' >"$CASE_DIR/victim-good/keep.txt"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  run_backend
  assert_eq "marker good content coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  [ -f "$CASE_DIR/victim-good/keep.txt" ] || {
    echo "  FAIL: owned directory content was modified" >&2
    return 1
  }

  # A stale marker left after the original directory was deleted must not
  # allow cleaning a new foreign directory created in its place. With the
  # marker stored inside the directory, deleting the directory removes the
  # marker, so a replacement foreign directory is never considered owned.
  new_case ownership_stale_marker
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/stale-marker"
  mkdir -p "$AUDIT_COVERAGE_DIR" "$CASE_DIR/victim-stale"
  printf 'keep
' >"$CASE_DIR/victim-stale/keep.txt"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  rm -rf -- "$AUDIT_COVERAGE_DIR"
  mkdir -p "$AUDIT_COVERAGE_DIR/foreign"
  printf 'foreign
' >"$AUDIT_COVERAGE_DIR/foreign/keep.txt"
  run_backend
  assert_eq "stale marker coverage exit code" "1" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Failed" || return 1
  assert_file_contains "stale marker coverage reason" "$CASE_DIR/backend.out" "not owned by the CI scripts" || return 1
  [ -f "$CASE_DIR/victim-stale/keep.txt" ] || {
    echo "  FAIL: stale-marker directory content was modified" >&2
    return 1
  }
  if [ ! -e "$AUDIT_COVERAGE_DIR/foreign/keep.txt" ]; then
    echo "  FAIL: foreign directory created on the stale-marker path was touched" >&2
    return 1
  fi

  # A directory recreated at the same place with a fresh valid marker is owned.
  new_case ownership_recreated_dir
  export AUDIT_COVERAGE_DIR="$CASE_DIR/.audit/recreated-dir"
  mkdir -p "$AUDIT_COVERAGE_DIR" "$CASE_DIR/victim-recreated"
  printf 'keep
' >"$CASE_DIR/victim-recreated/keep.txt"
  mark_output_dir "$AUDIT_COVERAGE_DIR"
  run_backend
  assert_eq "recreated dir coverage exit code" "0" "$RUN_RC" || return 1
  assert_result "Backend" "Coverage" "Not Configured" || return 1
  [ -f "$CASE_DIR/victim-recreated/keep.txt" ] || {
    echo "  FAIL: recreated owned directory content was modified" >&2
    return 1
  }
}
test_sqlfluff_integration_contract() {
  local case_dir="$TMP_ROOT/sqlfluff_integration"
  local bin="$TMP_ROOT/sqlfluff_integration_bin"
  mkdir -p "$bin" "$case_dir"
  cat >"$bin/sqlfluff" <<'EOF'
#!/usr/bin/env bash
{
  printf 'sqlfluff|%s|argc=%s\n' "$(pwd)" "$#"
  for arg in "$@"; do
    printf 'arg|%s\n' "$arg"
  done
} >>"${INTEGRATION_LOG:?}"
case " $* " in
  *" --version "*)
    echo "sqlfluff, version ${FAKE_SQLFLUFF_VERSION:-4.6.1}"
    exit 0
    ;;
esac
last=""
for arg in "$@"; do
  last=$arg
done
if [ ! -f "$last" ]; then
  echo "unexpected SQL file path: $last" >&2
  exit 2
fi
if grep -q 'SELEC 1;' "$last"; then
  echo "PRS: Line 1, Position 1: Found unparsable section: 'SELEC 1;'" >&2
  exit 1
fi
if ! grep -q 'SELECT 1;' "$last"; then
  echo "unexpected SQL content in $last" >&2
  exit 2
fi
echo "All Finished!"
exit 0
EOF
  chmod +x "$bin/sqlfluff"

  if grep -q -- '--nofail' "$TESTS_DIR/sqlfluff-integration.sh"; then
    echo "  FAIL: integration test must not use --nofail" >&2
    return 1
  fi

  local rc=0
  mkdir -p "$case_dir/tmp"
  : >"$case_dir/log"
  : >"$case_dir/summary.md"
  env \
    PATH="$bin:$ORIGINAL_PATH" \
    INTEGRATION_LOG="$case_dir/log" \
    GITHUB_STEP_SUMMARY="$case_dir/summary.md" \
    TMPDIR="$case_dir/tmp" \
    bash "$TESTS_DIR/sqlfluff-integration.sh" >"$case_dir/out" 2>&1 || rc=$?
  assert_eq "sqlfluff integration exit code" "0" "$rc" || return 1
  assert_file_contains "sqlfluff integration output" "$case_dir/out" \
    "SQLFluff integration passed" || return 1
  assert_file_contains "sqlfluff integration summary" "$case_dir/summary.md" \
    "### SQLFluff integration" || return 1
  assert_file_contains "sqlfluff integration summary result" "$case_dir/summary.md" \
    "accepted valid PostgreSQL SQL and rejected syntactically invalid SQL" || return 1
  assert_file_contains "sqlfluff integration config path" "$case_dir/log" \
    "arg|$REPO_ROOT/.sqlfluff" || return 1
  assert_file_contains "sqlfluff integration lint command" "$case_dir/log" \
    "arg|lint" || return 1
  if ! grep -qE '^sqlfluff\|.*\|argc=5$' "$case_dir/log"; then
    echo "  FAIL: integration test did not pass expected SQLFluff arguments" >&2
    sed -n '1,60p' "$case_dir/log" | sed 's/^/    /' >&2
    return 1
  fi

  local valid_path invalid_path
  valid_path=$(sed -n 's/^arg|//p' "$case_dir/log" | grep -F 'valid query.sql' | head -n 1)
  invalid_path=$(sed -n 's/^arg|//p' "$case_dir/log" | grep -F 'invalid query.sql' | head -n 1)
  [ -n "$valid_path" ] || {
    echo "  FAIL: integration test did not pass the valid SQL file path" >&2
    return 1
  }
  [ -n "$invalid_path" ] || {
    echo "  FAIL: integration test did not pass the invalid SQL file path" >&2
    return 1
  }
  if [ -e "$valid_path" ] || [ -e "$invalid_path" ]; then
    echo "  FAIL: integration test temporary SQL files were not removed" >&2
    return 1
  fi
  if [ -n "$(find "$case_dir/tmp" -mindepth 1 2>/dev/null)" ]; then
    echo "  FAIL: integration test left files in its temporary directory" >&2
    return 1
  fi

  rc=0
  mkdir -p "$case_dir/mismatch-tmp"
  : >"$case_dir/mismatch.log"
  : >"$case_dir/mismatch-summary.md"
  env \
    PATH="$bin:$ORIGINAL_PATH" \
    FAKE_SQLFLUFF_VERSION="9.9.9" \
    INTEGRATION_LOG="$case_dir/mismatch.log" \
    GITHUB_STEP_SUMMARY="$case_dir/mismatch-summary.md" \
    TMPDIR="$case_dir/mismatch-tmp" \
    bash "$TESTS_DIR/sqlfluff-integration.sh" >"$case_dir/mismatch.out" 2>&1 || rc=$?
  assert_eq "sqlfluff version mismatch exit code" "1" "$rc" || return 1
  assert_file_contains "sqlfluff version mismatch output" "$case_dir/mismatch.out" \
    "does not match pinned version" || return 1
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

run_test() {
  local test_name=$1
  if ( "$test_name" ); then
    echo "ok - $test_name"
    PASSED=$((PASSED + 1))
  else
    echo "not ok - $test_name" >&2
    FAILED=$((FAILED + 1))
  fi
}

run_test test_shell_syntax
run_test test_global_json_is_valid
run_test test_backend_stale_result_does_not_fail_current_run
run_test test_backend_build_failure_without_tests_exits_nonzero
run_test test_backend_project_fallback_and_suffixes
run_test test_backend_detects_sln_slnx_and_both_test_markers
run_test test_detect_contacts_compatibility_and_yarn_classic
run_test test_frontend_multi_root_labels
run_test test_frontend_multi_root_failure_isolated
run_test test_detect_workspaces_and_excluded_packages
run_test test_frontend_lockfile_and_package_manager_errors
run_test test_frontend_yarn_modern_and_corepack
run_test test_node_version_detection
run_test test_detect_empty_repository
run_test test_detect_sanitizes_metadata_and_never_evaluates_paths
run_test test_coverage_not_configured_and_summary
run_test test_coverage_failures_are_visible_after_passing_tests
run_test test_sql_lint_skips_without_tracked_sql
run_test test_sql_lint_passes_tracked_paths_safely
run_test test_sql_lint_failure_is_reported
run_test test_frontend_coverage_not_configured
run_test test_frontend_coverage_package_managers
run_test test_frontend_coverage_validation_and_errors
run_test test_frontend_coverage_directory_safety
run_test test_frontend_clear_coverage_output
run_test test_frontend_clear_coverage_output_marker
run_test test_frontend_clear_coverage_output_unsafe_structures
run_test test_frontend_prepare_projects_safety
run_test test_frontend_clear_coverage_output_stale_report
run_test test_frontend_prepare_projects_child_ownership
run_test test_frontend_collect_coverage_excludes_marker
run_test test_frontend_reports_preserved_after_main
run_test test_audit_mark_output_dir
run_test test_audit_cleanup_dangling_symlink
run_test test_frontend_coverage_multi_project_no_overwrite
run_test test_backend_coverage_directory_safety
run_test test_prepare_safe_output_dir_path_symlinks
run_test test_path_has_symlink_component_special
run_test test_coverage_directory_ownership
run_test test_frontend_service_dir_cleanup
run_test test_sqlfluff_integration_contract

# Audit-system tests live in their own file because they build full fixture
# repositories and exercise git/gh publication flows.
if [ -f "$TESTS_DIR/audit-tests.sh" ]; then
  if bash "$TESTS_DIR/audit-tests.sh"; then
    echo "ok - audit-script-tests"
    PASSED=$((PASSED + 1))
  else
    echo "not ok - audit-script-tests" >&2
    FAILED=$((FAILED + 1))
  fi
fi

echo
echo "Passed: $PASSED, Failed: $FAILED"
if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
exit 0
