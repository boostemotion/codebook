# Repository Guidelines

## Project Structure & Module Organization
This is a Flutter app (`cipherbook`) targeting Android, Windows, and iOS (Phase 1: unsigned SideStore build, not yet device-verified). It stores sensitive vault data locally and supports encrypted LAN synchronization.
- `lib/`: application code
- `lib/models/`: data models
- `lib/services/`: crypto, storage, Bitwarden interchange, quick unlock, LAN sync, and utility services
- `lib/state/`: session/controller logic and import plans
- `lib/presentation/`: default Prism frontend, pages, theme, and Riverpod bridge
- `lib/ui/`: legacy Material fallback, used only with `CIPHERBOOK_FRONTEND_V2=false`
- `packages/prism_shell/`: reusable responsive shell and navigation
- `plugins/prism_ui/`: bundled Prism component and motion library
- `test/`: unit and flow tests (`*_test.dart`)
- `android/`, `windows/`, `ios/`: platform host code
- `docs/`: architecture, frontend, design, security, development, and release documentation
- `packaging/`: Windows installer scripts
- `tool/`: debug and asset helper scripts

Keep business logic in `lib/services/` and default UI code in `lib/presentation/`. Do not add new
features to the legacy `lib/ui/` fallback unless the task explicitly targets that fallback.

## Build, Test, and Development Commands
Run from repository root:
- `flutter pub get`: install dependencies
- `flutter analyze --no-pub lib test`: static analysis with `flutter_lints`
- `flutter test --no-pub`: run all tests
- `flutter test --no-pub test/<name>_test.dart`: run a focused test
- `flutter run -d windows` or `flutter run -d android`: local development run
- `flutter build apk --release`: build Android release APK
- `flutter build windows --release`: build Windows release binary
- `flutter test --no-pub --update-goldens test/<name>_screenshot_test.dart`: update intentional visual baselines

Windows builds require the Visual Studio C++ Build Tools environment. If your machine has path/encoding issues, prefer ASCII-only build paths for release builds. Exact commands are documented in `docs/development.md`.

## Coding Style & Naming Conventions
- Follow `analysis_options.yaml` (`package:flutter_lints/flutter.yaml`).
- Use 2-space indentation and Dart formatter defaults.
- File names: `snake_case.dart`.
- Classes/enums: `PascalCase`.
- Methods/variables/parameters: `lowerCamelCase`.
- Keep widgets small and composable; move non-UI logic to services/controllers.
- Use `lib/presentation/theme/cipherbook_visual_tokens.dart` instead of duplicating colors or spacing.

## Testing Guidelines
- Framework: `flutter_test`.
- Test files must end with `*_test.dart` under `test/`.
- Add or update tests for every behavior change in services/state layers, especially crypto, storage recovery, session locking, LAN sync, and Bitwarden import matching.
- Before opening a PR, run:
  - `dart format lib test`
  - `flutter analyze --no-pub lib test`
  - `flutter test --no-pub`

No explicit coverage gate is configured; treat meaningful regression coverage as required.

## Documentation Guidelines

- Keep `README.md`, `CHANGELOG.md`, `docs/architecture.md`, `docs/frontend.md`,
  `docs/security.md`, and `docs/release.md` aligned with actual behavior.
- `pubspec.yaml` is the only source of the application version and build number.
- Document unsupported boundaries explicitly; do not claim Bitwarden parity, independent security audit, production signing, or verified iOS support until the acceptance conditions in `docs/ios.md` are met.
- Keep platform-specific build and ADB commands in `docs/development.md` rather than duplicating them across many files.
- Keep only current design guidance in `docs/design/`; do not commit builder tasks, review rounds, or transient QA reports.
- Preserve `packages/prism_shell/LICENSE`, `plugins/prism_ui/LICENSE`, `plugins/prism_ui/NOTICE`, and
  `THIRD_PARTY_NOTICES.md` when updating vendored frontend code.

## Commit & Pull Request Guidelines
Recent history shows short, action-focused commit subjects (Chinese and English are both used). Follow this style:
- Subject line: concise, imperative, and scoped (for example, `Add Windows device key store plugin`).
- One logical change per commit.

PRs should include:
- What changed and why
- Risk/impact summary (crypto, storage, import/export, platform code)
- Linked issue (if available)
- Screenshots or short recordings for UI changes
- Verification notes with exact commands run

## Security & Configuration Tips
This project handles sensitive vault data. Do not log secrets, keys, plaintext passwords, TOTP seeds, Bitwarden plaintext exports, or LAN device tokens. Do not commit `build/`, `dist/`, `release/`, signing keys, real vaults, or plaintext exchange files. Validate crypto/storage changes with focused tests before merging.

The bundled Prism frontend is GPL-3.0. Do not describe the repository as having a unified license
until a project-level licensing decision has been made and recorded.

See `docs/security.md` for the threat model and `SECURITY.md` for private vulnerability reporting.
