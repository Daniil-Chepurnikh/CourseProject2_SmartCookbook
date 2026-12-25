#!/usr/bin/env bash
#
# Publishes the machine-generated audit report through a pull request.
#
# Called by .github/workflows/audit-report.yml, and only from the default
# branch. Creates or refreshes the automation branch and its pull request.
#
# Exits without doing anything when the report did not change, so repeated
# runs never create empty commits or duplicate pull requests. The workflow
# that calls this script has no pull_request trigger, therefore an update of
# the report can never re-trigger the audit and cause a loop.
#
# Usage: scripts/publish-audit-report.sh <report-file> <base-branch> [automation-branch]

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)

REPORT_SOURCE=${1:-}
BASE_BRANCH=${2:-}
BRANCH=${3:-audit/machine-report}
REPORT_PATH="docs/audits/generated/latest.md"
PR_TITLE="chore(audit): обновить машинный отчёт"
PR_LABEL="documentation"
BOT_NAME='github-actions[bot]'
BOT_EMAIL='41898282+github-actions[bot]@users.noreply.github.com'

tmp_report=""
tmp_committed=""
tmp_body=""

cleanup() {
  [ -z "$tmp_report" ] || rm -f -- "$tmp_report"
  [ -z "$tmp_committed" ] || rm -f -- "$tmp_committed"
  [ -z "$tmp_body" ] || rm -f -- "$tmp_body"
}
trap cleanup EXIT

usage() {
  echo "usage: $0 <report-file> <base-branch> [automation-branch]" >&2
  exit 2
}

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ] || [ -z "$REPORT_SOURCE" ] || [ -z "$BASE_BRANCH" ]; then
  usage
fi

validate_branch_name() {
  local name=$1 label=$2
  case $name in
    '' | -* | HEAD | *[[:space:]]* | *..* | *//* | *.lock | *\\* | *~* | *^* | *:* | *\?* | *\[* | /* | */)
      echo "error: invalid $label: $name" >&2
      return 1
      ;;
  esac
  if [[ $name == *'@{'* ]]; then
    echo "error: invalid $label: $name" >&2
    return 1
  fi
  if ! git check-ref-format --branch "$name" >/dev/null 2>&1; then
    echo "error: invalid $label: $name" >&2
    return 1
  fi
}

if [ ! -f "$REPORT_SOURCE" ] || [ ! -r "$REPORT_SOURCE" ]; then
  echo "error: report file not found: $REPORT_SOURCE" >&2
  exit 1
fi
if [ ! -s "$REPORT_SOURCE" ]; then
  echo "error: report file is empty: $REPORT_SOURCE" >&2
  exit 1
fi
if ! command -v gh >/dev/null 2>&1; then
  echo "error: GitHub CLI (gh) is not available" >&2
  exit 1
fi
if [ -z "${GH_TOKEN:-}" ] && ! gh auth status >/dev/null 2>&1; then
  echo "error: no GitHub authentication available (GH_TOKEN or gh auth login)" >&2
  exit 1
fi

# Resolve the source before changing directory or branches.
report_dir=$(cd -- "$(dirname -- "$REPORT_SOURCE")" && pwd -P)
REPORT_SOURCE="$report_dir/$(basename -- "$REPORT_SOURCE")"
tmp_report=$(mktemp)
cp -- "$REPORT_SOURCE" "$tmp_report"

cd -- "$REPO_ROOT"
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "error: not a Git repository: $REPO_ROOT" >&2
  exit 1
fi

validate_branch_name "$BASE_BRANCH" "base branch" || exit 2
validate_branch_name "$BRANCH" "automation branch" || exit 2
if [ "$BRANCH" = "$BASE_BRANCH" ]; then
  echo "error: automation branch must differ from base branch" >&2
  exit 2
fi

# --- Skip when nothing changed ---------------------------------------------

tmp_committed=$(mktemp)

if git show "HEAD:$REPORT_PATH" >"$tmp_committed" 2>/dev/null; then
  if cmp -s -- "$tmp_committed" "$tmp_report"; then
    echo "Machine report is unchanged; no pull request needed."
    exit 0
  fi
fi

# The checked-out HEAD is the audited base revision. Capture it before
# switching to the automation branch so commit and PR metadata stay accurate.
BASE_REVISION=$(git rev-parse --verify HEAD)

# --- Prepare the automation branch -----------------------------------------

if git ls-remote --exit-code --heads origin "$BRANCH" >/dev/null 2>&1; then
  git fetch --no-tags origin "refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
  git checkout -B "$BRANCH" "refs/remotes/origin/$BRANCH"
else
  git checkout -B "$BRANCH"
fi

mkdir -p -- "$(dirname -- "$REPORT_PATH")"
cp -- "$tmp_report" "$REPORT_PATH"
git add -- "$REPORT_PATH"

if git diff --cached --quiet; then
  echo "Machine report did not change after all; nothing to publish."
  exit 0
fi

git -c "user.name=$BOT_NAME" -c "user.email=$BOT_EMAIL" commit -m "$PR_TITLE" \
  -m "Отчёт сформирован скриптом scripts/audit.sh для ревизии $BASE_REVISION."

git push --set-upstream origin "$BRANCH"

# --- Create or reuse the pull request --------------------------------------

existing=$(gh pr list --head "$BRANCH" --base "$BASE_BRANCH" --state open --json number --jq '.[0].number // empty')

if [ -n "$existing" ]; then
  case $existing in
    *[!0-9]*)
      echo "error: unexpected pull request number from gh: $existing" >&2
      exit 1
      ;;
  esac
  echo "Pull request #$existing is already open for $BRANCH."
  exit 0
fi

body_file=".github/pull_request_template.md"
tmp_body=$(mktemp)

{
  echo '## Автоматический отчёт'
  echo
  echo 'Pull Request создан workflow `.github/workflows/audit-report.yml` и содержит'
  printf 'только машинный отчёт `%s`, сформированный для ревизии `%s`.\n' "$REPORT_PATH" "$BASE_REVISION"
  echo
  echo 'Ручные правки этого файла будут перезаписаны следующим запуском аудита.'
  echo 'Экспертные выводы нужно оформлять в `docs/audits/reports/`.'
  echo
  if [ -f "$body_file" ]; then
    cat -- "$body_file"
  else
    echo '_Шаблон Pull Request не найден._'
  fi
} >"$tmp_body"

gh pr create \
  --base "$BASE_BRANCH" \
  --head "$BRANCH" \
  --title "$PR_TITLE" \
  --label "$PR_LABEL" \
  --body-file "$tmp_body"

echo "Published machine report through a pull request from $BRANCH to $BASE_BRANCH."
