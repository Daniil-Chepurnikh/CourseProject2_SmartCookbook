#!/usr/bin/env bash
#
# Local technical audit for SmartCookbook.
#
# Usage:
#   scripts/audit.sh                 run every check and print a summary
#   scripts/audit.sh --report FILE   additionally write a Markdown report
#   scripts/audit.sh --help          show help
#
# Backend and Frontend checks are delegated to scripts/ci, so CI, this script
# and the audit workflow share a single implementation. On top of that the
# script adds dependency vulnerability scans and a combined summary.
#
# Works in Git Bash on Windows and on Linux/macOS.
#
# Exit code:
#   0  every required check passed or was not configured
#   1  at least one required check failed or could not be verified, or the
#      work directory is unsafe
#   2  the script itself was invoked incorrectly

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=ci/lib.sh
. "$SCRIPT_DIR/ci/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/audit.sh [options]

Options:
  --report FILE   write a Markdown report to FILE
  -h, --help      show this help

Environment:
  AUDIT_WORK_DIR   dedicated directory for generated logs and results
                   (default: <repository root>/.audit). It must not be a
                   filesystem root, home directory, repository root, parent
                   of the repository, or a symlink. Inside the repository
                   only .audit is accepted.
  AUDIT_REVISION   revision to record in the report (default: git HEAD)
  AUDIT_BRANCH     branch to record in the report (default: git branch)

Checks are grouped into Backend and Frontend. A check that the repository is
not set up for is reported as "Not Configured", never as "Passed". A required
check that could not be completed is reported as "Not Verified" and makes the
audit exit non-zero, without pretending that vulnerabilities were found.
EOF
}

