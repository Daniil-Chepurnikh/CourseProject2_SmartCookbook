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
#
# Coverage is produced by Coverlet when test projects reference
# coverlet.collector. Each test project writes to its own results directory and
# ReportGenerator (pinned in .config/dotnet-tools.json) merges the Cobertura
# XML files into an HTML report, a merged Cobertura file and a text summary.
# Coverage never imposes a minimum threshold and is never reported as 0% when
# the repository has no test projects.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

SECTION="Backend"

coverage_slug() {
  local slug
  slug=$(printf '%s' "$1" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/^-//; s/-$//')
  if [ -z "$slug" ]; then
    slug="project"
  fi
  printf '%s\n' "$slug"
}

# Validates and prepares a clean coverage output directory. The directory
# itself must pass prepare_safe_output_dir(), the known output paths must not
# be symbolic links, and only those known output paths are removed. Unrelated
# files in the directory are never deleted, and stale reports from a previous
# run cannot be mistaken for the current run's results.
coverage_prepare() {
  local requested=${AUDIT_COVERAGE_DIR:-$AUDIT_LOG_DIR/coverage}
  local resolved sub

  resolved=$(prepare_safe_output_dir "$requested" "AUDIT_COVERAGE_DIR") || return 1

  for sub in TestResults report; do
    if [ -L "$resolved/$sub" ]; then
      echo "error: refusing to clean symbolic link in coverage directory: $resolved/$sub" >&2
      return 1
    fi
    if [ -e "$resolved/$sub" ] && [ ! -d "$resolved/$sub" ]; then
      echo "error: coverage output path is not a directory: $resolved/$sub" >&2
      return 1
    fi
  done
  if [ -L "$resolved/coverage-summary.md" ] ||
    { [ -e "$resolved/coverage-summary.md" ] && [ ! -f "$resolved/coverage-summary.md" ]; }; then
    echo "error: refusing to replace unsafe coverage summary path: $resolved/coverage-summary.md" >&2
    return 1
  fi

  rm -rf -- "$resolved/TestResults" "$resolved/report" || return 1
  rm -f -- "$resolved/coverage-summary.md" || return 1
  mkdir -p -- "$resolved/TestResults" || return 1
  AUDIT_COVERAGE_DIR=$resolved
  export AUDIT_COVERAGE_DIR
}

# Extracts an attribute value from the root <coverage> attributes stored in
# $1. Attribute values in Cobertura root elements never contain whitespace.
coverage_root_attr() {
  local root=$1 name=$2 token value
  for token in $root; do
    case $token in
      "$name"=*)
        value=${token#*=}
        value=${value%>}
        value=${value#\"}
        value=${value%\"}
        printf '%s\n' "$value"
        return 0
        ;;
    esac
  done
  return 1
}

coverage_percent() {
  local covered=$1 valid=$2
  awk -v covered="$covered" -v valid="$valid" '
    BEGIN {
      if (valid + 0 > 0) {
        printf "%.2f\n", covered * 100 / valid
      } else {
        print "n/a"
      }
    }
  '
}

# ReportGenerator is a .NET process, so MSYS/Git Bash paths such as /c/... must
# be passed in Windows form; Linux/macOS keep their native paths.
coverage_native_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s\n' "$1"
  fi
}

# Generates the ReportGenerator outputs from the per-project Coverlet results
# and records a Coverage row. Any missing Cobertura input, tool restore failure
# or ReportGenerator failure is recorded as Failed so it stays visible after
# successful tests.
generate_coverage_report() {
  local coverage_dir=$AUDIT_COVERAGE_DIR
  local report_dir="$coverage_dir/report"
  local reports=() report
  while IFS= read -r -d '' report; do
    reports+=("$report")
  done < <(find "$coverage_dir/TestResults" -type f -name '*.cobertura.xml' -print0 2>/dev/null | LC_ALL=C sort -z)

  if [ "${#reports[@]}" -eq 0 ]; then
    record "$SECTION" "Coverage" "Failed" \
      "dotnet test produced no Cobertura XML; ensure test projects reference coverlet.collector"
    return 1
  fi

  local tool_log="$AUDIT_LOG_DIR/Backend-coverage-tool-restore.log"
  printf '$ dotnet tool restore\n' >"$tool_log"
  if ! dotnet tool restore >>"$tool_log" 2>&1; then
    record "$SECTION" "Coverage" "Failed" \
      "dotnet tool restore failed for pinned ReportGenerator; log: $(basename -- "$tool_log")"
    return 1
  fi

  local reports_arg="" report_native
  for report in "${reports[@]}"; do
    report_native=$(coverage_native_path "$report") || {
      record "$SECTION" "Coverage" "Failed" "cannot resolve Cobertura report path: $report"
      return 1
    }
    if [ -z "$reports_arg" ]; then
      reports_arg=$report_native
    else
      reports_arg="$reports_arg;$report_native"
    fi
  done
  local target_arg
  target_arg=$(coverage_native_path "$report_dir") || {
    record "$SECTION" "Coverage" "Failed" "cannot resolve coverage report directory: $report_dir"
    return 1
  }

  if ! mkdir -p -- "$report_dir"; then
    record "$SECTION" "Coverage" "Failed" "cannot create coverage report directory: $report_dir"
    return 1
  fi

  local report_log="$AUDIT_LOG_DIR/Backend-coverage-report.log"
  {
    printf '$ dotnet tool run reportgenerator'
    printf ' %q' "-reports:$reports_arg" "-targetdir:$target_arg" "-reporttypes:Html;Cobertura;TextSummary"
    printf '\n'
  } >"$report_log"
  if ! dotnet tool run reportgenerator \
    "-reports:$reports_arg" \
    "-targetdir:$target_arg" \
    "-reporttypes:Html;Cobertura;TextSummary" >>"$report_log" 2>&1; then
    record "$SECTION" "Coverage" "Failed" \
      "ReportGenerator failed after tests; log: $(basename -- "$report_log")"
    return 1
  fi

  if [ ! -s "$report_dir/index.html" ] ||
    [ ! -s "$report_dir/Cobertura.xml" ] ||
    [ ! -s "$report_dir/Summary.txt" ]; then
    record "$SECTION" "Coverage" "Failed" \
      "ReportGenerator did not produce HTML, Cobertura and TextSummary outputs; log: $(basename -- "$report_log")"
    return 1
  fi

  local root lines_covered lines_valid branches_covered branches_valid
  root=$(tr '\n\r' '  ' <"$report_dir/Cobertura.xml" | grep -m 1 -oE '<coverage[[:space:]][^>]*' || true)
  lines_covered=$(coverage_root_attr "$root" lines-covered || true)
  lines_valid=$(coverage_root_attr "$root" lines-valid || true)
  branches_covered=$(coverage_root_attr "$root" branches-covered || true)
  branches_valid=$(coverage_root_attr "$root" branches-valid || true)

  if ! [[ $lines_covered =~ ^[0-9]+$ && $lines_valid =~ ^[0-9]+$ &&
    $branches_covered =~ ^[0-9]+$ && $branches_valid =~ ^[0-9]+$ ]]; then
    record "$SECTION" "Coverage" "Failed" \
      "merged Cobertura XML has no line/branch counters; log: $(basename -- "$report_log")"
    return 1
  fi

  local line_percent branch_percent line_display branch_display
  line_percent=$(coverage_percent "$lines_covered" "$lines_valid")
  branch_percent=$(coverage_percent "$branches_covered" "$branches_valid")
  if [ "$line_percent" = "n/a" ]; then
    line_display="n/a"
  else
    line_display="$line_percent%"
  fi
  if [ "$branch_percent" = "n/a" ]; then
    branch_display="n/a"
  else
    branch_display="$branch_percent%"
  fi

  local summary="$coverage_dir/coverage-summary.md"
  if ! {
    echo '### Backend coverage'
    echo ''
    printf -- '- **Line coverage:** %s (%s/%s)\n' "$line_display" "$lines_covered" "$lines_valid"
    printf -- '- **Branch coverage:** %s (%s/%s)\n' "$branch_display" "$branches_covered" "$branches_valid"
    # shellcheck disable=SC2016
    printf -- '- **Artifacts:** `backend-coverage` — HTML: `report/index.html`, merged Cobertura: `report/Cobertura.xml`, text summary: `report/Summary.txt`\n'
  } >"$summary"; then
    record "$SECTION" "Coverage" "Failed" "cannot write coverage summary: $summary"
    return 1
  fi

  record "$SECTION" "Coverage" "Passed" \
    "lines $line_display ($lines_covered/$lines_valid), branches $branch_display ($branches_covered/$branches_valid); artifact: backend-coverage (report/index.html)"
  return 0
}

main() {
  audit_init || return 1

  if ! command -v dotnet >/dev/null 2>&1; then
    record "$SECTION" ".NET SDK" "Not Verified" "dotnet CLI is not available on this machine"
    return 1
  fi
  record "$SECTION" ".NET SDK" "Passed" "$(dotnet --version 2>/dev/null | head -n 1)"

  local coverage_ready=0
  if coverage_prepare; then
    coverage_ready=1
  else
    record "$SECTION" "Coverage" "Failed" \
      "cannot prepare coverage output directory; set AUDIT_COVERAGE_DIR to a dedicated directory"
  fi

  # Prefer solutions; fall back to individual projects so that a repository
  # without a solution file is still built completely.
  local targets=() tests=() item
  while IFS= read -r item; do
    [ -n "$item" ] && targets+=("$item")
  done < <(backend_targets)
  while IFS= read -r item; do
    [ -n "$item" ] && tests+=("$item")
  done < <(backend_test_projects)

  if [ "${#targets[@]}" -eq 0 ]; then
    record "$SECTION" "Solution" "Not Configured" "no .sln/.slnx or .csproj found"
    record "$SECTION" "Build" "Not Configured" "no .sln/.slnx or .csproj found"
    record "$SECTION" "Tests" "Not Configured" "no .NET project found"
    if [ "$coverage_ready" -eq 1 ]; then
      record "$SECTION" "Coverage" "Not Configured" "no .NET test projects found"
    fi
    if audit_run_failed; then
      return 1
    fi
    return 0
  fi

  local solutions solution_list="" solution
  solutions=$(backend_solutions)
  if [ -n "$solutions" ]; then
    while IFS= read -r solution; do
      [ -n "$solution" ] || continue
      if [ -z "$solution_list" ]; then
        solution_list=$solution
      else
        solution_list="$solution_list $solution"
      fi
    done <<<"$solutions"
    record "$SECTION" "Solution" "Passed" "$solution_list"
  else
    record "$SECTION" "Solution" "Not Configured" \
      "no .sln/.slnx found; building project files directly: $(backend_projects | tr '\n' ' ' | sed -e 's/ *$//')"
  fi

  local target suffix
  for target in "${targets[@]}"; do
    suffix=$(check_label_suffix "${#targets[@]}" "$target")
    run_check "$SECTION" "restore$suffix" "$AUDIT_REPO_ROOT" dotnet restore "$target"
    run_check "$SECTION" "build (Release)$suffix" "$AUDIT_REPO_ROOT" \
      dotnet build "$target" --configuration Release --no-restore
    run_check "$SECTION" "format$suffix" "$AUDIT_REPO_ROOT" \
      dotnet format "$target" --verify-no-changes --no-restore
  done

  if [ "${#tests[@]}" -eq 0 ]; then
    record "$SECTION" "Tests" "Not Configured" \
      "no test project found (Microsoft.NET.Test.Sdk or <IsTestProject>true)"
    if [ "$coverage_ready" -eq 1 ]; then
      record "$SECTION" "Coverage" "Not Configured" "no .NET test projects found"
    fi
  else
    local project index=0 project_results
    for project in "${tests[@]}"; do
      suffix=$(check_label_suffix "${#tests[@]}" "$project")
      if [ "$coverage_ready" -eq 1 ]; then
        index=$((index + 1))
        project_results="$AUDIT_COVERAGE_DIR/TestResults/$(printf '%02d' "$index")-$(coverage_slug "$project")"
        run_check "$SECTION" "test$suffix" "$AUDIT_REPO_ROOT" \
          dotnet test "$project" --configuration Release --verbosity normal \
          "--collect:XPlat Code Coverage" \
          --results-directory "$project_results"
      else
        run_check "$SECTION" "test$suffix" "$AUDIT_REPO_ROOT" \
          dotnet test "$project" --configuration Release --verbosity normal
      fi
    done

    if [ "$coverage_ready" -eq 1 ]; then
      generate_coverage_report || true
    fi
  fi

  if audit_run_failed; then
    return 1
  fi
  return 0
}

main "$@"
exit $?
