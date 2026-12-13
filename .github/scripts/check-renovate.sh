#!/usr/bin/env bash
# Fail when Renovate does not keep the organization's repositories current. That is when:
#   - default.json automerges a major update or a digest update outside the tjentic pins, or stops enabling the Dependency Dashboard;
#   - default.json delays a release from outside the tjentic organization by anything but 3 days, or delays a tjentic pin;
#   - a repository has its own Renovate config that extends anything but the preset, turns automerge on or off, sets a
#     release delay option or turns the dashboard off;
#   - a repository has no open Dependency Dashboard issue from Renovate, which is how a repository the app
#     does not cover shows up, a day after it is added;
#   - the Renovate app is installed on selected repositories instead of all of them.
# The last two depend on the state of the organization rather than on a change, so CHECK_COVERAGE=false leaves
# them out, for a run that gates a change. They run by default.
# Needs gh and jq, and GH_TOKEN with read access to the organization's repositories. A token that cannot read
# the app's installation skips that one check. A repository the token cannot list is not checked.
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

# True when a config other than the preset sets anything else that changes whether or how an update merges: a
# merge setting anywhere, or an `extends` below the top level, whose preset this check does not inspect.
changes_merging() {
  jq -e '. as $top
    | [.. | objects | keys[] | select(IN("platformAutomerge", "automergeType", "automergeStrategy", "automergeSchedule", "ignoreTests", "requiredStatusChecks", "minimumReleaseAge", "minimumReleaseAgeBehaviour", "internalChecksFilter", "internalChecksAsSuccess", "stabilityDays"))]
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
    report "$source enables or configures automerge, which could let an update merge without a review"
  fi
  if changes_merging <<< "$config"; then
    report "$source sets a merge option, a release delay option or a nested preset, which could let an update merge without a review or a wait"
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

# Only minor, patch, pin and pinDigest updates and the pin group automerge: a major or other digest update needs a review, and the ruleset lets Renovate past
# the required `review` status.
jq -e '.automerge == false' default.json > /dev/null || report "default.json must not automerge updates by default"
# Every automerging object, anywhere in the file, is a direct package rule: the non-major rule, which has exactly these
# keys so no matcher narrows it, or the pin rule, which matches only tjentic git pins. Each is there once.
jq -e '[.packageRules[] | select(.groupName == "tjentic publisher pins")] as $pins
  | [.packageRules[] | select(.automerge == true and .groupName == "non-major dependencies")] as $rules
  | ($pins | length) == 1 and ($pins[0].automerge == true)
    and ($pins | all(.matchDatasources == ["git-refs"] and .matchPackageNames == ["https://github.com/tjentic/**", "https://github.com/tommystandards/**"]))
    and ($rules | length) == 1 and ($rules[0] | del(.description)) == {matchDatasources: ["!git-refs"], matchUpdateTypes: ["minor", "patch", "pin", "pinDigest"], groupName: "non-major dependencies", automerge: true}
    and ([.. | objects | select(.automerge == true)] == ([.packageRules[] | select(.automerge == true)]))
    and ([.packageRules[] | select(.automerge == true)] | length) == 2' \
  default.json > /dev/null || report "default.json must automerge only the non-major update types and one tjentic publisher pins group, which matches only tjentic git pins"
# The review-only digest group is one rule with exactly these keys and comes before the pin rule, so the tjentic pins,
# which the pin rule groups later, keep their own group and neither automerging group takes a digest.
jq -e '[.packageRules[] | .groupName] as $groups
  | [.packageRules[] | select(.groupName == "digest updates")] as $digests
  | ([.packageRules[] | select(.groupName == "non-major dependencies" or .groupName == "tjentic publisher pins")] | length) == 2
    and ([.packageRules[] | select(has("groupName"))] | length) == 3
    and ($digests | length) == 1 and ($digests[0] | del(.description)) == {matchUpdateTypes: ["digest"], groupName: "digest updates"}
    and ($groups | index("digest updates")) < ($groups | index("tjentic publisher pins"))' \
  default.json > /dev/null || report "default.json must group digest updates in one rule, before the tjentic publisher pins rule, with no automerge"
# Nothing below the top level may switch automerge off again, which would stop those updates merging.
jq -e '[.packageRules[], .lockFileMaintenance] | all(.automerge != false)' default.json > /dev/null \
  || report "default.json must not turn automerge off inside a rule"
# A release from outside the tjentic organization waits, and a tjentic pin does not. The one delay rule has exactly these
# keys, so no matcher narrows it, and nothing else in the file skips or loosens the wait.
jq -e '[.packageRules[] | select(has("minimumReleaseAge"))] as $delays
  | ($delays | length) == 1
    and ($delays[0] | del(.description)) == {
      matchPackageNames: ["!tjentic/**", "!https://github.com/tjentic/**", "!tommystandards/**", "!https://github.com/tommystandards/**"],
      minimumReleaseAge: "3 days",
      minimumReleaseAgeBehaviour: "timestamp-optional"
    }
    and ([.. | objects | select(has("minimumReleaseAge") or has("minimumReleaseAgeBehaviour") or has("internalChecksFilter") or has("internalChecksAsSuccess") or has("stabilityDays"))] | length) == 1' \
  default.json > /dev/null || report "default.json must delay every release from outside the tjentic organization by 3 days, in one rule, and no tjentic pin"
# The org default config extends the preset and can override it, so it must not enable automerge either.
enables_automerge < org-inherited-config.json && report "org-inherited-config.json enables automerge"
changes_merging < org-inherited-config.json && report "org-inherited-config.json sets a merge option, a release delay option or a nested preset"
jq -e --arg preset "$preset" '.extends == [$preset]' org-inherited-config.json > /dev/null \
  || report "org-inherited-config.json must extend only $preset"
# The preset's own merge settings are fixed: Renovate merges by pull request, after the checks, through its own API.
jq -e '. as $top | .platformAutomerge == false and .automergeType == "pr" and .automergeStrategy == "merge-commit"
  and ([.. | objects | keys[] | select(IN("ignoreTests", "requiredStatusChecks", "automergeSchedule", "internalChecksAsSuccess", "stabilityDays"))] | length == 0)
  and ([.. | objects | select(. != $top) | keys[] | select(IN("platformAutomerge", "automergeType", "automergeStrategy"))] | length == 0)
  and ([.. | objects | select(. != $top) | select(has("extends"))] | length == 0)
  and (.extends == ["config:recommended", "helpers:pinGitHubActionDigests"])' \
  default.json > /dev/null || report "default.json must merge by pull request through Renovate, after the checks, with no merge option in a rule"
jq -e '[.. | objects | (.extends // []) | if type == "string" then [.] else . end | arrays | .[] | select(type == "string" and test("^(default)?:?automerge"; "i"))] | length == 0' \
  default.json > /dev/null || report "default.json must not extend an automerge preset"
disables_dashboard < default.json && report "default.json turns off the ${dashboard_title}, so every repository would lose it"
jq -e '.dependencyDashboard.enabled == true' default.json > /dev/null || report "default.json must enable the ${dashboard_title} for every repository"
[ "$check_coverage" != true ] || check_installation

# Archived repositories are left out: Renovate does not open pull requests in a read-only repository.
listing=$(gh api --paginate "orgs/${organization}/repos?per_page=100" \
  --jq ".[] | select(.archived | not) | [.full_name, ((.created_at | fromdateiso8601) > now - ${grace_days} * 86400), .fork, .has_issues] | @tsv")
repositories=()
[ -z "$listing" ] || mapfile -t repositories <<< "$listing"
count=0
awaiting=0
for row in "${repositories[@]}"; do
  IFS=$'\t' read -r repository recent fork has_issues <<< "$row"
  count=$((count + 1))
  check_dashboard "$repository" "$recent" "$fork" "$has_issues"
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

if [ "$check_coverage" = true ]; then
  echo "checked ${count} repositories (${awaiting} created within ${grace_days} days, so not yet expected to have a dashboard), ${problems} problems"
else
  echo "checked ${count} repositories' configs without dashboard coverage, ${problems} problems"
fi
[ "$problems" -eq 0 ]
