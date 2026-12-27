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
exit 0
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
exit 0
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
exit 0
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
  unset FAIL_DOTNET FAIL_INSTALL_ROOT GITHUB_OUTPUT FAIL_SQLFLUFF FAKE_SKIP_COBERTURA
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
