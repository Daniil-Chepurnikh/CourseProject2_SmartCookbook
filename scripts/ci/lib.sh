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
# engines.node declares a concrete version. Node 24 is the current LTS line.
AUDIT_DEFAULT_NODE_VERSION="${AUDIT_DEFAULT_NODE_VERSION:-24}"

# Number of Failed rows recorded by the current script invocation. It is reset
# by audit_init so that a failure from an earlier run appended to the same
# results file can never leak into this run's exit code.
AUDIT_RUN_FAILURES="${AUDIT_RUN_FAILURES:-0}"

# Creates the working directories and moves to the repository root, so that the
# relative paths produced by the detection helpers always resolve correctly.
# Never truncates an existing results file: backend.sh and frontend.sh append
# to the same file.
audit_init() {
  AUDIT_LOG_DIR="${AUDIT_LOG_DIR:-$(mktemp -d)}"
  AUDIT_RESULTS_FILE="${AUDIT_RESULTS_FILE:-$AUDIT_LOG_DIR/results.tsv}"
  mkdir -p -- "$AUDIT_LOG_DIR" "$(dirname -- "$AUDIT_RESULTS_FILE")" || return 1
  touch -- "$AUDIT_RESULTS_FILE" || return 1
  AUDIT_RUN_FAILURES=0
  cd -- "$AUDIT_REPO_ROOT" || return 1
}

