#!/usr/bin/env bash
#
# Frontend (HTML / SCSS / TypeScript / Vite) quality checks.
#
# Usage: scripts/ci/frontend.sh
#
# Discovers npm/yarn/pnpm projects from their real configuration (package.json,
# workspace fields and lock files), installs dependencies in a frozen mode and
# runs only the checks the project actually declares. Anything the project does
# not configure is reported as "Not Configured" instead of being silently
# treated as passed.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./lib.sh
. "$SCRIPT_DIR/lib.sh"

SECTION="Frontend"

# Suffix appended to check names when several independent projects exist, so
# that their results and log files stay distinguishable.
LABEL_SUFFIX=""

# Installs dependencies without ever generating or updating a lock file.
install_dependencies() {
  local root=$1 pm=$2 major

  case $pm in
    npm)
      if [ ! -f "$root/package-lock.json" ]; then
        record "$SECTION" "install" "Failed" \
          "npm project without package-lock.json; 'npm ci' is impossible and CI must not generate lock files"
        return 1
      fi
      run_check "$SECTION" "install" "$root" npm ci
      ;;
    yarn)
      major=$(yarn --version 2>/dev/null | cut -d. -f1)
      case $major in
        '' | *[!0-9]*) major=1 ;;
      esac
      if [ "$major" -ge 2 ]; then
        corepack enable >/dev/null 2>&1 || true
        run_check "$SECTION" "install" "$root" yarn install --immutable
      else
        run_check "$SECTION" "install" "$root" yarn install --frozen-lockfile
      fi
      ;;
    pnpm)
      corepack enable >/dev/null 2>&1 || true
      run_check "$SECTION" "install" "$root" pnpm install --frozen-lockfile
      ;;
    *)
      record "$SECTION" "install" "Failed" "unsupported package manager: $pm"
      return 1
      ;;
  esac
}

# Runs a script declared by the project, or reports that it is not configured.
run_declared_script() {
  local root=$1 label=$2 script=$3 pm=$4

  if ! json_has_script "$root/package.json" "$script"; then
    record "$SECTION" "$label" "Not Configured" "no \"$script\" script in $root/package.json"
    return 0
  fi

  run_check "$SECTION" "$label" "$root" "$pm" run "$script"
}

check_root() {
  local root=$1
  local pm node_version

  pm=$(frontend_package_manager "$root")
  if [ -z "$pm" ]; then
    record "$SECTION" "package manager$LABEL_SUFFIX" "Failed" \
      "cannot determine the package manager for $root: declare \"packageManager\" in package.json or keep exactly one lock file"
    return 1
  fi
  record "$SECTION" "package manager$LABEL_SUFFIX" "Passed" "$pm ($root)"

  node_version=$(frontend_node_version "$root") || node_version=$AUDIT_DEFAULT_NODE_VERSION
  record "$SECTION" "Node.js$LABEL_SUFFIX" "Passed" \
    "$(node --version 2>/dev/null || echo 'n/a') installed, $node_version requested"

  if ! install_dependencies "$root" "$pm"; then
    local script
    for script in format lint typecheck test build; do
      record "$SECTION" "$script$LABEL_SUFFIX" "Not Verified" "dependency installation failed"
    done
    return 1
  fi

  run_declared_script "$root" "format$LABEL_SUFFIX" "format" "$pm"
  run_declared_script "$root" "lint$LABEL_SUFFIX" "lint" "$pm"
  run_declared_script "$root" "typecheck$LABEL_SUFFIX" "typecheck" "$pm"
  run_declared_script "$root" "test$LABEL_SUFFIX" "test" "$pm"
  run_declared_script "$root" "build$LABEL_SUFFIX" "build" "$pm"
}

main() {
  audit_init

  local roots=() manifest
  while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    # Workspace members are checked through their root, not as projects.
    frontend_is_workspace_member "$manifest" && continue
    roots+=("$(dirname -- "$manifest")")
  done <<<"$(frontend_manifests)"

  if [ "${#roots[@]}" -eq 0 ]; then
    record "$SECTION" "Project detection" "Not Configured" \
      "no package.json found outside generated directories; frontend checks are not applicable yet"
    return 0
  fi

  if ! command -v node >/dev/null 2>&1; then
    record "$SECTION" "Node.js" "Not Verified" "node is not available on this machine"
    return 1
  fi

  local root
  for root in "${roots[@]}"; do
    if [ "${#roots[@]}" -gt 1 ]; then
      LABEL_SUFFIX=" (${root})"
    else
      LABEL_SUFFIX=""
    fi
    check_root "$root"
  done

  if audit_has_failures; then
    return 1
  fi
  return 0
}

main "$@"
exit $?