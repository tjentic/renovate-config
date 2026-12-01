# Set up the Renovate app

An org owner does this once, in the browser. Nothing here can be scripted from the repository: installing a
GitHub App and choosing its repositories is an owner action.

1. Open <https://github.com/apps/renovate> and choose **Install** (or **Configure**, if the app is already
   on your account).
2. Choose the `tjentic` organization, then **All repositories**, so a new repository is covered at once. If you
   choose selected repositories instead, include `renovate-config`: the app reads the org default config from it.
3. Confirm. The app signs in to the Mend developer portal at <https://developer.mend.io/github/tjentic>, where
   each repository's run log is.

The org default config is `org-inherited-config.json` in `tjentic/renovate-config`. It turns onboarding off and makes
a repository's own config optional, so a new repository needs no "Configure Renovate" pull request. Mend's hosted
app reads it from the organization's `renovate-config` repository, so there is nothing to enter in the portal, but
it turns the org default config on only after it sees a commit to that file. A commit made before the app covered
`renovate-config` does not count. After installing the app, or adding `renovate-config` to its repositories, merge
a change to the file, then wait a minute.

## Check that it works

- Every repository the app covers has an open "Dependency Dashboard" issue from `renovate[bot]`. A repository
  without one is outside the app's repository selection, and none of its pins move: go back to step 2.
- In <https://developer.mend.io/github/tjentic>, open a repository's latest run. It shows the inherited config
  and no onboarding pull request.
- `tjentic/tjentic` gets one pull request, "Update tjentic publisher pins", whenever a publisher's default branch
  moves. Renovate merges it when the checks pass.
- If a pull request waits, check whether the repository now has a branch ruleset or required review. Renovate
  merges as the app, so such a rule needs the app as a bypass actor.

## Check the repositories

The `automerge` workflow runs daily, and on every change here. It fails when a public repository's own Renovate
config drops `github>tjentic/renovate-config` or turns automerge off. It cannot see private repositories, because it
runs with this repository's token.
