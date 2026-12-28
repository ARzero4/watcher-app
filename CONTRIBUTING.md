# Contributing

Check existing issues before starting work. Discuss major changes first.

## Setup

Use the Flutter/Dart version in `pubspec.yaml` and the check workflow. Platform setup: [Android](docs/android.md), [Linux](docs/linux.md).

```sh
flutter pub get
flutter analyze
flutter test
```

Some tests need a local service: follow [.github/workflows/check.yml](.github/workflows/check.yml). Use synthetic or authorized media and throwaway local accounts. Rust helper tests are in `torrent/`; service tests are in `server/`.

## Submitting changes

- Link the issue and describe the fix, platform and tests run.
- Include screenshots for UI changes.
- Never commit production credentials, private data or unlicensed samples.
- Do not bypass access controls or DRM.
- Review and test AI-assisted work yourself; disclose material assistance.

Security issues: see [SECURITY.md](SECURITY.md).
