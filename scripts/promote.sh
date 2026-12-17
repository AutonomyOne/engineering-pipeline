#!/usr/bin/env bash
# Merge a promotion pull request (dev -> staging, or staging -> main) by
# fast-forward: the base branch is moved to the pull request's head commit,
# and GitHub then marks the pull request merged.
#
# It merges only when GitHub reports the pull request as mergeable under the
# base branch's ruleset, and it checks the approval (for main) and the
# required CI check on the exact commit being promoted.
#
# Env:
#   PR                    pull request number
#   REPO                  owner/name
#   GH_TOKEN              token used for the GitHub API; must not belong to a
#                         ruleset bypass actor, so GitHub reports the real
#                         merge state
#   REQUIRED_CHECK        name of the check that must have passed on the
#                         commit (default: lint-and-test)
#   PROMOTE_POLL_SECONDS  seconds between mergeability polls (default: 10)
# The git remote's credentials make the push.

set -euo pipefail

fail() {
  echo "$*" >&2
  exit 1
}

pr="${PR:?PR must be set to the promotion pull request number}"
repo="${REPO:?REPO must be set to owner/name}"
check="${REQUIRED_CHECK:-lint-and-test}"

pull() { gh api "repos/${repo}/pulls/${pr}" --jq "$1"; }

IFS=$'\t' read -r base head head_repo state draft author merged \
  < <(pull '[.base.ref, .head.ref, .head.repo.full_name, .state, .draft, .user.login, .merged] | @tsv')

case "${head}:${base}" in
  dev:staging | staging:main) ;;
  *) fail "PR #${pr} is ${head} -> ${base}; Promote only merges dev -> staging or staging -> main" ;;
esac
[ "$head_repo" = "$repo" ] || fail "PR #${pr} comes from ${head_repo}, not ${repo}"
if [ "$state" != open ]; then
  # The trigger can ask twice (a re-run, a second approval); a pull request
  # Promote already merged is fine. One merged any other way is not.
  if [ "$merged" = true ]; then
    git fetch --quiet origin "$base"
    if git merge-base --is-ancestor "$(pull '.head.sha')" "origin/${base}"; then
      echo "PR #${pr} is already promoted; nothing to do"
      exit 0
    fi
    fail "PR #${pr} was merged without Promote (the merge button?), so ${base} now has a commit ${head} doesn't. Realign the branches by hand."
  fi
  fail "PR #${pr} is ${state}"
fi
[ "$draft" = false ] || fail "PR #${pr} is a draft"

# GitHub computes mergeability in the background, so right after a check
# finishes or a review lands it can still read "unknown" or "blocked". Give it
# a minute to settle before refusing.
merge_state=unknown
for _ in 1 2 3 4 5 6; do
  merge_state="$(pull '.mergeable_state')"
  case "$merge_state" in clean | has_hooks) break ;; esac
  sleep "${PROMOTE_POLL_SECONDS:-10}"
done
case "$merge_state" in
  clean | has_hooks) ;;
  *) fail "PR #${pr} isn't mergeable under the ${base} ruleset (state: ${merge_state}). It needs its required approval and checks first." ;;
esac

# Read the head commit after the state check, so a push in between can't slip
# an unreviewed commit through.
sha="$(pull '.head.sha')"

if [ "$base" = main ]; then
  approvers="$(gh api "repos/${repo}/pulls/${pr}/reviews?per_page=100" --jq "
    [.[] | select(.user.login != \"${author}\" and .state != \"COMMENTED\")]
    | group_by(.user.login) | map(max_by(.submitted_at))
    | map(select(.state == \"APPROVED\" and .commit_id == \"${sha}\") | .user.login)
    | join(\", \")")"
  [ -n "$approvers" ] || fail "PR #${pr} has no approval of ${sha} from anyone other than ${author}"
  echo "Approved by ${approvers}"
fi

# CI runs on every commit that lands on dev, so the result is on this commit.
check_query="$(jq -rn --arg v "$check" '$v | @uri')"
ci="$(gh api "repos/${repo}/commits/${sha}/check-runs?check_name=${check_query}&filter=latest" \
  --jq '.check_runs | map(.conclusion // "pending")
        | if length == 0 then "missing"
          elif all(. == "success") then "success"
          else map(select(. != "success"))[0] end')"
[ "$ci" = success ] || fail "${check} on ${sha} is '${ci}'; promote only a commit whose CI passed"

git fetch --quiet origin "$head" "$base"
git merge-base --is-ancestor "$sha" "origin/${head}" ||
  fail "${sha} is no longer on ${head}; re-run Promote"
git merge-base --is-ancestor "origin/${base}" "$sha" || fail "${base} has commits that ${sha} doesn't contain, so this isn't a fast-forward.
Something reached ${base} without Promote (the merge button, or a direct push). Realign the branches by hand first."

commits="$(git log --oneline "origin/${base}..${sha}")"
git push origin "${sha}:refs/heads/${base}"
echo "Promoted ${base} to ${sha} (PR #${pr})"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Promoted \`${base}\` to \`${sha:0:7}\` (PR #${pr})"
    echo
    echo '```'
    echo "$commits"
    echo '```'
  } >>"$GITHUB_STEP_SUMMARY"
fi
