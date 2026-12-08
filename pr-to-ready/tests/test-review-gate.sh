#!/usr/bin/env bash
set -euo pipefail

ACTION_PATH=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pr-to-ready-test.XXXXXXXX")
trap 'rm -rf -- "$TEST_DIR"' EXIT
mkdir "$TEST_DIR/bin"

cat > "$TEST_DIR/bin/git" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_GIT_LOG"
case "$1" in
  rev-parse) echo true ;;
  commit-tree) echo ready-sha ;;
esac
EOF
chmod +x "$TEST_DIR/bin/git"

cat > "$TEST_DIR/bin/gh" <<'EOF'
#!/usr/bin/env bash
[[ "${TEST_GH_PERMISSION:-}" == "error" ]] && { echo "gh: HTTP 401" >&2; exit 1; }
if [[ "$*" == *"/reviews/"* ]]; then echo "${TEST_GH_ASSOCIATION:-CONTRIBUTOR}"; exit 0; fi
echo "${TEST_GH_PERMISSION:-none}"
EOF
chmod +x "$TEST_DIR/bin/gh"

export PATH="$TEST_DIR/bin:$PATH"
export TEST_GIT_LOG="$TEST_DIR/git.log"
export GITHUB_ACTION_PATH="$ACTION_PATH"
export GITHUB_EVENT_NAME="pull_request_review"
export GITHUB_EVENT_PATH="$TEST_DIR/event.json"
export GITHUB_REPOSITORY="example/repo"
export GITHUB_STEP_SUMMARY="$TEST_DIR/summary"
export INPUT_USER_NAME="Test"
export INPUT_USER_EMAIL="test@example.com"

check_review() {
  local expected=$1 state=$2 body=$3 association=$4 base=${5:-main} pr_state=${6:-open} head_repo=${7:-example/repo}
  jq -n --arg state "$state" --arg body "$body" --arg association "$association" \
    --arg base "$base" --arg pr_state "$pr_state" --arg head_repo "$head_repo" \
    '{review: {id: 7, state: $state, body: $body, author_association: $association, user: {login: "tester"}},
      pull_request: {number: 1, title: "Test", state: $pr_state, base: {ref: $base},
        head: {ref: "copilot/test", sha: "head-sha", repo: {full_name: $head_repo}}}}' > "$GITHUB_EVENT_PATH"
  : > "$TEST_GIT_LOG"
  : > "$GITHUB_STEP_SUMMARY"
  local actual=accepted
  if ! "$ACTION_PATH/pr_to_ready.ah" > "$TEST_DIR/output" 2>&1; then
    actual=rejected
  fi
  if [[ "$actual" != "$expected" ]]; then
    echo "Expected $expected, got $actual: state=$state body=$body association=$association base=$base pr_state=$pr_state head_repo=$head_repo" >&2
    cat "$TEST_DIR/output" >&2
    exit 1
  fi
  if [[ "$actual" == accepted ]]; then
    grep -q '^push origin ' "$TEST_GIT_LOG"
  elif [[ "$actual" == rejected ]]; then
    grep -q "No pr-to-ready delivery:" "$TEST_DIR/output"
    grep -q "Delivery blocked:" "$GITHUB_STEP_SUMMARY"
  elif grep -q '^push origin ' "$TEST_GIT_LOG"; then
    echo "Rejected review unexpectedly pushed a branch" >&2
    exit 1
  fi
}

check_review accepted approved "" NONE
check_review accepted commented "ready" OWNER
check_review accepted commented $' \tReAdY\n' MEMBER
check_review accepted commented "ready" COLLABORATOR
check_review rejected commented "not ready" OWNER
check_review rejected commented "ready to merge" OWNER
check_review rejected commented "" OWNER
check_review rejected commented "ready" NONE
check_review rejected commented "ready" CONTRIBUTOR
TEST_GH_ASSOCIATION=MEMBER check_review accepted commented "ready" CONTRIBUTOR
TEST_GH_PERMISSION=admin check_review accepted commented "ready" CONTRIBUTOR
TEST_GH_PERMISSION=write check_review accepted commented "ready" CONTRIBUTOR
TEST_GH_PERMISSION=read check_review rejected commented "ready" CONTRIBUTOR
TEST_GH_PERMISSION=error check_review rejected commented "ready" CONTRIBUTOR
TEST_GH_PERMISSION=admin check_review rejected commented "not ready" CONTRIBUTOR
check_review rejected changes_requested "ready" OWNER
check_review rejected commented "ready" OWNER develop
check_review rejected commented "ready" OWNER main closed
check_review rejected commented "ready" OWNER main open example/fork

echo "Review gate tests passed"
