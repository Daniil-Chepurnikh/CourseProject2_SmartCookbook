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
#
# Coverage follows an explicit contract: a project opts in by declaring the
# "test:coverage" script in package.json. When it is present, only that command
# is executed and it must produce coverage/index.html and
# coverage/coverage-summary.json. Reports from every project are copied into a
# separate project-NN directory under AUDIT_FRONTEND_COVERAGE_DIR/projects, so
# multiple projects never overwrite each other.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

SECTION="Frontend"

# Suffix appended to check names when several independent projects exist, so
# that their results and log files stay distinguishable.
LABEL_SUFFIX=""

# Ordinal of the project currently being checked and whether the shared
# frontend coverage output directory could be prepared safely.
PROJECT_INDEX=0
FRONTEND_COVERAGE_READY=0

# Validates and cleans only the known generated subdirectory of
# AUDIT_FRONTEND_COVERAGE_DIR. Unrelated files in a user-provided directory are
# left untouched, and unsafe locations are refused by prepare_safe_output_dir.
prepare_frontend_coverage() {
  local requested=${AUDIT_FRONTEND_COVERAGE_DIR:-$AUDIT_LOG_DIR/frontend-coverage}
  local resolved

  resolved=$(prepare_safe_output_dir "$requested" "AUDIT_FRONTEND_COVERAGE_DIR") || return 1
  if [ -L "$resolved/projects" ] ||
    { [ -e "$resolved/projects" ] && [ ! -d "$resolved/projects" ]; }; then
    echo "error: refusing to clean unsafe projects path in AUDIT_FRONTEND_COVERAGE_DIR: $resolved/projects" >&2
    return 1
  fi
  # Mark projects/ as CI-owned if it does not exist yet; verify an existing
  # directory carries a valid marker before touching its contents.
  if [ -d "$resolved/projects" ] && ! audit_dir_is_owned "$resolved/projects"; then
    echo "error: projects directory exists without CI ownership marker: $resolved/projects" >&2
    return 1
  fi
  if [ ! -d "$resolved/projects" ]; then
    mkdir -p -- "$resolved/projects" || return 1
    audit_mark_output_dir "$resolved/projects" >/dev/null 2>&1 || true
  fi
  # Clean only known CI artifact subdirectories inside projects/.
  local entry name
  for entry in "$resolved/projects"/* "$resolved/projects"/.*; do
    # Dangling symlink counts as unknown content.
    if [ -L "$entry" ] && [ ! -e "$entry" ]; then
      echo "error: refusing to clean unsafe projects entry: $entry" >&2
      return 1
    fi
    [ -e "$entry" ] || continue
    name=$(basename -- "$entry")
    case $name in
      .|..|"$AUDIT_OUTPUT_MARKER_NAME") ;;
      project-*)
        if [ -L "$entry" ] || [ ! -d "$entry" ]; then
          echo "error: refusing to clean unsafe projects entry: $entry" >&2
          return 1
        fi
        rm -rf -- "$entry" || return 1
        ;;
      *)
        # Unknown entries are preserved: they are not CI artifacts.
        ;;
    esac
  done
  AUDIT_FRONTEND_COVERAGE_DIR=$resolved
  export AUDIT_FRONTEND_COVERAGE_DIR
}

record_scripts_not_verified() {
  local reason=$1 script
  for script in format lint typecheck test build; do
    record "$SECTION" "$script$LABEL_SUFFIX" "Not Verified" "$reason"
  done
  if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
    record "$SECTION" "Coverage$LABEL_SUFFIX" "Not Verified" "$reason"
  fi
}

# Removes stale coverage output of the current project before test:coverage
# runs, so results left from an earlier run can never be mistaken for fresh
# coverage. A directory is removed only when CI can prove it owns it (valid
# ownership marker whose content matches the canonical path) AND every entry
# inside is a known generated coverage artifact or the marker itself. Unknown
# files, directories and symlinks are never deleted.
clear_frontend_coverage_output() {
  local root=$1
  local dir=$root/coverage
  echo "DEBUG_CCO: dir=$dir exists=$([ -e "$dir" ] && echo yes || echo no) is_link=$([ -L "$dir" ] && echo yes || echo no)" >&2
  if [ -L "$dir" ]; then
    echo "error: refusing to clean symbolic link coverage directory: $dir" >&2
    return 1
  fi
  if [ -e "$dir" ]; then
    if [ ! -d "$dir" ]; then
      echo "error: coverage output path is not a directory: $dir" >&2
      return 1
    fi
    # Never delete files that Git tracks from the coverage directory.
    if git -C "$AUDIT_REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 &&
      [ -n "$(git -C "$AUDIT_REPO_ROOT" ls-files -- "$dir" 2>/dev/null)" ]; then
      echo "error: refusing to delete tracked Git files from coverage directory: $dir" >&2
      return 1
    fi
    # Remove only if CI owns it (valid ownership marker) and all contents are
    # known generated artifacts or the marker itself. Without a marker but with
    # exclusively generated artifacts, the directory is also safe to remove
    # because test:coverage will regenerate it from scratch.
    if audit_dir_is_owned "$dir"; then
      # Validation pass: every entry must be a known generated artifact or the
      # marker. Unknown files, directories, symlinks and dangling symlinks
      # cause refusal before anything is deleted.
      local entry name
      for entry in "$dir"/* "$dir"/.*; do
        # Symlinks (including dangling ones) are never safe to delete.
        if [ -L "$entry" ]; then
          echo "error: refusing to delete symlink: $entry" >&2
          return 1
        fi
        # Entries that glob matches but -e cannot resolve (broken junctions
        # or symlinks on some platforms) are unknown content.
        if [ ! -e "$entry" ]; then
          echo "error: refusing to delete unknown content: $entry" >&2
          return 1
        fi
        name=$(basename -- "$entry")
        case $name in
          .|..|"$AUDIT_OUTPUT_MARKER_NAME") ;;
          index.html|coverage-summary.json|lcov.info)
            if [ -L "$entry" ] || [ ! -f "$entry" ]; then
              echo "error: refusing to delete $entry: not a regular file" >&2
              return 1
            fi
            ;;
          src)
            if [ -L "$entry" ] || [ ! -d "$entry" ]; then
              echo "error: refusing to delete $entry: not a directory" >&2
              return 1
            fi
            local sub
            for sub in "$entry"/* "$entry"/.*; do
              [ -e "$sub" ] || continue
              case $(basename -- "$sub") in
                .|..) ;;
                *.html)
                  if [ -L "$sub" ] || [ ! -f "$sub" ]; then
                    echo "error: refusing to delete $sub: not a regular HTML file" >&2
                    return 1
                  fi
                  ;;
                *) echo "error: refusing to delete unknown content: $sub" >&2
                   return 1 ;;
              esac
            done
            ;;
          *)
            echo "error: refusing to delete unknown content in coverage directory: $entry" >&2
            return 1
            ;;
        esac
      done
      # Deletion pass: all entries verified safe.
      for entry in "$dir"/* "$dir"/.*; do
        [ -e "$entry" ] || continue
        rm -rf -- "$entry" || return 1
      done
      rmdir -- "$dir" || return 1
      return 0
    fi
    if coverage_dir_is_generated_only "$dir"; then
      rm -rf -- "$dir" || return 1
      return 0
    fi
    echo "error: refusing to delete coverage directory without CI ownership marker or with unknown content: $dir" >&2
    return 1
  fi
  return 0
}

# True when $1 contains exclusively generated coverage artifacts:
# index.html, coverage-summary.json, optional lcov.info as regular files;
# optional src/ as a regular directory containing only regular .html files;
# plus the CI ownership marker. Anything else (directories, symlinks,
# dangling symlinks, unknown files) causes refusal.
coverage_dir_is_generated_only() {
  local dir=$1 entry name has_html=0 has_json=0
  for entry in "$dir"/* "$dir"/.*; do
    # Symlinks (including dangling ones) are never safe to delete.
    if [ -L "$entry" ]; then
      return 1
    fi
    # Entries that glob matches but -e cannot resolve are unknown content.
    if [ ! -e "$entry" ]; then
      return 1
    fi
    name=$(basename -- "$entry")
    case $name in
      .|..)
        ;;
      index.html|coverage-summary.json|lcov.info)
        if [ ! -f "$entry" ]; then
          return 1
        fi
        [ "$name" = "index.html" ] && has_html=1
        [ "$name" = "coverage-summary.json" ] && has_json=1
        ;;
      coverage)
        # Nested coverage/ directory is not a recognised CI artifact.
        return 1
        ;;
      src)
        if [ ! -d "$entry" ]; then
          return 1
        fi
        local sub
        for sub in "$entry"/* "$entry"/.*; do
          # Symlinks inside src/ are not safe.
          if [ -L "$sub" ]; then
            return 1
          fi
          # Entries that glob matches but -e cannot resolve are unknown.
          if [ ! -e "$sub" ]; then
            return 1
          fi
          case $(basename -- "$sub") in
            .|..) ;;
            *.html)
              if [ ! -f "$sub" ]; then
                return 1
              fi
              ;;
            *) return 1 ;;
          esac
        done
        ;;
      *) return 1 ;;
    esac
  done
  [ "$has_html" -eq 1 ] && [ "$has_json" -eq 1 ]
}

# Reads the real coverage-summary.json produced by the project's coverage tool
# and prints TSV: line percent, covered lines, total lines, branch percent,
# covered branches, total branches. Percentages are taken from the report (the
# `pct` fields); nothing is recalculated from the counters. Missing or
# non-numeric branch data is reported as "n/a" with 0/0 counters.
frontend_coverage_metrics() {
  local file=$1
  node -e '
    const fs = require("fs");
    const path = process.argv[1];
    const isNumber = (value) => typeof value === "number" && Number.isFinite(value);
    let data;
    try {
      data = JSON.parse(fs.readFileSync(path, "utf8").replace(/^\uFEFF/, ""));
    } catch (error) {
      console.error("coverage-summary.json is not valid JSON");
      process.exit(1);
    }
    const total = data && data.total;
    if (!total || typeof total !== "object" || !total.lines ||
        !isNumber(total.lines.covered) || !isNumber(total.lines.total)) {
      console.error("coverage-summary.json has no total.lines counters");
      process.exit(1);
    }
    const lines = total.lines;
    const linePct = lines.total > 0 && isNumber(lines.pct) ? lines.pct.toFixed(2) : "n/a";
    let branchPct = "n/a";
    let branchesCovered = 0;
    let branchesTotal = 0;
    if (total.branches && typeof total.branches === "object" &&
        isNumber(total.branches.covered) && isNumber(total.branches.total)) {
      branchesCovered = total.branches.covered;
      branchesTotal = total.branches.total;
      if (branchesTotal > 0 && isNumber(total.branches.pct)) {
        branchPct = total.branches.pct.toFixed(2);
      }
    }
    process.stdout.write([
      linePct,
      lines.covered,
      lines.total,
      branchPct,
      branchesCovered,
      branchesTotal,
    ].join("\t") + "\n");
  ' "$file"
}

# Validates the coverage report of one project, copies it into a unique
# directory under AUDIT_FRONTEND_COVERAGE_DIR (projects/project-NN/) and
# records the Coverage row.
collect_frontend_coverage() {
  local root=$1
  local source=$root/coverage
  local label="Coverage$LABEL_SUFFIX"
  local dest_rel dest metrics line_pct lines_covered lines_total
  local branch_pct branches_covered branches_total line_display branch_display
  local branch_count_display=""
  local number_re='^[0-9]+(\.[0-9]+)?$'

  if [ "$FRONTEND_COVERAGE_READY" -ne 1 ]; then
    return 1
  fi
  if [ -L "$source" ] || [ ! -d "$source" ]; then
    record "$SECTION" "$label" "Failed" \
      "test:coverage did not create coverage directory: $source"
    return 1
  fi
  if [ -L "$source/index.html" ] || [ ! -s "$source/index.html" ]; then
    record "$SECTION" "$label" "Failed" \
      "test:coverage did not produce HTML report: $source/index.html"
    return 1
  fi
  if [ -L "$source/coverage-summary.json" ] || [ ! -s "$source/coverage-summary.json" ]; then
    record "$SECTION" "$label" "Failed" \
      "test:coverage did not produce machine-readable report: $source/coverage-summary.json"
    return 1
  fi

  if ! metrics=$(frontend_coverage_metrics "$source/coverage-summary.json" \
    2>"$AUDIT_LOG_DIR/Frontend-coverage-parse.log"); then
    record "$SECTION" "$label" "Failed" \
      "cannot parse machine-readable coverage report: $source/coverage-summary.json"
    return 1
  fi
  IFS=$'\t' read -r line_pct lines_covered lines_total \
    branch_pct branches_covered branches_total <<<"$metrics"

  if ! {
    [[ $line_pct =~ $number_re || $line_pct = "n/a" ]] &&
      [[ $lines_covered =~ ^[0-9]+$ && $lines_total =~ ^[0-9]+$ ]] &&
      [[ $branch_pct =~ $number_re || $branch_pct = "n/a" ]] &&
      [[ $branches_covered =~ ^[0-9]+$ && $branches_total =~ ^[0-9]+$ ]]
  }; then
    record "$SECTION" "$label" "Failed" \
      "machine-readable coverage report has invalid metrics: $source/coverage-summary.json"
    return 1
  fi

  if [ "$line_pct" = "n/a" ]; then
    line_display="n/a"
  else
    line_display="${line_pct}%"
  fi
  if [ "$branch_pct" = "n/a" ]; then
    branch_display="n/a"
  else
    branch_display="${branch_pct}%"
    branch_count_display=" ($branches_covered/$branches_total)"
  fi

  dest_rel="projects/project-$(printf '%02d' "$PROJECT_INDEX")"
  dest="$AUDIT_FRONTEND_COVERAGE_DIR/$dest_rel"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    record "$SECTION" "$label" "Failed" \
      "refusing to overwrite existing coverage artifact directory: $dest_rel"
    return 1
  fi
  if ! mkdir -p -- "$dest"; then
    record "$SECTION" "$label" "Failed" \
      "cannot create coverage artifact directory: $dest_rel"
    return 1
  fi
  if ! cp -R -- "$source/." "$dest/" 2>>"$AUDIT_LOG_DIR/Frontend-coverage-copy.log"; then
    rm -rf -- "$dest" 2>/dev/null || true
    record "$SECTION" "$label" "Failed" \
      "cannot copy coverage report to artifact directory: $dest_rel"
    return 1
  fi
  if [ ! -s "$dest/index.html" ] || [ ! -s "$dest/coverage-summary.json" ]; then
    rm -rf -- "$dest" 2>/dev/null || true
    record "$SECTION" "$label" "Failed" \
      "copied coverage report is incomplete: $dest_rel"
    return 1
  fi

  # Coverage has been copied safely; remove the generated output from the
  # checked-out project so it does not pollute later checks.
  rm -rf -- "$source" 2>/dev/null || true

  record "$SECTION" "$label" "Passed" \
    "project: $root; lines $line_display ($lines_covered/$lines_total), branches $branch_display$branch_count_display; artifact: frontend-coverage ($dest_rel/index.html)"
  return 0
}

# Runs either test:coverage (when declared) or the ordinary test script.
# test:coverage is an explicit opt-in contract: plain `test` is not run next to
# it, so projects whose `test` already includes coverage are not tested twice.
run_test_scripts() {
  local root=$1
  shift
  local runner=("$@")
  local coverage_label="Coverage$LABEL_SUFFIX"
  local test_status=0

  if json_has_script "$root/package.json" "test:coverage"; then
    if [ -L "$root/coverage" ] ||
      { [ -e "$root/coverage" ] && [ ! -d "$root/coverage" ]; }; then
      record "$SECTION" "test:coverage$LABEL_SUFFIX" "Failed" \
        "unsafe coverage output path in $root"
      if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
        record "$SECTION" "$coverage_label" "Failed" \
          "refusing to use unsafe coverage directory: $root/coverage"
      fi
      return 0
    fi
    if ! clear_frontend_coverage_output "$root"; then
      record "$SECTION" "test:coverage$LABEL_SUFFIX" "Failed" \
        "cannot remove stale coverage directory in $root"
      if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
        record "$SECTION" "$coverage_label" "Failed" \
          "cannot remove stale coverage directory: $root/coverage"
      fi
      return 0
    fi

    if run_check "$SECTION" "test:coverage$LABEL_SUFFIX" "$root" \
      "${runner[@]}" run test:coverage; then
      if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
        # Mark the freshly generated coverage directory as CI-owned so that a
        # later run can safely remove it as stale output.
        audit_mark_output_dir "$root/coverage" >/dev/null 2>&1 || true
        collect_frontend_coverage "$root" || true
      fi
    else
      test_status=$?
      if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
        record "$SECTION" "$coverage_label" "Failed" \
          "project: $root; test:coverage failed (exit=$test_status); no coverage report generated"
      fi
    fi
    return 0
  fi

  run_declared_script "$root" "test$LABEL_SUFFIX" test "${runner[@]}"
  if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
    record "$SECTION" "$coverage_label" "Not Configured" \
      "project: $root; package.json does not define test:coverage"
  fi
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
  run_test_scripts "$root" "${runner[@]}"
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

  FRONTEND_COVERAGE_READY=0
  if prepare_frontend_coverage; then
    FRONTEND_COVERAGE_READY=1
  else
    record "$SECTION" "Coverage" "Failed" \
      "cannot prepare coverage output directory; set AUDIT_FRONTEND_COVERAGE_DIR to a dedicated directory"
  fi

  local root index=0
  for root in "${roots[@]}"; do
    index=$((index + 1))
    PROJECT_INDEX=$index
    if [ "${#roots[@]}" -gt 1 ]; then
      LABEL_SUFFIX=" ($root)"
    else
      LABEL_SUFFIX=""
    fi
    check_root "$root"
  done

  if [ "$FRONTEND_COVERAGE_READY" -eq 1 ]; then
    # Keep the artifact path absent when no project produced a coverage report.
    # Remove the projects subdirectory (CI-owned, created by
    # prepare_frontend_coverage), then the service directory only if it is
    # empty (or contained only the CI ownership marker). User data is never
    # removed.
    rm -rf -- "$AUDIT_FRONTEND_COVERAGE_DIR/projects" 2>/dev/null || true
    audit_cleanup_owned_dir "$AUDIT_FRONTEND_COVERAGE_DIR" >/dev/null 2>&1 || true
  fi

  if audit_run_failed; then
    return 1
  fi
  return 0
}

main "$@"
exit $?
