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

cd -- "$REPO_ROOT"

if [ -z "$REPORT_SOURCE" ] || [ -z "$BASE_BRANCH" ]; then
  echo "usage: $0 <report-file> <base-branch> [automation-branch]" >&2
  exit 2
fi

if [ ! -f "$REPORT_SOURCE" ]; then
  echo "error: report file not found: $REPORT_SOURCE" >&2
  exit 1
fi

if [ -z "${GH_TOKEN:-}" ] && ! gh auth status >/dev/null 2>&1; then
  echo "error: no GitHub authentication available (GH_TOKEN or gh auth login)" >&2
  exit 1
fi

git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'

# --- Skip when nothing changed ---------------------------------------------

tmp_committed=$(mktemp)
trap 'rm -f -- "$tmp_committed"' EXIT

if git show "HEAD:$REPORT_PATH" >"$tmp_committed" 2>/dev/null; then
  if cmp -s -- "$tmp_committed" "$REPORT_SOURCE"; then
    echo "Machine report is unchanged; no pull request needed."
    exit 0
  fi
fi

# --- Prepare the automation branch -----------------------------------------

if git ls-remote --exit-code --heads origin "$BRANCH" >/dev/null 2>&1; then
  git fetch --no-tags origin "$BRANCH"
  git checkout -B "$BRANCH" "origin/$BRANCH"
else
  git checkout -B "$BRANCH"
fi

mkdir -p -- "$(dirname -- "$REPORT_PATH")"
cp -- "$REPORT_SOURCE" "$REPORT_PATH"
git add -- "$REPORT_PATH"

if git diff --cached --quiet; then
  echo "Machine report did not change after all; nothing to publish."
  exit 0
fi

revision=$(git rev-parse HEAD)
git commit -m "$PR_TITLE" \
  -m "Отчёт сформирован скриптом scripts/audit.sh для ревизии $revision."

git push --set-upstream origin "$BRANCH"

# --- Create or reuse the pull request --------------------------------------

existing=$(gh pr list --head "$BRANCH" --base "$BASE_BRANCH" --state open --json number --jq '.[0].number // empty')

if [ -n "$existing" ]; then
  echo "Pull request #$existing is already open for $BRANCH."
  exit 0
fi

body_file=".github/pull_request_template.md"
tmp_body=$(mktemp)
trap 'rm -f -- "$tmp_committed" "$tmp_body"' EXIT

{
  echo '## Автоматический отчёт'
  echo
  echo "Pull Request создан workflow \`.github/workflows/audit-report.yml\` и содержит"
  echo "только машинный отчёт \`$REPORT_PATH\`, сформированный для ревизии $revision."
  echo
  echo 'Ручные правки этого файла будут перезаписаны следующим запуском аудита.'
  echo 'Экспертные выводы нужно оформлять в `docs/audits/reports/`.'
  echo
  if [ -f "$body_file" ]; then
    cat "$body_file"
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