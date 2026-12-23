// Renovate posts `review` only on an update that has a release-age wait, and it may then hold back one with no release
// time. Run the preset through Renovate's own config steps and prove both for the updates that carry no release time.
import { readFileSync } from 'node:fs';
import { getConfig } from '../../node_modules/renovate/dist/config/defaults.js';
import { massageConfig } from '../../node_modules/renovate/dist/config/massage.js';
import { mergeChildConfig } from '../../node_modules/renovate/dist/config/utils.js';
import { checkMinimumReleaseAge } from '../../node_modules/renovate/dist/util/minimum-release-age.js';
import { applyPackageRules } from '../../node_modules/renovate/dist/util/package-rules/index.js';
import { computeInternalChecksStatus } from '../../node_modules/renovate/dist/workers/repository/update/branch/status-checks.js';

const preset = massageConfig(JSON.parse(readFileSync(new URL('../../default.json', import.meta.url))));
const config = mergeChildConfig(getConfig(), preset);
const pin = {
  datasource: 'git-refs',
  depName: 'tjentic/tjentic-standards',
  packageName: 'https://github.com/tjentic/tjentic-standards.git',
  updateType: 'digest',
};
const upgrades = {
  pin,
  'third-party pin': { ...pin, depName: 'example/tool', packageName: 'https://github.com/example/tool.git' },
  'security fix': { ...pin, isVulnerabilityAlert: true },
  'lock file maintenance': { isLockFileMaintenance: true, updateType: 'lockFileMaintenance' },
};

for (const [name, upgrade] of Object.entries(upgrades)) {
  let resolved = await applyPackageRules({ ...config, ...upgrade });
  if (upgrade.isVulnerabilityAlert) {
    resolved = mergeChildConfig(resolved, config.vulnerabilityAlerts);
  }
  // Release lookup holds an update back by this same answer.
  if (checkMinimumReleaseAge(resolved, undefined).isPending !== false) {
    console.error(`Renovate would hold back a ${name} with no release time`);
    process.exitCode = 1;
  }
  const status = await computeInternalChecksStatus({ upgrades: [resolved] });
  if (status?.stabilityStatus !== 'green') {
    console.error(`Renovate would not post review on a ${name}: ${JSON.stringify(status)}`);
    process.exitCode = 1;
  }
}
