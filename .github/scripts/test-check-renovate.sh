#!/usr/bin/env bash
# Test check-renovate.sh against a fake gh that serves canned GitHub responses, so no network or token is needed.
# Needs jq. Run it from anywhere.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repository_root=$(cd "$script_dir/../.." && pwd)
cache_dir=${XDG_CACHE_HOME:-$HOME/.cache}
mkdir -p "$cache_dir"
scratch=$(mktemp -d "$cache_dir/check-renovate-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

# The fake gh answers `gh api [flags] <endpoint> [--jq <filter>]` from $FIXTURES: the endpoint without its query
# string, with / turned into __, is the file name. A missing file is an API error. A write (-X POST or PATCH) changes
# nothing: it appends the method, the endpoint and its fields to $FIXTURES/writes.
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" << 'FAKE'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
shift
endpoint='' filter='.' method=GET fields='' name=''
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    -H) shift ;;
    -X) method=$2; shift ;;
    -f) fields="$fields $2"; [[ $2 != name=* ]] || name=${2#name=}; shift ;;
    --*) ;;
    *) endpoint=$1 ;;
  esac
  shift
done
# A GraphQL query is a read, served from graphql__<repository name>.
[ "$endpoint" != graphql ] || endpoint="graphql__$name"
if [ "$method" != GET ]; then
  echo "$method $endpoint$fields" >> "$FIXTURES/writes"
  [ -z "${FAIL_WRITES:-}" ] || { echo "gh: Forbidden (HTTP 403)" >&2; exit 1; }
  echo "https://github.com/written"
  exit 0
