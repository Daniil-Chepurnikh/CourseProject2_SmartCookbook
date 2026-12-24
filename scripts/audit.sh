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
#   1  at least one required check failed
#   2  the script itself was invoked incorrectly

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./ci/lib.sh
. "$SCRIPT_DIR/ci/lib.sh"

usage() {
  cat <<'EOF'
Usage: scripts/audit.sh [options]

Options:
  --report FILE   write a Markdown report to FILE
  -h, --help      show this help

Environment:
  AUDIT_WORK_DIR  directory for logs and intermediate results
                  (default: <repository root>/.audit)

Checks are grouped into Backend and Frontend. A check that the repository is
not set up for is reported as "Not Configured", never as "Passed".
EOF
}

REPORT_FILE=""
while [ $# -gt 0 ]; do
  case $1 in
    --report)
      if [ $# -lt 2 ]; then
        echo "error: --report requires a path" >&2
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

AUDIT_WORK_DIR="${AUDIT_WORK_DIR:-$AUDIT_REPO_ROOT/.audit}"
export AUDIT_LOG_DIR="$AUDIT_WORK_DIR/logs"
export AUDIT_RESULTS_FILE="$AUDIT_WORK_DIR/results.tsv"

rm -rf -- "$AUDIT_LOG_DIR"
mkdir -p -- "$AUDIT_LOG_DIR"
: >"$AUDIT_RESULTS_FILE"

# ---------------------------------------------------------------------------
# Dependency vulnerability scans
# ---------------------------------------------------------------------------

# `dotnet list package --vulnerable` exits with 0 even when vulnerable packages
# are found, so its output has to be inspected instead of trusting the status.
# DOTNET_CLI_UI_LANGUAGE keeps the wording stable regardless of the locale of
# the machine running the audit.
scan_nuget_vulnerabilities() {
  local target=$1 log slug status=0
  slug=$(printf '%s' "$target" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/-$//')
  log="$AUDIT_LOG_DIR/nuget-vulnerabilities-$slug.log"

  printf '$ dotnet list %s package --vulnerable --include-transitive\n\n' "$target" >"$log"
  DOTNET_CLI_UI_LANGUAGE=en \
    dotnet list "$target" package --vulnerable --include-transitive >>"$log" 2>&1 || status=$?

  if [ "$status" -ne 0 ]; then
    record "Backend" "NuGet vulnerabilities" "Not Verified" "scan failed with exit=$status"
  elif grep -qiE 'has the following vulnerable packages|contains the following vulnerable packages' "$log"; then
    record "Backend" "NuGet vulnerabilities" "Failed" "vulnerable packages found, see $(basename -- "$log")"
  elif grep -qiE 'does not contain any vulnerable packages|no vulnerable packages' "$log"; then
    record "Backend" "NuGet vulnerabilities" "Passed" "no vulnerable packages found"
  else
    record "Backend" "NuGet vulnerabilities" "Not Verified" "unrecognised output, see $(basename -- "$log")"
  fi
}

# Runs the audit command of the package manager itself: these tools do exit
# non-zero when vulnerabilities at or above the requested level are found.
scan_node_vulnerabilities() {
  local root=$1 pm=$2

  case $pm in
    npm) run_check "Frontend" "npm audit" "$root" npm audit --audit-level=high ;;
    yarn) run_check "Frontend" "yarn audit" "$root" yarn audit --groups dependencies,devDependencies ;;
    pnpm) run_check "Frontend" "pnpm audit" "$root" pnpm audit --audit-level=high ;;
    *)
      record "Frontend" "dependency audit" "Not Configured" "no package manager determined for $root"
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

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

revision() {
  git -C "$AUDIT_REPO_ROOT" rev-parse HEAD 2>/dev/null || echo "unknown"
}

branch_name() {
  git -C "$AUDIT_REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown"
}

