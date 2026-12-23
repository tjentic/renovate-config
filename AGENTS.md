# Working on renovate-config

The tjentic organization's shared Renovate configuration. `default.json` is the preset every repository inherits,
and `org-inherited-config.json` is the org default config that applies it. Read the [README](README.md) first.

- Use no GitHub App of our own and no bot identity. The hosted Mend Renovate app is the only automation identity.
- Keep GitHub merging each update the moment its checks pass: `platformAutomerge` on, and Renovate posting the required
  `review` status itself through `statusCheckNames`, which needs a wait above zero on every update. Each public repository allows auto-merge and requires its tests, not only `review`, since GitHub merges without
  waiting for a check it does not require. Here `main` requires `Renovate automerge`, `Renovate config validator`,
  `Check script tests` and `review`.
  Source: Tommy, 2026-12-22.
- Every Renovate update merges itself once the checks pass, majors, digests and lock file maintenance included, and no
  agent is ever needed unless a test fails. Never add a rule that holds an update for a review: a gate is a test that fails
  the pull request, and the daily check opens an issue for one that stays open a day. Source: Tommy, 2026-12-16.
- Keep a repository's own `renovate.json` rare. Extend the preset instead of copying it.

## Verify a change

```sh
npm ci
npm run validate
npm test
GH_TOKEN=$(gh auth token) .github/scripts/check-renovate.sh
```

To test a manager change, run Renovate in dry-run against a checkout that has the files it reads:

```sh
RENOVATE_CONFIG_FILE=<clone>/default.json GITHUB_COM_TOKEN=$(gh auth token) \
  <clone>/node_modules/.bin/renovate --platform=local --dry-run=lookup
```

## Merging

Until TJentic merges pull requests itself, agents merge their own once the required checks pass: merge the exact head that passed (`gh pr merge <number> --merge --match-head-commit <sha>`), and delete the branch only after the pull request shows `MERGED`. The grant itself is `merge = "agents"` in `.tjentic/config.toml`. Remove this section once TJentic reads that file. Source: Tommy, 2026-12-01.
