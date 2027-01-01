// The version shown in the top bar. `__ABERP_VERSION__` is compiled into the
// screens (see vite.config.ts), so it names the build that is running, not
// whatever the checkout on disk has moved on to.

import type { HealthResponse } from "./api";

export const APP_VERSION: string = __ABERP_VERSION__;

/** A release reads "2.37.5"; everything else reads "dev <commit>". */
function isRelease(version: string): boolean {
  return /^\d/.test(version);
}

/** The backend's version when it differs from these screens, else `null`.
 *
 * The Studio runs its own screens against the MacBook's backend, and a window
 * left open across an upgrade does the same, so the two can drift apart.
 * Dev screens are never compared: run_desktop.sh builds both sides together and
 * leaves the backend unlabelled. A backend without a version is a mismatch for
 * release screens: it was built before this field existed, or by hand. */
export function differingBackendVersion(
  health: HealthResponse | null,
  appVersion: string = APP_VERSION,
): string | null {
  if (health === null || !isRelease(appVersion)) return null;
  if (health.version === appVersion) return null;
  return health.version ?? "unknown";
}