# record <section> <check> <status> [detail]
record() {
  local section=$1 check=$2 status=$3 detail=${4:-}
  section=${section//$'\t'/ }
  section=${section//$'\r'/ }
  section=${section//$'\n'/ }
  check=${check//$'\t'/ }
  check=${check//$'\r'/ }
  check=${check//$'\n'/ }
  detail=${detail//$'\t'/ }
  detail=${detail//$'\r'/ }
  detail=${detail//$'\n'/ }
  printf '%s\t%s\t%s\t%s\n' "$section" "$check" "$status" "$detail" >>"$AUDIT_RESULTS_FILE"
  if [ "$status" = "Failed" ]; then
    AUDIT_RUN_FAILURES=$((AUDIT_RUN_FAILURES + 1))
  fi
  printf '%-8s | %-26s | %-14s | %s\n' "$section" "$check" "$status" "$detail"
}

# True when the current script invocation recorded at least one Failed check.
audit_run_failed() {
  [ "${AUDIT_RUN_FAILURES:-0}" -gt 0 ]
}

# run_check <section> <check> <cwd> <command> [args...]
# Runs the command inside <cwd>, captures its output into a log file and
# records the result.
run_check() {
  local section=$1 check=$2 cwd=$3
  shift 3
  local slug log status=0
  slug=$(printf '%s-%s' "$section" "$check" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/^-//; s/-$//')
  [ -n "$slug" ] || slug="check"
  log="$AUDIT_LOG_DIR/$slug.log"

  {
    printf '$ (cd %q && ' "$cwd"
    printf '%q ' "$@"
    printf ')\n\n'
  } >"$log"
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
  if [ "$#" -eq 0 ]; then
    return 0
  fi
  printf '%s' "$1"
  shift
  local item
  for item in "$@"; do
    printf ' %s' "$item"
  done
}

# check_label_suffix <count> <value>
# Returns an empty suffix for a single item and " (<value>)" for several
# independent targets/projects, so that result rows and log names stay unique.
check_label_suffix() {
  if [ "$1" -gt 1 ]; then
    printf ' (%s)' "$2"
  fi
}

# True when at least one check was recorded as Failed in the results file.
audit_has_failures() {
  [ -f "$AUDIT_RESULTS_FILE" ] || return 1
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
      detail = ($4 == "" ? "-" : $4)
      gsub(/\|/, "\\|", detail)
      printf "| %s | %s | %s | %s |\n", $1, $2, $3, detail
    }
  ' "$file"
}

# ---------------------------------------------------------------------------
# File discovery
# ---------------------------------------------------------------------------

# Lists repository-relative file paths, ignoring generated and vendored trees.
# Uses the git index when available so that local build output is not audited.
# Output is sorted with a fixed locale so reports are deterministic.
audit_list_files() {
  {
    if git -C "$AUDIT_REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
      git -C "$AUDIT_REPO_ROOT" ls-files -z
    else
      (
        cd -- "$AUDIT_REPO_ROOT" &&
          find . -type d \( -name .git -o -name node_modules -o -name dist -o -name bin -o -name obj \) -prune \
            -o -type f -print0
      )
    fi &&
      true
  } |
    tr '\0' '\n' |
    sed -e 's|^\./||' |
    grep -vE '(^|/)(node_modules|dist|build|bin|obj|coverage|TestResults)(/|$)' |
    grep -v '^$' |
    LC_ALL=C sort -u || true
}

# ---------------------------------------------------------------------------
# Backend detection
# ---------------------------------------------------------------------------

backend_solutions() {
  audit_list_files | grep -iE '\.(sln|slnx)$' || true
}

backend_projects() {
  audit_list_files | grep -iE '\.csproj$' || true
}

# Prefer solutions; fall back to individual projects so that a repository
# without a solution file is still built completely.
backend_targets() {
  local solutions
  solutions=$(backend_solutions)
  if [ -n "$solutions" ]; then
    printf '%s\n' "$solutions"
  else
    backend_projects
  fi
}

backend_test_projects() {
  local project
  while IFS= read -r project; do
    [ -n "$project" ] || continue
    if [ -f "$AUDIT_REPO_ROOT/$project" ] &&
      grep -qiE 'Microsoft\.NET\.Test\.SDK|<IsTestProject>[[:space:]]*true[[:space:]]*</IsTestProject>' \
        "$AUDIT_REPO_ROOT/$project"; then
      printf '%s\n' "$project"
    fi
  done < <(backend_projects)
}

# ---------------------------------------------------------------------------
# Frontend detection
# ---------------------------------------------------------------------------

# Minimal JSON field readers. Node.js is used when available for correct JSON
# parsing; the shell fallback covers simple package.json files on machines
# without Node.js.

json_string_field() {
  # json_string_field <file> <key>
  local file=$1 key=$2
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      try {
        const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
        const value = data[process.argv[2]];
        if (typeof value === "string") process.stdout.write(value);
      } catch (_) {}
    ' "$file" "$key" 2>/dev/null
    return 0
  fi
  tr '\n' ' ' <"$file" |
    grep -oE "\"$key\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" |
    head -n 1 |
    sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/'
}

json_has_script() {
  # json_has_script <file> <script-name>
  local file=$1 script=$2
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      try {
        const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
        const scripts = data.scripts;
        const name = process.argv[2];
        process.exit(scripts && typeof scripts === "object" &&
          Object.prototype.hasOwnProperty.call(scripts, name) ? 0 : 1);
      } catch (_) {
        process.exit(1);
      }
    ' "$file" "$script" 2>/dev/null
    return $?
  fi
  tr '\n' ' ' <"$file" |
    grep -qE "\"scripts\"[[:space:]]*:[[:space:]]*\{[^}]*\"$script\"[[:space:]]*:"
}

json_engines_node() {
  local file=$1
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      try {
        const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
        const value = data.engines && data.engines.node;
        if (typeof value === "string") process.stdout.write(value);
      } catch (_) {}
    ' "$file" 2>/dev/null
    return 0
  fi
  tr '\n' ' ' <"$file" |
    grep -oE '"engines"[[:space:]]*:[[:space:]]*\{[^}]*\}' |
    grep -oE '"node"[[:space:]]*:[[:space:]]*"[^"]*"' |
    head -n 1 |
    sed -E 's/.*:[[:space:]]*"([^"]*)"$/\1/'
}

# Prints workspace patterns from package.json `workspaces` (array or
# `{ "packages": [...] }`), one per line.
json_workspaces() {
  local file=$1
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      try {
        const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
        let patterns = data.workspaces;
        if (patterns && !Array.isArray(patterns) && typeof patterns === "object") {
          patterns = patterns.packages;
        }
        if (Array.isArray(patterns)) {
          for (const item of patterns) {
            if (typeof item === "string" && item.length > 0) console.log(item);
          }
        }
      } catch (_) {}
    ' "$file" 2>/dev/null
    return 0
  fi
  tr '\n' ' ' <"$file" |
    grep -oE '"workspaces"[[:space:]]*:[[:space:]]*(\{[^}]*"packages"[[:space:]]*:[[:space:]]*\[[^]]*\]|\[[^]]*\])' |
    grep -oE '"[^"]+"' |
    sed -E 's/^"//; s/"$//' |
    grep -vE '^(workspaces|packages)$' || true
}

# Prints workspace patterns from pnpm-workspace.yaml, one per line.
pnpm_workspace_patterns() {
  local file=$1
  [ -f "$file" ] || return 0
  awk '
    /^[[:space:]]*packages[[:space:]]*:/ { in_packages = 1; next }
    in_packages && /^[[:space:]]*-[[:space:]]*/ {
      line = $0
      sub(/^[[:space:]]*-[[:space:]]*/, "", line)
      sub(/[[:space:]]*#.*$/, "", line)
      gsub(/^["'"'"']|["'"'"']$/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      if (line != "") print line
      next
    }
    in_packages && /^[^[:space:]#]/ { in_packages = 0 }
  ' "$file"
}

# Prints every package.json that is not inside a generated directory.
frontend_manifests() {
  audit_list_files | grep -iE '(^|/)package\.json$' || true
}

# Converts a workspace glob pattern to an extended regular expression.
# `**/` also matches zero directories, `*` and `?` never cross `/`.
glob_to_regex() {
  local pattern=$1 out="" i=0 c next len
  pattern=${pattern#./}
  pattern=${pattern%/}
  len=${#pattern}
  while [ "$i" -lt "$len" ]; do
    c=${pattern:i:1}
    case $c in
      '*')
        if [ "${pattern:i+1:1}" = "*" ]; then
          i=$((i + 1))
          next=${pattern:i+1:1}
          if [ "$next" = "/" ]; then
            i=$((i + 1))
            out+="(.*/)?"
          else
            out+=".*"
          fi
        else
          out+="[^/]*"
        fi
        ;;
      '?')
        out+="[^/]"
        ;;
      '.' | '+' | '(' | ')' | '[' | ']' | '{' | '}' | '^' | '$' | '|')
        out+="\\$c"
        ;;
      *)
        out+=$c
        ;;
    esac
    i=$((i + 1))
  done
  printf '%s' "$out"
}

# glob_matches <pattern> <path>
glob_matches() {
  local pattern=$1 path=$2 regex
  regex=$(glob_to_regex "$pattern")
  [[ $path =~ ^${regex}$ ]]
}

# True when <manifest> matches workspace patterns read from standard input.
# The patterns belong to the workspace root at <ancestor>.
workspace_patterns_match() {
  local ancestor=$1 manifest=$2
  local member_manifest member_dir matched=0 pattern negated

  if [ "$ancestor" = "." ]; then
    member_manifest=$manifest
  else
    member_manifest=${manifest#"$ancestor"/}
  fi
  member_dir=$(dirname -- "$member_manifest")

  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    pattern=${pattern#./}
    pattern=${pattern%/}
    case $pattern in
      '')
        continue
        ;;
      '!'*)
        negated=1
        pattern=${pattern#!}
        ;;
      *)
        negated=0
        ;;
    esac
    [ -n "$pattern" ] || continue
    if glob_matches "$pattern" "$member_dir" || glob_matches "$pattern" "$member_manifest"; then
      if [ "$negated" -eq 1 ]; then
        matched=0
      else
        matched=1
      fi
    fi
  done

  [ "$matched" -eq 1 ]
}

# True when <manifest> belongs to a workspace root instead of being a project
# of its own. Workspace members are checked through their root, so a monorepo
# is never mistaken for a collection of independent projects. Only packages
# actually matched by declared workspace patterns count as members.
frontend_is_workspace_member() {
  local manifest=$1 dir parent root_dir
  # The manifest of the repository root is always a project root.
  [ "$manifest" = "package.json" ] && return 1

  dir=$(dirname -- "$manifest")
  while :; do
    parent=$(dirname -- "$dir")
    # Stop once the filesystem root is reached or dir is already ".".
    [ "$parent" = "$dir" ] && break
    dir=$parent

    root_dir=$dir
    if [ "$root_dir" = "." ]; then
      root_dir=""
    fi

    if [ -f "$AUDIT_REPO_ROOT/${root_dir:+$root_dir/}package.json" ]; then
      if json_workspaces "$AUDIT_REPO_ROOT/${root_dir:+$root_dir/}package.json" |
        workspace_patterns_match "$dir" "$manifest"; then
        return 0
      fi
    fi
    if [ -f "$AUDIT_REPO_ROOT/${root_dir:+$root_dir/}pnpm-workspace.yaml" ]; then
      if pnpm_workspace_patterns "$AUDIT_REPO_ROOT/${root_dir:+$root_dir/}pnpm-workspace.yaml" |
        workspace_patterns_match "$dir" "$manifest"; then
        return 0
      fi
    fi
    [ "$dir" = "." ] && break
  done
  return 1
}

# Prints npm | yarn | pnpm, or another manager declared in packageManager so
# the caller can report it explicitly, or nothing when it is ambiguous.
frontend_package_manager() {
  local dir=$1 declared manager version
  if [ -f "$dir/package.json" ]; then
    declared=$(json_string_field "$dir/package.json" packageManager)
    if [ -n "$declared" ]; then
      manager=${declared%%@*}
      version=""
      if [ "$manager" != "$declared" ]; then
        version=${declared#*@}
      fi
      if [[ $manager =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ -n "$version" ]; then
        printf '%s\n' "$manager"
        return 0
      fi
    fi
  fi

  local found=()
  [ -f "$dir/pnpm-lock.yaml" ] && found+=(pnpm)
  [ -f "$dir/yarn.lock" ] && found+=(yarn)
  if [ -f "$dir/package-lock.json" ] || [ -f "$dir/npm-shrinkwrap.json" ]; then
    found+=(npm)
  fi

  if [ "${#found[@]}" -eq 1 ]; then
    printf '%s\n' "${found[0]}"
  fi
}

# Prints the lock file expected for <pm>, for diagnostics.
frontend_expected_lockfile() {
  case $1 in
    npm) printf 'package-lock.json or npm-shrinkwrap.json\n' ;;
    yarn) printf 'yarn.lock\n' ;;
    pnpm) printf 'pnpm-lock.yaml\n' ;;
  esac
}

# True when <dir> has a lock file suitable for frozen installation with <pm>.
frontend_has_lockfile() {
  local dir=$1 pm=$2
  case $pm in
    npm) [ -f "$dir/package-lock.json" ] || [ -f "$dir/npm-shrinkwrap.json" ] ;;
    yarn) [ -f "$dir/yarn.lock" ] ;;
    pnpm) [ -f "$dir/pnpm-lock.yaml" ] ;;
    *) return 1 ;;
  esac
}

# Prints a concrete Node.js major version from an LTS codename, if known.
node_major_from_lts_codename() {
  local name
  name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case $name in
    argon) printf '4\n' ;;
    boron) printf '6\n' ;;
    carbon) printf '8\n' ;;
    dubnium) printf '10\n' ;;
    erbium) printf '12\n' ;;
    fermium) printf '14\n' ;;
    gallium) printf '16\n' ;;
    hydrogen) printf '18\n' ;;
    iron) printf '20\n' ;;
    jod) printf '22\n' ;;
    krypton) printf '24\n' ;;
    *) return 1 ;;
  esac
}

