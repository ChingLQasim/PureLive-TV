# PureLive-TV 巡检修复清单

> 分支：`dev`
> 范围：基于 2026-12-30 全仓逻辑与 Android TV 交互巡检确认的真实缺陷（共 24 项，分 4 批执行）。
> 约束：不修改版本号、不推送远端、不创建 PR；文件路径以反引号标注避免触发文档死链校验。

## 进度总览

- [x] **Batch 1**：核心包（`packages/live_media`、`packages/live_core`、`packages/live_ui`）— 7/7
- [x] **Batch 2**：播放页焦点、生命周期、刷新率/音频焦点与弹幕 — 3/3
- [x] **Batch 3**：TV 壳层、焦点嵌套、路由守卫、关注/分区/搜索 — 7/7
- [x] **Batch 4**：TV 设置壳层、空壳开关隐藏、备份/WebDAV、更新下载与扫码登录 — 7/7
- [x] **Batch 5**：全量格式化、Python 门禁、静态分析与全套测试

---

## Batch 1：核心包（`packages/live_media`、`packages/live_core`、`packages/live_ui`）

- [x] **1.1 `FlvSplicer._switchTo` 未清 `_held` 导致非对齐重连后长播画面卡死**
  - 文件：`packages/live_media/lib/src/relay/flv_splicer.dart`
  - 验收：新增 `_clearHold()` 并在 `_switchTo`、`run()` 弹出 `held`、`_teardown()` 统一清理 `_held`/`_holdTimer`/`_holdUntil`（`_switchTo` 中同步清 `_handoverTimer = null` 与 `_holdUsed = false`）；`packages/live_media/test/flv_splicer_test.dart` 复现 `!aligned` + `_held` 切换并验证单调无冻结、`maxVideoGap == 40`。
- [x] **1.2 `HlsRoute.renewNow` 用旧 `_line.headers` 覆盖新 `next.headers`**
  - 文件：`packages/live_media/lib/src/relay/hls_relay.dart`
  - 验收：`_headersFor(url, {LivePlayLine? forLine})` 基于 `(forLine ?? _line).headers` 合并 `recipe.cookies` 与 `_cookies`；`renewNow()` 传入 `forLine: next`；`packages/live_media/test/relay_test.dart` 验证新头生效、旧头不泄漏、同源 Cookie 保留且失败保留旧 `_line`。
- [x] **1.3 B 站房间跳分区丢弃 `parent_area_id` 导致 `areaType: ''`**
  - 文件：`packages/live_core/lib/src/sites/bilibili/bilibili_api.dart`、`packages/live_core/lib/src/sites/bilibili/bilibili_site.dart`、`packages/live_core/lib/src/room_area_resolver.dart`
  - 验收：`BilibiliApi.roomAreaReference` 仅在 `areaId` 与 `parentAreaId` 均为正整数时构建 `LiveArea`；`_listRoom`/`roomDetail`/`accountFollows`/`_searchRoom`/`_searchUser`/`refreshFollowBatch` 填入 `areaReference`；`knownRoomAreaReference` 不再为 B 站合成空 `areaType`；`_validReference` 要求 B 站 `areaId` 为正且 `areaType` 为非负整数；`_match` 去重纳入 `areaType`。更新 `room_area_reference_test.dart` 及 B 站单测。
- [x] **1.4 B 站已登录但 `storedUid == 0` 时被降级走匿名 `try_look=1` 网关**
  - 文件：`packages/live_core/lib/src/sites/bilibili/bilibili_site.dart`
  - 验收：新增 `_isSignedIn(_Session)` 同时认可 `danmakuUid > 0` 与非空 `SESSDATA`（大小写不敏感）；`_resolvePlayback` 据此判定 `guestGateway`；补充 `bilibili_site_test.dart` 覆盖登录态 `storedUid==0` 与登出残留 `storedUid>0`。
