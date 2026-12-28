# PureLive-TV 仓库说明

独立维护的 Android TV（`arm64-v8a`）直播聚合客户端，基于上游 `wzgrx/PureLive`（AGPLv3）精简重构而来，仅保留 **哔哩哔哩 / 斗鱼 / 虎牙 / 抖音** 四个平台。

## 分支与 CI / 发布模型

- **`dev`**：日常开发分支；禁止直接向受保护的 `master` 提交或强推。
- **`master`**：默认发布分支，已开启分支保护（必需检查为快速 `secret-audit`，仓库已启用 `auto-merge`）。
  - 创建 PR 后若存在待完成的 reviewer（如 Copilot 自动评审），先等待评审返回并检查 `reviews`/`comments`；若存在 High 级别 bug 须先在 `dev` 修复并推送，确认无未修复 High 级问题后再执行 `gh pr merge --auto --merge`（保留 `dev` 分支）。
  - `.github/workflows/ci.yml` 自动运行 `secret-audit`；全量 `quality-gate` 仅在手动触发 `workflow_dispatch` 时运行。
- **`update-feed`**：独立的自动更新元数据分支，由 `Release Android TV` 工作流在发布后自动写入经 `integrity_manifest.py validate` 校验的 `assets/version.json` 和 `assets/releases.json`（客户端从该分支拉取更新，不再读取 `master`）。

## 版本号与发布不变量

- **三处同步**：修改版本时必须同步更新：
  1. `apps/pure_live/pubspec.yaml`（`version: <ver>+<build>`）
  2. `apps/pure_live/lib/shared/version/app_version.dart`（`pubspecVersion`、`pubspecBuild`）
  3. 基准 `assets/version.json` 与 `assets/releases.json`（`version_num = major*1e8 + minor*1e6 + patch*1e4 + build`）
- **正式版规则**：所有发布默认标记为正式 Release（`prerelease: false`，使用 `gh release create --latest`），不再因 `major == 0` 自动设为 pre-release。
- **应用标识不变量**：保持 `applicationId = "com.mystyle.purelive.ac"`、release 显示名 `android:label = "Pure Live TV"`、`namespace = "com.mystyle.purelive"` 及固定 release 签名不变，确保后续无损覆盖升级。
- **安装包命名**：Release 资产文件名 `PureLive-<version>-<build>-android-arm64-v8a-release.apk` 被 `update_feed.dart` 与 `integrity_manifest.py` 绑定校验，**不可去掉版本号**。
- **测试断言注意**：若当前 `appVersion` 为 `0.x`，版本测试中用于代表“更旧版本”的样例必须使用 `0.0.9` 等真正低于 `appVersion` 的版本号。

## 安全红线

- 签名文件、`key.properties`、密钥口令、Token、真实 Cookie 与内网 IP 绝不进入 Git；每次推送前必须通过 `tools/gate/check_secrets.py`。
- 涉及更换签名或卸载设备端旧包前，必须确认公共目录已导出含敏感数据的 `.json.gz` 备份并完成结构校验（禁止打印 Cookie 明文）。
- 保留 AGPLv3 `LICENSE` 及 `README.md` / `README.en.md` 中对 `wzgrx/PureLive` 的署名。