tool_version() {
  # tool_version <command> -> version, "unknown" or "not installed"
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "not installed"
    return
  fi
  local value
  value=$("$1" --version 2>/dev/null | head -n 1)
  echo "${value:-unknown}"
}

write_report() {
  local file=$1
  local root

  mkdir -p -- "$(dirname -- "$file")"

  {
    echo '# SmartCookbook — машинный технический отчёт'
    echo
    echo '> Файл формируется автоматически скриптом `scripts/audit.sh` и'
    echo '> перезаписывается при каждом аудите. Правки вручную теряются:'
    echo '> экспертные выводы нужно оформлять в `docs/audits/reports/`.'
    echo
    echo '| Параметр | Значение |'
    echo '| --- | --- |'
    echo "| Ревизия | \`$(revision)\` |"
    echo "| Ветка | \`$(branch_name)\` |"
    echo "| Операционная система | $(uname -srm 2>/dev/null || echo unknown) |"
    echo "| Bash | $BASH_VERSION |"
    echo "| .NET SDK | $(tool_version dotnet) |"
    echo "| Node.js | $(tool_version node) |"
    echo "| npm | $(tool_version npm) |"
    echo "| Yarn | $(tool_version yarn) |"
    echo "| pnpm | $(tool_version pnpm) |"
    echo
    echo '## Результаты проверок'
    echo
    render_markdown "$AUDIT_RESULTS_FILE"
    echo
    echo '## Пропущенные и непроверенные проверки'
    echo
    echo 'Проверки, не приведшие к подтверждённому результату. Они не считаются'
    echo 'успешно пройденными.'
    echo
    echo '| Область | Проверка | Состояние | Причина |'
    echo '| --- | --- | --- | --- |'
    awk -F'\t' '
      NF >= 3 && $1 != "" && $3 != "Passed" {
        printf "| %s | %s | %s | %s |\n", $1, $2, $3, ($4 == "" ? "-" : $4)
      }
    ' "$AUDIT_RESULTS_FILE"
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
  echo "SmartCookbook audit"
  echo "Repository: $AUDIT_REPO_ROOT"
  echo "Revision:   $(revision)"
  echo "Logs:       $AUDIT_LOG_DIR"
  echo

  echo '--- Backend ---'
  bash "$SCRIPT_DIR/ci/backend.sh"
  echo

  echo '--- Frontend ---'
  bash "$SCRIPT_DIR/ci/frontend.sh"
  echo

  # Vulnerability scans only make sense when the corresponding stack restored
  # or installed successfully.
  echo '--- Dependencies ---'
  if check_succeeded "Backend" "restore"; then
    local target
    while IFS= read -r target; do
      [ -n "$target" ] || continue
      scan_nuget_vulnerabilities "$target"
    done < <(backend_solutions)
  else
    record "Backend" "NuGet vulnerabilities" "Not Verified" "restore did not succeed"
  fi

  local manifest root scanned=false
  while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    frontend_is_workspace_member "$manifest" && continue
    root=$(dirname -- "$manifest")
    if check_succeeded "Frontend" "install"; then
      scan_node_vulnerabilities "$root"
      scanned=true
    fi
  done <<<"$(frontend_manifests)"

  if [ "$scanned" = false ] && ! check_succeeded "Frontend" "install"; then
    if [ -z "$(frontend_manifests)" ]; then
      record "Frontend" "dependency audit" "Not Configured" "no package.json found"
    else
      record "Frontend" "dependency audit" "Not Verified" "dependency installation did not succeed"
    fi
  fi
  echo

  echo '--- Summary ---'
  render_markdown "$AUDIT_RESULTS_FILE"
  echo

  if [ -n "$REPORT_FILE" ]; then
    write_report "$REPORT_FILE"
    echo "Report written to: $REPORT_FILE"
  fi

  if audit_has_failures; then
    echo
    echo "Audit finished with failures. See $AUDIT_LOG_DIR for details."
    return 1
  fi

  echo
  echo "Audit finished without failures."
  return 0
}

main "$@"
exit $?