- [x] **1.5 斗鱼 `getAccountFollows` 泄露 `LTP0` 与缺设备 ID & `followBatch` 残留 `startedAt`**
  - 文件：`packages/live_core/lib/src/sites/douyu/douyu_site.dart`、`packages/live_core/lib/src/sites/douyu/douyu_api.dart`、`packages/live_core/lib/src/live_room.dart`
  - 验收：`getAccountFollows` 在 `_renew()` 后校验 `sessionToken != null` 并经 `DouyuApi.cookieHeader` 剥离 `LTP0`、补齐 `dy_did`/`acf_did`；`followBatch` 直接构造新 `LiveRoom` 不残留瞬时字段；`LiveRoom.mergeFrom` 与 `copyWith` 在状态切换（含 `unknown -> offline/banned/carousel`）时清理 `startedAt`/`restriction`/`broadcastId`。补充 `account_follows_test.dart`、`douyu_site_test.dart`、`live_room_upgrades_test.dart`。
- [x] **1.6 虎牙 `getAccountFollows` 遇到纯视频号页提前截断分页**
  - 文件：`packages/live_core/lib/src/sites/huya/huya_site.dart`
  - 验收：累计 `rawSeen`，在 `total > 0` 时按总页数或 `rawSeen >= total` 结束，在 `total <= 0` 时仅因短尾页或非空纯重复页结束；补充 `account_follows_test.dart` 中间页/首页纯视频号及 `total == 0` 用例。
- [x] **1.7 `KeyboardScrollArea` 劫持 `ArrowLeft` 破坏横向按钮回退**
  - 文件：`packages/live_ui/lib/src/widgets/keyboard_scroll_area.dart`
  - 验收：子控件持焦按左键时优先在 `_focus.traversalDescendants` 内找左侧垂直重叠兄弟节点，找不到才回退到 `_focus.requestFocus()`（不破坏桌面双栏左移回列表行为）；补充 `apps/pure_live/test/tv/tv_version_routes_test.dart` 横向回退断言。

---

## Batch 2：播放页焦点、生命周期、刷新率/音频焦点与弹幕（`apps/pure_live`）

- [x] **2.1 `TvLivePlayPage` 抽屉与控制栏焦点卡死修复**
  - 文件：`apps/pure_live/lib/tv/room/tv_live_play_page.dart`、`apps/pure_live/lib/tv/room/tv_room_overlays.dart`、`apps/pure_live/lib/tv/room/tv_room_settings_panel.dart`、`apps/pure_live/lib/tv/room/tv_super_chat_panel.dart`、`apps/pure_live/lib/tv/room/tv_chat_panel.dart`
  - 验收：`_keys` 设 `skipTraversal: true`；五大抽屉/控制栏均用 `FocusScope(autofocus: true)` 隔离（`TvSuperChatPanel` 使用自有 `_scope` 并支持 `browserBack`）；`_focusControls()` 在 `_firstControl` 不可聚焦时降级 `tvFocusFirst(_controlsScope)`；`_showControls()`/`switchTo()` 保持互斥与控制栏焦点；`_showSuperChats()` 补 `_syncAutoRoomSwitch()`。
- [x] **2.2 后台生命周期、睡眠定时恢复、音频焦点、屏幕常亮与帧率匹配**
  - 文件：`apps/pure_live/lib/features/live_play/logic/background_playback.dart`、`apps/pure_live/lib/shared/audio/audio_focus.dart`、`apps/pure_live/lib/tv/room/tv_live_play_page.dart`
  - 验收：`RoomBackgroundPolicy` 管理 `controller.mayAutoStart`、退后台挂起弹幕并仅暂停活跃播放、回前台守卫 `sleepTimerFinished`/`interruptionHeld`/`audioFocus`；`RoomAudioFocus.onAppResumed` 复检 `mayPlayNow` 并暴露 `audioFocusPortProvider`；`TvLivePlayPage` 接入 `RoomRefreshRate`、`RoomAudioFocus`、`keepScreenOn: Settings.enableScreenKeepOn`；`AutoRoomSwitch.maySwitch` 检查前台与无抽屉/控制栏覆盖。
