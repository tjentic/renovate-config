# Working on renovate-config

The tjentic organization's shared Renovate configuration. `default.json` is the preset every repository inherits,
and `org-inherited-config.json` is the org default config that applies it. Read the [README](README.md) first.

- Use no GitHub App of our own and no bot identity. The hosted Mend Renovate app is the only automation identity.
- Do not set `platformAutomerge`: each ruleset requires `review`, which Renovate bypasses, so GitHub's auto-merge
  would wait for a status that never comes. Automerge only minor, patch, pin and pinDigest updates and the `tjentic`
  pin group: the bypass would let a major update, a moved-tag digest or a third-party git pin merge without a
  review. Source: Tommy, 2026-12-04.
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
