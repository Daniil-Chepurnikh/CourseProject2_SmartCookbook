#!/usr/bin/env bash
#
# Regression tests for scripts/audit.sh and scripts/publish-audit-report.sh.
#
# All tests use temporary fixture repositories and fake external commands.
# Run with: bash scripts/ci/tests/audit-tests.sh

# Functions are invoked dynamically by run_test and through the EXIT trap.
# shellcheck disable=SC2317

set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPTS_DIR=$(cd -- "$TESTS_DIR/../.." && pwd)
REPO_ROOT=$(cd -- "$SCRIPTS_DIR/.." && pwd)

for required in bash git mktemp; do
  if ! command -v "$required" >/dev/null 2>&1; then
    echo "error: $required is required to run these tests" >&2
    exit 1
  fi
done
if ! command -v node >/dev/null 2>&1; then
  echo "error: node is required to run these tests" >&2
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
if [[ "$*" == *"package --vulnerable"* ]]; then
  if [ "${FAKE_DOTNET_UNKNOWN_VULNERABLE:-0}" = "1" ]; then
    echo 'unexpected scan output with no known summary'
  elif [ -n "${VULNERABLE_DOTNET:-}" ] && [[ "$*" == *"$VULNERABLE_DOTNET"* ]]; then
    echo 'The given project `App` has the following vulnerable packages'
  else
    echo 'The given project `App` has no vulnerable packages given the current sources.'
  fi
fi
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
if [ "${1:-}" = "audit" ] && [ -n "${FAIL_AUDIT_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_AUDIT_ROOT" ]; then
  echo "fake npm audit failure" >&2
  exit 1
fi
exit 0
EOF

cat >"$FAKEBIN/yarn" <<'EOF'
#!/usr/bin/env bash
printf 'yarn|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
marker="${FAKE_LOG:-/dev/null}.yarn-installed"
if [ "${1:-}" = "--version" ]; then
  if [ "${FAKE_YARN_UNAVAILABLE_AFTER_INSTALL:-0}" = "1" ] && [ -f "$marker" ]; then
    echo "fake yarn is unavailable after install" >&2
    exit 1
  fi
  echo "${FAKE_YARN_VERSION:-1.22.22}"
  exit 0
fi
if [ "${1:-}" = "install" ]; then
  if [ -n "${FAIL_INSTALL_ROOT:-}" ] &&
    [ "$(basename -- "$(pwd)")" = "$FAIL_INSTALL_ROOT" ]; then
    echo "fake yarn install failure" >&2
    exit 1
  fi
  if [ "${FAKE_YARN_UNAVAILABLE_AFTER_INSTALL:-0}" = "1" ]; then
    : >"$marker"
  fi
fi
case "${1:-}" in
  audit | npm)
    if [ -n "${FAIL_AUDIT_ROOT:-}" ] && [ "$(basename -- "$(pwd)")" = "$FAIL_AUDIT_ROOT" ]; then
      echo "fake yarn audit failure" >&2
      exit 1
    fi
    ;;
esac
exit 0
EOF

cat >"$FAKEBIN/pnpm" <<'EOF'
#!/usr/bin/env bash
printf 'pnpm|%s|%s\n' "$(pwd)" "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "--version" ]; then
  echo "${FAKE_PNPM_VERSION:-9.0.0}"
  exit 0
fi
if [ "${1:-}" = "install" ] && [ -n "${FAIL_INSTALL_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_INSTALL_ROOT" ]; then
  echo "fake pnpm install failure" >&2
  exit 1
fi
if [ "${1:-}" = "audit" ] && [ -n "${FAIL_AUDIT_ROOT:-}" ] &&
  [ "$(basename -- "$(pwd)")" = "$FAIL_AUDIT_ROOT" ]; then
  echo "fake pnpm audit failure" >&2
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

cat >"$FAKEBIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh|%s\n' "$*" >>"${FAKE_LOG:-/dev/null}"
if [ "${1:-}" = "auth" ] && [ "${2:-}" = "status" ]; then
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "list" ]; then
  if [ -n "${FAKE_EXISTING_PR:-}" ]; then
    printf '%s\n' "$FAKE_EXISTING_PR"
  fi
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "create" ]; then
  previous=""
  for argument in "$@"; do
    if [ "$previous" = "--body-file" ] && [ -n "${FAKE_GH_BODY_OUT:-}" ]; then
      cp -- "$argument" "$FAKE_GH_BODY_OUT"
    fi
    previous=$argument
  done
  echo "https://example.invalid/pull/1"
  exit 0
fi
exit 0
EOF

chmod +x "$FAKEBIN/dotnet" "$FAKEBIN/npm" "$FAKEBIN/yarn" "$FAKEBIN/pnpm" "$FAKEBIN/corepack" "$FAKEBIN/gh"

PASSED=0
FAILED=0

