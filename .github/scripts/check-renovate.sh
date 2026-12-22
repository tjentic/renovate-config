#!/usr/bin/env bash
# Fail when Renovate does not keep the organization's repositories current. That is when:
#   - default.json stops automerging every update, or lock file maintenance, or stops enabling the Dependency Dashboard;
#   - default.json delays a release from outside the tjentic organization by anything but 3 days, or delays a tjentic pin;
#   - a repository has its own Renovate config that extends anything but the preset, turns automerge on or off, sets a
#     release delay option, holds updates for approval or a limit, or turns the dashboard off;
#   - a repository has no open Dependency Dashboard issue from Renovate, which is how a repository the app
#     does not cover shows up, a day after it is added;
#   - the Renovate app is installed on selected repositories instead of all of them;
#   - a public repository does not allow auto-merge, or requires no test on its default branch;
#   - a Renovate pull request has been open more than a day, which means its checks fail or something else holds it. The
#     check opens an issue in ISSUE_REPOSITORY, if set, naming the pull request and what holds it, and closes that issue
#     once the pull request is gone.
# The last four depend on the state of the organization rather than on a change, so CHECK_COVERAGE=false leaves
# them out, for a run that gates a change. They run by default.
# ISSUE_REPOSITORY is for the workflow's own token: the check finds its issues by that token's author, so a run by hand
# leaves it unset.
# Needs gh and jq, and GH_TOKEN with read access to the organization's repositories, and write access to issues in
# ISSUE_REPOSITORY when that is set. A token that cannot read the app's installation skips that one check. A
# repository the token cannot list is not checked, and one whose pull requests it cannot read fails the check and keeps
# its stuck-pull-request issues open.
set -euo pipefail

organization=tjentic
preset="github>${organization}/renovate-config"
config_paths='^(renovate\.json5?|\.renovaterc(\.json5?)?|\.github/renovate\.json5?|\.gitlab/renovate\.json5?|package\.json)$'
dashboard_title="Dependency Dashboard"
dashboard_author="renovate[bot]"
dashboard_author_query="renovate%5Bbot%5D"
installations_url="https://github.com/organizations/${organization}/settings/installations"
# Renovate opens a repository's dashboard a run or two after the repository is added, so a new repository gets
# two days before it must have one.
grace_days=2
check_coverage=${CHECK_COVERAGE:-true}
issue_repository=${ISSUE_REPOSITORY:-}
# The owner's rule: no Renovate pull request stays open a day without an issue saying why. A healthy one merges as
# soon as its required checks pass, so one that passes the day because a sibling's merge made it rebase and
# test again gets an issue that closes itself once it merges.
stuck_after_days=1
stuck_title_pattern='^Renovate pull request .+#[0-9]+ is stuck$'
problems=0

report() {
  echo "::error::$1"
  problems=$((problems + 1))
}

# True when any object anywhere in the config sets automerge to true, or extends an automerge preset such as
# :automergeAll or :automergeMinor. Any `automerge*` preset counts, even one that only sets the type, so that a
# repository takes no part in the decision. A string `extends` is a one-item list, as Renovate reads it.
enables_automerge() {
  jq -e '[.. | objects | select(
    .automerge == true
    or ((.extends // []) | if type == "string" then [.] else . end | arrays | any(type == "string" and test("^(default)?:?automerge"; "i")))
  )] | length > 0' > /dev/null
}

# True when a config other than the preset sets anything else that changes whether or how an update merges: a merge
# or hold setting anywhere, or an `extends` below the top level, whose preset this check does not inspect. What a
# repository disables, by rule or by manager, is its own business, so it passes: no pull request opens for it, so
# nothing is left stuck.
changes_merging() {
  jq -e '. as $top
    | [.. | objects | keys[] | select(IN("platformAutomerge", "automergeType", "automergeStrategy", "automergeSchedule", "statusCheckNames", "statusCheckWhen", "ignoreTests", "requiredStatusChecks", "minimumReleaseAge", "minimumReleaseAgeBehaviour", "internalChecksFilter", "internalChecksAsSuccess", "stabilityDays", "dependencyDashboardApproval", "prCreation", "prConcurrentLimit", "prHourlyLimit"))]
      + [.. | objects | select(has("extends") and (. != $top)) | "extends"]
    | length > 0' > /dev/null
}

