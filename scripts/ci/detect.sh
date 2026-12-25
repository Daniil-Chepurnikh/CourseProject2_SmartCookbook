#!/usr/bin/env bash
#
# Reports what the repository actually contains as key=value lines suitable for
# $GITHUB_OUTPUT.
#
# .github/workflows/ci.yml uses this to decide which jobs and steps run, so a
# stack that does not exist yet is reported as "Not Configured" instead of
# silently producing a green result.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

audit_init || exit 1

# --- Backend ---------------------------------------------------------------

solutions=$(backend_solutions | tr '\n' ' ' | sed -e 's/ *$//')
projects=$(backend_projects | tr '\n' ' ' | sed -e 's/ *$//')
tests=$(backend_test_projects | tr '\n' ' ' | sed -e 's/ *$//')

has_backend=false
if [ -n "$solutions" ] || [ -n "$projects" ]; then
  has_backend=true
fi

# --- Frontend --------------------------------------------------------------

roots=()
while IFS= read -r manifest; do
  [ -n "$manifest" ] || continue
  # Workspace members are covered by their root, not treated as projects.
  frontend_is_workspace_member "$manifest" && continue
  roots+=("$(dirname -- "$manifest")")
done <<<"$(frontend_manifests)"

has_frontend=false
if [ "${#roots[@]}" -gt 0 ]; then
  has_frontend=true
fi

node_version=""
package_manager=""
for root in "${roots[@]}"; do
  if [ -z "$node_version" ]; then
    if detected=$(frontend_node_version "$root"); then
      node_version=$detected
    fi
  fi

  pm=$(frontend_package_manager "$root" || true)
  [ -n "$pm" ] || pm="ambiguous"
  if [ "${#roots[@]}" -gt 1 ]; then
    entry="$root: $pm"
  else
    entry=$pm
  fi
  if [ -z "$package_manager" ]; then
    package_manager=$entry
  else
    package_manager="$package_manager; $entry"
  fi
done
if [ -z "$node_version" ]; then
  node_version=$AUDIT_DEFAULT_NODE_VERSION
fi
if ! [[ $node_version =~ ^[0-9]+$ ]]; then
  node_version=$AUDIT_DEFAULT_NODE_VERSION
fi

# --- Output ----------------------------------------------------------------

emit() {
  local key=$1 value
  case $key in
    '' | *[!a-z0-9_]*)
      echo "error: invalid output key: $key" >&2
      return 1
      ;;
  esac
  # Flatten CR/LF so a crafted path can never inject extra output lines into
  # $GITHUB_OUTPUT.
  value=$(printf '%s' "$2" | tr '\r\n' '  ')
  printf '%s=%s\n' "$key" "$value"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$key" "$value" >>"$GITHUB_OUTPUT"
  fi
}

emit has_backend "$has_backend"
emit backend_solutions "$solutions"
emit backend_projects "$projects"
emit backend_test_projects "$tests"
emit has_frontend "$has_frontend"
emit frontend_roots "$(join_list "${roots[@]}")"
emit frontend_package_manager "$package_manager"
emit node_version "$node_version"
