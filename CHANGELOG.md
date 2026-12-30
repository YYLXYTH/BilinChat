# Changelog

All notable changes to BilinChat are documented in this file.

## [Unreleased]

### Added
- Native look overhaul: Material 3 blue theme, platform-adaptive density, and real Material controls.
- Android top-bar navigation and Windows text-labeled navigation bar.
- SQLite message cache for faster history loading and offline access.
- Android manifest hardening, protocol registration, and release signing configuration.
- Window position/size persistence across restarts.
- CI pipeline now runs Flutter tests (pinned Flutter 3.50.4) and release workflow publishes `SHA256SUMS.txt` checksums.
- In-app "检查更新" (Check for Updates) entry in Settings, comparing the installed version with the latest GitHub release.
- Asset self-hosting for icons and media resources.
