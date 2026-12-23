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
# shellcheck source=./lib.sh
. "$SCRIPT_DIR/lib.sh"

audit_init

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

node_version="$AUDIT_DEFAULT_NODE_VERSION"
package_manager=""
for root in "${roots[@]}"; do
  if detected=$(frontend_node_version "$root"); then
    node_version=$detected
  fi
  if [ -z "$package_manager" ]; then
    package_manager=$(frontend_package_manager "$root")
  fi
done

# --- Output ----------------------------------------------------------------

emit() {
  printf '%s=%s\n' "$1" "$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  fi
}

emit has_backend "$has_backend"
emit backend_solutions "$solutions"
emit backend_test_projects "$tests"
emit has_frontend "$has_frontend"
emit frontend_roots "$(join_list "${roots[@]}")"
emit frontend_package_manager "$package_manager"
emit node_version "$node_version"