# True when any object anywhere in the config sets automerge to false.
disables_automerge() {
  jq -e '[.. | objects | select(.automerge == false)] | length > 0' > /dev/null
}

# True when any object anywhere in the config turns the dashboard off, as `dependencyDashboard.enabled: false`,
# the older `dependencyDashboard: false` or the :disableDependencyDashboard preset.
disables_dashboard() {
  jq -e '[.. | objects | select(
    (.dependencyDashboard | if type == "object" then .enabled else . end) == false
    or ((.extends // []) | if type == "string" then [.] else . end | arrays | index(":disableDependencyDashboard") != null)
  )] | length > 0' > /dev/null
}

check_config() { # <source> <config JSON>
  local source=$1 config=$2
  # The preset alone: another preset's contents are not inspected, so one could enable automerge unseen.
  if ! jq -e --arg preset "$preset" '(.extends // []) | if type == "string" then [.] else . end | . == [$preset]' <<< "$config" > /dev/null; then
    report "$source must extend only $preset at its top level"
  fi
  if disables_automerge <<< "$config"; then
    report "$source disables automerge"
  fi
  if enables_automerge <<< "$config"; then
    report "$source enables or configures automerge, which the preset already does for every update"
  fi
  if changes_merging <<< "$config"; then
    report "$source sets a merge option, a hold, a release delay option or a nested preset, which could change when an update merges"
  fi
  if disables_dashboard <<< "$config"; then
    report "$source turns off the ${dashboard_title}, which is how this check sees that Renovate covers the repository"
  fi
}

# The number of open issues in a repository that the Renovate bot opened as the dashboard.
dashboards_in() { # <repository>
  gh api --paginate "repos/${1}/issues?state=open&creator=${dashboard_author_query}&per_page=100" \
    --jq ".[] | select(.title == \"${dashboard_title}\" and (has(\"pull_request\") | not)) | .number" | wc -l
}

check_dashboard() { # <repository> <created within the grace period> <fork> <has_issues>
  local repository=$1 recent=$2 fork=$3 has_issues=$4
  if [ "$check_coverage" != true ]; then
    return
  fi
  if [ "$fork" = true ]; then
    return # Renovate does not process a fork unless the fork opts in.
  fi
  if [ "$recent" = true ]; then
    awaiting=$((awaiting + 1))
    return
  fi
  if [ "$has_issues" != true ]; then
    report "${repository} has issues turned off, so Renovate cannot open its ${dashboard_title}. Turn issues on in the repository's settings"
  elif [ "$(dashboards_in "$repository")" -eq 0 ]; then
    report "${repository} has no open ${dashboard_title} issue from ${dashboard_author}, so Renovate is not covering it. Check the app's repository access at ${installations_url}"
  fi
}

# GitHub merges an update as soon as its checks pass only where auto-merge is allowed. It waits for required checks
# only, and Renovate posts `review` itself, so the default branch must require a test as well. A private repository can
# have neither on the free plan, and Renovate processes neither a fork nor, yet, a new repository.
check_auto_merge() { # <repository> <created within the grace period> <fork> <private> <default branch>
  [ "$check_coverage" = true ] && [ "$2" != true ] && [ "$3" != true ] && [ "$4" != true ] || return 0
  local allowed required
  # shellcheck disable=SC2016 # $owner and $name are GraphQL variables
  if ! allowed=$(gh api graphql -f query='query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { autoMergeAllowed } }' \
    -f owner="${1%/*}" -f name="${1#*/}" --jq '.data.repository.autoMergeAllowed' 2> /dev/null); then
    report "${1}'s auto-merge setting could not be read. Check the token's access"
  elif [ "$allowed" != true ]; then
    report "${1} does not allow auto-merge. Turn on \"Allow auto-merge\" in its settings"
  fi
  if ! required=$(gh api --paginate "repos/${1}/rules/branches/${5}" \
    --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context != "review") | .context' 2> /dev/null); then
    report "${1}'s rules for ${5} could not be read. Check the token's access"
  elif [ -z "$required" ]; then
    report "${1} requires no test on ${5}, so an update can merge untested, or waits for another Renovate run. Require a test in its ruleset"
  fi
}

