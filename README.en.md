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

## Supported Platforms

| Platform | Features |
| --- | --- |
| Bilibili | Live playback, danmaku, TV QR login, multi-account switching, follow sync |
| Douyu | Live playback, danmaku, web login / cookie import, follow sync |
| Huya | Live playback, danmaku, native TV QR login |
| Douyin | Live playback, danmaku, native TV QR login |

## Branch & Release Model

- **`master`** (default, protected): Release branch. Push / PR runs fast `secret-audit`; the full `quality-gate` (Python gates, formatting, static analysis, full test suite) is triggered manually via `workflow_dispatch`. When `apps/pure_live/pubspec.yaml` introduces a new `version+build`, `.github/workflows/release-android-tv.yml` automatically builds and publishes a signed `arm64-v8a` APK as a formal **`Latest`** GitHub Release (`prerelease: false`).
- **`dev`**: Active development branch. Push / PR runs fast `secret-audit`. Keep `apps/pure_live/pubspec.yaml`, `apps/pure_live/lib/shared/version/app_version.dart`, and baseline `assets/version.json` / `assets/releases.json` in sync when bumping versions (e.g. `0.2.2+5`).
- **`update-feed`**: Dedicated auto-update metadata branch updated automatically by `Release Android TV` after each release with `integrity_manifest.py`-validated `assets/version.json` and `assets/releases.json`.

## Android Build Details

- Package ID: `com.mystyle.purelive.ac` (coexists with upstream `com.mystyle.purelive`)
- App label: `Pure Live TV`
- Target ABI: `arm64-v8a` (`minSdk 26`, `--target-platform android-arm64 --split-per-abi`)
- Release artifact: `PureLive-<version>-<build>-android-arm64-v8a-release.apk` (with `SHA256SUMS.txt`)

Exact toolchain versions are pinned in [toolchain.env](toolchain.env) (Flutter `3.50.1`, Dart `3.14.0`, JDK `27`, Android compileSdk `37.2`, NDK `30.0.16248370`, build-tools `37.0.0`).

```bash
python3 tools/flutter_sdk/prepare.py --apply --bootstrap-tests --sdk /path/to/isolated/flutter
export FLUTTER_ROOT=/path/to/isolated/flutter
export PATH="$FLUTTER_ROOT/bin:$PATH"

flutter pub get --enforce-lockfile
python3 tools/gate/check_secrets.py
python3 tools/gate/check_deps.py
python3 tools/gate/check_fixtures.py
python3 tools/gate/check_ui_structure.py
python3 tools/docs/docs.py --check
python3 tools/docs/owners.py --check

cd apps/pure_live
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

## License

[GNU Affero General Public License v3.0](LICENSE) (AGPLv3).