fi
file="$FIXTURES/$(sed 's|?.*||; s|/|__|g' <<< "$endpoint")"
[ -f "$file" ] || { echo "gh: Not Found (HTTP 404): $endpoint" >&2; exit 1; }
if [[ $endpoint == */contents/* ]]; then cat "$file"; else jq -r "$filter" "$file"; fi
FAKE
chmod +x "$scratch/bin/gh"

timestamp() { # <days ago>
  jq -rn --argjson days "$1" 'now - $days * 86400 | floor | todate'
}

failures=0
assert() { # <description> <condition result: 0 holds>
  if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

new_case() { # <name>: an empty org with the app installed on all repositories
  case_dir="$scratch/$1"
  FIXTURES="$case_dir/fixtures"
  mkdir -p "$FIXTURES"
  cp "$repository_root/default.json" "$repository_root/org-inherited-config.json" "$case_dir/"
  echo '[]' > "$FIXTURES/orgs__tjentic__repos"
  installation all
}

installation() { # <repository_selection>
  jq -n --arg selection "$1" \
    '{installations: [{app_slug: "other", repository_selection: "selected"}, {app_slug: "renovate", repository_selection: $selection}]}' \
    > "$FIXTURES/orgs__tjentic__installations"
}

add_repository() { # <name> <days since created> [archived] [fork] [has_issues]
  jq --arg name "$1" --arg created "$(timestamp "$2")" --argjson archived "${3:-false}" \
    --argjson fork "${4:-false}" --argjson issues "${5:-true}" \
    '. + [{full_name: ("tjentic/" + $name), created_at: $created, archived: $archived, fork: $fork, has_issues: $issues}]' \
    "$FIXTURES/orgs__tjentic__repos" > "$FIXTURES/repos.tmp"
  mv "$FIXTURES/repos.tmp" "$FIXTURES/orgs__tjentic__repos"
  echo '[]' > "$FIXTURES/repos__tjentic__$1__pulls"
  echo '{"data": {"repository": {"autoMergeAllowed": true}}}' > "$FIXTURES/graphql__$1"
  required_checks "$1" test review
}

required_checks() { # <repository> <context>...
  local repository=$1
  shift
  jq -n '[{type: "required_status_checks", parameters: {required_status_checks: [$ARGS.positional[] | {context: .}]}}]' \
    --args "$@" > "$FIXTURES/repos__tjentic__${repository}__rules__branches__main"
}

add_issues() { # <name> <issues JSON array>
  echo "$2" > "$FIXTURES/repos__tjentic__$1__issues"
}

# A pull request Renovate opened <days ago> days ago, with the head commit <sha>.
add_renovate_pull() { # <repository> <number> <days ago> <sha>
  local file="$FIXTURES/repos__tjentic__$1__pulls"
  jq --argjson number "$2" --arg created "$(timestamp "$3")" --arg sha "$4" --arg repository "$1" \
    '. + [{number: $number, html_url: ("https://github.com/tjentic/" + $repository + "/pull/" + ($number | tostring)), user: {login: "renovate[bot]"}, created_at: $created, head: {sha: $sha}}]' \
    "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}

add_check_runs() { # <repository> <sha> <check runs JSON array>
  jq -n --argjson runs "$3" '{check_runs: $runs}' > "$FIXTURES/repos__tjentic__$1__commits__$2__check-runs"
}

add_statuses() { # <repository> <sha> <statuses JSON array>
  jq -n --argjson statuses "$3" '{statuses: $statuses}' > "$FIXTURES/repos__tjentic__$1__commits__$2__status"
}

status_case=0
dashboard='{"number": 1, "title": "Dependency Dashboard", "user": {"login": "renovate[bot]"}}'

run_check() { # sets $output and $status; CHECK_COVERAGE comes from the caller's environment
  status=0
  output=$(cd "$case_dir" && PATH="$scratch/bin:$PATH" FIXTURES="$FIXTURES" "$script_dir/check-renovate.sh" 2>&1) || status=$?
}

contains() { grep -qF -- "$1" <<< "$output"; }

new_case covered
add_repository covered 30
add_issues covered "[$dashboard]"
run_check
assert "a repository with a dashboard passes" "$status"
assert "the summary counts it" "$(contains 'checked 1 repositories' && echo 0 || echo 1)"

new_case missing
add_repository covered 30
add_issues covered "[$dashboard]"
add_repository uncovered 30
add_issues uncovered '[]'
run_check
assert "a repository without a dashboard fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"
assert "the failure names it" "$(contains '::error::tjentic/uncovered has no open Dependency Dashboard issue' && echo 0 || echo 1)"
assert "the failure gives the settings URL" "$(contains 'https://github.com/organizations/tjentic/settings/installations' && echo 0 || echo 1)"
assert "the failure leaves out a covered repository" "$(contains 'tjentic/covered ' && echo 1 || echo 0)"

new_case lookalikes
add_repository lookalikes 30
add_issues lookalikes '[
  {"number": 2, "title": "Dependency Dashboard", "pull_request": {"url": "x"}},
  {"number": 3, "title": "Something else"}
]'
run_check
assert "a pull request or another issue is not a dashboard" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case archived
add_repository archived 30 true
run_check
assert "an archived repository is left out" "$status"

new_case fork
add_repository forked 30 false true
run_check
assert "a fork is left out" "$status"

new_case listing_fails
rm "$FIXTURES/orgs__tjentic__repos"
run_check
assert "a failed repository listing fails the check" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case grace
add_repository young 1
run_check
assert "a repository inside its grace period passes without a dashboard" "$status"
assert "the summary counts it as awaiting" "$(contains '1 created within 2 days' && echo 0 || echo 1)"

new_case change_run
add_repository uncovered 30
add_issues uncovered '[]'
installation selected
CHECK_COVERAGE=false run_check
assert "a run that gates a change ignores missing dashboards and the installation" "$status"
assert "it says coverage was not checked" "$(contains 'without dashboard coverage' && echo 0 || echo 1)"

new_case change_run_config
add_repository optout 30
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__optout__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "automerge": false}' > "$FIXTURES/repos__tjentic__optout__contents__renovate.json"
CHECK_COVERAGE=false run_check
assert "a run that gates a change still fails on a repository config" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case scheduled_run
add_repository uncovered 30
add_issues uncovered '[]'
CHECK_COVERAGE=true run_check
assert "a scheduled run fails on missing dashboards" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case after_grace
add_repository older 3
run_check
assert "a repository past its grace period needs a dashboard" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case no_issues
add_repository noissues 30 false false false
run_check
assert "a repository with issues turned off fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"
assert "the failure says issues are off" "$(contains 'tjentic/noissues has issues turned off' && echo 0 || echo 1)"

new_case selected
installation selected
run_check
assert "an installation on selected repositories fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"
assert "the failure gives the settings URL" "$(contains 'installed on selected repositories' && contains 'https://github.com/organizations/tjentic/settings/installations' && echo 0 || echo 1)"

new_case not_installed
echo '{"installations": []}' > "$FIXTURES/orgs__tjentic__installations"
run_check
assert "a missing installation fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case unreadable
rm "$FIXTURES/orgs__tjentic__installations"
add_repository covered 30
add_issues covered "[$dashboard]"
run_check
assert "an installation the token cannot read is skipped" "$status"
assert "the skip says why" "$(contains 'this token cannot read the organization' && echo 0 || echo 1)"

new_case dashboard_off
add_repository optout 30
add_issues optout "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__optout__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "dependencyDashboard": {"enabled": false}}' > "$FIXTURES/repos__tjentic__optout__contents__renovate.json"
run_check
assert "a repository config that turns the dashboard off fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case legacy_dashboard_off
add_repository legacy 30
add_issues legacy "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__legacy__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config", ":disableDependencyDashboard"]}' > "$FIXTURES/repos__tjentic__legacy__contents__renovate.json"
run_check
assert "a repository config that extends the disabling preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case dashboard_on
add_repository optin 30
add_issues optin "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__optin__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "dependencyDashboard": {"enabled": true}}' > "$FIXTURES/repos__tjentic__optin__contents__renovate.json"
run_check
assert "a repository config that leaves the dashboard on passes" "$status"

new_case preset_no_release_age
jq 'del(.packageRules[2].minimumReleaseAge)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that stops delaying outside releases fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_release_age_for_pins
jq '.minimumReleaseAge = "3 days"' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that delays every release, tjentic pins included, fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_release_age_narrowed
jq '.packageRules[2].matchUpdateTypes = ["major"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that narrows the release delay with another matcher fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_release_age_optional
jq '.internalChecksFilter = "none"' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that filters out the release delay fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_release_age
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "packageRules": [{"matchPackageNames": ["**"], "minimumReleaseAge": null}]}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that removes the release delay fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case org_config_release_age
jq '.minimumReleaseAge = null' "$case_dir/org-inherited-config.json" > "$case_dir/org.tmp"
mv "$case_dir/org.tmp" "$case_dir/org-inherited-config.json"
run_check
assert "an org default config that removes the release delay fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_internal_checks
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "internalChecksAsSuccess": true}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that counts internal checks as success fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_stability_days
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "stabilityDays": 0}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that sets stabilityDays fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_automerges_everything
run_check
assert "the shipped preset automerges every update, lock file maintenance included" "$status"

new_case preset_stops_automerging
jq '.automerge = false' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that stops automerging by default fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_lock_file_maintenance_waits
jq 'del(.lockFileMaintenance.automerge)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset whose lock file maintenance does not automerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_major_waits
jq '.packageRules += [{matchUpdateTypes: ["major"], automerge: false}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that holds major updates for a review fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_digest_waits
jq '(.packageRules[] | select(.groupName == "digest updates")) += {automerge: false}' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that holds digest updates for a review fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case stuck_pull
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_renovate_pull stuck 7 3 aaa111
add_check_runs stuck aaa111 '[{"name": "Rulesets hold", "conclusion": "failure", "status": "completed"}, {"name": "lint", "conclusion": "success", "status": "completed"}, {"name": "slow", "conclusion": null, "status": "in_progress"}]'
add_statuses stuck aaa111 '[{"context": "renovate/artifacts", "state": "failure"}, {"context": "renovate/stability-days", "state": "success"}]'
run_check
assert "a Renovate pull request open for days fails the check" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"
assert "the failure names the pull request" "$(contains 'https://github.com/tjentic/stuck/pull/7 has been open more than 1 day' && echo 0 || echo 1)"
assert "the failure names the failing and unfinished checks" "$(contains 'Rulesets hold (failure), slow (in_progress), renovate/artifacts (failure)' && echo 0 || echo 1)"
assert "the failure leaves out a passing check" "$(contains 'lint (' && echo 1 || echo 0)"
assert "no issue is opened without a repository for it" "$([ ! -f "$FIXTURES/writes" ] && echo 0 || echo 1)"

new_case stuck_pull_issue
add_repository renovate-config 30
add_issues renovate-config "[$dashboard]"
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_renovate_pull stuck 7 3 aaa111
add_check_runs stuck aaa111 '[{"name": "Rulesets hold", "conclusion": "failure", "status": "completed"}]'
add_statuses stuck aaa111 '[]'
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a stuck pull request opens one issue in the issue repository" "$([ "$(grep -c '^POST repos/tjentic/renovate-config/issues ' "$FIXTURES/writes")" -eq 1 ] && echo 0 || echo 1)"
assert "the issue is titled for the pull request" "$(grep -qF 'title=Renovate pull request tjentic/stuck#7 is stuck' "$FIXTURES/writes" && echo 0 || echo 1)"
assert "the issue says why" "$(grep -qF 'Rulesets hold (failure)' "$FIXTURES/writes" && echo 0 || echo 1)"

new_case stuck_pull_issue_exists
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/stuck#7 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}]"
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_renovate_pull stuck 7 3 aaa111
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a stuck pull request that has an issue gets no second one" "$([ ! -f "$FIXTURES/writes" ] && echo 0 || echo 1)"

new_case stuck_pull_resolved
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/stuck#7 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}, {\"number\": 10, \"title\": \"Another issue\"}]"
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a check with no stuck pull request passes" "$status"
assert "the issue of a pull request that is gone closes" "$([ "$(grep -c '^PATCH repos/tjentic/renovate-config/issues/9 ' "$FIXTURES/writes")" -eq 1 ] && echo 0 || echo 1)"
assert "an unrelated issue stays open" "$(grep -q 'issues/10 ' "$FIXTURES/writes" && echo 1 || echo 0)"

new_case young_pull
add_repository young 30
add_issues young "[$dashboard]"
add_renovate_pull young 3 0 bbb222
run_check
assert "a Renovate pull request under a day old passes" "$status"

new_case other_author_pull
add_repository mine 30
add_issues mine "[$dashboard]"
add_renovate_pull mine 4 9 ccc333
jq '.[0].user.login = "someone"' "$FIXTURES/repos__tjentic__mine__pulls" > "$FIXTURES/p.tmp"
mv "$FIXTURES/p.tmp" "$FIXTURES/repos__tjentic__mine__pulls"
run_check
assert "an old pull request from a person is not Renovate's" "$status"

new_case change_run_pull
add_repository stuck 30
add_renovate_pull stuck 7 3 aaa111
CHECK_COVERAGE=false run_check
assert "a run that gates a change leaves stuck pull requests to the daily run" "$status"

new_case stuck_pulls_unlistable
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/gone#7 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}]"
add_repository gone 30
add_issues gone "[$dashboard]"
rm -f "$FIXTURES/repos__tjentic__gone__pulls"
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a repository whose pull requests can't be listed fails the check" "$([ "$status" -ne 0 ] && contains "tjentic/gone's open pull requests could not be listed" && echo 0 || echo 1)"
assert "no issue closes while a listing failed" "$([ ! -f "$FIXTURES/writes" ] && echo 0 || echo 1)"

new_case stuck_issues_unlistable
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_renovate_pull stuck 7 3 aaa111
add_check_runs stuck aaa111 '[]'
add_statuses stuck aaa111 '[]'
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "an issue repository that can't be listed fails the check" "$([ "$status" -ne 0 ] && contains "could not be listed, so no issue is opened or closed" && echo 0 || echo 1)"
assert "no issue opens while the issues are unknown" "$([ ! -f "$FIXTURES/writes" ] && echo 0 || echo 1)"

new_case stuck_checks_unreadable
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_renovate_pull stuck 7 3 aaa111
run_check
assert "a stuck pull request whose checks can't be read says so" "$(contains 'its checks could not be read' && echo 0 || echo 1)"

new_case preset_hold_for_approval
jq '.packageRules += [{matchUpdateTypes: ["major"], dependencyDashboardApproval: true}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule that holds updates for approval fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_switches_off
jq '.packageRules += [{matchUpdateTypes: ["major"], enabled: false}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule that switches major updates off fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case org_config_turns_off
jq '.automerge = false' "$case_dir/org-inherited-config.json" > "$case_dir/org.tmp"
mv "$case_dir/org.tmp" "$case_dir/org-inherited-config.json"
run_check
assert "an org default config that turns automerge off fails" "$([ "$status" -ne 0 ] && contains 'turns automerge off' && echo 0 || echo 1)"

new_case issue_write_fails
add_repository renovate-config 30
add_issues renovate-config "[$dashboard]"
add_repository stuck 30
add_issues stuck "[$dashboard]"
add_repository later 30
add_issues later '[]'
add_renovate_pull stuck 7 3 aaa111
add_check_runs stuck aaa111 '[]'
add_statuses stuck aaa111 '[]'
FAIL_WRITES=1 ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a failed issue write is reported and the check goes on" "$(contains 'Could not open an issue in tjentic/renovate-config' && contains 'tjentic/later has no open Dependency Dashboard' && contains 'checked 3 repositories' && echo 0 || echo 1)"

new_case repository_disables_a_manager_by_key
add_repository pinned 30
add_issues pinned "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__pinned__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "pyenv": {"enabled": false}}' > "$FIXTURES/repos__tjentic__pinned__contents__renovate.json"
run_check
assert "a repository that disables one manager by its key passes" "$status"

new_case repository_disables_a_manager
add_repository pinned 30
add_issues pinned "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__pinned__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "packageRules": [{"matchManagers": ["pyenv"], "enabled": false}]}' > "$FIXTURES/repos__tjentic__pinned__contents__renovate.json"
run_check
assert "a repository rule that disables one manager passes" "$status"

new_case stuck_issue_of_a_person
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/gone#7 is stuck\", \"user\": {\"login\": \"someone\"}}]"
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "an issue a person opened with a stuck title is left alone" "$([ ! -f "$FIXTURES/writes" ] && echo 0 || echo 1)"

new_case stuck_pulls_one_unlistable
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/gone#7 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}, {\"number\": 11, \"title\": \"Renovate pull request tjentic/fine#3 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}]"
add_repository gone 30
add_issues gone "[$dashboard]"
rm "$FIXTURES/repos__tjentic__gone__pulls"
add_repository fine 30
add_issues fine "[$dashboard]"
ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "an unlistable repository keeps its issue open" "$(grep -q 'issues/9 ' "$FIXTURES/writes" && echo 1 || echo 0)"
assert "a repository that listed fine has its resolved issue closed" "$(grep -q '^PATCH repos/tjentic/renovate-config/issues/11 ' "$FIXTURES/writes" && echo 0 || echo 1)"

new_case preset_limits_updates
jq '.packageRules += [{matchUpdateTypes: ["major"], prHourlyLimit: 1}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule that limits updates fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_dashboard_off_once
add_repository optout 30
add_issues optout "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__optout__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "dependencyDashboard": {"enabled": false}}' > "$FIXTURES/repos__tjentic__optout__contents__renovate.json"
run_check
assert "a turned-off dashboard is one problem, not also a switched-off update" "$(contains '1 problems' && echo 0 || echo 1)"

new_case preset_widens_the_off_rule
jq '(.packageRules[] | select(.enabled == false)) |= del(.matchPackageNames)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset whose switched-off rule is widened to every package in plugin-template fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case close_fails_with_two_stuck
add_repository renovate-config 30
add_issues renovate-config "[$dashboard, {\"number\": 9, \"title\": \"Renovate pull request tjentic/gone#7 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}, {\"number\": 12, \"title\": \"Renovate pull request tjentic/two#2 is stuck\", \"user\": {\"login\": \"github-actions[bot]\"}}]"
add_repository two 30
add_issues two "[$dashboard]"
add_renovate_pull two 1 3 aaa111
add_renovate_pull two 2 3 bbb222
add_check_runs two aaa111 '[]'
add_statuses two aaa111 '[]'
add_check_runs two bbb222 '[]'
add_statuses two bbb222 '[]'
FAIL_WRITES=1 ISSUE_REPOSITORY=tjentic/renovate-config run_check
assert "a failed close is reported" "$(contains 'Could not close tjentic/renovate-config#9' && echo 0 || echo 1)"
assert "an issue that already exists for one of two stuck pull requests is not reopened" "$(grep -q 'title=Renovate pull request tjentic/two#2' "$FIXTURES/writes" && echo 1 || echo 0)"
assert "the other stuck pull request still gets its issue" "$(grep -q 'title=Renovate pull request tjentic/two#1 is stuck' "$FIXTURES/writes" && echo 0 || echo 1)"

new_case preset_automerge_extends
jq '.extends += [":automergeDigest"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that extends an automerge preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_automerges
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "automerge": true}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that enables automerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_automerge_preset
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config", ":automergeAll"]}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that extends an automerge preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_long_automerge_preset
jq '.extends += ["default:automergeAll"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that extends default:automergeAll fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_later_rule_disables
jq '.packageRules += [{matchDatasources: ["git-refs"], automerge: false}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset with a later rule that turns automerge off fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case org_config_automerges
jq '.automerge = true' "$case_dir/org-inherited-config.json" > "$case_dir/org.tmp"
mv "$case_dir/org.tmp" "$case_dir/org-inherited-config.json"
run_check
assert "an org default config that enables automerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_automerge_string
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "packageRules": [{"matchPackageNames": ["**"], "extends": ":automergeAll"}]}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository rule that extends an automerge preset as a string fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_foreign_preset
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config", "github>someone/presets"]}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that extends another preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_nested_preset
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "packageRules": [{"matchPackageNames": ["**"], "extends": ["github>someone/presets"]}]}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository rule that extends another preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_ignore_tests
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "ignoreTests": true}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that ignores tests fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case repository_platform_automerge
add_repository eager 30
add_issues eager "[$dashboard]"
echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__eager__git__trees__HEAD"
echo '{"extends": ["github>tjentic/renovate-config"], "platformAutomerge": true}' > "$FIXTURES/repos__tjentic__eager__contents__renovate.json"
run_check
assert "a repository config that sets platformAutomerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_ignore_tests
jq '.ignoreTests = true' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that ignores tests fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_rule_platform_automerge
jq '(.packageRules[] | select(.groupName == "tjentic publisher pins")) += {platformAutomerge: true}' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule that sets platformAutomerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_later_rule_platform
jq '.packageRules += [{matchDatasources: ["git-refs"], platformAutomerge: true}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule matched by datasource that sets platformAutomerge fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_foreign_extends
jq '.extends += ["github>someone/presets"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that extends a foreign preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case org_config_foreign_extends
jq '.extends += ["github>someone/presets"]' "$case_dir/org-inherited-config.json" > "$case_dir/org.tmp"
mv "$case_dir/org.tmp" "$case_dir/org-inherited-config.json"
run_check
assert "an org default config that extends a foreign preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_silent
jq 'del(.dependencyDashboard)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that stops enabling the dashboard fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_off
jq '.dependencyDashboard.enabled = false' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that turns the dashboard off fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case auto_merge_off
add_repository slow 30
add_issues slow "[$dashboard]"
echo '{"data": {"repository": {"autoMergeAllowed": false}}}' > "$FIXTURES/graphql__slow"
run_check
assert "a repository that does not allow auto-merge fails" "$([ "$status" -ne 0 ] && contains 'tjentic/slow does not allow auto-merge' && echo 0 || echo 1)"
CHECK_COVERAGE=false run_check
assert "a run that gates a change ignores the repository's auto-merge setting" "$status"

new_case no_required_test
add_repository bare 30
add_issues bare "[$dashboard]"
required_checks bare review
run_check
assert "a repository that requires only review fails" "$([ "$status" -ne 0 ] && contains 'tjentic/bare requires no test' && echo 0 || echo 1)"
echo '[{"type": "pull_request"}]' > "$FIXTURES/repos__tjentic__bare__rules__branches__main"
run_check
assert "a repository that requires no check at all fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case unreadable_settings
add_repository hidden 30
add_issues hidden "[$dashboard]"
rm "$FIXTURES/graphql__hidden" "$FIXTURES/repos__tjentic__hidden__rules__branches__main"
run_check
assert "a setting that cannot be read fails" "$([ "$status" -ne 0 ] && contains "auto-merge setting could not be read" && contains "rules for main could not be read" && echo 0 || echo 1)"

new_case unprocessed_settings
add_repository young 1
add_repository forked 30 false true
rm "$FIXTURES/graphql__young" "$FIXTURES/graphql__forked"
run_check
assert "a new repository and a fork are not held to auto-merge" "$status"

new_case preset_rule_renames_status
jq '.packageRules[0].statusCheckNames = {minimumReleaseAge: null}' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset rule that stops posting review fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

# Each of these keeps the release-delay keys as they are, so only the rule on the status can fail it.
# shellcheck disable=SC2016 # the backticks are literal
for mutation in \
  '.statusCheckNames.minimumReleaseAge = "renovate/stability-days"' \
  '.statusCheckWhen = {mergeConfidence: "never"}' \
  '.packageRules[0].statusCheckNames = {mergeConfidence: null}' \
  '.packageRules[0].statusCheckWhen = {mergeConfidence: "never"}'; do
  new_case "preset_status_$((status_case += 1))"
  jq "$mutation" "$case_dir/default.json" > "$case_dir/default.tmp"
  mv "$case_dir/default.tmp" "$case_dir/default.json"
  run_check
  assert "a preset with $mutation fails on the review status" "$([ "$status" -ne 0 ] && contains 'post `review` on every update' && echo 0 || echo 1)"
done

for setting in statusCheckNames statusCheckWhen; do
  new_case "repository_$setting"
  add_repository quiet 30
  add_issues quiet "[$dashboard]"
  echo '{"tree": [{"type": "blob", "path": "renovate.json"}]}' > "$FIXTURES/repos__tjentic__quiet__git__trees__HEAD"
  echo '{"extends": ["github>tjentic/renovate-config"], "'"$setting"'": {"mergeConfidence": null}}' > "$FIXTURES/repos__tjentic__quiet__contents__renovate.json"
  run_check
  assert "a repository config that sets $setting fails" "$([ "$status" -ne 0 ] && contains 'tjentic/quiet' && echo 0 || echo 1)"
done

new_case preset_zero_wait
jq '.minimumReleaseAge = "0 days"' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset with a zero wait, which Renovate drops, fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

# The workflow is what picks the mode, so it must turn coverage on for the schedule and a manual run only.
coverage_line=$(grep 'CHECK_COVERAGE:' "$repository_root/.github/workflows/renovate.yml" || true)
assert "the workflow checks coverage on a schedule and a manual run only" \
  "$([[ $coverage_line == *"github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'"* ]] && echo 0 || echo 1)"
assert "the required check keeps its name" \
  "$(grep -q '^    name: Renovate automerge$' "$repository_root/.github/workflows/renovate.yml" && echo 0 || echo 1)"

# main requires these beside `review`: GitHub merges an update without waiting for a check it does not require.
assert "the required validation checks keep their names" \
  "$(grep -q '^    name: Renovate config validator$' "$repository_root/.github/workflows/validate.yml" &&
    grep -q '^    name: Check script tests$' "$repository_root/.github/workflows/validate.yml" && echo 0 || echo 1)"

[ "$failures" -eq 0 ] || { echo "${failures} failed"; exit 1; }
echo "all passed"