- [x] **2.3 弹幕抽屉状态/模板/重连策略、本地表情渲染与关闭断连**
  - 文件：`apps/pure_live/lib/tv/room/tv_danmaku_drawer.dart`、`apps/pure_live/lib/tv/room/tv_chat_panel.dart`、`apps/pure_live/lib/tv/room/tv_live_play_page.dart`、`apps/pure_live/lib/features/live_play/logic/room_controller_danmaku.dart`、`apps/pure_live/lib/features/live_play/logic/room_controller_lifecycle.dart`、`apps/pure_live/lib/features/live_play/logic/room_controller_playback.dart`、`apps/pure_live/lib/shared/danmaku/managed_connection.dart`
  - 验收：`TvDanmakuDrawerBody` 真实反映 `chatConnection` 与 `danmaku.status`、按 `DanmakuTemplate.presetOf` 匹配并用 `applyPreset`、在托管开启时提供重试/定期重连子开关；`TvChatPanel` 响应 `Settings.danmakuListStyle`；`_Picture` 接入 `EmoteTableBuilder` 与 `DanmakuFrameRateBuilder`；TV 关闭弹幕即断开连接（不依赖隐藏的 `enablePipDanmaku`），关闭前自增 `_danmakuEpoch`；`managed_connection.dart` 异常分支释放 `run`。

---

## Batch 3：TV 壳层、焦点嵌套、路由守卫、关注/分区/搜索（`apps/pure_live`）

- [x] **3.1 修复 5 处 TV 焦点嵌套行（兄弟 `Row + TvFocusable` 模式）**
  - 文件：`apps/pure_live/lib/features/web_dav/web_dav_page.dart`、`apps/pure_live/lib/features/tags/tag_tile.dart`、`apps/pure_live/lib/features/account/bilibili_accounts.dart`、`apps/pure_live/lib/features/live_play/local_interaction/local_interaction_settings_page.dart`
  - 验收：TV 模式下 `_EntryRow`、`_serverSwitcherPanel`（面板外包 `TvSettingsStyle`）、`TagTile`、`BilibiliAccountsGroup._row`、`_PhraseRow` 的主行与操作按钮互为兄弟且矩形不重叠，非 TV 分支保持不变。
- [x] **3.2 “关注的分区”页“自定义分区”按钮不可达**
  - 文件：`apps/pure_live/lib/tv/pages/tv_followed_areas_pane.dart`
  - 验收：`TvTabBar` 按 RTL 绑定 `onRight`/`onLeft` 进入 `tv-followed-custom-add`，按钮返回方向对齐 RTL。
- [x] **3.3 `TvFocusRegion` 横向切焦点自动滚入视口**
  - 文件：`apps/pure_live/lib/tv/widgets/tv_focus_region.dart`
  - 验收：横向切换过滤 `mounted && canRequestFocus` 节点，聚焦后仅沿 `Axis.horizontal` 触发 `Scrollable.ensureVisible`（同步无挂起动画）。
- [x] **3.4 `TvFavoritesPane` 抽屉焦点恢复 & 分页/视图刷新修复**
  - 文件：`apps/pure_live/lib/tv/pages/tv_favorites_pane.dart`
  - 验收：稳定 `Stack` + `ExcludeFocus(excluding: _drawerOpen)` 不重建主内容；`_closeDrawer()` 在 post-frame 调 `tvFocusFirst(_actionsFocus)`；`refresh()` 在空列表、分页空页及自定义视图下正确触发刷新而不空转（保留分页非空页 `refreshExact(_currentPage)` 契约）。
- [x] **3.5 前台自动切房路由守卫 `_mayOpenRoom()` 失效修复**
  - 文件：`apps/pure_live/lib/app/app.dart`
  - 验收：`_mayOpenRoom()` 改为读取 `liveRouteObserver.topPage.value?.name`（`null` 返回 `false`）。
- [x] **3.6 TV 批量关注导入静默丢弃链接 & 未捕获异常**
  - 文件：`apps/pure_live/lib/tv/widgets/tv_room_tools.dart`
  - 验收：导入复用 `FollowImportController` 解析链接种子并反馈汇总结果；导出包裹 `try / on FollowBatchException / on Object` 并提示 toast。
