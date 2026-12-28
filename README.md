<h1 align="center">PureLive TV（纯粹直播 TV 版）</h1>

<p align="center"><b>简体中文</b> · <a href="README.en.md">English</a></p>

<p align="center">
  面向 Android TV（<code>arm64-v8a</code>）的精简直播聚合客户端，仅保留国内四个常用直播平台：<strong>哔哩哔哩、斗鱼、虎牙、抖音</strong>。
</p>

<p align="center">
  <a href="https://github.com/ChingLQasim/PureLive-TV/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/ChingLQasim/PureLive-TV?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=2e6fe0"></a>
  <a href="LICENSE"><img alt="许可证" src="https://img.shields.io/github/license/ChingLQasim/PureLive-TV?label=%E8%AE%B8%E5%8F%AF%E8%AF%81&color=555"></a>
</p>

---

## 分叉声明（Attribution）

本项目分叉自 [**wzgrx/PureLive**](https://github.com/wzgrx/PureLive)（基于上游提交 `31157ec0` / 标签 `v6.0.0+6000`），保留原作者版权声明，遵循 **GNU AGPLv3**（见 [LICENSE](LICENSE)）开源协议。

当前仓库为独立维护分支，移除了非 Android TV 端（桌面 / 手机 / Apple Runner）、IPTV / VOD / 录制 / 投屏及其他海外或小众平台，专注打磨 **Android TV 遥控器体验、四平台登录与关注同步、稳定播放**。

## 支持平台

| 平台 | 状态 |
| --- | --- |
| 哔哩哔哩（Bilibili） | 直播观看、弹幕、TV 扫码登录、多账号切换、平台关注同步 |
| 斗鱼（Douyu） | 直播观看、弹幕、网页登录 / Cookie 导入、平台关注同步 |
| 虎牙（Huya） | 直播观看、弹幕、TV 端纯扫码登录 |
| 抖音（Douyin） | 直播观看、弹幕、TV 端纯扫码登录 |

## Android 安装包说明

- 应用包名：`com.mystyle.purelive.ac`（可与原版 `com.mystyle.purelive` 共存）
- 应用名称：`Pure Live TV`
- 构建架构：`android-arm64`（`arm64-v8a`，`minSdk 26`）
- 安装包命名：`PureLive-<version>-<build>-android-arm64-v8a-release.apk`（附带 `SHA256SUMS.txt`）
- 签名策略：所有正式发布均使用统一 Release Keystore 签名，同一签名体系下可直接覆盖升级并保留登录态与配置。

> 从早期 debug 签名包首次切换到正式签名包时，请先在电视端「设置 → 备份与恢复 → 创建备份」选择**包含敏感数据（账号/Cookie）**导出备份文件至 `/storage/emulated/0/Download/PureLive`（或通过 WebDAV / `adb pull` 备份），卸载旧包并安装正式签名包后恢复即可。

## 分支与自动发布

| 分支 | 用途 | 自动化 |
| --- | --- | --- |
| `master` | 发布分支（默认分支，受保护） | Push / PR 自动运行快速 `secret-audit`（密钥扫描）；全量 `quality-gate`（Python 门禁、格式化、静态分析、全量测试）通过 `workflow_dispatch` 手动触发；`master` 更新且版本号（`version+build`）未发布时，自动构建 `arm64-v8a` Release APK 并发布为正式 Release（`Latest`） |
| `dev` | 日常开发分支 | Push / PR 自动运行快速 `secret-audit`；验证通过后提 PR 合入 `master` 发版 |
| `update-feed` | 自动更新元数据分支 | 由 `Release Android TV` 工作流在发布后自动写入经 `integrity_manifest.py` 校验的 `assets/version.json` 和 `assets/releases.json`，客户端从该分支检测并校验更新 |

### 发版流程

1. 在 `dev` 分支完成开发与测试，同步更新三处版本：`apps/pure_live/pubspec.yaml`、`apps/pure_live/lib/shared/version/app_version.dart`、基准 `assets/version.json` & `assets/releases.json`（版本号格式如 `0.2.2+5`）。
2. 提交 PR 将 `dev` 合入 `master`，检查与评审通过后合并。
3. GitHub Actions（`.github/workflows/release-android-tv.yml`）自动签包、生成 `SHA256SUMS.txt`、创建正式 `v<version>+<build>` Release（标记为 `Latest`），并更新 `update-feed` 分支元数据。

## 从源码构建

工具链版本以仓库根目录 [toolchain.env](toolchain.env) 为准（Flutter `3.50.1` + 语义补丁、Dart `3.14.0`、JDK `27`、Android compileSdk `37.2`、NDK `30.0.16248370`、build-tools `37.0.0`）。

```bash
# 准备隔离 Flutter SDK 补丁（首次）
python3 tools/flutter_sdk/prepare.py --apply --bootstrap-tests --sdk /path/to/isolated/flutter
export FLUTTER_ROOT=/path/to/isolated/flutter
export PATH="$FLUTTER_ROOT/bin:$PATH"

# 拉取依赖并运行质量门禁
flutter pub get --enforce-lockfile
python3 tools/gate/check_secrets.py
python3 tools/gate/check_deps.py
python3 tools/gate/check_fixtures.py
python3 tools/gate/check_ui_structure.py
python3 tools/docs/docs.py --check
python3 tools/docs/owners.py --check

# 构建 Android TV arm64-v8a release APK
cd apps/pure_live
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

正式签名需在 `apps/pure_live/android/key.properties` 配置本地 keystore（已被 `.gitignore` 忽略，切勿提交到仓库）。CI 发布使用以下 4 个 GitHub Repository Secrets：

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

## 许可证

与上游一致，采用 [GNU Affero General Public License v3.0](LICENSE)（AGPLv3）。