assert_eq() {
  local label=$1 expected=$2 actual=$3
  if [ "$expected" != "$actual" ]; then
    echo "  FAIL: $label: expected [$expected], got [$actual]" >&2
    return 1
  fi
}

assert_contains() {
  local label=$1 needle=$2 file=$3
  if ! grep -qF -- "$needle" "$file"; then
    echo "  FAIL: $label does not contain: $needle" >&2
    sed -n '1,80p' "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_not_contains() {
  local label=$1 needle=$2 file=$3
  if grep -qF -- "$needle" "$file"; then
    echo "  FAIL: $label unexpectedly contains: $needle" >&2
    sed -n '1,80p' "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_text_contains() {
  local label=$1 needle=$2 text=$3
  if ! printf '%s\n' "$text" | grep -qF -- "$needle"; then
    echo "  FAIL: $label does not contain: $needle" >&2
    printf '%s\n' "$text" | sed -n '1,80p' | sed 's/^/    /' >&2
    return 1
  fi
}

assert_result() {
  local file=$1 section=$2 check=$3 status=$4
  if ! awk -F'\t' -v s="$section" -v c="$check" -v st="$status" \
    '$1 == s && $2 == c && $3 == st { found = 1 } END { exit !found }' "$file"; then
    echo "  FAIL: missing result row: $section | $check | $status" >&2
    sed -n '1,100p' "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_no_result_check() {
  local file=$1 section=$2 check=$3
  if awk -F'\t' -v s="$section" -v c="$check" \
    '$1 == s && $2 == c { found = 1 } END { exit !found }' "$file"; then
    echo "  FAIL: unexpected result row: $section | $check" >&2
    sed -n '1,100p' "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

new_audit_case() {
  local name=$1
  CASE_ROOT="$TMP_ROOT/audit-$name"
  CASE_REPO="$CASE_ROOT/repo"
  CASE_WORK="$CASE_ROOT/work"
  mkdir -p "$CASE_REPO" "$CASE_WORK"
  export AUDIT_REPO_ROOT="$CASE_REPO"
  export AUDIT_WORK_DIR="$CASE_WORK"
  export FAKE_LOG="$CASE_ROOT/fake.log"
  : >"$FAKE_LOG"
  unset AUDIT_LOG_DIR AUDIT_RESULTS_FILE AUDIT_REVISION AUDIT_BRANCH
  unset FAIL_DOTNET VULNERABLE_DOTNET FAIL_INSTALL_ROOT FAIL_AUDIT_ROOT
  unset FAKE_DOTNET_UNKNOWN_VULNERABLE FAKE_YARN_UNAVAILABLE_AFTER_INSTALL
  unset FAKE_YARN_VERSION FAKE_NPM_VERSION FAKE_PNPM_VERSION FAKE_DOTNET_VERSION
  unset FAKE_COREPACK_ENABLED FAKE_COREPACK_YARN_VERSION FAKE_COREPACK_PNPM_VERSION
  export PATH="$FAKEBIN:$ORIGINAL_PATH"
  AUDIT_OUT="$CASE_ROOT/audit.out"
  AUDIT_RC=0
}

run_audit() {
  AUDIT_RC=0
  bash "$SCRIPTS_DIR/audit.sh" "$@" >"$AUDIT_OUT" 2>&1 || AUDIT_RC=$?
  case ${AUDIT_WORK_DIR:-} in
    */.audit | */.audit/*) RESULTS_FILE="$AUDIT_REPO_ROOT/.audit/results.tsv" ;;
    '') RESULTS_FILE="$AUDIT_REPO_ROOT/.audit/results.tsv" ;;
    *) RESULTS_FILE="$AUDIT_WORK_DIR/results.tsv" ;;
  esac
  return 0
}

write_csproj() {
  local rel=$1
  mkdir -p "$CASE_REPO/$(dirname -- "$rel")"
  cat >"$CASE_REPO/$rel" <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>
</Project>
EOF
}

# ---------------------------------------------------------------------------
# audit.sh tests
# ---------------------------------------------------------------------------

test_audit_work_dir_validation() {
  new_audit_case workdir_root
  export AUDIT_WORK_DIR="/"
  run_audit
  assert_eq "root work dir exit" "1" "$AUDIT_RC" || return 1
  assert_contains "root rejection" "refusing to use a filesystem root" "$AUDIT_OUT" || return 1

  new_audit_case workdir_repo
  export AUDIT_WORK_DIR="$CASE_REPO"
  run_audit
  assert_eq "repo work dir exit" "1" "$AUDIT_RC" || return 1
  assert_contains "repo rejection" "must not be the repository root" "$AUDIT_OUT" || return 1

  new_audit_case workdir_parent
  export AUDIT_WORK_DIR="$CASE_ROOT"
  run_audit
  assert_eq "parent work dir exit" "1" "$AUDIT_RC" || return 1
  assert_contains "parent rejection" "must not be a parent of the repository" "$AUDIT_OUT" || return 1

  new_audit_case workdir_inside_source
  mkdir -p "$CASE_REPO/src"
  export AUDIT_WORK_DIR="$CASE_REPO/src"
  run_audit
  assert_eq "source work dir exit" "1" "$AUDIT_RC" || return 1
  assert_contains "inside repo rejection" "must be .audit or a subdirectory of .audit" "$AUDIT_OUT" || return 1
  [ ! -e "$CASE_REPO/src/results.tsv" ] || {
    echo "  FAIL: rejected source work dir was modified" >&2
    return 1
  }

  new_audit_case workdir_logs_file
  printf 'not a directory\n' >"$CASE_WORK/logs"
  run_audit
  assert_eq "logs file exit" "1" "$AUDIT_RC" || return 1
  assert_contains "logs file rejection" "refusing unsafe logs path" "$AUDIT_OUT" || return 1
  assert_eq "logs file preserved" "not a directory" "$(cat "$CASE_WORK/logs")" || return 1

  new_audit_case workdir_symlink
  mkdir -p "$CASE_ROOT/victim"
  printf 'keep\n' >"$CASE_ROOT/victim/sentinel.log"
  # Some Windows configurations turn plain `ln -s` into a copy; only run this
  # assertion where a real symbolic link was created.
  if ln -s "$CASE_ROOT/victim" "$CASE_WORK/logs" 2>/dev/null && [ -L "$CASE_WORK/logs" ]; then
    run_audit
    assert_eq "symlink logs exit" "1" "$AUDIT_RC" || return 1
    assert_contains "symlink rejection" "refusing unsafe logs path" "$AUDIT_OUT" || return 1
    [ -f "$CASE_ROOT/victim/sentinel.log" ] || {
      echo "  FAIL: rejected symlink logs target was modified" >&2
      return 1
    }
  fi

  new_audit_case workdir_default
  write_csproj "App.csproj"
  unset AUDIT_WORK_DIR
  run_audit
  assert_eq "default work dir exit" "0" "$AUDIT_RC" || return 1
  [ -f "$CASE_REPO/.audit/results.tsv" ] || {
    echo "  FAIL: default .audit results file was not created" >&2
    return 1
  }
  assert_result "$CASE_REPO/.audit/results.tsv" "Backend" "restore" "Passed" || return 1

  new_audit_case workdir_cleanup
  printf 'stale\n' >"$CASE_WORK/logs.stale-placeholder"
  mkdir -p "$CASE_WORK/logs"
  printf 'stale\n' >"$CASE_WORK/logs/old.log"
  printf 'keep\n' >"$CASE_WORK/logs/keep.txt"
  printf 'keep\n' >"$CASE_WORK/sentinel.txt"
  write_csproj "App.csproj"
  run_audit
  assert_eq "cleanup exit" "0" "$AUDIT_RC" || return 1
  [ ! -e "$CASE_WORK/logs/old.log" ] || {
    echo "  FAIL: stale audit log was not removed" >&2
    return 1
  }
  [ -f "$CASE_WORK/logs/keep.txt" ] || {
    echo "  FAIL: unrelated file in logs directory was removed" >&2
    return 1
  }
  [ -f "$CASE_WORK/sentinel.txt" ] || {
    echo "  FAIL: unrelated file in work directory was removed" >&2
    return 1
  }
}

test_audit_nuget_project_only_and_vulnerable() {
  new_audit_case nuget_project
  write_csproj "src/App.csproj"
  run_audit
  assert_eq "project audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "restore" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" "Passed" || return 1
  assert_contains "nuget project scan command" \
    "list src/App.csproj package --vulnerable --include-transitive" "$FAKE_LOG" || return 1

  new_audit_case nuget_project_vulnerable
  write_csproj "src/App.csproj"
  export VULNERABLE_DOTNET="src/App.csproj"
  run_audit
  assert_eq "vulnerable audit exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" "Failed" || return 1
}

test_audit_nuget_multi_target_restore_status() {
  new_audit_case nuget_multi
  printf 'Microsoft Visual Studio Solution File, Format Version 12.00\n' >"$CASE_REPO/First.sln"
  printf 'Microsoft Visual Studio Solution File, Format Version 12.00\n' >"$CASE_REPO/Second.sln"
  export FAIL_DOTNET="restore Second.sln"
  run_audit
  assert_eq "multi target failing audit exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "restore (First.sln)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Backend" "restore (Second.sln)" "Failed" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities (First.sln)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities (Second.sln)" "Not Verified" || return 1
  assert_no_result_check "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" || return 1
  assert_contains "first solution scan" "list First.sln package --vulnerable" "$FAKE_LOG" || return 1
  assert_not_contains "second solution scan skipped" "list Second.sln package --vulnerable" "$FAKE_LOG" || return 1
}

test_audit_vulnerability_scan_failures() {
  new_audit_case nuget_scan_error
  write_csproj "src/App.csproj"
  export FAIL_DOTNET="package --vulnerable"
  run_audit --report "$CASE_ROOT/report.md"
  assert_eq "nuget scan error audit exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "restore" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" "Not Verified" || return 1
  [ -s "$CASE_ROOT/report.md" ] || {
    echo "  FAIL: audit report was not written after a failed scan" >&2
    return 1
  }
  assert_contains "nuget scan error report status" \
    "| Backend | NuGet vulnerabilities | Not Verified | scan failed with exit=1," \
    "$CASE_ROOT/report.md" || return 1
  assert_not_contains "nuget scan error is not marked Failed" \
    "| Backend | NuGet vulnerabilities | Failed |" "$CASE_ROOT/report.md" || return 1
  assert_not_contains "nuget scan error is not presented as found vulnerabilities" \
    "vulnerable packages found" "$CASE_ROOT/report.md" || return 1

  new_audit_case nuget_unknown_output
  write_csproj "src/App.csproj"
  export FAKE_DOTNET_UNKNOWN_VULNERABLE="1"
  run_audit --report "$CASE_ROOT/report.md"
  assert_eq "nuget unknown output audit exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" "Not Verified" || return 1
  assert_contains "nuget unknown output report status" \
    "| Backend | NuGet vulnerabilities | Not Verified | unrecognised output," \
    "$CASE_ROOT/report.md" || return 1
  assert_not_contains "nuget unknown output is not marked Failed" \
    "| Backend | NuGet vulnerabilities | Failed |" "$CASE_ROOT/report.md" || return 1

  new_audit_case successful_scan
  write_csproj "src/App.csproj"
  run_audit --report "$CASE_ROOT/report.md"
  assert_eq "ordinary successful audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Backend" "NuGet vulnerabilities" "Passed" || return 1
  assert_contains "successful audit report status" \
    "| Backend | NuGet vulnerabilities | Passed | no vulnerable packages found," \
    "$CASE_ROOT/report.md" || return 1
}

test_audit_yarn_scan_unavailable() {
  new_audit_case yarn_modern_scan_unavailable
  printf '{"name":"modern","packageManager":"yarn@4.5.0","scripts":{"build":"echo ok"}}\n' \
    >"$CASE_REPO/package.json"
  printf '__metadata:\n  version: 8\n' >"$CASE_REPO/yarn.lock"
  export FAKE_YARN_VERSION="4.5.0"
  export FAKE_YARN_UNAVAILABLE_AFTER_INSTALL="1"
  export FAKE_COREPACK_ENABLED="0"
  run_audit --report "$CASE_ROOT/report.md"
  assert_eq "yarn modern scan unavailable audit exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "build" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn audit" "Not Verified" || return 1
  [ -s "$CASE_ROOT/report.md" ] || {
    echo "  FAIL: audit report was not written when Yarn became unavailable" >&2
    return 1
  }
  assert_contains "yarn unavailable report status" \
    "| Frontend | yarn audit | Not Verified | Yarn 4 is unavailable for . |" \
    "$CASE_ROOT/report.md" || return 1
  assert_not_contains "yarn unavailable is not marked Failed" \
    "| Frontend | yarn audit | Failed |" "$CASE_ROOT/report.md" || return 1
  assert_not_contains "unavailable Yarn scanner was not invoked" \
    "npm audit --all --recursive" "$FAKE_LOG" || return 1
}

test_audit_frontend_multi_root_and_workspace_scanning() {
  new_audit_case frontend_multi
  mkdir -p "$CASE_REPO/web" "$CASE_REPO/api"
  printf '{"name":"web","scripts":{"build":"vite build"}}\n' >"$CASE_REPO/web/package.json"
  printf '{}\n' >"$CASE_REPO/web/package-lock.json"
  printf '{"name":"api","scripts":{"build":"tsc -p ."}}\n' >"$CASE_REPO/api/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_REPO/api/yarn.lock"
  run_audit
  assert_eq "multi root audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install (api)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install (web)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn audit (api)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "npm audit (web)" "Passed" || return 1
  assert_no_result_check "$RESULTS_FILE" "Frontend" "dependency audit" || return 1
  assert_contains "web npm audit cwd and command" \
    "npm|$CASE_REPO/web|audit --audit-level=high" "$FAKE_LOG" || return 1
  assert_contains "api yarn audit cwd and command" \
    "yarn|$CASE_REPO/api|audit --groups dependencies,devDependencies" "$FAKE_LOG" || return 1

  new_audit_case frontend_multi_failure
  mkdir -p "$CASE_REPO/web" "$CASE_REPO/api"
  printf '{"name":"web","scripts":{"build":"vite build"}}\n' >"$CASE_REPO/web/package.json"
  printf '{}\n' >"$CASE_REPO/web/package-lock.json"
  printf '{"name":"api","scripts":{"build":"tsc -p ."}}\n' >"$CASE_REPO/api/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_REPO/api/yarn.lock"
  export FAIL_INSTALL_ROOT="web"
  run_audit
  assert_eq "multi root failed install exit" "1" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install (web)" "Failed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install (api)" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "dependency audit (web)" "Not Verified" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn audit (api)" "Passed" || return 1
  assert_no_result_check "$RESULTS_FILE" "Frontend" "npm audit (web)" || return 1
  assert_not_contains "failed root is not audited" "npm|$CASE_REPO/web|audit" "$FAKE_LOG" || return 1

  new_audit_case frontend_workspace
  cat >"$CASE_REPO/package.json" <<'EOF'
{"name":"root","private":true,"workspaces":["packages/*"]}
EOF
  printf '# yarn lockfile v1\n\n' >"$CASE_REPO/yarn.lock"
  mkdir -p "$CASE_REPO/packages/app"
  printf '{"name":"app","scripts":{"build":"vite build"}}\n' >"$CASE_REPO/packages/app/package.json"
  run_audit
  assert_eq "workspace audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn audit" "Passed" || return 1
  assert_no_result_check "$RESULTS_FILE" "Frontend" "install (packages/app)" || return 1
  assert_not_contains "workspace member is not audited separately" \
    "packages/app|" "$FAKE_LOG" || return 1
}

test_audit_yarn_modern_and_pnpm_scans() {
  new_audit_case yarn_modern
  printf '{"name":"modern","packageManager":"yarn@4.5.0","scripts":{"build":"echo ok"}}\n' >"$CASE_REPO/package.json"
  printf '__metadata:\n  version: 8\n' >"$CASE_REPO/yarn.lock"
  export FAKE_YARN_VERSION="4.5.0"
  run_audit
  assert_eq "yarn modern audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn npm audit" "Passed" || return 1
  assert_contains "yarn modern audit command" \
    "yarn|$CASE_REPO|npm audit --all --recursive" "$FAKE_LOG" || return 1
  assert_not_contains "yarn classic audit not used" \
    "audit --groups dependencies,devDependencies" "$FAKE_LOG" || return 1

  new_audit_case yarn_modern_corepack
  printf '{"name":"modern","packageManager":"yarn@4.5.0","scripts":{"build":"echo ok"}}\n' >"$CASE_REPO/package.json"
  printf '__metadata:\n  version: 8\n' >"$CASE_REPO/yarn.lock"
  export FAKE_YARN_VERSION="1.22.22"
  export FAKE_COREPACK_ENABLED="1"
  export FAKE_COREPACK_YARN_VERSION="4.5.0"
  run_audit
  assert_eq "corepack yarn modern audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "install" "Passed" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn npm audit" "Passed" || return 1
  assert_contains "corepack yarn install command" \
    "corepack|$CASE_REPO|yarn install --immutable" "$FAKE_LOG" || return 1
  assert_contains "corepack yarn modern audit command" \
    "corepack|$CASE_REPO|yarn npm audit --all --recursive" "$FAKE_LOG" || return 1

  new_audit_case yarn_classic
  printf '{"name":"classic","scripts":{"build":"echo ok"}}\n' >"$CASE_REPO/package.json"
  printf '# yarn lockfile v1\n\n' >"$CASE_REPO/yarn.lock"
  export FAKE_YARN_VERSION="1.22.22"
  run_audit
  assert_eq "yarn classic audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "yarn audit" "Passed" || return 1
  assert_contains "yarn classic audit command" \
    "yarn|$CASE_REPO|audit --groups dependencies,devDependencies" "$FAKE_LOG" || return 1

  new_audit_case pnpm_scan
  printf '{"name":"pnpm-app","scripts":{"build":"vite build"}}\n' >"$CASE_REPO/package.json"
  printf "lockfileVersion: '9.0'\n" >"$CASE_REPO/pnpm-lock.yaml"
  export FAKE_PNPM_VERSION="9.0.0"
  run_audit
  assert_eq "pnpm audit exit" "0" "$AUDIT_RC" || return 1
  assert_result "$RESULTS_FILE" "Frontend" "pnpm audit" "Passed" || return 1
  assert_contains "pnpm audit command" \
    "pnpm|$CASE_REPO|audit --audit-level=high" "$FAKE_LOG" || return 1
}

test_audit_report_deterministic_and_cli() {
  new_audit_case report
  write_csproj "src/App.csproj"
  export AUDIT_REVISION="0123456789abcdef0123456789abcdef01234567"
  export AUDIT_BRANCH="master"
  export FAKE_DOTNET_VERSION="10.0.100"
  run_audit --report "$CASE_ROOT/report-one.md"
  assert_eq "first report audit exit" "0" "$AUDIT_RC" || return 1
  export FAKE_DOTNET_VERSION="11.0.101"
  export AUDIT_WORK_DIR="$CASE_ROOT/work2"
  run_audit --report "$CASE_ROOT/report-two.md"
  assert_eq "second report audit exit" "0" "$AUDIT_RC" || return 1

  if ! cmp -s "$CASE_ROOT/report-one.md" "$CASE_ROOT/report-two.md"; then
    echo "  FAIL: machine report differs across runs/machines" >&2
    diff -u "$CASE_ROOT/report-one.md" "$CASE_ROOT/report-two.md" >&2 || true
    return 1
  fi
  assert_contains "report revision metadata" \
    '| Ревизия | `0123456789abcdef0123456789abcdef01234567` |' "$CASE_ROOT/report-one.md" || return 1
  assert_contains "report branch metadata" '| Ветка | `master` |' "$CASE_ROOT/report-one.md" || return 1
  assert_contains "normalized SDK detail" 'dotnet CLI available' "$CASE_ROOT/report-one.md" || return 1
  assert_not_contains "no OS metadata" "Операционная система" "$CASE_ROOT/report-one.md" || return 1
  assert_not_contains "no Bash version metadata" "Bash" "$CASE_ROOT/report-one.md" || return 1
  assert_not_contains "no SDK patch version leak" "10.0.100" "$CASE_ROOT/report-one.md" || return 1
  assert_not_contains "no second SDK patch version leak" "11.0.101" "$CASE_ROOT/report-one.md" || return 1

  local rc=0
  bash "$SCRIPTS_DIR/audit.sh" --unknown >/dev/null 2>&1 || rc=$?
  assert_eq "unknown option exit" "2" "$rc" || return 1
  rc=0
  bash "$SCRIPTS_DIR/audit.sh" --report >/dev/null 2>&1 || rc=$?
  assert_eq "missing report path exit" "2" "$rc" || return 1
  rc=0
  bash "$SCRIPTS_DIR/audit.sh" --help >/dev/null 2>&1 || rc=$?
  assert_eq "help exit" "0" "$rc" || return 1
}

# ---------------------------------------------------------------------------
# publish-audit-report.sh tests
# ---------------------------------------------------------------------------

PUBLISH_ROOT=""
PUBLISH_REPO=""
PUBLISH_REMOTE=""
PUBLISH_OUT=""
PUBLISH_RC=0

new_publish_case() {
  local name=$1
  PUBLISH_ROOT="$TMP_ROOT/publish-$name"
  PUBLISH_REPO="$PUBLISH_ROOT/repo"
  PUBLISH_REMOTE="$PUBLISH_ROOT/remote.git"
  mkdir -p "$PUBLISH_REPO/scripts" "$PUBLISH_REPO/.github" "$PUBLISH_REPO/docs/audits/generated"
  cp -- "$SCRIPTS_DIR/publish-audit-report.sh" "$PUBLISH_REPO/scripts/publish-audit-report.sh"
  printf 'old machine report\n' >"$PUBLISH_REPO/docs/audits/generated/latest.md"
  printf '## Pull request template\n' >"$PUBLISH_REPO/.github/pull_request_template.md"

  git init -q --bare "$PUBLISH_REMOTE"
  git -C "$PUBLISH_REPO" init -q
  git -C "$PUBLISH_REPO" config user.name "Test User"
  git -C "$PUBLISH_REPO" config user.email "test@example.invalid"
  git -C "$PUBLISH_REPO" add -A
  git -C "$PUBLISH_REPO" commit -qm "initial fixture"
  git -C "$PUBLISH_REPO" branch -M master
  git -C "$PUBLISH_REPO" remote add origin "$PUBLISH_REMOTE"
  git -C "$PUBLISH_REPO" push -q -u origin master

  PUBLISH_SOURCE="$PUBLISH_ROOT/source.md"
  printf 'new machine report\n' >"$PUBLISH_SOURCE"
  PUBLISH_OUT="$PUBLISH_ROOT/publish.out"
  PUBLISH_LOG="$PUBLISH_ROOT/gh.log"
  : >"$PUBLISH_LOG"
  export FAKE_LOG="$PUBLISH_LOG"
  export GH_TOKEN="test-token"
  unset FAKE_EXISTING_PR FAKE_GH_BODY_OUT
  export PATH="$FAKEBIN:$ORIGINAL_PATH"
  PUBLISH_RC=0
}

run_publish() {
  PUBLISH_RC=0
  bash "$PUBLISH_REPO/scripts/publish-audit-report.sh" "$@" >"$PUBLISH_OUT" 2>&1 || PUBLISH_RC=$?
  return 0
}

test_publish_unchanged_is_noop() {
  new_publish_case unchanged
  printf 'old machine report\n' >"$PUBLISH_SOURCE"
  run_publish "$PUBLISH_SOURCE" master
  assert_eq "unchanged exit" "0" "$PUBLISH_RC" || return 1
  assert_contains "unchanged message" "unchanged" "$PUBLISH_OUT" || return 1
  [ -z "$(git -C "$PUBLISH_REMOTE" branch --list 'audit/machine-report')" ] || {
    echo "  FAIL: unchanged run created an automation branch" >&2
    return 1
  }
  [ ! -s "$PUBLISH_LOG" ] || {
    echo "  FAIL: unchanged run invoked gh" >&2
    return 1
  }
}

test_publish_creates_branch_commit_and_pr() {
  new_publish_case create
  local base_revision
  base_revision=$(git -C "$PUBLISH_REPO" rev-parse HEAD)
  export FAKE_GH_BODY_OUT="$PUBLISH_ROOT/pr-body.md"
  (cd -- "$PUBLISH_ROOT" && bash "$PUBLISH_REPO/scripts/publish-audit-report.sh" source.md master >"$PUBLISH_OUT" 2>&1)
  PUBLISH_RC=$?
  assert_eq "create exit" "0" "$PUBLISH_RC" || return 1
  assert_contains "create output" "Published machine report" "$PUBLISH_OUT" || return 1
  assert_eq "remote report content" "new machine report" \
    "$(git -C "$PUBLISH_REMOTE" show audit/machine-report:docs/audits/generated/latest.md)" || return 1
  local message
  message=$(git -C "$PUBLISH_REMOTE" log -1 --format=%B audit/machine-report)
  if [[ "$message" != *"для ревизии $base_revision."* ]]; then
    echo "  FAIL: commit message does not reference audited revision $base_revision: $message" >&2
    return 1
  fi
  assert_contains "gh pr create call" \
    "gh|pr create --base master --head audit/machine-report" "$PUBLISH_LOG" || return 1
  assert_contains "PR body revision" "ревизии \`$base_revision\`" "$FAKE_GH_BODY_OUT" || return 1
  assert_contains "PR body report path" "docs/audits/generated/latest.md" "$FAKE_GH_BODY_OUT" || return 1

  # A rerun on the default branch with the same report must be idempotent.
  git -C "$PUBLISH_REPO" checkout -q master
  local branch_before
  branch_before=$(git -C "$PUBLISH_REMOTE" rev-parse audit/machine-report)
  printf 'new machine report\n' >"$PUBLISH_SOURCE"
  run_publish "$PUBLISH_SOURCE" master
  assert_eq "idempotent rerun exit" "0" "$PUBLISH_RC" || return 1
  assert_contains "idempotent message" "did not change after all" "$PUBLISH_OUT" || return 1
  assert_eq "remote branch not advanced" "$branch_before" \
    "$(git -C "$PUBLISH_REMOTE" rev-parse audit/machine-report)" || return 1

  # With a changed report and an already-open PR, push and reuse the PR.
  git -C "$PUBLISH_REPO" checkout -q master
  printf 'third machine report\n' >"$PUBLISH_SOURCE"
  export FAKE_EXISTING_PR="42"
  : >"$PUBLISH_LOG"
  run_publish "$PUBLISH_SOURCE" master
  assert_eq "existing PR exit" "0" "$PUBLISH_RC" || return 1
  assert_contains "existing PR reuse" "Pull request #42 is already open" "$PUBLISH_OUT" || return 1
  assert_contains "gh pr list call" "gh|pr list --head audit/machine-report --base master" "$PUBLISH_LOG" || return 1
  assert_not_contains "no duplicate PR created" "gh|pr create" "$PUBLISH_LOG" || return 1
  assert_eq "remote report updated" "third machine report" \
    "$(git -C "$PUBLISH_REMOTE" show audit/machine-report:docs/audits/generated/latest.md)" || return 1
}

test_publish_validates_inputs_and_branches() {
  new_publish_case validation
  local remote_before
  remote_before=$(git -C "$PUBLISH_REMOTE" rev-parse master)

  run_publish
  assert_eq "missing args exit" "2" "$PUBLISH_RC" || return 1

  printf 'changed\n' >"$PUBLISH_SOURCE"
  run_publish "$PUBLISH_SOURCE"
  assert_eq "missing base exit" "2" "$PUBLISH_RC" || return 1

  run_publish "$PUBLISH_SOURCE" "--help"
  assert_eq "option-like base exit" "2" "$PUBLISH_RC" || return 1

  run_publish "$PUBLISH_SOURCE" master "--help"
  assert_eq "option-like automation branch exit" "2" "$PUBLISH_RC" || return 1

  run_publish "$PUBLISH_SOURCE" master "bad branch name"
  assert_eq "invalid automation branch exit" "2" "$PUBLISH_RC" || return 1

  run_publish "$PUBLISH_SOURCE" master master
  assert_eq "automation branch equal base exit" "2" "$PUBLISH_RC" || return 1

  run_publish "$PUBLISH_ROOT/does-not-exist.md" master
  assert_eq "missing report exit" "1" "$PUBLISH_RC" || return 1

  : >"$PUBLISH_ROOT/empty.md"
  run_publish "$PUBLISH_ROOT/empty.md" master
  assert_eq "empty report exit" "1" "$PUBLISH_RC" || return 1

  assert_eq "remote master untouched" "$remote_before" \
    "$(git -C "$PUBLISH_REMOTE" rev-parse master)" || return 1
  [ -z "$(git -C "$PUBLISH_REMOTE" branch --list 'audit/machine-report')" ] || {
    echo "  FAIL: invalid invocation created an automation branch" >&2
    return 1
  }
}

test_audit_shell_syntax() {
  local script
  for script in "$SCRIPTS_DIR"/*.sh "$SCRIPTS_DIR"/ci/*.sh "$TESTS_DIR"/*.sh; do
    [ -f "$script" ] || continue
    if ! bash -n "$script"; then
      echo "  FAIL: syntax error in $script" >&2
      return 1
    fi
  done
}

test_audit_workflow_publish_semantics() {
  local workflow="$REPO_ROOT/.github/workflows/audit-report.yml"
  if [ ! -f "$workflow" ]; then
    echo "  FAIL: missing workflow $workflow" >&2
    return 1
  fi

  # A failed audit must still publish the generated report while keeping the
  # audit job failed, and publishing must remain restricted to the default
  # branch without a pull_request_target trigger.
  assert_contains "publish runs on failed audit" \
    "always() &&" "$workflow" || return 1
  assert_contains "publish requires successful or failed audit" \
    "(needs.audit.result == 'success' || needs.audit.result == 'failure')" "$workflow" || return 1
  assert_contains "publish restricted to default branch" \
    "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)" "$workflow" || return 1
  assert_contains "publish has explicit write permissions" \
    "pull-requests: write" "$workflow" || return 1
  assert_contains "publish downloads artifacts" \
    "actions/download-artifact@" "$workflow" || return 1
  assert_contains "audit checkout drops credentials" \
    "persist-credentials: false" "$workflow" || return 1
  assert_not_contains "no untrusted pull_request_target trigger" \
    "pull_request_target" "$workflow" || return 1
  assert_not_contains "audit cannot be triggered by pull requests" \
    "pull_request:" "$workflow" || return 1
  assert_contains "workflow dispatch invokes publisher through env" \
    'bash scripts/publish-audit-report.sh' "$workflow" || return 1

  # Verify step-level behavior for a failed audit that already produced its
  # report: the report is uploaded unconditionally and the publish job runs
  # after failure while still depending on the failed audit job.
  local audit_job publish_job run_step upload_step
  audit_job=$(awk '/^  audit:/ { flag = 1 } /^  publish:/ { flag = 0 } flag' "$workflow")
  publish_job=$(awk '/^  publish:/ { flag = 1 } flag' "$workflow")
  run_step=$(printf '%s\n' "$audit_job" | awk '
    /- name: Run audit/ { flag = 1; next }
    flag && /^      - name:/ { exit }
    flag
  ')
  upload_step=$(printf '%s\n' "$audit_job" | awk '
    /- name: Upload audit artifacts/ { flag = 1; next }
    flag && /^      - name:/ { exit }
    flag
  ')

  assert_text_contains "audit run writes report before exiting" \
    "--report /tmp/smartcookbook-audit/latest.md" "$run_step" || return 1
  assert_text_contains "report upload runs after failed audit" \
    "if: always()" "$upload_step" || return 1
  assert_text_contains "report upload keeps generated report" \
    "path: /tmp/smartcookbook-audit" "$upload_step" || return 1
  assert_text_contains "publish job depends on audit" \
    "needs: audit" "$publish_job" || return 1
  assert_text_contains "publish downloads generated report" \
    "actions/download-artifact@" "$publish_job" || return 1
  assert_text_contains "publish passes generated report to publisher" \
    "/tmp/smartcookbook-audit/latest.md" "$publish_job" || return 1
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

run_test test_audit_shell_syntax
run_test test_audit_workflow_publish_semantics
run_test test_audit_work_dir_validation
run_test test_audit_nuget_project_only_and_vulnerable
run_test test_audit_nuget_multi_target_restore_status
run_test test_audit_vulnerability_scan_failures
run_test test_audit_yarn_scan_unavailable
run_test test_audit_frontend_multi_root_and_workspace_scanning
run_test test_audit_yarn_modern_and_pnpm_scans
run_test test_audit_report_deterministic_and_cli
run_test test_publish_unchanged_is_noop
run_test test_publish_creates_branch_commit_and_pr
run_test test_publish_validates_inputs_and_branches

echo
echo "Audit script tests passed: $PASSED, failed: $FAILED"
if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
exit 0
