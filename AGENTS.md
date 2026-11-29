# Working on renovate-config

The tjentic organization's shared Renovate configuration. `default.json` is the preset every repository inherits,
and `org-inherited-config.json` is the org default config that applies it. Read the [README](README.md) first.

- Use no GitHub App of our own and no bot identity. The hosted Mend Renovate app is the only automation identity.
- Do not set `platformAutomerge`: no branch rulesets or required checks exist, so GitHub's auto-merge would merge
  before the checks ran.
- Keep a repository's own `renovate.json` rare. Extend the preset instead of copying it.

## Verify a change

```sh
npm ci
npm run validate
GH_TOKEN=$(gh auth token) .github/scripts/check-automerge.sh
```

To test a manager change, run Renovate in dry-run against a checkout that has the files it reads:

```sh
RENOVATE_CONFIG_FILE=<clone>/default.json GITHUB_COM_TOKEN=$(gh auth token) \
  <clone>/node_modules/.bin/renovate --platform=local --dry-run=lookup
```
