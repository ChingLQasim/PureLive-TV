# PureLive-TV 待办清单（Backlog）

本文件记录评审中延后处理、暂不阻塞当前版本的改进项。

## 来源：PR #3 Copilot Code Review（延后的 12 条 Medium）

PR 链接：https://github.com/ChingLQasim/PureLive-TV/pull/3

> 本轮（`v0.2.1+4`）已修复 1 条 High + 5 条 TV 关键 Medium（虎牙异常日志脱敏、`QrCodeCard` `Positioned.fill` 居中填充、双栏设置路由注册、抖音隐藏 WebView `ExcludeFocus`、虎牙 302 逐跳换票与登录凭据校验）。以下 12 条唯一评论留作后续迭代处理（其中 `#discussion_r5036219913` 同时涉及抖音与虎牙，按文件拆列如下）。

### `apps/pure_live/lib/features/account/douyin_qr_login.dart`

1. **取码错误透传与超时提示**（`#discussion_r5036219320`）：接口返回不含二维码的业务错误时桥接脚本未上报失败，原生页缺少取码超时，可能长期停留在加载中。
2. **XHR `open` 缓存 URL 转字符串**（`#discussion_r5036219369`）：`XMLHttpRequest.prototype.open` 允许传入 `URL` 对象，原样缓存后在 `send` 调用 `indexOf` 会抛 `TypeError`。
3. **DOM 二维码兜底收窄**（`#discussion_r5036219417`）：避免任意大尺寸内嵌 PNG 覆盖有效二维码，优先保留接口结果并统一比较格式以免把 `scanned` 回退为 `waiting`。
4. **新二维码 URL 清理旧字节**（`#discussion_r5036219490`）：收到仅含 `url` 的新 `qrcode` 事件时应整体替换二维码数据，避免继续显示旧 `_qrBytes`。
5. **桥接 `confirmed` 不提前锁死 `verifying`**（`#discussion_r5036219532`）：尚无 `sessionid` 时若提前进入 `verifying`，后续过期/刷新事件会被守卫屏蔽，应仅在实际核验 Cookie 时进入 `verifying`。
6. **核验期间禁止刷新或引入代次**（`#discussion_r5036219585`）：账号核验未返回时刷新可能导致旧检查保存旧 Cookie 并关闭新一轮登录页。
7. **轮询先等待 Cookie 清理完成**（`#discussion_r5036219635`）：`initState` 立即启动定时器而 WebView 创建等待 `_cleared`，清理超过 1.5s 时可能误读并保存旧 `sessionid`。
8. **手动保存也校验会话 Cookie**（`#discussion_r5036219692`）：点击“已登录，保存”且核验遇网络/风控错误时，不应把仅有 `ttwid`/`nonce` 的访客 Cookie 当作登录成功保存。
9. **拒绝 Cookie 缓存有效期与刷新清除**（`#discussion_r5036219752`）：同一 Cookie 被拒绝后应设置过期时间，并在刷新或新的确认事件后允许重试核验。
10. **切换“填写 Cookie”暂停后台自动流程**（`#discussion_r5036219913`，与虎牙同项）：打开手动填写 Cookie 页面后，后台扫码流程不应继续保存并 `maybePop` 栈顶编辑页；完成回调也只应关闭自身路由。

### `apps/pure_live/lib/features/account/huya_qr_login.dart`

11. **`verifying` 阶段刷新竞态**（`#discussion_r5036219860`）：异步保存 Cookie 期间仍可触发 `load()`，旧回调可能写入账号并关闭页面，应在 `verifying` 拒绝刷新或提交前校验代次。
12. **切换“填写 Cookie”暂停后台自动流程**（`#discussion_r5036219913`，与抖音同项）：进入手动编辑页时应暂停并作废自动扫码流程（含在途任务），且完成回调只关闭自身路由。

### `packages/live_ui/lib/src/widgets/qr_code_widget.dart`

13. **`Image.memory` 缺少 `errorBuilder`**（`#discussion_r5036220127`）：远端返回非图片或截断字节时解码失败会产生未处理异常且卡片留白，应提供失败占位并复用刷新按钮。