REPORT_FILE=""
while [ $# -gt 0 ]; do
  case $1 in
    --report)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "error: --report requires a non-empty path" >&2
        exit 2
      fi
      REPORT_FILE=$2
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Resolve the report path while still in the caller's directory: the main
# procedure below switches to the repository root so relative project paths
# work for all checks.
if [ -n "$REPORT_FILE" ]; then
  case $REPORT_FILE in
    /* | [A-Za-z]:[\\/]*) ;;
    *) REPORT_FILE="$(pwd -P)/$REPORT_FILE" ;;
  esac
fi

# ---------------------------------------------------------------------------
# Safe work directory
# ---------------------------------------------------------------------------

# Validates and prepares AUDIT_WORK_DIR. The script only ever removes its own
# *.log files from <work>/logs and truncates <work>/results.tsv, but a typo
# such as AUDIT_WORK_DIR=/ or AUDIT_WORK_DIR=$HOME must still be rejected
# instead of writing logs into an unrelated directory.
prepare_work_dir() {
  local requested=${AUDIT_WORK_DIR:-"$AUDIT_REPO_ROOT/.audit"}
  local repo_real work_real home_real logs results entry

  if [ -z "$requested" ]; then
    echo "error: AUDIT_WORK_DIR must not be empty" >&2
    return 1
  fi
  if [ -L "$requested" ]; then
    echo "error: AUDIT_WORK_DIR must not be a symbolic link: $requested" >&2
    return 1
  fi

  if ! repo_real=$(cd -- "$AUDIT_REPO_ROOT" 2>/dev/null && pwd -P); then
    echo "error: repository root does not exist: $AUDIT_REPO_ROOT" >&2
    return 1
  fi

  if ! mkdir -p -- "$requested"; then
    echo "error: cannot create AUDIT_WORK_DIR: $requested" >&2
    return 1
  fi
  if [ ! -d "$requested" ]; then
    echo "error: AUDIT_WORK_DIR is not a directory: $requested" >&2
    return 1
  fi
  if ! work_real=$(cd -- "$requested" && pwd -P); then
    echo "error: cannot resolve AUDIT_WORK_DIR: $requested" >&2
    return 1
  fi

  case $work_real in
    / | // | /cygdrive | /[A-Za-z] | /[A-Za-z]/)
      echo "error: refusing to use a filesystem root as AUDIT_WORK_DIR: $work_real" >&2
      return 1
      ;;
  esac

  if [ "$work_real" = "$repo_real" ]; then
    echo "error: AUDIT_WORK_DIR must not be the repository root" >&2
    return 1
  fi
  # The repository must not live inside the work directory: an accidental
  # parent directory is almost certainly a typo and must never be cleaned.
  case $repo_real in
    "$work_real"/*)
      echo "error: AUDIT_WORK_DIR must not be a parent of the repository: $work_real" >&2
      return 1
      ;;
  esac
  case $work_real in
    "$repo_real/.git" | "$repo_real/.git"/*)
      echo "error: AUDIT_WORK_DIR must not point inside .git" >&2
      return 1
      ;;
  esac
  if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    home_real=$(cd -- "$HOME" 2>/dev/null && pwd -P) || home_real=""
    if [ -n "$home_real" ] && [ "$work_real" = "$home_real" ]; then
      echo "error: refusing to use the home directory as AUDIT_WORK_DIR" >&2
      return 1
    fi
  fi
  case $work_real in
    "$repo_real"/*)
      case $work_real in
        "$repo_real/.audit" | "$repo_real/.audit"/*) ;;
        *)
          echo "error: AUDIT_WORK_DIR inside the repository must be .audit or a subdirectory of .audit" >&2
          return 1
          ;;
      esac
      ;;
  esac

  logs="$work_real/logs"
  results="$work_real/results.tsv"
  if [ -L "$logs" ] || { [ -e "$logs" ] && [ ! -d "$logs" ]; }; then
    echo "error: refusing unsafe logs path in AUDIT_WORK_DIR: $logs" >&2
    return 1
  fi
  if [ -L "$results" ] || { [ -e "$results" ] && [ ! -f "$results" ]; }; then
    echo "error: refusing unsafe results path in AUDIT_WORK_DIR: $results" >&2
    return 1
  fi

  if ! mkdir -p -- "$logs"; then
    echo "error: cannot create audit log directory: $logs" >&2
    return 1
  fi

  # Remove stale check logs without recursively deleting anything. Regular
  # files and symbolic links only; directories and unrelated files stay.
  for entry in "$logs"/*.log; do
    if [ -f "$entry" ] || [ -L "$entry" ]; then
      rm -f -- "$entry" || return 1
    fi
  done
  if ! : >"$results"; then
    echo "error: cannot write audit results file: $results" >&2
    return 1
  fi

  AUDIT_REPO_ROOT=$repo_real
  AUDIT_WORK_DIR=$work_real
  AUDIT_LOG_DIR=$logs
  AUDIT_RESULTS_FILE=$results
  export AUDIT_REPO_ROOT AUDIT_WORK_DIR AUDIT_LOG_DIR AUDIT_RESULTS_FILE
}

if ! prepare_work_dir; then
  exit 1
fi

# ---------------------------------------------------------------------------
# Dependency vulnerability scans
# ---------------------------------------------------------------------------

# `dotnet list package --vulnerable` exits with 0 even when vulnerable packages
# are found, so its output has to be inspected instead of trusting the status.
# DOTNET_CLI_UI_LANGUAGE keeps the wording stable regardless of the locale of
# the machine running the audit.
scan_nuget_vulnerabilities() {
  local target=$1 suffix=${2:-}
  local label="NuGet vulnerabilities$suffix"
  local slug log status=0
  slug=$(printf '%s' "$target" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/^-//; s/-$//')
  [ -n "$slug" ] || slug="project"
  log="$AUDIT_LOG_DIR/nuget-vulnerabilities-$slug.log"

  printf '$ dotnet list %s package --vulnerable --include-transitive\n\n' "$target" >"$log"
  DOTNET_CLI_UI_LANGUAGE=en \
    dotnet list "$target" package --vulnerable --include-transitive >>"$log" 2>&1 || status=$?

  if [ "$status" -ne 0 ]; then
    record "Backend" "$label" "Not Verified" "scan failed with exit=$status, log: $(basename -- "$log")"
  elif grep -qiE 'has the following vulnerable packages|contains the following vulnerable packages' "$log"; then
    record "Backend" "$label" "Failed" "vulnerable packages found, log: $(basename -- "$log")"
  elif grep -qiE 'does not contain any vulnerable packages|no vulnerable packages' "$log"; then
    record "Backend" "$label" "Passed" "no vulnerable packages found, log: $(basename -- "$log")"
  else
    record "Backend" "$label" "Not Verified" "unrecognised output, log: $(basename -- "$log")"
  fi
}

# Runs the audit command of the package manager itself: these tools do exit
# non-zero when vulnerabilities at or above the requested level are found.
scan_node_vulnerabilities() {
  local root=$1 suffix=$2 pm=$3
  local major runner_str check_name
  local runner=()

  case $pm in
    npm)
      run_check "Frontend" "npm audit$suffix" "$root" npm audit --audit-level=high
      ;;
    yarn)
      major=$(frontend_yarn_major "$root")
      if ! runner_str=$(frontend_yarn_runner "$root" "$major"); then
        record "Frontend" "yarn audit$suffix" "Not Verified" \
          "Yarn $major is unavailable for $root"
        return 0
      fi
      read -r -a runner <<<"$runner_str"
      if [ "$major" -ge 2 ]; then
        # Yarn Modern: --all covers every workspace in the project and
        # --recursive extends the scan to transitive dependencies.
        check_name="yarn npm audit$suffix"
        run_check "Frontend" "$check_name" "$root" "${runner[@]}" npm audit --all --recursive
      else
        check_name="yarn audit$suffix"
        run_check "Frontend" "$check_name" "$root" "${runner[@]}" audit --groups dependencies,devDependencies
      fi
      ;;
    pnpm)
      if ! runner_str=$(frontend_pnpm_runner "$root"); then
        record "Frontend" "pnpm audit$suffix" "Not Verified" "pnpm is unavailable for $root"
        return 0
      fi
      read -r -a runner <<<"$runner_str"
      run_check "Frontend" "pnpm audit$suffix" "$root" "${runner[@]}" audit --audit-level=high
      ;;
    *)
      record "Frontend" "dependency audit$suffix" "Not Configured" \
        "no supported package manager determined for $root"
      ;;
  esac
}

# True when the given check was recorded with the given status.
check_succeeded() {
  local section=$1 name=$2
  awk -F'\t' -v s="$section" -v n="$name" \
    '$1 == s && $2 == n && $3 == "Passed" { found = 1 } END { exit !found }' \
    "$AUDIT_RESULTS_FILE"
}

# True when a required check failed or could not be verified. `Not Verified`
# stays a distinct status in the report, but it must not allow the audit to
# finish successfully because a mandatory scan did not actually run.
audit_has_blocking_results() {
  [ -f "$AUDIT_RESULTS_FILE" ] || return 1
  awk -F'\t' '$3 == "Failed" || $3 == "Not Verified" { found = 1 } END { exit !found }' \
    "$AUDIT_RESULTS_FILE"
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

revision() {
  if [ -n "${AUDIT_REVISION:-}" ]; then
    printf '%s' "$AUDIT_REVISION"
    return 0
  fi
  git -C "$AUDIT_REPO_ROOT" rev-parse HEAD 2>/dev/null || echo "unknown"
}

branch_name() {
  if [ -n "${AUDIT_BRANCH:-}" ]; then
    printf '%s' "$AUDIT_BRANCH"
    return 0
  fi
  git -C "$AUDIT_REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown"
}

# Markdown table cell: collapse line breaks, escape pipes, avoid backticks
# breaking inline code spans in metadata values.
markdown_cell() {
  printf '%s' "$1" | tr '\r\n' '  ' | sed -e 's/|/\\|/g; s/`/'"'"'/g'
}

# Removes machine-dependent details (SDK/Node patch versions) from a copy of
# the results, so the generated report depends only on tracked repository
# content and recorded check outcomes.
normalized_results() {
  awk -F'\t' 'BEGIN { OFS = "\t" }
    NF >= 3 && $1 != "" {
      detail = ($4 == "" ? "-" : $4)
      if ($1 == "Backend" && $2 == ".NET SDK" && $3 == "Passed") {
        detail = "dotnet CLI available"
      } else if ($1 == "Frontend" && $2 ~ /^Node\.js( \(.*\))?$/) {
        if ($3 == "Passed") {
          detail = "installed Node.js matches the requested major version"
        } else if ($3 == "Failed" && detail ~ /installed/) {
          detail = "installed Node.js does not match the requested major version"
        }
      }
      print $1, $2, $3, detail
    }
  ' "$AUDIT_RESULTS_FILE"
}

write_report() {
  local file=$1
  local normalized

  mkdir -p -- "$(dirname -- "$file")"

  normalized=$(normalized_results)
  {
    echo '# SmartCookbook — машинный технический отчёт'
    echo
    echo '> Файл формируется автоматически скриптом `scripts/audit.sh` и'
    echo '> перезаписывается при каждом аудите. Правки вручную теряются:'
    echo '> экспертные выводы нужно оформлять в `docs/audits/reports/`.'
    echo
    echo '| Параметр | Значение |'
    echo '| --- | --- |'
    printf '| Ревизия | `%s` |\n' "$(markdown_cell "$(revision)")"
    printf '| Ветка | `%s` |\n' "$(markdown_cell "$(branch_name)")"
    echo
    echo '## Результаты проверок'
    echo
    if [ -z "$normalized" ]; then
      echo '_Проверки не записаны._'
    else
      printf '%s\n' "$normalized" | awk -F'\t' '
        BEGIN {
          print "| Area | Check | Status | Detail |"
          print "| --- | --- | --- | --- |"
        }
        NF >= 3 {
          detail = ($4 == "" ? "-" : $4)
          gsub(/\|/, "\\|", detail)
          printf "| %s | %s | %s | %s |\n", $1, $2, $3, detail
        }
      '
    fi
    echo
    echo '## Пропущенные и непроверенные проверки'
    echo
    echo 'Проверки, не приведшие к подтверждённому результату. Они не считаются'
    echo 'успешно пройденными.'
    echo
    echo '| Область | Проверка | Состояние | Причина |'
    echo '| --- | --- | --- | --- |'
    if [ -n "$normalized" ]; then
      printf '%s\n' "$normalized" | awk -F'\t' '
        NF >= 3 && $3 != "Passed" {
          detail = ($4 == "" ? "-" : $4)
          gsub(/\|/, "\\|", detail)
          printf "| %s | %s | %s | %s |\n", $1, $2, $3, detail
        }
      '
    fi
    echo
    echo '## Ограничения аудита'
    echo
    echo '- Автоматические проверки покрывают только то, что реально настроено'
    echo '  в репозитории: сборку, форматирование, тесты и анализ уязвимостей.'
    echo '- Архитектура, качество кода, безопасность браузерного кода, контракты'
    echo '  API и доступность интерфейса автоматикой не оцениваются; для этого'
    echo '  нужен экспертный аудит по `docs/audits/METHODOLOGY.md`.'
    echo '- Направления, помеченные `Not Configured` или `Not Implemented`,'
    echo '  означают отсутствие соответствующей части приложения, а не её'
    echo '  исправность.'
    echo '- Ссылки вида `log: <имя>` указывают на файлы в каталоге артефактов'
    echo '  запуска workflow или в локальном каталоге `.audit/logs/`; в'
    echo '  репозиторий логи не попадают.'
    echo
    echo '## Постоянные ссылки на проверки'
    echo
    echo '- [CI](../../../.github/workflows/ci.yml)'
    echo '- [CodeQL](../../../.github/workflows/codeql.yml)'
    echo '- [Dependency Review](../../../.github/workflows/dependency-review.yml)'
    echo '- [Аудиторский workflow](../../../.github/workflows/audit-report.yml)'
  } >"$file"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
  if ! cd -- "$AUDIT_REPO_ROOT"; then
    echo "error: cannot enter repository root: $AUDIT_REPO_ROOT" >&2
    return 1
  fi

  echo "SmartCookbook audit"
  echo "Repository: $AUDIT_REPO_ROOT"
  echo "Revision:   $(revision)"
  echo "Logs:       $AUDIT_LOG_DIR"
  echo

  local backend_rc=0 frontend_rc=0

  echo '--- Backend ---'
  bash "$SCRIPT_DIR/ci/backend.sh" || backend_rc=$?
  echo

  echo '--- Frontend ---'
  bash "$SCRIPT_DIR/ci/frontend.sh" || frontend_rc=$?
  echo

  # Vulnerability scans only make sense for a target whose restore/install
  # succeeded. Check names match the per-target labels emitted by the scripts.
  echo '--- Dependencies ---'

  local targets=() target count suffix
  while IFS= read -r target; do
    [ -n "$target" ] && targets+=("$target")
  done < <(backend_targets)
  count=${#targets[@]}

  if [ "$count" -eq 0 ]; then
    record "Backend" "NuGet vulnerabilities" "Not Configured" "no .sln/.slnx or .csproj found"
  else
    for target in "${targets[@]}"; do
      suffix=$(check_label_suffix "$count" "$target")
      if check_succeeded "Backend" "restore$suffix"; then
        scan_nuget_vulnerabilities "$target" "$suffix"
      else
        record "Backend" "NuGet vulnerabilities$suffix" "Not Verified" \
          "restore did not succeed for $target"
      fi
    done
  fi

  local roots=() manifest root
  while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    frontend_is_workspace_member "$manifest" && continue
    roots+=("$(dirname -- "$manifest")")
  done <<<"$(frontend_manifests)"
  count=${#roots[@]}

  if [ "$count" -eq 0 ]; then
    record "Frontend" "dependency audit" "Not Configured" "no package.json found"
  else
    for root in "${roots[@]}"; do
      suffix=$(check_label_suffix "$count" "$root")
      if ! check_succeeded "Frontend" "install$suffix"; then
        record "Frontend" "dependency audit$suffix" "Not Verified" \
          "dependency installation did not succeed for $root"
        continue
      fi
      scan_node_vulnerabilities "$root" "$suffix" "$(frontend_package_manager "$root" || true)"
    done
  fi
  echo

  echo '--- Summary ---'
  render_markdown "$AUDIT_RESULTS_FILE"
  echo

  if [ -n "$REPORT_FILE" ]; then
    write_report "$REPORT_FILE"
    echo "Report written to: $REPORT_FILE"
  fi

  if [ "$backend_rc" -ne 0 ] || [ "$frontend_rc" -ne 0 ] ||
    audit_has_blocking_results; then
    echo
    echo "Audit finished with failures or unverified required checks. See $AUDIT_LOG_DIR for details."
    return 1
  fi

  echo
  echo "Audit finished without failures."
  return 0
}

main "$@"
exit $?
