# renovate-config

The tjentic organization's shared Renovate configuration. It keeps every repository's plugin pins and other
dependencies current: Renovate opens each update, and merges every minor, patch, pin and pinDigest update
itself once the repository's checks pass, and the group of `tjentic` pins. Major updates, other digest updates and lock
file maintenance wait for a review.

```mermaid
flowchart TB
    Owner[Org owner]:::outside -->|1 installs the app once| App[Mend Renovate app]:::outside
    subgraph Config[renovate-config]
        Inherited[org-inherited-config.json]:::inside -->|2 extends| Preset[default.json]:::inside
        Check[daily check]:::inside
    end
    App -->|3 reads the org default| Inherited
    App -->|4 opens updates, merges the minor, patch, pin and tjentic ones| Repos[tjentic repositories]:::outside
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
| 4 | For each repository it opens one pull request per group, then merges it itself once the checks pass, if it is a minor, patch, pin or pinDigest update or the `tjentic` pin group. Any other waits for a review. |
| 5 | For a `tjentic` pin, in a marketplace file, a workflow or an `action.yml`, it looks up the head of the pinned repository's default branch. |
| 6 | A daily workflow, which a pull request here runs without the two organization checks, fails when a repository has no open "Dependency Dashboard" issue from Renovate, when the app is not installed on all repositories, or when a repository's own Renovate config extends anything but the preset, turns automerge on or off, turns the dashboard off or sets a release delay option. |

## What the preset does

- Automerges every minor, patch, pin and pinDigest update, and the group of `tjentic` pins below, through Renovate itself
  (`platformAutomerge: false`), after the checks pass. A major update waits for a person or agent, because the
  repositories' rulesets let Renovate merge without the required `review` status, and only these updates are meant to use
  that. GitHub's own auto-merge would wait for a status Renovate never sets.
- Leaves to a review a git pin that is not a `tjentic` one, such as a plugin pinned in a marketplace file, and any other
  digest update, such as a moved action tag. Neither has a release to delay, so there is no way to vet the new code
  first. A first pin to a digest merges, because it fixes the version already in use.
- Waits three days after a release from outside the `tjentic` organization (`minimumReleaseAge`), so a bad or
  malicious release is usually pulled before it lands. A `tjentic` pin has no delay (the rule exempts packages named `tjentic/…`, `tommystandards/…` or their `https://github.com/` URLs), and a security fix is exempt,
  because Renovate's vulnerability alerts clear the delay, in a repository whose dependency graph and Dependabot
  alerts are on. A source that publishes no release time, such as a Docker
  tag, is not delayed (`timestamp-optional`): required timestamps would hold those updates
  back for good, which a dry run showed for a Docker tag. A 0.x minor release counts as minor, so it merges too, once
  the checks pass. The delay covers only the updates Renovate proposes, not a transitive version a package manager
  resolves while it rewrites a lock file: a package manager's own release-age setting would be needed for that.
- Moves every plugin pin whose repository is in the `tjentic` or `tommystandards` organization as one group, the `tjentic` pins below, at any time. A pin is a
  `url`, `git-subdir` or `github` source in a marketplace file, with a full `sha`, such as `agent` in
  `https://github.com/tjentic/agent-standards.git`. The pin follows the head of the repository's default branch.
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
