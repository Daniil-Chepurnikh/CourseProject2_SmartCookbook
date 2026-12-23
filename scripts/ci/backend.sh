#!/usr/bin/env bash
#
# Backend (C# / .NET) quality checks.
#
# Usage: scripts/ci/backend.sh
#
# Appends results to $AUDIT_RESULTS_FILE (see lib.sh) and exits non-zero when a
# required check fails or when the .NET SDK is unavailable. Checks that the
# repository is not set up for yet are reported as "Not Configured", never as
# Passed.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./lib.sh
. "$SCRIPT_DIR/lib.sh"

SECTION="Backend"

main() {
  audit_init

  if ! command -v dotnet >/dev/null 2>&1; then
    record "$SECTION" ".NET SDK" "Not Verified" "dotnet CLI is not available on this machine"
    return 1
  fi
  record "$SECTION" ".NET SDK" "Passed" "$(dotnet --version 2>/dev/null | head -n 1)"

  # Prefer solutions; fall back to individual projects so that a repository
  # without a solution file is still built completely.
  local targets=() item
  while IFS= read -r item; do
    [ -n "$item" ] && targets+=("$item")
  done < <(backend_solutions)

  if [ "${#targets[@]}" -eq 0 ]; then
    while IFS= read -r item; do
      [ -n "$item" ] && targets+=("$item")
    done < <(backend_projects)
    record "$SECTION" "Solution" "Not Configured" "no .sln/.slnx found; building project files directly"
  else
    record "$SECTION" "Solution" "Passed" "$(join_list "${targets[@]}")"
  fi

  if [ "${#targets[@]}" -eq 0 ]; then
    record "$SECTION" "Build" "Not Configured" "no .sln/.slnx or .csproj found"
    record "$SECTION" "Tests" "Not Configured" "no .NET project found"
    return 0
  fi

  for target in "${targets[@]}"; do
    run_check "$SECTION" "restore" "$AUDIT_REPO_ROOT" dotnet restore "$target"
    run_check "$SECTION" "build (Release)" "$AUDIT_REPO_ROOT" \
      dotnet build "$target" --configuration Release --no-restore
    run_check "$SECTION" "format" "$AUDIT_REPO_ROOT" \
      dotnet format "$target" --verify-no-changes --no-restore
  done

  local tests=()
  while IFS= read -r item; do
    [ -n "$item" ] && tests+=("$item")
  done < <(backend_test_projects)

  if [ "${#tests[@]}" -eq 0 ]; then
    record "$SECTION" "Tests" "Not Configured" \
      "no test project found (Microsoft.NET.Test.Sdk or <IsTestProject>true)"
    return 0
  fi

  for project in "${tests[@]}"; do
    run_check "$SECTION" "test" "$AUDIT_REPO_ROOT" \
      dotnet test "$project" --configuration Release --verbosity normal
  done

  if audit_has_failures; then
    return 1
  fi
  return 0
}

main "$@"
exit $?