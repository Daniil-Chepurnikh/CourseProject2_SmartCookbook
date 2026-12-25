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
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

SECTION="Frontend"

# Suffix appended to check names when several independent projects exist, so
# that their results and log files stay distinguishable.
LABEL_SUFFIX=""

record_scripts_not_verified() {
  local reason=$1 script
  for script in format lint typecheck test build; do
    record "$SECTION" "$script$LABEL_SUFFIX" "Not Verified" "$reason"
  done
}

# Runs a script declared by the project, or reports that it is not configured.
run_declared_script() {
  local root=$1 label=$2 script=$3
  shift 3
  local runner=("$@")

  if ! json_has_script "$root/package.json" "$script"; then
    record "$SECTION" "$label" "Not Configured" "no \"$script\" script in $root/package.json"
    return 0
  fi

  run_check "$SECTION" "$label" "$root" "${runner[@]}" run "$script"
}

check_root() {
  local root=$1
  local pm node_version installed_version installed_major
  local lock_expected major runner_str
  local runner=()
  local install_args=()

  pm=$(frontend_package_manager "$root")
  if [ -z "$pm" ]; then
    record "$SECTION" "package manager$LABEL_SUFFIX" "Failed" \
      "cannot determine the package manager for $root: declare \"packageManager\" in package.json or keep exactly one lock file"
    record_scripts_not_verified "package manager is ambiguous"
    return 1
  fi

  case $pm in
    npm | yarn | pnpm) ;;
    *)
      record "$SECTION" "package manager$LABEL_SUFFIX" "Failed" \
        "unsupported package manager \"$pm\" for $root"
      record_scripts_not_verified "unsupported package manager"
      return 1
      ;;
  esac
  record "$SECTION" "package manager$LABEL_SUFFIX" "Passed" "$pm ($root)"

  node_version=$(frontend_node_version "$root") || node_version=$AUDIT_DEFAULT_NODE_VERSION
  installed_version=$(node --version 2>/dev/null | head -n 1)
  installed_major=${installed_version#v}
  installed_major=${installed_major%%.*}
  if ! [[ $installed_major =~ ^[0-9]+$ ]]; then
    record "$SECTION" "Node.js$LABEL_SUFFIX" "Failed" \
      "cannot determine installed Node.js version"
    record_scripts_not_verified "Node.js version is unknown"
    return 1
  fi
  if [ "$((10#$installed_major))" -ne "$node_version" ]; then
    record "$SECTION" "Node.js$LABEL_SUFFIX" "Failed" \
      "$installed_version installed, $node_version requested; refusing to run checks with the wrong Node.js line"
    record_scripts_not_verified "Node.js version mismatch"
    return 1
  fi
  record "$SECTION" "Node.js$LABEL_SUFFIX" "Passed" \
    "$installed_version installed, $node_version requested"

  if ! frontend_has_lockfile "$root" "$pm"; then
    lock_expected=$(frontend_expected_lockfile "$pm")
    record "$SECTION" "install$LABEL_SUFFIX" "Failed" \
      "$pm project at $root without $lock_expected; frozen installation is impossible and CI must not generate lock files"
    record_scripts_not_verified "lock file is missing"
    return 1
  fi

  case $pm in
    npm)
      runner=(npm)
      install_args=(ci)
      ;;
    yarn)
      major=$(frontend_yarn_major "$root")
      if ! runner_str=$(frontend_yarn_runner "$root" "$major"); then
        record "$SECTION" "install$LABEL_SUFFIX" "Failed" \
          "Yarn $major is required at $root but neither a matching yarn binary nor a working Corepack shim is available"
        record_scripts_not_verified "Yarn $major is unavailable"
        return 1
      fi
      read -r -a runner <<<"$runner_str"
      if [ "$major" -ge 2 ]; then
        install_args=(install --immutable)
      else
        install_args=(install --frozen-lockfile)
      fi
      ;;
    pnpm)
      if ! runner_str=$(frontend_pnpm_runner "$root"); then
        record "$SECTION" "install$LABEL_SUFFIX" "Failed" \
          "pnpm is required at $root but neither pnpm nor a working Corepack shim is available"
        record_scripts_not_verified "pnpm is unavailable"
        return 1
      fi
      read -r -a runner <<<"$runner_str"
      install_args=(install --frozen-lockfile)
      ;;
  esac

  if ! run_check "$SECTION" "install$LABEL_SUFFIX" "$root" "${runner[@]}" "${install_args[@]}"; then
    record_scripts_not_verified "dependency installation failed"
    return 1
  fi

  run_declared_script "$root" "format$LABEL_SUFFIX" format "${runner[@]}"
  run_declared_script "$root" "lint$LABEL_SUFFIX" lint "${runner[@]}"
  run_declared_script "$root" "typecheck$LABEL_SUFFIX" typecheck "${runner[@]}"
  run_declared_script "$root" "test$LABEL_SUFFIX" test "${runner[@]}"
  run_declared_script "$root" "build$LABEL_SUFFIX" build "${runner[@]}"
}

main() {
  audit_init || return 1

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
      LABEL_SUFFIX=" ($root)"
    else
      LABEL_SUFFIX=""
    fi
    check_root "$root"
  done

  if audit_run_failed; then
    return 1
  fi
  return 0
}

main "$@"
exit $?
