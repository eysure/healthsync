# HealthSync

Personal fork of [PulsHealth](https://github.com/PulsHealth/pulshealth) (Apache-2.0), built under a different
name, icon and bundle ID as its [TRADEMARK.md](TRADEMARK.md) requires. Not affiliated with PulsHealth.

- Bundle ID `com.eysure.healthsync`, team `4X4GNE86K2`.
- Pro features are unlocked in this build (no in-app purchase).
- `.github/workflows/testflight.yml` archives on GitHub's macOS runner and uploads to TestFlight
  (internal testing only). Secrets: `ASC_KEY_P8`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `DIST_P12_BASE64`,
  `DIST_P12_PASSWORD`, `PROFILE_BASE64`.
- Signing assets were created with `tools/asc/asc.py` (App Store Connect API); the distribution certificate
  expires 2027-12-14 and the profile is named `HealthSync App Store`.
- Icon: `python3 tools/icon/make_icon.py <appiconset dir>`.
- Upstream: `git fetch upstream && git merge upstream/main`.