# Tab-separated number, URL and head commit of each Renovate pull request open longer than stuck_after_days.
stuck_pulls_in() { # <repository>
  gh api --paginate "repos/${1}/pulls?state=open&per_page=100" \
    --jq ".[] | select(.user.login == \"${dashboard_author}\" and ((.created_at | fromdateiso8601) < now - ${stuck_after_days} * 86400)) | [.number, .html_url, .head.sha] | @tsv"
}

# What holds a pull request: the checks and statuses on its head that have failed, or have not finished.
holding_checks() { # <repository> <head commit>
  local runs statuses line holding=''
  if ! runs=$(gh api --paginate "repos/${1}/commits/${2}/check-runs?per_page=100" \
    --jq '.check_runs[] | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral") | "\(.name) (\(.conclusion // .status))"' 2> /dev/null) \
    || ! statuses=$(gh api --paginate "repos/${1}/commits/${2}/status?per_page=100" \
      --jq '.statuses[] | select(.state != "success") | "\(.context) (\(.state))"' 2> /dev/null); then
    echo "its checks could not be read, so look at the pull request"
    return
  fi
  while IFS= read -r line; do
    [ -z "$line" ] || holding="${holding:+$holding, }${line}"
  done <<< "${runs}"$'\n'"${statuses}"
  echo "${holding:-no check fails, so look at the merge state}"
}

# Open issues in ISSUE_REPOSITORY that this check opened, as the workflow's token, for a stuck pull request, as number,
# tab and title per line. A person's issue with the same title is left alone.
stuck_issues() {
  gh api --paginate "repos/${issue_repository}/issues?state=open&per_page=100" \
    --jq ".[] | select((has(\"pull_request\") | not) and .user.login == \"github-actions[bot]\" and (.title | test(\"${stuck_title_pattern}\"))) | \"\(.number)\t\(.title)\""
}

# Report a stuck pull request, and open an issue for it when there is none. A pull request has at most one open issue.
report_stuck() { # <repository> <number> <URL> <head commit>
  local title why
  title="Renovate pull request ${1}#${2} is stuck"
  why=$(holding_checks "$1" "$4")
  report "${3} has been open more than ${stuck_after_days} day, so it is not merging itself: ${why}"
  stuck_titles+=("$title")
  if [ -n "$issue_repository" ] && [ "$issues_listed" = true ] && ! grep -qxF -- "$title" <<< "$open_stuck_titles"; then
    if ! gh api -X POST "repos/${issue_repository}/issues" -f title="$title" \
      -f body="${3} was opened by Renovate more than ${stuck_after_days} day ago and has not merged. Holding it: ${why}. Fix the cause, or the pull request. It merges once its required checks pass. A commit pushed by hand needs its own \`review\` status, which Renovate does not post. This issue closes itself, from the daily check, once the pull request is closed or merged." \
      --jq '.html_url' > /dev/null; then
      report "Could not open an issue in ${issue_repository} for ${3}. Check that its issues are on and the token can write them"
    fi
  fi
}

# True when the title names a repository whose pull requests could not be listed.
unlisted() { # <issue title>
  local repository
  for repository in "${unlisted_repositories[@]}"; do
    [[ $1 == "Renovate pull request ${repository}#"* ]] && return 0
  done
  return 1
}

# Close the issues of pull requests that are no longer stuck. A repository that could not be listed keeps its issues.
close_resolved_issues() {
  local number title
  while IFS=$'\t' read -r number title; do
    [ -n "$number" ] || continue
    if ! grep -qxF -- "$title" <<< "$(printf '%s\n' "${stuck_titles[@]}")" && ! unlisted "$title"; then
      if ! gh api -X PATCH "repos/${issue_repository}/issues/${number}" -f state=closed -f state_reason=completed --jq '.html_url' > /dev/null; then
        report "Could not close ${issue_repository}#${number}, the issue of a pull request that is gone"
      fi
    fi
  done <<< "$open_stuck_issues"
}

