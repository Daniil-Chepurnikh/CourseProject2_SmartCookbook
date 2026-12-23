#!/usr/bin/env bash
#
# Shared helpers for SmartCookbook quality checks.
#
# Sourced by scripts/ci/detect.sh, scripts/ci/backend.sh, scripts/ci/frontend.sh
# and scripts/audit.sh. Detection and check logic lives here once and is reused
# by CI, by the local audit run and by the audit workflow, so the three never
# drift apart.
#
# Results are appended to $AUDIT_RESULTS_FILE as TSV rows:
#
#   section <TAB> check <TAB> status <TAB> detail
#
# `status` is always one of:
#
#   Passed | Failed | Not Configured | Not Applicable | Not Verified
#
# A check that could not run is never reported as Passed.

# No `set -e` on purpose: a failing check has to be recorded and the remaining
# checks have to keep running.
set -uo pipefail

# Repository root, derived from the location of this file (scripts/ci/lib.sh).
AUDIT_REPO_ROOT="${AUDIT_REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"

# Node.js major version used when neither .nvmrc, .node-version nor
# engines.node declares one. Node 24 is the current LTS line.
AUDIT_DEFAULT_NODE_VERSION="${AUDIT_DEFAULT_NODE_VERSION:-24}"

# Creates the working directories and moves to the repository root, so that the
# relative paths produced by the detection helpers always resolve correctly.
# Never truncates an existing results file: backend.sh and frontend.sh append
# to the same file.
audit_init() {
  AUDIT_LOG_DIR="${AUDIT_LOG_DIR:-$(mktemp -d)}"
  AUDIT_RESULTS_FILE="${AUDIT_RESULTS_FILE:-$AUDIT_LOG_DIR/results.tsv}"
  mkdir -p -- "$AUDIT_LOG_DIR" "$(dirname -- "$AUDIT_RESULTS_FILE")"
  touch -- "$AUDIT_RESULTS_FILE"
  cd -- "$AUDIT_REPO_ROOT" || return 1
}

