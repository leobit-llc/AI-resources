#!/usr/bin/env bash
set -euo pipefail

# Expects GH_TOKEN, REPO, PR_NUMBER and HEAD_SHA in the environment.
WORK_DIR="${REVIEW_WORK_DIR:-/tmp}"
REVIEW_FILE="${WORK_DIR}/review.json"
SORTED_FILE="${WORK_DIR}/review_sorted.json"
ERROR_FILE="${WORK_DIR}/review_error.txt"
BOT_MARKER="🤖 **Claude Code Review**"
FAILED=0

if [ ! -f "$REVIEW_FILE" ]; then
  echo "::error::No review file generated"
  exit 1
fi

if ! jq -e 'type == "array" and all(has("file") and has("line") and has("body"))' "$REVIEW_FILE" > /dev/null 2>&1; then
  echo "::error::Invalid review.json format — expected array of {file, line, body}"
  cat "$REVIEW_FILE"
  exit 1
fi

COMMENT_COUNT=$(jq length "$REVIEW_FILE")
echo "Posting ${COMMENT_COUNT} review comments..."

if [ "$COMMENT_COUNT" -eq 0 ]; then
  gh pr comment "$PR_NUMBER" --repo "$REPO" --body "${BOT_MARKER} — No issues found. Looks good!"
  echo "Posted 'no issues' summary"
  exit 0
fi

# List every line of the new file version that a diff shows, as "path<TAB>line".
diff_lines() {
  awk '
    /^diff --git / { in_hunk = 0; path = ""; next }
    !in_hunk && /^\+\+\+ / { path = substr($0, 5); sub(/\t$/, "", path); sub(/^b\//, "", path); next }
    /^@@ / { split($3, n, ","); line = substr(n[1], 2) + 0; in_hunk = 1; next }
    !in_hunk || path == "/dev/null" { next }
    /^[ +]/ { print path "\t" line; line++ }
  ' "$1"
}

diff_lines "${WORK_DIR}/pr_diff_u3.patch" > "${WORK_DIR}/lines_u3.tsv"
diff_lines "${WORK_DIR}/pr_diff_u10.patch" > "${WORK_DIR}/lines_u10.tsv"

# Sort comments by where they can be posted:
#   general - not tied to a line
#   batch   - line is in GitHub's own diff (3 lines of context), always accepted
#   single  - line is only in the 10-line context, GitHub may reject it
#   outside - line is not in the diff, cannot be inline
jq --rawfile u3 "${WORK_DIR}/lines_u3.tsv" --rawfile u10 "${WORK_DIR}/lines_u10.tsv" '
  def lineset: split("\n") | map({key: ., value: true}) | from_entries;
  ($u3 | lineset) as $near | ($u10 | lineset) as $wide |
  map(
    "\(.file)\t\(.line)" as $key |
    . + {kind: (
      if .file == null or .line == null then "general"
      elif $near[$key] then "batch"
      elif $wide[$key] then "single"
      else "outside" end
    )}
  ) | group_by(.kind) | map({key: .[0].kind, value: .}) | from_entries
' "$REVIEW_FILE" > "$SORTED_FILE"

count() { jq --arg k "$1" '.[$k] // [] | length' "$SORTED_FILE"; }
item() { jq -c --arg k "$1" --argjson i "$2" '.[$k][$i]' "$SORTED_FILE"; }

# post_comment <text>: plain PR comment
post_comment() {
  if printf '%s\n\n%s\n' "$BOT_MARKER" "$1" | gh pr comment "$PR_NUMBER" --repo "$REPO" --body-file -; then
    echo "Comment posted"
  else
    echo "::warning::Could not post a comment"
    FAILED=$((FAILED + 1))
  fi
  sleep 0.3
}

# post_with_location <item>: plain PR comment that names the file and line
post_with_location() {
  post_comment "$(echo "$1" | jq -r '"**`\(.file):\(.line)`** — \(.body)"')"
}

# post_inline <item>: single inline comment, or a plain one if GitHub rejects it
post_inline() {
  if echo "$1" | jq --arg commit "$HEAD_SHA" --arg marker "$BOT_MARKER" '{
      commit_id: $commit,
      path: .file,
      line: (.line | tonumber),
      side: "RIGHT",
      body: ($marker + "\n\n" + .body)
    }' | gh api --method POST "/repos/${REPO}/pulls/${PR_NUMBER}/comments" --input - > /dev/null 2> "$ERROR_FILE"; then
    echo "Inline comment posted: $(echo "$1" | jq -r '"\(.file):\(.line)"')"
    sleep 0.3
  else
    echo "Inline comment rejected, posting as a plain comment: $(head -c 300 "$ERROR_FILE")"
    post_with_location "$1"
  fi
}

for ((i = 0; i < $(count general); i++)); do
  post_comment "$(item general "$i" | jq -r '.body')"
done

# Post inline comments as one PR review
BATCH_COUNT=$(count batch)
if [ "$BATCH_COUNT" -gt 0 ]; then
  if jq --arg commit "$HEAD_SHA" --arg marker "$BOT_MARKER" '{
      commit_id: $commit,
      body: $marker,
      event: "COMMENT",
      comments: [.batch[] | {path: .file, line: (.line | tonumber), side: "RIGHT", body: .body}]
    }' "$SORTED_FILE" | gh api --method POST "/repos/${REPO}/pulls/${PR_NUMBER}/reviews" --input - > /dev/null 2> "$ERROR_FILE"; then
    echo "Posted review with ${BATCH_COUNT} inline comments"
  else
    echo "Batch review failed, posting comments one by one: $(head -c 300 "$ERROR_FILE")"
    for ((i = 0; i < BATCH_COUNT; i++)); do
      post_inline "$(item batch "$i")"
    done
  fi
fi

for ((i = 0; i < $(count single); i++)); do
  post_inline "$(item single "$i")"
done

for ((i = 0; i < $(count outside); i++)); do
  post_with_location "$(item outside "$i")"
done

if [ "$FAILED" -gt 0 ]; then
  echo "::error::${FAILED} of ${COMMENT_COUNT} comments could not be posted"
  exit 1
fi
