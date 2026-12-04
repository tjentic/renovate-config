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
# string, with / turned into __, is the file name. A missing file is an API error.
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" << 'FAKE'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
shift
endpoint='' filter='.'
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    -H) shift ;;
    --*) ;;
    *) endpoint=$1 ;;
  esac
  shift
done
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
}

add_issues() { # <name> <issues JSON array>
  echo "$2" > "$FIXTURES/repos__tjentic__$1__issues"
}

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

new_case preset_automerges_all
jq '.automerge = true' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges every update fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_automerges_other_group
jq '.packageRules += [{matchPackageNames: ["**"], automerge: true}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges a rule besides the non-major updates and the pins fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_automerges_major
jq '.packageRules[0].matchUpdateTypes += ["major"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges major updates fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_non_major_stay
jq 'del(.packageRules[0].automerge)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that stops automerging non-major updates fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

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

new_case preset_non_major_narrowed
jq '.packageRules[0].matchPackageNames = ["nothing"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that narrows the non-major automerge rule fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_automerge_outside_rules
jq '.lockFileMaintenance += {automerge: true, matchUpdateTypes: ["patch"]}' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges lock file maintenance under a non-major matcher fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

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

new_case preset_automerges_third_party_digest
jq '.packageRules[0].matchUpdateTypes += ["digest"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges digest updates of anything but tjentic pins fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_digest_after_pins
jq '.packageRules |= (map(select(.groupName == "digest updates")) as $digest | map(select(.groupName != "digest updates")) + $digest)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that groups digest updates after the pin rule fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_digest_group_renamed
jq '(.packageRules[] | select(.groupName == "digest updates") | .groupName) = "non-major dependencies"' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that puts digest updates in the automerging group fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_digest_in_automerging_group
jq '.packageRules += [{matchUpdateTypes: ["digest"], groupName: "non-major dependencies"}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset with another rule that puts digest updates in the automerging group fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_other_digest_group
jq '.packageRules += [{matchUpdateTypes: ["digest"], groupName: "other digests"}]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset with a later group for digest updates fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_pins_stay
jq '(.packageRules[] | select(.groupName == "tjentic publisher pins")) |= del(.automerge)' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that stops automerging the pins fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_nested_automerge
jq '.lockFileMaintenance.automerge = true' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that automerges lock file maintenance fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_automerge_extends
jq '.extends += [":automergeDigest"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that extends an automerge preset fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

new_case preset_widened_pins
jq '(.packageRules[] | select(.groupName == "tjentic publisher pins") | .matchPackageNames) = ["**"]' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset that widens the automerging pin rule fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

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

new_case preset_duplicate_pin_rule
jq '.packageRules = [{groupName: "tjentic publisher pins", matchPackageNames: ["**"], automerge: true}] + .packageRules' "$case_dir/default.json" > "$case_dir/default.tmp"
mv "$case_dir/default.tmp" "$case_dir/default.json"
run_check
assert "a preset with a second, wider pin rule fails" "$([ "$status" -ne 0 ] && echo 0 || echo 1)"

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

# The workflow is what picks the mode, so it must turn coverage on for the schedule and a manual run only.
coverage_line=$(grep 'CHECK_COVERAGE:' "$repository_root/.github/workflows/renovate.yml" || true)
assert "the workflow checks coverage on a schedule and a manual run only" \
  "$([[ $coverage_line == *"github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'"* ]] && echo 0 || echo 1)"
assert "the required check keeps its name" \
  "$(grep -q '^    name: Renovate automerge$' "$repository_root/.github/workflows/renovate.yml" && echo 0 || echo 1)"

[ "$failures" -eq 0 ] || { echo "${failures} failed"; exit 1; }
echo "all passed"
