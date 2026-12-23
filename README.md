# renovate-config

The tjentic organization's shared Renovate configuration. It keeps every repository's plugin pins and other
dependencies current: Renovate opens each update and GitHub merges every one once the repository's required checks pass: minor,
patch, pin, pinDigest, digest and major updates, lock file maintenance and the group of `tjentic` pins. No agent or
person merges one. A pull request whose checks fail is not merged, and the daily check opens an issue for it.

```mermaid
flowchart TB
    Owner[Org owner]:::outside -->|1 installs the app once| App[Mend Renovate app]:::outside
    subgraph Config[renovate-config]
        Inherited[org-inherited-config.json]:::inside -->|2 extends| Preset[default.json]:::inside
        Check[daily check]:::inside
    end
    App -->|3 reads the org default| Inherited
    App -->|4 opens updates, which GitHub merges| Repos[tjentic repositories]:::outside
    App -->|5 looks up each publisher head| Publishers[Publisher repositories]:::outside
    Check -->|6 reads each repository's Renovate config and dashboard| Repos
    classDef inside fill:#1F6FEB,stroke:#0B3D91,color:#FFFFFF
    classDef outside fill:#F2CC60,stroke:#9A6700,color:#1F2328
```

| # | What moves |
| --- | --- |
| 1 | An org owner installs the hosted Mend Renovate app on the organization. See [set up the app](docs/setup/README.md). |
| 2 | The org default config makes `default.json` the preset for every repository, with onboarding off and a repository's own config optional. |
| 3 | The app reads `org-inherited-config.json` from this repository at the start of each run. |
| 4 | For each repository it opens one pull request per group and turns on GitHub's auto-merge, whatever the update type. |
| 5 | For a `tjentic` pin, in a marketplace file, a workflow or an `action.yml`, it looks up the head of the pinned repository's default branch. |
| 6 | A daily workflow, which a pull request here runs without the organization checks, fails when a repository has no open "Dependency Dashboard" issue from Renovate, when the app is not installed on all repositories, when a public repository does not allow auto-merge or requires no test, when a Renovate pull request has been open more than a day, or when a repository's own Renovate config extends anything but the preset, turns automerge on or off, turns the dashboard off, sets a release delay option, holds updates for approval or a limit. For a pull request open more than a day it also opens an issue here, naming the pull request and the checks that hold it, and closes the issue once the pull request is gone. |

## What the preset does

- Merges every update as soon as its checks pass, through GitHub's auto-merge (`platformAutomerge: true`): minor,
  patch, pin, pinDigest, digest and major updates, lock file maintenance and the group of `tjentic` pins below.
  Nobody reviews one, because the owner decided that every update merges itself unless a test fails (Tommy,
  2026-12-16). Renovate posts the required `review` status on its own updates, by naming its release-age status
  `review` with a wait of `1 second` outside the delay below (Renovate reads `0 days` as no wait and posts nothing), so GitHub does not wait for another Renovate run. It posts
  nothing on a branch someone else has pushed to, which then needs its own review. GitHub waits only for required
  checks, so a repository that wants a gate on an update puts it in a required test. A repository needs "Allow
  auto-merge" on and a required test as well as `review`; without them an update waits for a later Renovate run, or merges untested. GitHub does not wait for a retest when
  `main` moves after the checks ran, though Renovate's next run rebases a pull request still open, so a break from
  combining two updates can show on `main`. A repository whose pull requests run no checks, and whose rules require
  none, merges every update untested, since `review` is then its only status. A private repository on the free plan cannot use
  auto-merge, so [set it up to ask Renovate to run instead](docs/setup/README.md#a-private-repository).
- Leaves a pull request whose checks fail open, and the daily check opens an issue for it once it has been open a day.
  A fix to the cause, or a rule in the repository's own Renovate config, such as `allowedVersions` for a release a
  dependency does not accept yet, lets it merge. The issue closes itself when the pull request is gone.
- Waits three days after a release from outside the `tjentic` organization (`minimumReleaseAge`), so a bad or
  malicious release is usually pulled before it lands. Only a source with a release time gets the delay: a third-party git
  pin or a moved action tag has none, so it merges as soon as its required checks pass, which is the owner's decision. A `tjentic` pin has no delay (the rule exempts packages named `tjentic/…`, `tommystandards/…` or their `https://github.com/` URLs), and a security fix is exempt,
  because Renovate's vulnerability alerts clear the delay, in a repository whose dependency graph and Dependabot
  alerts are on. A source that publishes no release time, such as a Docker
  tag, is not delayed (`timestamp-optional`): required timestamps would hold those updates
  back for good, which a dry run showed for a Docker tag. A 0.x minor release counts as minor, so it merges too, once
  the checks pass. The delay covers only the updates Renovate proposes, not a transitive version a package manager
  resolves while it rewrites a lock file: a package manager's own release-age setting would be needed for that.
- Moves every plugin pin whose repository is in the `tjentic` or `tommystandards` organization as one group, the `tjentic` pins below, at any time. A pin is a
  `url`, `git-subdir` or `github` source in a marketplace file, with a full `sha`, such as `agent` in
  `https://github.com/tommystandards/agent.git`. The pin follows the head of the repository's default branch.
  A source with a `ref` is out of scope: the `sha` would leave the ref behind.
- Moves, in the same group, every `tjentic` action, reusable workflow or tool pinned by a full sha in
  `.github/workflows/*.yml` or an `action.yml`: `uses: tommystandards/plugin-template@<sha>`, or
  `git+https://github.com/tommystandards/<repository>.git@<sha>`, from either organization. plugin-template's pins of itself stay put: each move would change its head and call for another. These repositories publish no tags, so Renovate's own
  GitHub Actions support skips a bare sha as unversioned. A `uses:` pin with a comment, such as `# v1`, is left to
  that support.
- Groups minor, patch, pin and pinDigest updates into one nightly pull request and other digest updates into another, and pins
  GitHub Actions to digests.

A repository needs its own `renovate.json` only for something specific to it. The org default config does not
reach a repository that has one, so that file must extend `github>tjentic/renovate-config`.
