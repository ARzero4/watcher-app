# Watcher

A cross-platform Flutter media player and library application with a native player, Rust helper and Node.js service.

**Status:** active development. Community releases and independent setup are still being prepared.

## Development

See the [contribution guide](CONTRIBUTING.md), [Android notes](docs/android.md), [Linux notes](docs/linux.md) and [CI checks](.github/workflows/check.yml).

```sh
flutter pub get
flutter analyze
flutter test
```

Some tests require a local service. Use synthetic or authorized media and local test accounts; never production credentials.

## Project structure

| Directory | Purpose |
| --- | --- |
| `lib/player/` | Playback, streams, subtitles and synchronization |
| `lib/data/`, `lib/browse/`, `lib/home/` | Library and navigation |
| `lib/downloads/` | Downloads |
| `torrent/` | Rust helper |
| `server/` | Local service |
| `engine/`, `tool/` | Native dependencies and packaging |
| `test/`, `integration_test/` | Automated checks |

## Contributing

[Development guide](CONTRIBUTING.md) · [Roadmap](docs/COMMUNITY_ROADMAP.md) · [Security](SECURITY.md)

## License

Proposed for original code: [MIT](LICENSE-MIT) OR [Apache-2.0](LICENSE-APACHE), subject to [third-party review](THIRD_PARTY.md). Vendor code and assets retain their own terms.