- [x] **3.7 移除搜索链接处理中的死路 `_Action.play`**
  - 文件：`apps/pure_live/lib/app/intake/text_input.dart`、`apps/pure_live/test/i18n_runtime_keys.dart`、`apps/pure_live/test/shared/text_input_intake_test.dart`
  - 验收：移除 `_Action.play` 分支；`keptUnusedKeys` 加入 `'input_link_play'`；更新对应单测断言。

---

## Batch 4：TV 设置壳层、空壳开关隐藏、备份/WebDAV、更新下载与扫码登录（`apps/pure_live`）

- [x] **4.1 移除 `WebDavHelpPage` 指向未注册 `/mine` 的死链卡片**
  - 文件：`apps/pure_live/lib/features/web_dav/web_dav_help.dart`、`apps/pure_live/test/i18n_runtime_keys.dart`
  - 验收：删除 `webdav-help-legacy-cloud` 卡片与无用导入；`keptUnusedKeys` 加入 `'backup_cloud_retired'`、`'backup_cloud_retired_desc'`。
- [x] **4.2 补齐所有 TV 设置子页与账号子路由的 `TvSettingsScaffold` 壳层**
  - 文件：`apps/pure_live/lib/tv/settings/tv_settings_section_page.dart`、`apps/pure_live/lib/routes/tv_router.dart`、`apps/pure_live/lib/features/tags/tags_page.dart`、`apps/pure_live/lib/shared/rooms/follow_batch_page.dart`、`apps/pure_live/lib/features/settings/settings_tiles.dart`、`apps/pure_live/lib/features/settings/playback_tiles.dart`、`apps/pure_live/lib/features/web_dav/web_dav_auto_backup_dialog.dart`、`apps/pure_live/lib/features/web_dav/web_dav_page.dart`、`apps/pure_live/lib/features/account/platform_web_login.dart`
  - 验收：剩余 10 个 `tvSharedPageRoutes` 补入 `tvSettingsRootTitles`；`tags_page`/`follow_batch_page` 使用 `settingsPageAppBar`；各 `Navigator.push` 在 TV 下包裹 `TvSettingsScaffold`。
- [x] **4.3 在 TV 设置中隐藏 8 项无实际生效路径的手机/旧平台开关**
  - 文件：`apps/pure_live/lib/features/settings/settings_catalog.dart`、`settings_catalog_sources.dart`、`settings_catalog_general.dart`、`settings_catalog_player.dart`、`settings_section_view.dart`、`settings_page.dart`
  - 验收：保留条目避免 `AppIcons` 与 `settings_audit` 失效，通过 `_notTv`/`_androidNonTv` 在 TV 隐藏 `twitch_languages`/`live_alert`/`live_alert_tags`/`live_alert_background`/`asmr_sleep`/`asmr_minutes`/`clipboard_rooms`/`hard_stop`；非 TV 设置页测试保持通过。
- [x] **4.4 备份选择器无 SAF 兜底与 `.json.gz` 过滤修复**
  - 文件：`apps/pure_live/lib/features/backup/file_browser.dart`、`apps/pure_live/lib/platform/plugins.dart`、`apps/pure_live/lib/features/backup/backup_page.dart`
  - 验收：`_isBackupName` 放行 `.json.gz`；`pickBackupPath` 与 `BackupPage` 捕获异常后回退 `showFileBrowser`。
- [x] **4.5 3.x 扁平旧备份覆盖恢复 & WebDAV 仅备份关注误弹全量选项**
  - 文件：`apps/pure_live/lib/shared/backup/backup_preview_dialog.dart`、`apps/pure_live/lib/features/web_dav/web_dav_page.dart`
  - 验收：`backup_preview_dialog` 空集合转 `null` 传给 `onlySyncParts`/`restoreBackup`；`_Menu.uploadFollows` 直接调 `_upload(BackupScope.follows)`。