# A repository whose pull requests can't be listed fails the check and keeps every issue open, because a pull request
# that was not seen is not one that is gone.
check_pulls() { # <repository>
  [ "$check_coverage" = true ] || return 0
  local number url head pulls
  if ! pulls=$(stuck_pulls_in "$1"); then
    report "${1}'s open pull requests could not be listed, so its stuck ones are unknown. Check the token's access"
    unlisted_repositories+=("$1")
    return
  fi
  while IFS=$'\t' read -r number url head; do
    [ -n "$number" ] || continue
    report_stuck "$1" "$number" "$url" "$head"
  done <<< "$pulls"
}

check_installation() {
  local selection
  if ! selection=$(gh api "orgs/${organization}/installations" \
    --jq '.installations[] | select(.app_slug == "renovate") | .repository_selection' 2> /dev/null); then
    echo "::notice::Skipped the Renovate app's repository selection: this token cannot read the organization's installations."
    return
  fi
  if [ -z "$selection" ]; then
    report "The Renovate app is not installed on ${organization}. Install it on All repositories at ${installations_url}"
  elif [ "$selection" != all ]; then
    report "The Renovate app is installed on ${selection} repositories, not all of them. Choose All repositories at ${installations_url}"
  fi
}

# Every update merges itself once its checks pass, a major one included, because no agent or person is meant to merge
# one. Automerge is on at the top, lock file maintenance has it too, and nothing anywhere turns it off again.
jq -e '.automerge == true' default.json > /dev/null || report "default.json must automerge every update by default"
jq -e '.lockFileMaintenance.enabled == true and .lockFileMaintenance.automerge == true' default.json > /dev/null \
  || report "default.json must enable lock file maintenance and automerge it"
disables_automerge < default.json && report "default.json must not turn automerge off inside a rule"
# A rule that switches updates off holds them as surely as one that stops their merge. Only plugin-template's own pins are off.
jq -e '[.. | objects | select(.enabled == false)] as $off
  | ($off | length) == 1 and ($off[0] | del(.description)) == {
      matchRepositories: ["tommystandards/plugin-template"],
      matchPackageNames: ["https://github.com/tommystandards/plugin-template.git"],
      enabled: false
    }' default.json > /dev/null \
  || report "default.json must not switch updates off, except plugin-template's own pins"
# A release from outside the tjentic organization waits, and a tjentic pin does not. The one delay rule has exactly these
# keys, so no matcher narrows it, and nothing else in the file skips or loosens the wait.
jq -e '[.packageRules[] | select(has("minimumReleaseAge"))] as $delays
  | ($delays | length) == 1
    and ($delays[0] | del(.description)) == {
      matchPackageNames: ["!tjentic/**", "!https://github.com/tjentic/**", "!tommystandards/**", "!https://github.com/tommystandards/**"],
      minimumReleaseAge: "3 days",
      minimumReleaseAgeBehaviour: "timestamp-optional"
    }
    and .minimumReleaseAge == "1 second" and .minimumReleaseAgeBehaviour == "timestamp-optional"
    and .vulnerabilityAlerts == {minimumReleaseAge: "1 second"}
    and ([.. | objects | keys[] | select(IN("minimumReleaseAge", "minimumReleaseAgeBehaviour", "internalChecksFilter", "internalChecksAsSuccess", "stabilityDays"))] | length) == 6' \
  default.json > /dev/null || report "default.json must delay every release from outside the tjentic organization by 3 days, in one rule, and no tjentic pin, and otherwise wait 1 second with minimumReleaseAgeBehaviour timestamp-optional, security fixes included, since Renovate reads 0 days as no wait"
# The org default config extends the preset and can override it, so it must not enable automerge either.
disables_automerge < org-inherited-config.json && report "org-inherited-config.json turns automerge off, which would override the preset"
enables_automerge < org-inherited-config.json && report "org-inherited-config.json enables automerge, which the preset already does"
changes_merging < org-inherited-config.json && report "org-inherited-config.json sets a merge option, a release delay option or a nested preset"
jq -e --arg preset "$preset" '.extends == [$preset]' org-inherited-config.json > /dev/null \
  || report "org-inherited-config.json must extend only $preset"
