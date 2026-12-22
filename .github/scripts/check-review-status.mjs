// A zero-day wait must pass on an update with no release time, or Renovate never posts `review` and the update waits.
import { readFileSync } from 'node:fs';
import { getConfig } from '../../node_modules/renovate/dist/config/defaults.js';
import { checkMinimumReleaseAge } from '../../node_modules/renovate/dist/util/minimum-release-age.js';
import { computeInternalChecksStatus } from '../../node_modules/renovate/dist/workers/repository/update/branch/status-checks.js';

// Renovate's defaults under the preset's top level, as a real update carries them.
const preset = { ...getConfig(), ...JSON.parse(readFileSync(new URL('../../default.json', import.meta.url))) };
const upgrades = {
  pin: { datasource: 'git-refs', updateType: 'digest' },
  'lock file maintenance': { isLockFileMaintenance: true, updateType: 'lockFileMaintenance' },
};

if (preset.minimumReleaseAgeBehaviour !== 'timestamp-required') {
  console.error(`Prove the strictest release-age behaviour: got ${preset.minimumReleaseAgeBehaviour}`);
  process.exitCode = 1;
}

// Release lookup holds nothing back only while the wait comes to no time at all.
const lookup = checkMinimumReleaseAge(preset, undefined);
if (lookup.minimumReleaseAgeMs !== 0 || lookup.isPending) {
  console.error(`Renovate would hold back a release with no timestamp: ${JSON.stringify(lookup)}`);
  process.exitCode = 1;
}

for (const [depName, upgrade] of Object.entries(upgrades)) {
  const status = await computeInternalChecksStatus({
    upgrades: [{ ...preset, ...upgrade, depName }],
  });
  if (status?.stabilityStatus !== 'green') {
    console.error(`Renovate would not post review on a ${depName} update: ${JSON.stringify(status)}`);
    process.exitCode = 1;
  }
}