- [x] **4.6 更新下载目录校验顺序 & TV 端隐藏/禁用 `file://` 二维码**
  - 文件：`apps/pure_live/lib/features/version/update_download.dart`、`apps/pure_live/lib/tv/tv_app.dart`
  - 验收：`ensureDownloadDirectory` 先校验可写再持久化；TV 端隐藏 `update-download-folder`；`TvAppFrame._showLink` 拒绝 `file` scheme。
- [x] **4.7 扫码页切 Cookie 使用 Replace 止泄漏 & 抖音/网页登录等待 Cookie 清理完成**
  - 文件：`apps/pure_live/lib/shared/settings/settings_content_navigation.dart`、`apps/pure_live/lib/features/account/bilibili_qr_login.dart`、`apps/pure_live/lib/features/account/huya_qr_login.dart`、`apps/pure_live/lib/features/account/douyin_qr_login.dart`、`apps/pure_live/lib/features/account/platform_web_login.dart`
  - 验收：`openSettingsDestination` 支持 `replace: true` 并在三平台扫码页切换 Cookie 时启用；抖音扫码与网页登录等待 `_cleared` 完成再启动/执行 Cookie 轮询。

---

## 门禁与测试验证记录

- **格式化**：`dart format packages/live_media packages/live_core packages/live_ui apps/pure_live` 完成（`746 files`, `28 changed`）；后续修改的 `apps/pure_live/test/tv/tv_browse_test.dart` 复检 `0 changed`。
- **静态分析（`dart analyze --fatal-infos`）**：
  - `packages/live_media`：`No issues found!`
  - `packages/live_core`：`No issues found!`
  - `packages/live_ui`：`No issues found!`
  - `apps/pure_live`：`No issues found!`
- **单元与组件测试**：
  - `packages/live_media`：`dart test` → `53/53 passed`
  - `packages/live_core`：`dart test` → `759/759 passed`
  - `packages/live_ui`：`flutter test` → `336/336 passed`
  - `apps/pure_live`：`flutter test` 全量首轮 `1370/1373 passed`（仅 `test/tv/tv_browse_test.dart` 的 3 条 `issue141` 用例因 `de7b40d` 在空关注页前置“刷新”按钮断言旧焦点顺序，已对齐 `test/tv/tv_test.dart` 并复测 `tv_browse_test.dart` → `9/9 passed`；新增 `test/tv/tv_audit_fixes_test.dart` `11/11 passed` 及 `test/tv/tv_version_routes_test.dart` 的 `audit 1.7` 用例 `1/1 passed`）。
- **Python 质量门禁（`/opt/homebrew/bin/python3.13`）**：
  - `tools/gate/check_deps.py`：通过（`10 workspace members, 0 errors`）
  - `tools/gate/check_fixtures.py`：通过（exit 0）
  - `tools/gate/check_secrets.py`：通过（`7480 tracked files, 0 issues`）
  - `tools/gate/check_ui_structure.py`：通过（exit 0）
  - `tools/docs/docs.py --check`：通过（exit 0）
  - `tools/docs/owners.py --check`：通过（exit 0）

---

## PR #8 Review 修复记录（基于 `0f112d6`）

