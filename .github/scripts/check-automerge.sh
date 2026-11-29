#!/usr/bin/env bash
# Fail when default.json stops enabling automerge, or when a public repository in the
# organization has its own Renovate config that drops the preset or turns automerge off.
# Needs gh and jq, and GH_TOKEN with read access to the organization's public repositories.
set -euo pipefail

organization=tjentic
preset="github>${organization}/renovate-config"
config_paths='^(renovate\.json5?|\.renovaterc(\.json5?)?|\.github/renovate\.json5?|\.gitlab/renovate\.json5?|package\.json)$'
problems=0

report() {
  echo "::error::$1"
  problems=$((problems + 1))
}

# True when any object anywhere in the config sets automerge to false.
disables_automerge() {
  jq -e '[.. | objects | select(.automerge == false)] | length > 0' > /dev/null
}

check_config() { # <source> <config JSON>
  local source=$1 config=$2
  if ! jq -e --arg preset "$preset" '(.extends // []) | index($preset) != null' <<< "$config" > /dev/null; then
    report "$source does not extend $preset"
  fi
  if disables_automerge <<< "$config"; then
    report "$source disables automerge"
  fi
}

disables_automerge < default.json && report "default.json disables automerge"
jq -e '.automerge == true' default.json > /dev/null || report "default.json must enable automerge for every update"

repositories=$(gh api --paginate "orgs/${organization}/repos?per_page=100" \
  --jq '.[] | select(.archived | not) | .full_name')
count=0
for repository in $repositories; do
  count=$((count + 1))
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

echo "checked ${count} repositories, ${problems} problems"
[ "$problems" -eq 0 ]