# The preset's own merge settings are fixed: GitHub merges each pull request once its required checks pass, and
# Renovate posts `review` on its own updates so that it can.
jq -e '. as $top | .platformAutomerge == true and .automergeType == "pr" and .automergeStrategy == "merge-commit"
  and ([.. | objects | keys[] | select(IN("ignoreTests", "requiredStatusChecks", "automergeSchedule", "internalChecksAsSuccess", "stabilityDays", "dependencyDashboardApproval", "prCreation", "prConcurrentLimit", "prHourlyLimit"))] | length == 0)
  and ([.. | objects | select(. != $top) | keys[] | select(IN("platformAutomerge", "automergeType", "automergeStrategy", "statusCheckNames", "statusCheckWhen"))] | length == 0)
  and .statusCheckNames == {minimumReleaseAge: "review"}
  and (has("statusCheckWhen") | not)
  and ([.. | objects | select(. != $top) | select(has("extends"))] | length == 0)
  and (.extends == ["config:recommended", "helpers:pinGitHubActionDigests"])' \
  default.json > /dev/null || report "default.json must merge by pull request with GitHub's auto-merge, after the checks, post \`review\` on every update, with no merge option in a rule"
jq -e '[.. | objects | (.extends // []) | if type == "string" then [.] else . end | arrays | .[] | select(type == "string" and test("^(default)?:?automerge"; "i"))] | length == 0' \
  default.json > /dev/null || report "default.json must not extend an automerge preset"
disables_dashboard < default.json && report "default.json turns off the ${dashboard_title}, so every repository would lose it"
jq -e '.dependencyDashboard.enabled == true' default.json > /dev/null || report "default.json must enable the ${dashboard_title} for every repository"
[ "$check_coverage" != true ] || check_installation

# Archived repositories are left out: Renovate does not open pull requests in a read-only repository.
listing=$(gh api --paginate "orgs/${organization}/repos?per_page=100" \
  --jq ".[] | select(.archived | not) | [.full_name, ((.created_at | fromdateiso8601) > now - ${grace_days} * 86400), .fork, .has_issues, (.private // false), (.default_branch // \"main\")] | @tsv")
repositories=()
[ -z "$listing" ] || mapfile -t repositories <<< "$listing"
count=0
awaiting=0
stuck_titles=()
open_stuck_issues=''
unlisted_repositories=()
issues_listed=true
if [ -n "$issue_repository" ] && [ "$check_coverage" = true ]; then
  if ! open_stuck_issues=$(stuck_issues); then
    report "${issue_repository}'s open issues could not be listed, so no issue is opened or closed for a stuck pull request"
    issues_listed=false
  fi
fi
open_stuck_titles=$(cut -f2- <<< "$open_stuck_issues")
for row in "${repositories[@]}"; do
  IFS=$'\t' read -r repository recent fork has_issues private default_branch <<< "$row"
  count=$((count + 1))
  check_dashboard "$repository" "$recent" "$fork" "$has_issues"
  check_pulls "$repository"
  check_auto_merge "$repository" "$recent" "$fork" "$private" "$default_branch"
  # An empty repository has no tree: gh api exits non-zero with HTTP 409 and the loop moves on.
  files=$(gh api "repos/${repository}/git/trees/HEAD?recursive=1" \
    --jq '.tree[] | select(.type == "blob") | .path' 2> /dev/null || true)
  for path in $(grep -E "$config_paths" <<< "$files" || true); do
    content=$(gh api -H 'Accept: application/vnd.github.raw+json' "repos/${repository}/contents/${path}")
    case "$path" in
      *.json5 | .renovaterc) report "${repository}/${path} must be JSON named renovate.json" ;;
      package.json)
        if jq -e 'has("renovate")' <<< "$content" > /dev/null; then
          check_config "${repository}/${path}" "$(jq '.renovate' <<< "$content")"
        fi
        ;;
      *) check_config "${repository}/${path}" "$content" ;;
    esac
  done
done

if [ -n "$issue_repository" ] && [ "$check_coverage" = true ] && [ "$issues_listed" = true ]; then
  close_resolved_issues
fi

if [ "$check_coverage" = true ]; then
  echo "checked ${count} repositories (${awaiting} created within ${grace_days} days, so not yet expected to have a dashboard), ${problems} problems"
else
  echo "checked ${count} repositories' configs without dashboard coverage, ${problems} problems"
fi
[ "$problems" -eq 0 ]
