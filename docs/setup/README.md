# Set up the Renovate app

An org owner does this once, in the browser. Nothing here can be scripted from the repository: installing a
GitHub App and choosing its repositories is an owner action.

1. Open <https://github.com/apps/renovate> and choose **Install** (or **Configure**, if the app is already
   on your account).
2. Choose the `tjentic` organization, then **All repositories**, so a new repository is covered at once. If you
   choose selected repositories instead, include `renovate-config`: the app reads the org default config from it.
   The daily check below fails for any public repository the app then misses.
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
  moves. GitHub merges it when the checks pass.
- Every pull request merges itself once its required checks pass: minor, patch, pin and pinDigest updates, digest and
  major updates, lock file maintenance and the pin pull request. One whose checks fail waits, and the daily check opens
  an issue here for it after a day. Each public repository needs "Allow auto-merge" turned on in its settings and a
  ruleset that requires at least one test besides `review`, which Renovate posts on its own updates. If an update whose checks pass stays
  open, look for a rule that asks for something else, such as an approving review, which GitHub waits for, or a required
  check that does not run on it. A release from outside the organization also waits three days, with no pull request yet: the update is listed as
  pending on the Dependency Dashboard until then. A repository whose pull requests run no checks, and whose rules require none, merges every update untested, since `review` is then its only status, so give it a test.

## A private repository

On the free plan a private repository has no auto-merge, so a passing update waits for Renovate's next run. In every
private repository, new, existing or newly made private,
[watch its pins with the private caller](https://github.com/tommystandards/renovate-config/blob/main/docs/watch-pins/README.md#a-private-repository),
which also asks Renovate to run when an update passes. The daily check cannot see private repositories, so nothing reports
one that skipped this.

## A repository with pins

Every repository that pins `tommystandards` or `tjentic` content
[watches its pins](https://github.com/tommystandards/renovate-config/blob/main/docs/watch-pins/README.md), so that none
waits for Renovate's own next run. The daily check does not look for the watcher, so nothing reports a repository, public or
private, that skipped it.

## Check the repositories

The `renovate` workflow runs daily, on every change here and on demand. A change here is gated only on what the
change can affect: the preset and each repository's own Renovate config. The checks that depend on the state of
the organization, dashboard coverage, the installation and stuck pull requests, run on the daily schedule and on demand, so a repository
the app has not reached yet fails the daily run and does not block a pull request here. It fails, and names each
repository, when:

- a repository has no open "Dependency Dashboard" issue opened by `renovate[bot]`. Renovate opens one in every
  repository it covers, so a missing one means the app cannot reach the repository, usually because it was
  installed on selected repositories. The fix is at
  <https://github.com/organizations/tjentic/settings/installations>: choose **All repositories**;
- the app's installation is not on **All repositories**. This needs a token that can read the organization's
  installations. The workflow's own token cannot, so it skips this part and says so in its log; run the script with
  an owner's token to include it;
- a public repository does not allow auto-merge, or requires no test on its default branch;
- a Renovate pull request has been open more than a day. The check opens an issue in this repository for it, titled
  "Renovate pull request OWNER/REPO#N is stuck", naming the checks that hold it, and closes the issue once the pull
  request is closed or merged. The scheduled and manual runs need `issues: write`, which the workflow grants;
- a repository's own Renovate config extends anything but `github>tjentic/renovate-config`, turns automerge on or off, turns the dashboard off, sets a release delay option, holds updates for approval (`dependencyDashboardApproval`, `prCreation`) or a limit (`prConcurrentLimit`, `prHourlyLimit`).

A repository gets two days after it is created before it must have a dashboard, because Renovate needs a run or
two to open it. Archived repositories and forks are left out, because Renovate does not process them. The workflow
cannot see private repositories, because it runs with this repository's token.

To run the whole check yourself, from a checkout of this repository, or to trigger the scheduled mode in GitHub:

```sh
GH_TOKEN=$(gh auth token) .github/scripts/check-renovate.sh
gh workflow run renovate.yml -R tjentic/renovate-config
```

Set `CHECK_COVERAGE=false` to leave the organization checks out, as a pull request run does.
