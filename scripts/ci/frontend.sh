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
    if ! mkdir -p -- "$resolved/projects"; then
      echo "error: cannot create projects directory: $resolved/projects" >&2
      return 1
    fi
    if ! audit_mark_output_dir "$resolved/projects"; then
      echo "error: cannot mark projects directory as CI-owned: $resolved/projects" >&2
      return 1
    fi
  fi
  # Clean artifact directories from a previous run. A directory is never
  # removed just because its name starts with project-: it must contain only
  # known coverage report files (or the CI ownership marker), and every entry
  # must be validated before anything is deleted. Unknown entries in projects/
  # and unknown content inside project-* are preserved; refusing to clean an
  # unsafe project directory stops the run with a clear diagnostic.
  local entry name
  for entry in "$resolved/projects"/* "$resolved/projects"/.*; do
    # Symlinks, including dangling ones, are never safe to follow or delete.
    if [ -L "$entry" ]; then
      echo "error: refusing to use symbolic link in projects directory: $entry" >&2
      return 1
    fi
    [ -e "$entry" ] || continue
    name=$(basename -- "$entry")
    case $name in
      .|..|"$AUDIT_OUTPUT_MARKER_NAME") ;;
      project-*)
        if [ ! -d "$entry" ]; then
          echo "error: refusing to clean non-directory projects entry: $entry" >&2
          return 1
        fi
        if audit_dir_is_owned "$entry"; then
          if ! coverage_report_dir_has_only_known_entries "$entry" 1; then
            echo "error: refusing to clean CI-owned project directory with unknown or unsafe content: $entry" >&2
            return 1
          fi
          if ! rm -rf -- "$entry"; then
            echo "error: cannot remove stale project directory: $entry" >&2
            return 1
          fi
        elif coverage_dir_is_all_known_artifacts "$entry"; then
          if ! rm -rf -- "$entry"; then
            echo "error: cannot remove stale project directory: $entry" >&2
            return 1
          fi
        else
          echo "error: refusing to clean project directory without proof of ownership or with unknown content: $entry" >&2
          return 1
        fi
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

# Recursively validates that a coverage report directory contains only known
# report entries. Root-level regular files may be the required report files,
# the static assets emitted by the Istanbul HTML reporter, or HTML report pages.
# Subdirectories (for example src/) may contain only regular .html report pages
# and further such directories. Symlinks (including dangling ones), hidden
# files, nested coverage directories, directories named like HTML files and any
# unknown file are rejected. The ownership marker is allowed only at the root
# and only when the caller permits it.
coverage_report_tree_is_valid() {
  local dir=$1 root=$2 allow_marker=$3 entry name
  for entry in "$dir"/* "$dir"/.*; do
    if [ -L "$entry" ]; then
      return 1
    fi
    [ -e "$entry" ] || continue
    name=$(basename -- "$entry")
    case $name in
      .|..) continue ;;
    esac
    if [ -d "$entry" ]; then
      case $name in
        .*|coverage|*.html|coverage-summary.json|lcov.info|base.css|block-navigation.js|favicon.png|prettify.css|prettify.js|sort-arrow-sprite.png|sorter.js)
          return 1
          ;;
      esac
      coverage_report_tree_is_valid "$entry" "$root" 0 || return 1
    elif [ -f "$entry" ]; then
      if [ "$dir" = "$root" ]; then
        case $name in
          "$AUDIT_OUTPUT_MARKER_NAME")
            if [ "$allow_marker" -ne 1 ]; then
              return 1
            fi
            ;;
          .*|coverage)
            return 1
            ;;
          index.html|coverage-summary.json|lcov.info|base.css|block-navigation.js|favicon.png|prettify.css|prettify.js|sort-arrow-sprite.png|sorter.js)
            ;;
          *.html)
            ;;
          *)
            return 1
            ;;
        esac
      else
        case $name in
          .*)
            return 1
            ;;
          *.html)
            ;;
          *)
            return 1
            ;;
        esac
      fi
    else
      return 1
    fi
  done
  return 0
}

coverage_report_dir_has_only_known_entries() {
  local dir=$1 allow_marker=${2:-0}
  if [ -L "$dir" ] || [ ! -d "$dir" ]; then
    return 1
  fi
  coverage_report_tree_is_valid "$dir" "$dir" "$allow_marker"
}

coverage_report_dir_is_complete() {
  local dir=$1
  [ ! -L "$dir/index.html" ] && [ -f "$dir/index.html" ] &&
    [ ! -L "$dir/coverage-summary.json" ] && [ -f "$dir/coverage-summary.json" ]
}

# True when $1 contains exclusively known generated coverage artifacts and has
# both required report files. The CI ownership marker is NOT allowed here.
coverage_dir_is_all_known_artifacts() {
  local dir=$1
  coverage_report_dir_has_only_known_entries "$dir" 0 &&
    coverage_report_dir_is_complete "$dir"
}

# Removes stale coverage output of the current project before test:coverage
# runs, so results left from an earlier run can never be mistaken for fresh
# coverage. A directory is removed only when CI can prove it owns it: it must
# contain a valid ownership marker whose content matches the canonical path,
# and every entry inside must be a known generated coverage artifact or the
# marker itself. A directory without the marker is never treated as CI-owned,
# even when its files look like a familiar coverage report. Unknown files,
# directories and symlinks are never deleted; refusal keeps all data intact.
clear_frontend_coverage_output() {
  local root=$1
  local dir=$root/coverage
  if [ -L "$dir" ]; then
    echo "error: refusing to clean symbolic link coverage directory: $dir" >&2
    return 1
  fi
  if [ ! -e "$dir" ]; then
    return 0
  fi
  if [ ! -d "$dir" ]; then
    echo "error: coverage output path is not a directory: $dir" >&2
    return 1
  fi
  # Never delete files that Git tracks from the coverage directory.
  if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 &&
    [ -n "$(git -C "$root" ls-files -- coverage 2>/dev/null)" ]; then
    echo "error: refusing to delete tracked Git files from coverage directory: $dir" >&2
    return 1
  fi
  if ! audit_dir_is_owned "$dir"; then
    echo "error: refusing to delete coverage directory without a valid CI ownership marker: $dir" >&2
    return 1
  fi
  if ! coverage_report_dir_has_only_known_entries "$dir" 1; then
    echo "error: refusing to delete coverage directory with unknown or unsafe content: $dir" >&2
    return 1
  fi
  if ! rm -rf -- "$dir"; then
    echo "error: cannot remove stale coverage directory: $dir" >&2
    return 1
  fi
  return 0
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

# Records a failed coverage artifact copy and removes the incomplete artifact
# directory. A removal error is reported and appended to the failure reason; it
# is never silently ignored.
frontend_artifact_failed() {
  local dest=$1 dest_rel=$2 label=$3 reason=$4
  if ! rm -rf -- "$dest"; then
    reason="$reason; cannot remove incomplete artifact directory: $dest_rel"
  fi
  record "$SECTION" "$label" "Failed" "$reason"
  return 1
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
  local entry name
  local number_re='^[0-9]+(\.[0-9]+)?$'

  if [ "${FRONTEND_COVERAGE_READY:-0}" -ne 1 ]; then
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

  if ! coverage_report_dir_has_only_known_entries "$source" 1; then
    record "$SECTION" "$label" "Failed" \
      "coverage directory contains unsupported or unsafe content: $source"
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
  # Copy every validated coverage artifact except the CI ownership marker, so
  # the marker never ends up in the published artifact.
  for entry in "$source"/* "$source"/.*; do
    if [ -L "$entry" ]; then
      frontend_artifact_failed "$dest" "$dest_rel" "$label" \
        "coverage directory contains an unexpected symlink: $entry"
      return 1
    fi
    [ -e "$entry" ] || continue
    name=$(basename -- "$entry")
    case $name in
      .|..|"$AUDIT_OUTPUT_MARKER_NAME") continue ;;
    esac
    if ! cp -R -- "$entry" "$dest/" \
      2>>"$AUDIT_LOG_DIR/Frontend-coverage-copy.log"; then
      frontend_artifact_failed "$dest" "$dest_rel" "$label" \
        "cannot copy coverage report to artifact directory: $dest_rel"
      return 1
    fi
  done
  if [ ! -s "$dest/index.html" ] || [ ! -s "$dest/coverage-summary.json" ]; then
    frontend_artifact_failed "$dest" "$dest_rel" "$label" \
      "copied coverage report is incomplete: $dest_rel"
    return 1
  fi

  # Coverage has been copied safely; remove the generated output from the
  # checked-out project so it does not pollute later checks. A removal error is
  # reported and fails the coverage check instead of being ignored.
  if ! rm -rf -- "$source"; then
    record "$SECTION" "$label" "Failed" \
      "cannot remove generated coverage directory: $source"
    return 1
  fi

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
        if [ ! -d "$root/coverage" ] || [ -L "$root/coverage" ]; then
          if ! collect_frontend_coverage "$root"; then
            :
          fi
        elif ! audit_mark_output_dir "$root/coverage"; then
          # Without a reliable ownership marker the generated directory must
          # not be copied or cleaned up later.
          record "$SECTION" "$coverage_label" "Failed" \
            "cannot mark generated coverage directory as CI-owned: $root/coverage"
        elif ! collect_frontend_coverage "$root"; then
          # collect_frontend_coverage already recorded the failure.
          :
        fi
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

# True when $1 is a CI-owned directory containing nothing but its valid
# ownership marker. Used to remove empty service directories after a run while
# never touching user data.
frontend_output_dir_has_only_marker() {
  local dir=$1 entry name
  if [ -L "$dir" ] || [ ! -d "$dir" ]; then
    return 1
  fi
  audit_dir_is_owned "$dir" || return 1
  for entry in "$dir"/* "$dir"/.*; do
    if [ -L "$entry" ]; then
      return 1
    fi
    [ -e "$entry" ] || continue
    name=$(basename -- "$entry")
    case $name in
      .|..|"$AUDIT_OUTPUT_MARKER_NAME") ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# True when at least one project coverage artifact exists and must be kept for
# GitHub Actions artifact upload after this script exits.
frontend_projects_contain_artifacts() {
  local service_dir=$1 entry
  for entry in "$service_dir"/projects/project-*; do
    if [ -e "$entry" ] || [ -L "$entry" ]; then
      return 0
    fi
  done
  return 1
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
    local service_dir=$AUDIT_FRONTEND_COVERAGE_DIR
    # Keep reports until GitHub Actions uploads them as artifacts. When no
    # project produced a report, remove only empty CI-owned service directories
    # (markers without any other content); user files and unknown entries are
    # preserved, and cleanup failures are reported instead of being hidden.
    if frontend_projects_contain_artifacts "$service_dir"; then
      :
    else
      if [ -d "$service_dir/projects" ] &&
        frontend_output_dir_has_only_marker "$service_dir/projects"; then
        if ! audit_cleanup_owned_dir "$service_dir/projects"; then
          record "$SECTION" "Coverage" "Failed" \
            "cannot clean empty coverage output directory: $service_dir/projects"
        fi
      fi
      if frontend_output_dir_has_only_marker "$service_dir"; then
        if ! audit_cleanup_owned_dir "$service_dir"; then
          record "$SECTION" "Coverage" "Failed" \
            "cannot clean empty coverage output directory: $service_dir"
        fi
      fi
    fi
  fi

  if audit_run_failed; then
    return 1
  fi
  return 0
}

main "$@"
exit $?