# Normalises a major version string, prints it without leading zeros.
normalize_node_major() {
  local value=$1
  case $value in
    '' | *[!0-9]*) return 1 ;;
  esac
  value=$((10#$value))
  if [ "$value" -lt 1 ] || [ "$value" -gt 999 ]; then
    return 1
  fi
  printf '%s\n' "$value"
}

# Prints a major version from .nvmrc / .node-version content.
node_major_from_version_file_value() {
  local raw=$1 value major
  raw=${raw%%#*}
  raw=$(printf '%s' "$raw" | tr -d '\r' | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')
  [ -n "$raw" ] || return 1

  value=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')
  case $value in
    lts/*)
      node_major_from_lts_codename "${value#lts/}" && return 0
      return 1
      ;;
    lts-*)
      node_major_from_lts_codename "${value#lts-}" && return 0
      return 1
      ;;
    node | stable | current | latest | '*')
      return 1
      ;;
  esac

  value=${value#v}
  major=${value%%.*}
  major=${major//[[:space:]]/}
  normalize_node_major "$major"
}

# Prints a major version from an engines.node semver range.
node_major_from_engines_range() {
  local raw=$1 branch token op rest major
  raw=$(printf '%s' "$raw" | tr -d '\r')
  raw=$(printf '%s' "$raw" | sed -E 's/([<>]=?|\^|~|=)[[:space:]]+/\1/g; s/[[:space:]]+$//; s/^[[:space:]]+//')
  [ -n "$raw" ] || return 1

  # Use the first non-empty alternative; it describes the minimum supported
  # line and is the most conservative choice for a single CI Node.js version.
  branch=${raw%%||*}
  branch=$(printf '%s' "$branch" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  [ -n "$branch" ] || return 1
  case $branch in
    '*' | 'latest' | 'node' | 'stable' | 'current')
      return 1
      ;;
  esac

  for token in $branch; do
    op=""
    rest=$token
    case $rest in
      '>='*) op='>='; rest=${rest#>=} ;;
      '<='*) op='<='; rest=${rest#<=} ;;
      '>'*) op='>'; rest=${rest#>} ;;
      '<'*) op='<'; rest=${rest#<} ;;
      '^'*) op='^'; rest=${rest#^} ;;
      '~'*) op='~'; rest=${rest#~} ;;
      '='*) op='='; rest=${rest#=} ;;
    esac
    rest=${rest#v}
    rest=${rest#V}
    major=${rest%%.*}
    major=${major%%x}
    major=${major%%X}
    case $major in
      '' | *[!0-9]*) continue ;;
    esac
    major=$(normalize_node_major "$major") || continue
    case $op in
      '>' )
        # An exclusive lower bound requires at least the next major when no
        # concrete minimum is given (e.g. >18 -> 19).
        printf '%s\n' "$((major + 1))"
        return 0
        ;;
      '<' | '<=')
        # Upper bounds alone do not select a concrete runtime version.
        continue
        ;;
      *)
        printf '%s\n' "$major"
        return 0
        ;;
    esac
  done
  return 1
}

# Prints the Node.js major version requested by the project, if any.
frontend_node_version() {
  local dir=$1 file raw detected

  for file in .nvmrc .node-version; do
    if [ -f "$dir/$file" ]; then
      raw=$(head -n 1 -- "$dir/$file" | tr -d '\r')
      if detected=$(node_major_from_version_file_value "$raw"); then
        printf '%s\n' "$detected"
        return 0
      fi
    fi
  done

  if [ -f "$dir/package.json" ]; then
    raw=$(json_engines_node "$dir/package.json" || true)
    if [ -n "$raw" ] && detected=$(node_major_from_engines_range "$raw"); then
      printf '%s\n' "$detected"
      return 0
    fi
  fi

  return 1
}

# Prints the Yarn major version used by the project: 1 for Yarn Classic and a
# value >= 2 for Yarn Modern. Declarations and lockfile metadata take
# precedence over the globally installed yarn binary.
frontend_yarn_major() {
  local dir=$1 declared version major lockfile
  if [ -f "$dir/package.json" ]; then
    declared=$(json_string_field "$dir/package.json" packageManager)
    case $declared in
      yarn@*)
        version=${declared#yarn@}
        version=${version%%+*}
        major=${version%%.*}
        if [[ $major =~ ^[0-9]+$ ]]; then
          major=$((10#$major))
          if [ "$major" -ge 1 ]; then
            printf '%s\n' "$major"
            return 0
          fi
        fi
        ;;
    esac
  fi

  if [ -f "$dir/.yarnrc.yml" ] || [ -d "$dir/.yarn/releases" ]; then
    printf '2\n'
    return 0
  fi

  lockfile="$dir/yarn.lock"
  if [ -f "$lockfile" ]; then
    if grep -qE '^__metadata:|^# This file is generated by running "yarn install"' "$lockfile" 2>/dev/null; then
      printf '2\n'
      return 0
    fi
    version=$(grep -m 1 -oE '^# yarn lockfile v[0-9]+' "$lockfile" 2>/dev/null | grep -oE '[0-9]+$' || true)
    if [ -n "$version" ]; then
      if [ "$version" -eq 1 ]; then
        printf '1\n'
      else
        printf '2\n'
      fi
      return 0
    fi
  fi

  if command -v yarn >/dev/null 2>&1; then
    version=$(cd -- "$AUDIT_REPO_ROOT/$dir" 2>/dev/null && yarn --version 2>/dev/null | head -n 1)
    major=${version%%.*}
    if [[ $major =~ ^[0-9]+$ ]]; then
      printf '%s\n' "$((10#$major))"
      return 0
    fi
  fi

  printf '1\n'
}

# Checks whether an installed command matches the required Yarn line.
yarn_major_matches() {
  local required=$1 installed=$2
  case $installed in
    '' | *[!0-9]*) return 1 ;;
  esac
  if [ "$required" -ge 2 ]; then
    [ "$installed" -ge 2 ]
  else
    [ "$installed" -eq 1 ]
  fi
}

# Prints the command to run Yarn for <root>: "yarn" or "corepack yarn".
# Returns non-zero when no matching Yarn is available.
frontend_yarn_runner() {
  local root=$1 required=$2 installed=""
  if command -v yarn >/dev/null 2>&1; then
    installed=$(cd -- "$AUDIT_REPO_ROOT/$root" 2>/dev/null && yarn --version 2>/dev/null | head -n 1 | cut -d. -f1)
    if yarn_major_matches "$required" "$installed"; then
      printf 'yarn\n'
      return 0
    fi
  fi
  if command -v corepack >/dev/null 2>&1; then
    installed=$(cd -- "$AUDIT_REPO_ROOT/$root" 2>/dev/null && corepack yarn --version 2>/dev/null | head -n 1 | cut -d. -f1)
    if yarn_major_matches "$required" "$installed"; then
      printf 'corepack yarn\n'
      return 0
    fi
  fi
  return 1
}

# Prints the command to run pnpm for <root>: "pnpm" or "corepack pnpm".
frontend_pnpm_runner() {
  local root=$1
  if command -v pnpm >/dev/null 2>&1; then
    printf 'pnpm\n'
    return 0
  fi
  if command -v corepack >/dev/null 2>&1; then
    if (cd -- "$AUDIT_REPO_ROOT/$root" 2>/dev/null && corepack pnpm --version >/dev/null 2>&1); then
      printf 'corepack pnpm\n'
      return 0
    fi
  fi
  return 1
}

# ---------------------------------------------------------------------------
# Safe output directories
# ---------------------------------------------------------------------------

# Ownership marker stored inside an output directory to prove that the
# directory was created for these CI scripts. The marker content is the
# canonical physical path of the directory, so a marker is bound to a specific
# directory and cannot be reused for a different path. The marker is kept
# inside the directory so that it disappears together with the directory: a
# stale marker outside a deleted directory can never make a new foreign
# directory look owned. Cleaning is only allowed for a directory that carries
# a valid marker; an existing directory without it may hold user data and must
# never be cleaned.
AUDIT_OUTPUT_MARKER_NAME=".smartcookbook-ci-output"

# Prints the ownership marker path inside a directory.
audit_output_marker() {
  printf '%s/%s\n' "$1" "$AUDIT_OUTPUT_MARKER_NAME"
}

# True when $1 is a directory these scripts created themselves.
# The directory is owned only when it contains a regular (non-symlink, not a
# directory) marker file whose content equals the canonical path of the
# directory. An arbitrary file with the right name is not enough.
audit_dir_is_owned() {
  local dir=$1 marker content real
  marker=$(audit_output_marker "$dir")
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
  content=$(cat -- "$marker" 2>/dev/null) || return 1
  content=${content%$'\n'}
  if ! real=$(cd -- "$dir" 2>/dev/null && pwd -P); then
    return 1
  fi
  [ "$content" = "$real" ]
}

# Creates the ownership marker for $1 (a canonical directory path). Refuses to
# overwrite an existing marker whose content does not match $1, so a marker of
# unknown origin is never silently replaced. When the marker already matches,
# the call is idempotent and repeated runs keep working.
audit_mark_output_dir() {
  local dir=$1 marker content real
  if ! real=$(cd -- "$dir" 2>/dev/null && pwd -P); then
    return 1
  fi
  marker=$(audit_output_marker "$real")
  # Check -L before -e: a dangling symbolic link is not seen by -e, but it
  # still exists as a path. Writing through it would create a file outside the
  # directory, so any symbolic link marker is rejected even when it is broken.
  if [ -L "$marker" ]; then
    echo "error: cannot use symbolic link as output directory marker: $marker" >&2
    return 1
  fi
  if [ -e "$marker" ]; then
    if [ ! -f "$marker" ]; then
      echo "error: cannot use unsafe output directory marker: $marker" >&2
      return 1
    fi
    content=$(cat -- "$marker" 2>/dev/null) || return 1
    content=${content%$'\n'}
    if [ "$content" != "$real" ]; then
      echo "error: output directory marker exists for a different directory: $marker" >&2
      return 1
    fi
    return 0
  fi
  # Create the marker atomically with noclobber (O_CREAT|O_EXCL semantics in
  # bash), so a path that appears between the checks above and the write can
  # never be overwritten or followed. If another process created the valid
  # marker concurrently, accept it; otherwise report the failure.
  if ! ( set -C; printf '%s\n' "$real" >"$marker" ) 2>/dev/null; then
    if audit_dir_is_owned "$real"; then
      return 0
    fi
    echo "error: cannot create output directory marker without overwriting an existing path: $marker" >&2
    return 1
  fi
}

# Removes the ownership marker from $1 if it belongs to this directory (marker
# content equals the canonical path), then removes $1 if it is empty. An
# existing directory without a valid marker is never removed: it may hold user
# data. Returns 0 when the directory was removed or did not exist, non-zero on
# unexpected errors.
audit_cleanup_owned_dir() {
  local dir=$1 marker content real entry count=0
  marker=$(audit_output_marker "$dir")
  if [ -L "$marker" ] || [ -e "$marker" ]; then
    if [ -L "$marker" ] || [ ! -f "$marker" ]; then
      echo "error: unsafe output directory marker: $marker" >&2
      return 1
    fi
    content=$(cat -- "$marker" 2>/dev/null) || return 1
    content=${content%$'\n'}
    if ! real=$(cd -- "$dir" 2>/dev/null && pwd -P); then
      return 1
    fi
    if [ "$content" != "$real" ]; then
      echo "error: output directory marker belongs to a different directory: $marker" >&2
      return 1
    fi
    for entry in "$dir"/* "$dir"/.*; do
      # Dangling symlink counts as unknown content.
      if [ -L "$entry" ] && [ ! -e "$entry" ]; then
        echo "error: refusing to remove marker: dangling symlink in directory: $entry" >&2
        return 1
      fi
      [ -e "$entry" ] || continue
      case $(basename -- "$entry") in
        .|..|"$AUDIT_OUTPUT_MARKER_NAME") ;;
        *) count=$((count + 1)) ;;
      esac
    done
    if [ "$count" -gt 0 ]; then
      echo "error: refusing to remove marker from non-empty directory: $dir" >&2
      return 1
    fi
    rm -f -- "$marker" || return 1
  fi
  rmdir -- "$dir" || return 1
}

# Prints the first path component of $1 that is a symbolic link, if any. Only
# components that already exist on disk are checked, so a path we are about to
# create through an existing symlink component is refused before any directory
# is created through the link.
#
# The path is split without word splitting or glob expansion, so paths with
# spaces, *, ?, [, ] are handled safely. Relative paths are converted to
# absolute form without resolving symlinks, so a symlink component is not lost.
path_has_symlink_component() {
  local path=$1 prefix="" component rest

  case $path in
    /*) ;;
    *) path="$PWD/$path" ;;
  esac

  rest=$path
  while [ -n "$rest" ]; do
    case $rest in
      */*)
        component=${rest%%/*}
        rest=${rest#*/}
        ;;
      *)
        component=$rest
        rest=""
        ;;
    esac
    [ -z "$component" ] && continue
    prefix="$prefix/$component"
    if [ -L "$prefix" ]; then
      printf '%s\n' "$prefix"
      return 0
    fi
  done
  return 1
}

# prepare_safe_output_dir <requested-path> <variable-name>
# Validates that a directory used for generated coverage output is safe to
# clean and prints its canonical path. Refuses empty paths, symbolic links,
# filesystem roots, the repository root, parents of the repository, anything
# inside .git, the home directory, and arbitrary directories inside the
# repository. Inside the repository only .audit and its subdirectories are
# allowed, so the local scripts/audit.sh workflow keeps working.
#
# Before creating anything, every existing path component is checked for
# symbolic links so that mkdir -p can never create directories through a link
# and write outside the intended location. The canonical physical path is
# checked after resolution as well.
#
# An already existing directory is additionally required to carry a valid
# ownership marker whose content matches its canonical path, so a directory
# that these scripts did not create (a system temporary directory, a folder of
# the user, a directory of another program) is never cleaned even when its
# path passes every check above.
prepare_safe_output_dir() {
  local requested=$1 name=${2:-output directory}
  local repo_real resolved home_real existed=0 rejected="" symlink_prefix

  while [ "${requested%/}" != "$requested" ] && [ "$requested" != "/" ]; do
    requested=${requested%/}
  done
  if [ -z "$requested" ]; then
    echo "error: $name must not be empty" >&2
    return 1
  fi
  if [ -L "$requested" ]; then
    echo "error: $name must not be a symbolic link: $requested" >&2
    return 1
  fi
  if symlink_prefix=$(path_has_symlink_component "$requested"); then
    echo "error: $name path component is a symbolic link: $symlink_prefix" >&2
    return 1
  fi
  if [ -e "$requested" ]; then
    if [ ! -d "$requested" ]; then
      echo "error: $name is not a directory: $requested" >&2
      return 1
    fi
    existed=1
  fi

  if ! repo_real=$(cd -- "$AUDIT_REPO_ROOT" 2>/dev/null && pwd -P); then
    echo "error: repository root does not exist: $AUDIT_REPO_ROOT" >&2
    return 1
  fi
  if ! mkdir -p -- "$requested"; then
    echo "error: cannot create $name: $requested" >&2
    return 1
  fi
  if [ ! -d "$requested" ]; then
    echo "error: $name is not a directory: $requested" >&2
    [ "$existed" -eq 1 ] || rmdir -- "$requested" 2>/dev/null || true
    return 1
  fi
  if ! resolved=$(cd -- "$requested" && pwd -P); then
    echo "error: cannot resolve $name: $requested" >&2
    [ "$existed" -eq 1 ] || rmdir -- "$requested" 2>/dev/null || true
    return 1
  fi

  case $resolved in
    / | // | /cygdrive | /[A-Za-z] | /[A-Za-z]/)
      rejected="filesystem root"
      ;;
  esac
  if [ -z "$rejected" ] && [ "$resolved" = "$repo_real" ]; then
    rejected="repository root"
  fi
  if [ -z "$rejected" ]; then
    case $repo_real in
      "$resolved"/*) rejected="parent of the repository" ;;
    esac
  fi
  if [ -z "$rejected" ]; then
    case $resolved in
      "$repo_real/.git" | "$repo_real/.git"/*) rejected="inside .git" ;;
    esac
  fi
  if [ -z "$rejected" ] && [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    home_real=$(cd -- "$HOME" 2>/dev/null && pwd -P) || home_real=""
    if [ -n "$home_real" ] && [ "$resolved" = "$home_real" ]; then
      rejected="home directory"
    fi
  fi
  if [ -z "$rejected" ]; then
    case $resolved in
      "$repo_real"/*)
        case $resolved in
          "$repo_real/.audit" | "$repo_real/.audit"/*) ;;
          *) rejected="inside the repository outside .audit" ;;
        esac
        ;;
    esac
  fi

  if [ -z "$rejected" ] && [ "$existed" -eq 1 ] && ! audit_dir_is_owned "$resolved"; then
    rejected="directory is not owned by the CI scripts (no valid ${AUDIT_OUTPUT_MARKER_NAME} marker inside it)"
  fi

  if [ -n "$rejected" ]; then
    echo "error: refusing to use $name ($rejected): $resolved" >&2
    if [ "$existed" -eq 0 ]; then
      rmdir -- "$requested" 2>/dev/null || true
    fi
    return 1
  fi

  if ! audit_mark_output_dir "$resolved"; then
    if [ "$existed" -eq 0 ]; then
      rmdir -- "$requested" 2>/dev/null || true
    fi
    return 1
  fi

  printf '%s\n' "$resolved"
}

# ---------------------------------------------------------------------------
# Backend coverage
# ---------------------------------------------------------------------------

# Renders the backend coverage summary for GitHub Actions. When the backend
# script produced a report, its machine-generated Markdown summary is reused.
# Otherwise the recorded Coverage row explains why coverage is unavailable.
render_coverage_summary() {
  local results=${1:-${AUDIT_RESULTS_FILE:-}}
  local coverage=${2:-${AUDIT_COVERAGE_DIR:-}}
  local row="" status="" detail=""

  if [ -n "$coverage" ] && [ -f "$coverage/coverage-summary.md" ]; then
    cat -- "$coverage/coverage-summary.md"
    return 0
  fi

  if [ -n "$results" ] && [ -f "$results" ]; then
    row=$(awk -F'\t' '
      $1 == "Backend" && $2 == "Coverage" { last = $3 "\t" $4 }
      END { if (last != "") print last }
    ' "$results")
  fi
  if [ -n "$row" ]; then
    status=${row%%$'\t'*}
    detail=${row#*$'\t'}
  fi

  case $status in
    "Not Configured")
      echo 'Coverage: Not Configured — .NET test projects not found.'
      ;;
    "Failed")
      echo "Coverage: Failed — ${detail:-coverage report generation failed.}"
      ;;
    "Passed")
      echo "Coverage: Passed — ${detail:-coverage report generated.}"
      ;;
    "Not Verified")
      echo "Coverage: Not Verified — ${detail:-coverage could not be verified.}"
      ;;
    "")
      echo 'Coverage: Not Verified — backend checks did not record coverage.'
      ;;
    *)
      echo "Coverage: $status — ${detail:-no details.}"
      ;;
  esac
}

# Splits a frontend coverage detail string of the form
# "project: <root>; <message>" and prints its parts as TSV.
frontend_coverage_detail_parts() {
  local detail=$1 project="." rest=$1
  case $detail in
    "project: "*)
      project=${detail#project: }
      project=${project%%;*}
      case $detail in
        *"; "*) rest=${detail#project: *; } ;;
      esac
      ;;
  esac
  printf '%s\t%s\n' "$project" "$rest"
}

# Renders Frontend coverage results recorded by scripts/ci/frontend.sh for
# GitHub Actions. Every project row is taken from the TSV results file, and
# percentages come from the real coverage-summary.json parsed by frontend.sh.
render_frontend_coverage_summary() {
  local results=${1:-${AUDIT_RESULTS_FILE:-}}
  local rows="" check status detail count=0 i project rest parts
  local checks=() statuses=() details=()

  if [ -z "$results" ] || [ ! -f "$results" ]; then
    return 0
  fi

  rows=$(awk -F'\t' '
    $1 == "Frontend" && ($2 == "Coverage" || $2 ~ /^Coverage \(/) {
      last[$2] = $3 "\t" $4
    }
    END { for (key in last) print key "\t" last[key] }
  ' "$results" | LC_ALL=C sort)
  [ -n "$rows" ] || return 0

  while IFS=$'\t' read -r check status detail; do
    [ -n "$check" ] || continue
    checks+=("$check")
    statuses+=("$status")
    details+=("$detail")
  done <<<"$rows"
  count=${#checks[@]}

  parts=$(frontend_coverage_detail_parts "${details[0]}")
  project=${parts%%$'\t'*}
  rest=${parts#*$'\t'}

  if [ "$count" -eq 1 ]; then
    case ${statuses[0]} in
      "Not Configured")
        echo 'Coverage: Not Configured — package.json does not define test:coverage.'
        return 0
        ;;
      "Failed")
        echo "Coverage: Failed — ${rest:-frontend coverage report generation failed.}"
        return 0
        ;;
      "Not Verified")
        echo "Coverage: Not Verified — ${rest:-frontend coverage could not be verified.}"
        return 0
        ;;
    esac
  fi

  echo '### Frontend coverage'
  echo ''
  for ((i = 0; i < count; i++)); do
    parts=$(frontend_coverage_detail_parts "${details[i]}")
    project=${parts%%$'\t'*}
    rest=${parts#*$'\t'}
    case ${statuses[i]} in
      "Passed")
        printf -- '- **%s** — %s\n' "$project" "$rest"
        ;;
      "Failed")
        printf -- '- **%s**: Failed — %s\n' "$project" "${rest:-frontend coverage report generation failed.}"
        ;;
      "Not Configured")
        printf -- '- **%s**: Not Configured — package.json does not define test:coverage.\n' "$project"
        ;;
      *)
        printf -- '- **%s**: %s — %s\n' "$project" "${statuses[i]}" "${rest:-no details}"
        ;;
    esac
  done
}
