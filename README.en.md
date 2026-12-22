<h1 align="center">PureLive TV</h1>

<p align="center"><a href="README.md">简体中文</a> · <b>English</b></p>

<p align="center">
  A streamlined Android TV (<code>arm64-v8a</code>) live-streaming client focusing on four platforms: <strong>Bilibili, Douyu, Huya, and Douyin</strong>.
</p>

<p align="center">
  <a href="https://github.com/ChingLQasim/PureLive-TV/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/ChingLQasim/PureLive-TV?label=release&color=2e6fe0"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/ChingLQasim/PureLive-TV?label=license&color=555"></a>
</p>

---

## Attribution

This repository is forked from [**wzgrx/PureLive**](https://github.com/wzgrx/PureLive) (upstream commit `31157ec0` / tag `v6.0.0+6000`). It preserves the original copyright notices under **GNU AGPLv3** ([LICENSE](LICENSE)).

Non-TV targets (mobile, desktop, Apple runners), IPTV, VOD, recording, casting, and other platforms have been removed to keep maintenance focused solely on Android TV.

## Branch & Release Model

- **`master`** (default, protected): Release branch. Runs full CI and automatically builds & publishes the signed `arm64-v8a` APK when `apps/pure_live/pubspec.yaml` introduces a new `version+build` tag (`v<version>+<build>`).
- **`dev`**: Active development branch. Runs full CI on pushes and pull requests.

## Android Build Details

- Package ID: `com.mystyle.purelive.ac` (coexists with upstream `com.mystyle.purelive`)
- App label: `pure-live-ac-<version>`
- Target ABI: `arm64-v8a` (`--target-platform android-arm64 --split-per-abi`)

Exact toolchain versions are pinned in [toolchain.env](toolchain.env).

```bash
python3 tools/flutter_sdk/prepare.py --apply --bootstrap-tests --sdk /path/to/isolated/flutter
export FLUTTER_ROOT=/path/to/isolated/flutter
export PATH="$FLUTTER_ROOT/bin:$PATH"

flutter pub get --enforce-lockfile
cd apps/pure_live
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

## License

[GNU Affero General Public License v3.0](LICENSE) (AGPLv3).