# record <section> <check> <status> [detail]
record() {
  local section=$1 check=$2 status=$3 detail=${4:-}
  detail=${detail//$'\t'/ }
  detail=${detail//$'\r'/ }
  detail=${detail//$'\n'/ }
  printf '%s\t%s\t%s\t%s\n' "$section" "$check" "$status" "$detail" >>"$AUDIT_RESULTS_FILE"
  printf '%-8s | %-26s | %-14s | %s\n' "$section" "$check" "$status" "$detail"
}

# run_check <section> <check> <cwd> <command> [args...]
# Runs the command inside <cwd>, captures its output into a log file and
# records the result.
run_check() {
  local section=$1 check=$2 cwd=$3
  shift 3
  local slug log status=0
  slug=$(printf '%s' "$check" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/-$//')
  log="$AUDIT_LOG_DIR/$slug.log"

  printf '$ (cd %s && %s)\n\n' "$cwd" "$*" >"$log"
  (
    cd -- "$cwd" && "$@"
  ) >>"$log" 2>&1 || status=$?

  if [ "$status" -eq 0 ]; then
    record "$section" "$check" "Passed" "log: $slug.log"
  else
    record "$section" "$check" "Failed" "exit=$status, log: $slug.log"
  fi
  return "$status"
}

# join_list <item>... -> space separated list, for compact detail messages.
join_list() {
  printf '%s ' "$@" | sed -e 's/ *$//'
}

# True when at least one check was recorded as Failed.
audit_has_failures() {
  awk -F'\t' '$3 == "Failed" { found = 1 } END { exit !found }' "$AUDIT_RESULTS_FILE"
}

# Renders the recorded results as a Markdown table.
render_markdown() {
  local file=${1:-$AUDIT_RESULTS_FILE}
  if [ ! -s "$file" ]; then
    echo "_No checks were recorded._"
    return 0
  fi
  echo "| Area | Check | Status | Detail |"
  echo "| --- | --- | --- | --- |"
  awk -F'\t' '
    NF >= 3 && $1 != "" {
      printf "| %s | %s | %s | %s |\n", $1, $2, $3, ($4 == "" ? "-" : $4)
    }
  ' "$file"
}

# ---------------------------------------------------------------------------
# File discovery
# ---------------------------------------------------------------------------

# Lists repository-relative file paths, ignoring generated and vendored trees.
# Uses the git index when available so that local build output is not audited.
audit_list_files() {
  if git -C "$AUDIT_REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$AUDIT_REPO_ROOT" ls-files -z
  else
    (
      cd -- "$AUDIT_REPO_ROOT" &&
        find . -type d \( -name .git -o -name node_modules -o -name dist -o -name bin -o -name obj \) -prune \
          -o -type f -print0
    )
  fi |
    tr '\0' '\n' |
    sed -e 's|^\./||' |
    grep -vE '(^|/)(node_modules|dist|build|bin|obj|coverage|TestResults)(/|$)' |
    grep -v '^$' || true
}

# ---------------------------------------------------------------------------
# Backend detection
# ---------------------------------------------------------------------------

backend_solutions() {
  audit_list_files | grep -iE '\.s(lsn|lnx)$' || true
}

backend_projects() {
  audit_list_files | grep -iE '\.csproj$' || true
}

backend_test_projects() {
  local project
  while IFS= read -r project; do
    [ -n "$project" ] || continue
    if [ -f "$AUDIT_REPO_ROOT/$project" ] &&
      grep -qiE 'Microsoft\.NET\.Test\.SDK|<IsTestProject>[[:space:]]*true' "$AUDIT_REPO_ROOT/$project"; then
      printf '%s\n' "$project"
    fi
  done < <(backend_projects)
}

# ---------------------------------------------------------------------------
# Frontend detection
# ---------------------------------------------------------------------------

# Minimal JSON field readers: enough for package.json without a jq dependency.
json_string_field() {
  # json_string_field <file> <key>
  tr '\n' ' ' <"$1" |
    grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" |
    head -n 1 |
    sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/'
}

json_has_key() {
  # json_has_key <file> <key>
  tr '\n' ' ' <"$1" | grep -qE "\"$2\"[[:space:]]*:"
}

json_has_script() {
  # json_has_script <file> <script-name>
  tr '\n' ' ' <"$1" |
    grep -qE "\"scripts\"[[:space:]]*:[[:space:]]*\{[^}]*\"$2\"[[:space:]]*:"
}

json_engines_node() {
  tr '\n' ' ' <"$1" |
    grep -oE '"engines"[[:space:]]*:[[:space:]]*\{[^}]*\}' |
    grep -oE '"node"[[:space:]]*:[[:space:]]*"[^"]*"' |
    head -n 1 |
    sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/'
}

# Prints every package.json that is not inside a generated directory.
frontend_manifests() {
  audit_list_files | grep -iE '(^|/)package\.json$' || true
}

# True when <manifest> belongs to a workspace root instead of being a project
# of its own. Workspace members are checked through their root, so a monorepo
# is never mistaken for a collection of independent projects.
frontend_is_workspace_member() {
  local manifest=$1 dir parent
  # The manifest of the workspace root itself is always a project root.
  [ "$manifest" = "package.json" ] && return 1

  dir=$(dirname -- "$manifest")
  while :; do
    if [ -f "$AUDIT_REPO_ROOT/$dir/package.json" ] &&
      json_has_key "$AUDIT_REPO_ROOT/$dir/package.json" workspaces; then
      return 0
    fi
    [ "$dir" = "." ] && break
    parent=$(dirname -- "$dir")
    [ "$parent" = "$dir" ] && break
    dir=$parent
  done
  return 1
}

# Prints npm | yarn | pnpm, or nothing when the package manager is ambiguous.
frontend_package_manager() {
  local dir=$1 declared
  declared=$(json_string_field "$dir/package.json" packageManager | cut -d'@' -f1)
  case $declared in
    npm | yarn | pnpm)
      printf '%s\n' "$declared"
      return 0
      ;;
  esac

  local found=()
  [ -f "$dir/pnpm-lock.yaml" ] && found+=(pnpm)
  [ -f "$dir/yarn.lock" ] && found+=(yarn)
  [ -f "$dir/package-lock.json" ] && found+=(npm)

  if [ "${#found[@]}" -eq 1 ]; then
    printf '%s\n' "${found[0]}"
  fi
}

# Prints the Node.js major version requested by the project, if any.
frontend_node_version() {
  local dir=$1 file value
  for file in .nvmrc .node-version; do
    if [ -f "$dir/$file" ]; then
      value=$(head -n 1 -- "$dir/$file" | tr -d ' \r\n')
      value=${value#v}
      if [ -n "$value" ]; then
        printf '%s\n' "${value%%.*}"
        return 0
      fi
    fi
  done

  if [ -f "$dir/package.json" ]; then
    value=$(json_engines_node "$dir/package.json" | grep -oE '[0-9]+' | head -n 1)
    if [ -n "$value" ]; then
      printf '%s\n' "$value"
      return 0
    fi
  fi

  return 1
}