- [x] **[R1] 3.x 扁平备份覆盖恢复跳过清理**：`apps/pure_live/lib/shared/backup/sync_parts.dart`（`syncPartsIn` 入口增加 `syncPartsSplittable` 守卫）与 `apps/pure_live/lib/shared/backup/backup_preview_dialog.dart`（显式 `!syncPartsSplittable(json)` 守卫）。
- [x] **[R2] `KeyboardScrollArea._siblingLeft()` 跨滚动容器误跳**：`packages/live_ui/lib/src/widgets/keyboard_scroll_area.dart` 限制同一 `Scrollable`、可见视口相交并排除祖孙节点；新增 `packages/live_ui/test/keyboard_scroll_area_test.dart`。
- [x] **[R3] `TvFocusRegion` 横向滚动 RTL 失效与联动外层纵向视图**：`apps/pure_live/lib/tv/widgets/tv_focus_region.dart` 改为定位自身 `RenderAbstractViewport`、双守卫 `hasViewportDimension && hasContentDimensions` 并同步 `position.jumpTo`。
- [x] **[R4] `RoomBackgroundPolicy.start()` 在 `inactive` 初始化漏挂起**：`apps/pure_live/lib/features/live_play/logic/background_playback.dart` 固定初始化 `_away = false`。
- [x] **[R5] 重写 6 条空转回归测试并补齐缺失分支**：
  - `packages/live_media/test/flv_splicer_test.dart`（延迟新连接首帧确保触发 `_held`，断言 `maxVideoGap == 40` 且 `out.video.last >= 369000`；变异移除 `_clearHold()` 后失败：`Expected <40>, Actual <101000>`）。
  - `packages/live_media/test/relay_test.dart`（验证同源 `Set-Cookie` 与新 `tok=fresh` 并存，另测 `recipe.cookies`）。
  - `apps/pure_live/test/tv/tv_audit_fixes_test.dart`（2.2 调用 `controller.start()` + 短 `minuteLength` + `inactive` 起播、4.3 使用真实 `settings-entry-*` 并校验可见项、4.5 端到端走 `restoreWithPreview` 并变异验证失败：`Expected empty, Actual [SyncPart.settings]`、4.6 使用真实 `download-directory-pick` 并以 `runAsync` 驱动真实 `dart:io` 不可写文件校验；另补 R3 LTR/RTL、4.6 `_showLink` 白名单、4.2 路由覆盖、3.4 抽屉关闭焦点恢复）。
  - 补充 `packages/live_core/test/`（B 站分区去重与非法 `areaType`、大小写/重复 `SESSDATA` 与非登录 Cookie、斗鱼 `copyWith` `unknown -> off-air`、虎牙重复页早停与 `pageSize == 0`）、`apps/pure_live/test/features/live_play/audio_focus_test.dart`、`apps/pure_live/test/shared/danmaku/managed_connection_test.dart` 与 `apps/pure_live/test/shared/text_input_intake_test.dart`。
- [x] **Optional #1–#7、死代码与 Nits**：`_showLink` 改 `http`/`https` + 非空 `host` 白名单；`tv_danmaku_drawer.dart` 提升 `watchSetting`；`tv_favorites_pane.dart` 空列表刷新重置 `allPlatforms`/`allTags` 并简化 `_closeDrawer`；`bilibili_site.dart` `_cookieField` 遍历 `allMatches` 且 `_isSignedIn` 仅认 `verifiedUid > 0` / 非空 `SESSDATA`；`huya_site.dart` 重复直播页早停提至顶层；`bilibili_api.dart` 对齐 `area_v2_id` 回退；`settings_section_view.dart` 统一 `SettingsRowStyle.tvOf(context)`；移除死代码 `TextResourceResult.play`；`live_room.dart` 抽出 `_sameBroadcastState` 并更新注释；`plugins.dart` 合并 `on Object`；`web_dav_page.dart` 移除冗余 `scope` 参数并复用 `wrapTvSettingsRoute`；`bilibili_accounts.dart` 传 `dividerIndent: 56`；`tag_tile.dart` 改 `EdgeInsetsDirectional.fromSTEB`；`tv_chat_panel.dart` 改用 `ChatListStyle.of`；移除本文件第 3–4 行尾空格。
- **说明**：`packages/live_core/test/sites/bilibili_api_test.dart` 在首次提交中同步更新了 `areaReference` 断言；`favorite_controller.dart`、`huya_api.dart`、`favorite_refresh_freshness_test.dart`、`account_follow_sync_test.dart`、`huya_qr_login_test.dart`、`components_test.dart` 为 `dart format` 纯格式变更。
- **复审后全量验证（`dart analyze --fatal-infos` 均为 `No issues found!`，`git diff --check` exit 0，6 项 Python 门禁全部 exit 0）**：
  - `packages/live_media`：`54/54 passed`
  - `packages/live_core`：`760/760 passed`
  - `packages/live_ui`：`338/338 passed`
  - `apps/pure_live`：`1380/1380 passed`（总计 **2,532/2,532** 通过）
