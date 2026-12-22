# OpenPaste 更新与问题追踪日志

用于持续记录已实现功能、已修复问题（含根因与改动文件）以及后续待优化项。

---

## 2026-12-22

### Feat — v1.2.6：收藏分组支持右键编辑（重命名/改色）与横向拖拽排序

- `Sources/OpenPasteCore/DatabaseManager.swift`、`Sources/OpenPaste/AppState.swift`：
  - 新增 `updatePinboard(id:name:colorHex:)` 与 `reorderPinboards(orderedIDs:)`，支持原地更新收藏分组的名称、色值以及基于 `sort_order` 的自定义排序持久化，保持组内已收藏卡片不受影响。
- `Sources/OpenPaste/DrawerView.swift`、`Sources/OpenPaste/DrawerPanel.swift`：
  - 将新建分组气泡重构为可复用的 `PinboardEditorPopoverView`（支持预填原名称、预设色点、内联 HSB 自定义取色盘及 `#HEX` 色值），并在收藏分组标签右键菜单中新增「编辑分组…」；
  - 为自建收藏分组标签增加横向按住拖拽排序：拖过相邻分组中线时以弹簧动画实时让位（带 6pt 间距滞回防抖、不等宽标签无跳动），松手后一次性落库，且与单击切换、右键菜单零冲突；
  - 扩展 `DrawerPanel` 的弹窗/输入法隔离逻辑，编辑分组期间输入空格、中文拼音或按 `Esc` 不会误触发预览或关闭整个抽屉。
- `Sources/OpenPasteSelfTest/main.swift`：
  - 新增 `updatePinboard` 与 `reorderPinboards` 持久化、排序递进及组内条目完整性回归测试。

---

## 2026-12-16

### Fix — v1.2.5：修复打开抽屉直接打字搜索时第一个字符被自动全选覆盖丢失的问题

- `Sources/OpenPaste/DrawerPanel.swift`：
  - **根因**：抽屉刚打开时搜索框未聚焦，直接盲打首字符时会先写入 `searchQuery` 再将焦点切给 `NSTextField`；macOS AppKit 默认在非空 `NSTextField` 获得焦点时自动全选全部文本，导致紧接着输入的第二个字符直接覆盖第一个字符；
  - **修复**：盲打触发聚焦时设置 `collapseInitialSearchSelection`，通过 `NSText.didBeginEditingNotification`、主线程异步回调及 `handleLocalKeyDown` 放行前的同步兜底三重保障，立即取消自动全选并将光标移至末尾，手速再快也不会吃掉首字符（手动 `⌘A` 全选不受影响）。

---

## 2026-12-14

### Fix — v1.2.4：修复横向滚动到后段后切换收藏/分类分组或搜索时不显示内容的问题

- `Sources/OpenPaste/AppState.swift`、`Sources/OpenPaste/DrawerView.swift`、`Sources/OpenPaste/DrawerPanel.swift`：
  - **根因**：列表滚到右侧较远偏移后，切换到条目较少的收藏/分类分组或输入搜索词时，旧 `LazyHStack` 停留在原右侧偏移位置，新列表的少量卡片落在屏幕左侧不可见区域，且因总宽度小于屏宽无法用滚轮滚回；
  - **修复**：给横向 `ScrollView` 绑定 `.id(appState.appliedTab)` 随数据同帧干净重建于 `x = 0`，并在筛选/搜索变化时立即归零 `NSScrollView` 与锚点；滚轮事件里补充越界自动回拉保护。

---

## 2026-12-11

### Feat — v1.2.3：补齐完整 OpenGraph 链接预览（`og:description` 摘要 + `og:image` 封面缩略图）

- `Sources/OpenPasteCore/LinkMetadataFetcher.swift`：
  - 提取苹果 `LPMetadataProvider` 的 `imageProvider`（缩至 180px 紧凑 PNG），并并行发起轻量无 Cookie HTML `<head>` 解析（自动拦截跳转至私网的重定向），补齐 `og:description` / `twitter:description` / `meta[name=description]` 摘要及 `og:image` 兜底下载与 HTML 实体解码。
- `Sources/OpenPasteCore/Models.swift`、`DatabaseManager.swift`、`ClipboardMonitor.swift`：
  - 新增 GRDB 无损迁移 `v4_link_og_description_and_image`（新增 `link_description`、`link_image_blob` 列，并将 `link_description` 纳入 FTS5 可搜索列）；
  - 更新 `updateLinkMetadata` 返回所有被替换的旧 blob 路径以便自动清理；去重命中缺少 OG 摘要/封面图的链接时自动补抓，删除卡片同步回收封面缩略图。
- `Sources/OpenPaste/ClipCardView.swift`：
  - 统一链接卡片为「域名胶囊 + 左文（标题+摘要）右图（`56×56` 圆角封面缩略图）+ 底部单行截断路径」排版，异步后台解码 Favicon 与封面图，零主线程卡顿；
  - `OpenPasteSelfTest` 新增 OpenGraph HTML 解析（双向属性顺序、实体解码、相对路径补全）与 `v4` 摘要搜索/旧图回收回归测试。

---

### Perf — v1.2.2：120Hz GPU CoreAnimation 丝滑抽屉动画与启动静默预热

- `Sources/OpenPaste/DrawerPanel.swift`：
  - 将抽屉滑入/滑出从低帧率的 `NSWindow.animator().setFrame(..., display: true)` 改为窗口原地不动、由 GPU CoreAnimation 120Hz 驱动 `slideContainer.layer` 的 `transform.translation.y` + `opacity` 动画（带 `animationGeneration` 竞态保护，快速连续按 `⇧⌘V` 零闪烁）；
  - 关闭每帧重算的窗口级 `hasShadow`，避免 WindowServer 对 3456×696 毛玻璃逐帧做 CPU 阴影合成；
  - 新增 `prewarm()` 在隐藏态静默创建面板、1:1 圆角蒙版、SwiftUI 视图树及首批来源 App 图标缓存。
- `Sources/OpenPaste/AppState.swift`、`Sources/OpenPaste/OpenPasteApp.swift`：
  - 启动 0.5 秒后触发 `prewarm()`，延后 4 秒执行后台过期清理并移除启动时无用的全量 `blobs/` 磁盘统计；
  - `prepareForPresentation()` 在搜索词为空且数据已最新时跳过冗余 SQLite 重查与重复动画，彻底消除弹出第 1 帧卡顿。

---

### Fix — v1.2.1：彻底取消自动居中跳动，改为原生最小跟滚（Scroll-into-View）

- `Sources/OpenPaste/DrawerPanel.swift`、`Sources/OpenPaste/DrawerView.swift`、`Sources/OpenPaste/AppState.swift`：
  - **根因**：此前通过 SwiftUI `proxy.scrollTo(newID, anchor: .center)` 自动居中选中卡片，导致鼠标双击第一下卡片漂移点偏，键盘 `← / →` 也会把原本在屏内或边缘的卡片猛地拽向屏幕中央；
  - **修复**：移除 SwiftUI 自动居中，改在 `DrawerWindowController` 内按卡片精确几何坐标（`18pt` 留白、`256pt` 宽、`14pt` 间距）直接驱动底层 `NSScrollView` 120Hz 最小跟滚——鼠标点击/双击/右键/删除完全不滚动；键盘 `← / →` 切换时，目标卡片已在视野内则纹丝不动，超出左右边界时仅平滑滚动刚好露出该卡片的最小距离。

---

### Feat — v1.2.0：复制与全局 `⌘V` 粘贴微音效反馈（4 套苹果原声风格 + 音量调节）

- `Sources/OpenPasteCore/SoundEffects.swift`：
  - 基于 `NSSound` 懒加载（关闭时零 CoreAudio 唤醒），使用独立实例控制音量，绝不影响系统提示音量；
  - 内置 4 套风格：默认 **「苹果经典气泡」**（`Media Keys.aif` + `acknowledgment_sent.caf`）、**「苹果起落双音」**（`begin_record.caf` + `end_record.caf`）、**「系统清脆短响」**（`Tink.aiff` + `Bottle.aiff`）以及升级版 **「极简木琴轻击」**（C6/G5 纯四度谐波短音，同时作为系统路径缺失时的兜底）；
  - 新增 `GlobalPasteSoundMonitor`：使用只读非阻塞 `NSEvent` 全局监听识别任意软件的 `⌘V` / `⌥⇧⌘V`（跳过按住连发与 `⇧⌘V` 抽屉热键，绝不读取输入字符），从抽屉自动粘贴前短暂抑制防双响，关闭音效时立即卸载监听。
- `Sources/OpenPasteCore/SettingsStore.swift`、`Sources/OpenPaste/AppState.swift`、`Sources/OpenPaste/SettingsView.swift`：
  - 新增 `soundEffectsEnabled`（默认开启）、`soundEffectStyle`（默认 `.applePop`）与 `soundEffectVolume`（默认 80%，20%–100% 可调）持久化设置；
  - 偏好设置「通用」页新增音效开关、4 套风格下拉选择、音量滑块及「试听复制 / 试听粘贴」按钮；
  - `OpenPasteSelfTest` 覆盖 WAV 合成解码与 4 套风格/音量/旧值迁移持久化测试。

---

## 2026-12-10

### Fix — v1.1.3：修复富文本卡片仅显示单行不自动换行的问题 + 云端固定自签名支持

- `Sources/OpenPaste/ClipCardView.swift`：
  - **根因**：AppKit `NSTextField`（不同于 iOS `UILabel`）设置 `lineBreakMode = .byTruncatingTail` 会强行关闭多行换行，且未同步 `preferredMaxLayoutWidth`；
  - **修复**：`AttributedPreviewText` 改用 `usesSingleLineMode = false`、`lineBreakMode = .byWordWrapping`、`cell?.wraps = true`、`cell?.isScrollable = false`、`cell?.truncatesLastVisibleLine = true`，并在 `sizeThatFits` 与 `layout()` 中同步 `preferredMaxLayoutWidth`，使富文本卡片支持 8 行自动换行并在末行优雅截断省略号。
- `.github/workflows/release.yml`、`scripts/build-app.sh`、`.gitignore`：
  - 支持从 GitHub Secrets（`MACOS_SIGN_P12_BASE64` / `MACOS_SIGN_P12_PASSWORD` / 可选 `MACOS_SIGN_IDENTITY`）导入固定自签名证书在云端临时钥匙串签名，未配置时自动回退 ad-hoc，并在任务结束后自动清理临时钥匙串与证书文件；`.gitignore` 增加证书/私钥扩展名防误提交。

---

### Fix — v1.1.2：消除白底抽屉圆角黑边、彻底隔离弹窗与输入法快捷键

- **彻底消除抽屉顶部圆角黑边与矩形阴影残留**（`DrawerPanel.swift`、`DrawerView.swift`）：
  - **根因**：SwiftUI `.clipShape` 无法裁剪底层 AppKit `NSVisualEffectView` 的 WindowServer 毛玻璃表面和 `NSPanel` 阴影，且原先的 `0.8pt` 顶部描边叠加在 `.clipShape` 外部，在浅色/白底背景下会露出底层矩形黑角与探出圆角的直边；同时无边框面板误加了 `.fullSizeContentView`；
  - **修复**：新增 `TopRoundedVisualEffectView` 作为 `panel.contentView`，按抽屉真实 `bounds.size` 1:1 动态生成 `NSVisualEffectView.maskImage`（顶部精确 18pt 圆弧、底部直角，规避 macOS 忽略 `capInsets` 导致毛玻璃边缘被拉伸畸变的问题）在 WindowServer 层精准裁剪毛玻璃与窗口阴影；移除 `.fullSizeContentView`；顶部细高光改用匹配 18pt 圆弧的渐隐描边并放在 `.clipShape` 内部。
- **修复新建固定分组按空格触发预览及所有输入态/输入法快捷键误触**（`DrawerPanel.swift`、`DrawerView.swift`、`AppState.swift`）：
  - **根因**：`handleLocalKeyDown` 原先未对 `isCreatingPinboard` 做前置全量拦截，且未判断中文输入法组字状态（`hasMarkedText()`），导致输入空格、方向键、`⌘⌫`、`⌘1–9`、`Esc` 时会误触卡片预览、删卡或直接关抽屉；
  - **修复**：
    - 保留更精致的原生 `.popover` 气泡（自动聚焦输入框，并在全局点击监听中放行子窗口区域防误关抽屉）；
    - 重构 `handleLocalKeyDown` 为严格状态机：优先放行所有 IME 输入法组字按键（`textView.hasMarkedText()`）；`isCreatingPinboard`（气泡弹窗）与 `renamingItem`（备注弹层）期间仅透传 `⌘A/C/X/V/Z` 与 `Esc` 关弹窗，其余按键（空格、回车、退格、`⌘⌫`、方向键、`⌘1–9`）完全交给输入框，零误触；
    - 预览态下屏蔽删卡与直接打字搜索，保留 `Space`/`Esc` 关闭、`Enter` 粘贴和 `⌘C`/`⌘A` 复制文本；
    - 搜索框非空时 `⌘⌫` 与 `⌘←` 归还原生行编辑行为，不再误删卡片或跳首条。
- **新建固定分组支持内嵌自定义取色器**（`DrawerView.swift`）：
  - 在 6 个预设色点末尾新增彩虹色环按钮，点击后在气泡内平滑展开 2D 饱和度/明度色盘 + 彩虹色相滑条 + `#HEX` 手动输入/粘贴框，全色域自由取色且不会触发系统 `NSColorPanel` 关闭 `.popover` 的问题。

---

### Fix — v1.1.1：删组二次确认与保活、FTS5 独立标题列、链接私网/敏感过滤与手动刷新

- **删除 Pinboard 分组二次确认与保活窗口**（`DatabaseManager.swift`、`AppState.swift`、`DrawerView.swift`、`DrawerPanel.swift`）：
  - 右键删除分组前弹出磨砂确认框，明确展示组内固定条目数与退回普通历史后的重新保留时长（且屏蔽误按回车触发）；
  - `deletePinboard(id:)` 原子更新受影响条目的 `updated_at = now` 再清空 `pinboard_id`，避免旧收藏退回普通历史后被下一次清理误删。
- **修复修改/清除备注标题后旧名仍可被 FTS 搜到的 Bug**（`DatabaseManager.swift`）：
  - GRDB 新增无损迁移 `v3_fts_title_columns`，为 `clips_fts` 拆分独立 `custom_title` / `link_title` 列并全量重建索引；
  - `updateCustomTitle` 与 `updateLinkMetadata` 改为精确覆写而非追加，改名或清空后旧标题立即可见为 0 命中且不再导致索引膨胀。
- **链接预览超时加固、私网/敏感参数过滤与透明说明**（`LinkMetadataFetcher.swift`、`SettingsView.swift`、`README.md`）：
  - `iconProvider.loadObject` 增加 3 秒独立超时与线程安全 `OnceGate` 守卫（叠加 7.5 秒总超时），防止异常站点卡死串行队列；
  - 自动抓取默认跳过 RFC1918 私网 IP（`10.*` / `192.168.*` / `172.16-31.*`）、CGNAT（`100.64-127.*`）、链路本地、单标签主机、`.local`/`.internal` 后缀、含凭据 URL 及含 `token`/`auth`/`secret`/`reset-password`/`unsubscribe` 等一次性敏感参数的链接；
  - 设置页与 README 明确标注「链接预览会由本机直接联网访问目标公网页面，关闭即可完全离线」。
- **旧链接/失败链接元数据补抓与右键手动刷新**（`ClipboardMonitor.swift`、`AppState.swift`、`ClipCardView.swift`）：
  - 重复复制已有 `.link` 条目（`touchIfExists` 去重路径）时，若标题与图标均为空则自动补抓一次；
  - 链接卡片右键菜单新增 **「刷新链接预览」**（用户主动触发，允许对内网/旧链接主动刷新并弹出状态提示）。
- **4 项交互与细节优化**：
  - `DrawerView.swift`：备注标题弹窗仅预填已有 `customTitle`，将自动抓取的 `linkTitle` 作为输入框 placeholder，避免直接点保存把自动标题固化为备注；
  - `OpenPasteApp.swift`：菜单栏「清空未固定历史」`NSAlert` 调整为「取消」在首位（默认回车），「清空未固定历史」为次按钮且无默认快捷键；
  - `ClipCardView.swift`：已固定卡片的星标提示与右键菜单统一明确展示「取消固定（分组名）」；
  - `ClipboardMonitor.swift`：`start()` 启动前检查 `CGDisplayIsAsleep(CGMainDisplayID())`，登录启动时若屏幕处于休眠状态则延迟到亮屏后再开启轮询。

---

### Feat & Fix — v1.1.0：苹果原生链接富预览、一键星标收藏、备注标题与 5 项安全加固

- **苹果原生 `LinkPresentation` 链接富预览**（`LinkMetadataFetcher.swift`、`ClipboardMonitor.swift`、`ClipCardView.swift`、`SettingsStore.swift`）：
  - 复制 `http/https` 链接时后台串行调用苹果官方 `LPMetadataProvider`（单并发、5 秒超时、自动跳过 `localhost` / `127.0.0.1`），提取网页标题与缩至 `64×64` PNG 的站点 Favicon 落盘存储，彻底避开并发内存尖峰与网页编码解析坑；
  - 链接卡片展示站点图标 + 网页标题 + 截断 URL，右键新增「在浏览器中打开」，偏好设置新增「自动获取链接网页标题与站点图标」开关。
- **一键星标收藏 & 自定义备注标题**（`DatabaseManager.swift`、`AppState.swift`、`ClipCardView.swift`、`DrawerView.swift`、`DrawerPanel.swift`）：
  - GRDB 新增 `v2_link_metadata_and_custom_title` 无损迁移（`custom_title` / `link_title` / `link_favicon_blob`）；
  - 卡片底栏新增星标按钮，点击一键收藏至「常用收藏」分组（首次使用自动创建，永久保留免清理）；
  - 右键任意卡片支持「添加/修改备注标题…」，弹出内嵌磨砂输入框，备注名醒目展示在卡片顶栏且支持直接搜索。
- **5 项审查加固修复**：
  - `SettingsView.swift` & `DatabaseManager.swift`：调低保留时长或最大条数前先用 `countUnpinnedAffected` 预估受影响条数，若 `> 0` 则弹 `confirmationDialog` 明确提示「将立即清理 N 条未固定历史」确认后再执行，并弹出「已清理 N 条历史记录」反馈；维护任务新增 `maintenanceGeneration` 与取消守卫；
  - `AppState.swift`：`reloadPinboards()` 增加 `pinboardGeneration` 代次守卫与旧任务取消，杜绝竞态冲掉新建分组；
  - `ClipboardMonitor.swift`：`setPaused(true)` 暂停监听时直接停用轮询定时器，恢复时再重启并重置 `lastChangeCount`；
  - `DatabaseManager.swift`：取消固定（`pinboardID == nil`）时刷新条目 `updated_at` 到当前时间，避免很旧的收藏取消固定后被立刻过期清理。
- **回归测试**：核心自测扩展至 **10/10** 全部通过。

---

### Perf — 息屏节能、唤醒零重绘抖动与定时器合并优化 (`2ae2877`)

- `Sources/OpenPasteCore/ClipboardMonitor.swift`：监听 `NSWorkspace.willSleepNotification` / `screensDidSleepNotification` 与唤醒通知，息屏/休眠期间自动停用剪贴板轮询定时器，亮屏时无缝恢复；定时器增加 `tolerance = 0.08` 配合系统节能合并唤醒。
- `Sources/OpenPaste/AppState.swift`：
  - `reloadPinboards()` 移至后台线程异步加载且仅在变化时更新状态；
  - `reloadClips()` 对比新旧列表后再写回 `@Published`，内容未变化时重新唤起 `⇧⌘V` 零整表 diff，避免首次滑入动画卡顿；
  - 每小时保留期清理定时器设置 `tolerance = 300`，且未实际删除任何过期记录时跳过不必要的刷新与磁盘目录扫描。
- `Sources/OpenPaste/SettingsView.swift`：辅助功能权限一旦授权成功即退出 1.5s 轮询协程，消除常驻后台空转。

---

## 2026-12-09

### Feat — v1.0.1：历史保留时长自动清理（默认 14 天 / 2 周）

- `Sources/OpenPasteCore/SettingsStore.swift`：新增 `retentionDays` 配置（默认 **14 天 / 2 周**，可选 `1 天 / 7 天 / 14 天 / 30 天 / 90 天 / 365 天 / 永久保留`）。
- `Sources/OpenPasteCore/DatabaseManager.swift`：新增 `pruneExpiredUnpinned(olderThan:)` 与 `pruneUnpinnedToLimit(_:)`，按时间与条数双重自动清理过期未固定历史并回收对应 `blobs/` 文件，固定在 Pinboards 分组里的内容永久保留。
- `Sources/OpenPaste/AppState.swift` & `SettingsView.swift`：应用启动、每小时定时及修改保留时长/条数上限时自动执行清理；偏好设置「存储与历史」页新增保留时长选择器。
- `Sources/OpenPasteSelfTest/main.swift`：新增过期清理回归测试（验证 20 天前未固定条目及 blob 均被清除，同时保留 20 天前已固定条目与 3 天前未固定条目），全部 **8/8** 通过。

---

### Feat — v1.0.0：自动化 Universal `.dmg` 打包与 GitHub Actions 自动发布 Release (`f2d48d5`)

- `scripts/build-app.sh`：新增 `OPENPASTE_VERSION` 动态版本号注入与 `OPENPASTE_UNIVERSAL=1` 双架构（Apple Silicon `arm64` + Intel `x86_64`）通用编译支持。
- `scripts/build-dmg.sh`：使用 macOS 原生 `hdiutil` 生成包含 `OpenPaste.app` 与 `Applications` 拖放快捷方式的压缩 `.dmg` 及 `SHA256SUMS.txt`。
- `.github/workflows/release.yml`：配置 GitHub Actions（`macos-15` Runner），支持推送 `v*` 标签或网页手动触发自动自测、打双架构 `.dmg` 并发布到 GitHub Releases。
- `README.md`：新增 GitHub Releases 直接下载安装与 `.dmg` 构建说明。

---

### Fix #13 — 搜索防抖回车防贴错、清空历史二次确认、损坏图片保护与时间戳自动刷新 (`d85ed4a`)

- **消除搜索防抖期按回车贴错旧项**（`AppState.swift`）：记录已生效的 `appliedSearchQuery` / `appliedTab`；在 110ms 防抖未落定时按 `Enter` 或 `⌘1–9`，立即同步执行一次当前筛选查询再粘贴最新匹配项（无结果则安全跳过）。
- **「清空未固定历史」补齐二次确认**（`SettingsView.swift`、`OpenPasteApp.swift`）：偏好设置新增 `confirmationDialog`，菜单栏新增原生 `NSAlert` 确认弹窗，避免误触丢失历史。
- **损坏图片解码失败保护原剪贴板**（`PasteEngine.swift`、`OpenPasteSelfTest/main.swift`）：将 `NSImage(data:)` 解码校验提前到 `clearContents()` 之前，解码失败直接返回 `.failedMissingPayload` 且不破坏用户原剪贴板，并补充回归测试。
- **抽屉常开时相对时间自动刷新**（`DrawerPanel.swift`、`DrawerView.swift`、`ClipCardView.swift`）：仅在抽屉实际打开期间每 30 秒刷新一次 `clockNow`，使「刚刚」能自动演进为「1 分钟前」等（抽屉关闭时零定时器空转）。

---

### Fix #12 — 修复首次打开与回首条时第 1 张卡片贴屏无左侧留白的问题 (`9eae3ad`)

- **现象**：首次唤起抽屉或点击「第一条」时，第 1 张卡片紧贴屏幕左边缘，与手动滚回最左端时的 `18pt` 留白样式不一致。
- **根因**：`proxy.scrollTo(firstID, anchor: .leading)` 直接将第 1 张卡片左边缘对齐到视口 `x = 0`，滚掉了外层 `.padding(.horizontal, 18)`。
- **修复**：`Sources/OpenPaste/DrawerView.swift` 在横向列表最左侧放置 `18pt` 宽的独立锚点 `cards-leading-anchor`，打开抽屉、点「第一条」及切换选中第 1 张卡片时均对齐至该锚点，始终保留完整 `18pt` 左侧留白与选中边框光晕。

---

### Fix #11 — 全面代码审查与自检加固（10 项修复） (`673f4da`)

- **剪贴板安全保护**（`PasteEngine.swift`）：先完整校验并加载目标文件/图片/富文本 payload，确认有效后再 `clearContents()` 写入；原文件丢失或附件缺失时绝不清空用户当前剪贴板。
- **富文本内容去重精度**（`ClipboardMonitor.swift`）：将 `rtfData` / `htmlData` 的完整 SHA-256 纳入去重 hash，彻底消除同字数不同颜色/样式误去重。
- **分页、防串数据与总数准确显示**（`DatabaseManager.swift`、`AppState.swift`、`DrawerView.swift`）：
  - `deleteClip` 同步递减 `currentOffset` 与 `matchingTotalCount`，防止删除后下一页跳过条目；
  - 引入单调递增 `queryGeneration` 查询代次，杜绝切换标签/搜索词时旧分页结果串入新列表；
  - 新增 `DatabaseManager.countClips` 共用筛选子句，底部栏改为显示当前筛选条件下的准确总条数（突破 60 条分页上限显示）。
- **AppKit 线程安全与缓存上限**（`AppColorExtractor.swift`、`ClipboardMonitor.swift`、`ClipCardView.swift`、`RichTextNormalizer.swift`）：
  - `AppColorExtractor` 图标主色提取改在主线程缓存并升级为线程安全 `CGContext` 实现；
  - `ClipCardView` 后台线程仅做纯磁盘读取与 `fileExists`，`NSWorkspace.icon` 与 `NSFontManager` 富文本规范化全部回到 `@MainActor` 执行；
  - `RichTextNormalizer.cache` 增加 `countLimit = 200` 与 `totalCostLimit = 32 MB` 上限。
- **自检补充修复**（`SettingsView.swift`、`SettingsStore.swift`、`OpenPasteApp.swift`、`QuickPreviewPopover.swift`、`DrawerView.swift`）：
  - 拆分零磁盘 I/O 的 `refreshAccessibilityPermission()`，且仅在偏好设置窗口实际可见时轮询；重开设置窗口时主动刷新统计数据；
  - `SettingsStore` 启动时与系统实际 `SMAppService.mainApp.status` 同步开机自启开关状态；
  - `Space` 预览弹窗对图片/文件隐藏不适用的「纯文本粘贴」按钮；切换顶部标签时自动重置横向滚动条至左侧首条。
- **回归测试**（`OpenPasteSelfTest/main.swift`）：扩展至 **7/7** 项核心断言（新增粘贴失败保护原剪贴板、同长度不同色 HTML 哈希区分、`countClips` 筛选计数测试）。

---

### Fix #10 — 修复已授权限后双击 / 回车依然不自动粘贴的焦点时序与 `CGEvent` 注入问题 (`b1a4c52`)

- **现象**：已授予辅助功能权限，双击或回车后内容已写入剪贴板并置顶，但原应用输入框没有收到 `⌘V`。
- **根因**：
  1. `DrawerWindowController.hide()` 带有 160ms 淡出动画，直到动画结束才调用 `panel.orderOut(nil)` 释放 Key Window；而 `PasteEngine` 在 50ms 就发出了 `⌘V`，事件全被正在关闭的抽屉面板吞掉。
  2. `CGEvent` 此前使用 `.privateState` + `.cghidEventTap` 且缺少左 Command 硬件标志位（`0x000008`），在 Electron/VS Code 及新版 macOS 上兼容性不如 `.cgSessionEventTap`。
- **修复**：
  - `Sources/OpenPaste/DrawerPanel.swift` & `DrawerView.swift`：新增 `hide(immediately: true)`，执行粘贴时在 `0ms` 立刻 `panel.orderOut(nil)` 将键盘焦点归还原应用（取消/点外部关闭保留 160ms 平滑收起动画）。
  - `Sources/OpenPasteCore/PasteEngine.swift`：采用 Maccy 同款成熟注入方案——`.combinedSessionState` + `maskCommand | 0x000008` + `.cgSessionEventTap`，并在 `orderOut` 后延时 `80ms` 发送 `⌘V`。

---

### Fix #9 — 修复按 `Space` 预览误触搜索框并跳回第一条的问题 (`461e6a6`)

- **现象**：选中某张卡片后按 `Space` 不会打开预览，反而聚焦搜索框并跳回第 1 条记录。
- **根因**：`panel.makeKey()` 后 AppKit 自动将 `firstResponder` 分配给了搜索框 `NSTextField`，且点击卡片时未释放该焦点，导致 `Space` 被当成普通字符输入搜索框（`" "`），触发 `reloadClips` 将选中项重置回第 1 条。
- **修复**：
  - `Sources/OpenPaste/DrawerPanel.swift` & `DrawerView.swift`：新增 `resignSearchFocus()`，在面板弹出与点击卡片时主动释放搜索框焦点，默认保持卡片导航模式；当搜索词为空或预览已打开时，`Space` 始终直接切换预览而不会输入前导空格。

---

### Feat & Perf #8 — 120Hz 顺滑惯性横向滚轮 + 重开自动回首条 + 一键「第一条」按钮 (`bef70c8`)

- **横向滚轮顺滑度升级**：
  - `Sources/OpenPaste/DrawerPanel.swift`：外接鼠标离散滚轮改为 120Hz 指数缓动插值滚动（单格步进提升至 `≥130pt`、快滚自动叠加惯性加速），触控板垂直滚动系数提升至 `1.45×` 并保留原生惯性。
- **自动回首条与一键返回按钮**：
  - `Sources/OpenPaste/DrawerPanel.swift`、`DrawerView.swift`、`AppState.swift`：每次重新唤起抽屉自动重置滚动位置到第 1 条（`⌘1`）；顶部工具栏新增一键 **「第一条」** 快捷按钮，并支持 **`⌘←`** / **`Home`** 快捷键瞬间滚回并选中最新一条。

---

### Feat & Perf #7 — 鼠标滚轮横向滚动 + 收录失败悬浮 HUD 提示 + 全链路 UI 流畅度优化 (`deed8ba`)

- **鼠标滚轮横向滚动**：
  - `Sources/OpenPaste/DrawerPanel.swift`：新增本地 `.scrollWheel` 监听，在底部卡片区将鼠标垂直滚轮（及触控板垂直滚动）平滑映射为横向卡片滚动，同时保留触控板原生双指横滑与预览弹窗滚动行为。
- **收录失败 / 体积超限悬浮提示**：
  - `Sources/OpenPasteCore/ClipboardMonitor.swift`：新增 `onClipSkipped` 回调，在文本/图片超体积上限或落盘出错时上报具体中文原因（隐私过滤仍保持静默）。
  - `Sources/OpenPaste/FloatingNoticeHUD.swift` & `Sources/OpenPaste/OpenPasteApp.swift`：新增点击穿透、无焦点的底部悬浮 HUD 提示胶囊，在抽屉收起状态下复制失败或粘贴缺失权限/原文件时立刻给出清晰提示。
- **UI 渲染与查询流畅度优化**：
  - `Sources/OpenPasteCore/Models.swift`、`BlobStorage.swift`、`RichTextNormalizer.swift`：`ByteCountFormatter` 改为 `static let` 复用；新增零磁盘 IO 的 O(1) 内存缓存查询接口 `cachedThumbnailIfLoaded` 与 `cachedPreview`。
  - `Sources/OpenPaste/ClipCardView.swift` & `DrawerView.swift`：彻底移除 `body` 内的同步读盘、PNG 解码、富文本解析与 `FileManager.fileExists`，全部改由 `.task` 异步加载；卡片实现 `Equatable` 减少跨卡片重绘，移除 hover 动态阴影半径重算。
  - `Sources/OpenPaste/AppState.swift`：`reloadClips`、`loadMoreIfNeeded` 与 `refreshStats` 改为可取消的后台异步查询，打字搜索与唤起抽屉零主线程阻塞。

---

### Fix #6 — 修复企业微信 / 5K 视网膜截图未收录 + 图标升级为方案 2（柔和暮光紫） (`1549afe`)

- **问题 1（企业微信截图未进入剪贴板历史）**：
  - 根因：① 5K 视网膜屏幕未压缩 TIFF 截图体积超过 50 MB，在转为紧凑 PNG 前就触发了 `maxImageBytes` 丢弃；② 企业微信/微信截图常同时附带不可见附件占位符 `￼`（`\u{FFFC}`）或临时截图文件路径，被误判跳过图片分支；③ 部分截图工具可能写入非标准图片类型或 `AutoGeneratedType`。
  - 修复：`Sources/OpenPasteCore/ClipboardMonitor.swift` 改为先将原始 TIFF 转为 PNG 再校验体积上限（原始 TIFF 放宽至 200 MB），过滤 `\u{FFFC}` 占位符，优先识别「图片数据 + 单张临时截图路径」，并补充 `NSImage(pasteboard:)` 兜底读取与 `NSURL` 文件引用规范化解析。
- **问题 2（图标更换与缓存刷新）**：
  - 替换为低饱和 **方案 2（柔和暮光紫 · Holmes 定制版）** 并重新生成全分辨率 `assets/AppIcon.icns`。
  - `scripts/build-app.sh` 打包末尾新增 `lsregister -f` 自动刷新 LaunchServices 图标注册缓存。

---

### Feat & Fix #5 — 搜索框 `⌘A` 等编辑快捷键修复 + 定制 Holmes macOS 应用图标 (`6cee0c8`)

- **问题 1（搜索框无法 `⌘A` 全选）**：
  - 根因：菜单栏 `LSUIElement` 应用默认无 `NSApp.mainMenu` 编辑菜单，且无焦点 `NSPanel` 处于非激活态时系统不会自动将 `⌘A/C/V/X/Z` 路由到文本框。
  - 修复：`Sources/OpenPaste/DrawerPanel.swift` 在搜索框编辑态显式分发 `⌘A`（全选）、`⌘C`、`⌘X`、`⌘V`、`⌘Z`、`⇧⌘Z` 至当前 `NSTextView`；`Sources/OpenPaste/OpenPasteApp.swift` 新增隐藏标准 `Edit` 主菜单，使设置页与新建分组弹窗内的输入框同样支持全套编辑快捷键。
- **问题 2（系统内无应用图标）**：
  - 新增定制 **Holmes** 主题 macOS 图标（`assets/AppIcon-source.jpg` → `assets/AppIcon-1024.png` → 全分辨率 `assets/AppIcon.icns`），通过 `scripts/generate-icns.sh` 自动按 macOS HIG 圆角矩形与投影规范生成，并由 `scripts/build-app.sh` 写入 `Info.plist`（`CFBundleIconFile = AppIcon`）和 `Contents/Resources/AppIcon.icns`。

---

### Fix #4 — 重打包 Ad-hoc 签名导致辅助功能权限失效引导与自动检测 (`cc08fa7`)

- **现象**：在系统设置「设备控制和数据访问 / 辅助功能」中 `OpenPaste` 开关显示已开启，但 `AXIsProcessTrusted()` 仍返回 `false`，导致双击/回车仅写入剪贴板并置顶，不触发自动 `⌘V`。
- **根因**：`codesign --sign -`（Ad-hoc 签名）每次重新编译都会变更二进制 CDHash，macOS TCC 不会因仅开关 toggle 而更新旧的 CDHash 绑定。
- **改进**：
  - `scripts/build-app.sh`：优先使用本机持久化签名证书 `OpenPaste Dev`（或环境变量 `OPENPASTE_SIGN_IDENTITY`），存在时后续重编不再失效权限；无证书时回退 Ad-hoc 并输出清理提示。
  - `Sources/OpenPaste/SettingsView.swift`：设置窗口打开期间每 1.5s 自动刷新辅助功能授权状态，并补充「先点 `−` 移除旧条目再重新添加」的明确提示。

---

### Refactor — 接入成熟生态库（`KeyboardShortcuts` + `Sauce` + `GRDB.swift`） (`66b3151`)

- **背景**：采用「差异化体验自研 + 通用底层用成熟轮子」策略，替换手写 Carbon 快捷键、硬编码 `V` 键码和 746 行手写 C `sqlite3` 数据库层，降低长期维护成本并避免系统边界 bug。
- **具体变更**：
  - `Package.swift`：接入 `sindresorhus/KeyboardShortcuts` (`1.15.0`，锁定以兼容纯 CommandLineTools 无 Xcode `#Preview` 宏插件环境)、`Clipy/Sauce` (`2.5.2`)、`groue/GRDB.swift` (`7.12.1`)。
  - `Sources/OpenPasteCore/HotKeyManager.swift` & `Sources/OpenPaste/SettingsView.swift`：用 `KeyboardShortcuts` 替换手写 Carbon 事件注册与键码映射，设置页升级为点击即录制的原生 `KeyboardShortcuts.Recorder`（自带系统快捷键冲突提示 + 一键恢复默认 `⇧⌘V`）。
  - `Sources/OpenPasteCore/PasteEngine.swift`：接入 `Sauce.shared.keyCode(for: .v)` 动态解析当前键盘布局/输入源对应的 `V` 键码，解决非 QWERTY 键盘模拟粘贴问题。
  - `Sources/OpenPasteCore/DatabaseManager.swift`：用 `GRDB.swift`（`DatabasePool` + `DatabaseMigrator` + `Codable` `FetchableRecord`/`MutablePersistableRecord`）重写，代码从 746 行精简至 390 行，保持与既有 `openpaste.sqlite` 表结构与时间戳格式 100% 兼容。
  - `scripts/build-app.sh`：自动拷贝 SwiftPM 依赖生成的 `*.bundle` 资源包（如 `KeyboardShortcuts` 本地化资源）到 `OpenPaste.app/Contents/Resources/`。

---

### Fix #3 — 双击卡片无法粘贴 & 粘贴/复制靠后条目后未置顶 (`83645cd`)

- **现象**：
  1. 双击已选中的卡片（尤其是富文本卡片）不会触发粘贴。
  2. 选中列表中靠后的条目执行粘贴或复制后，该条目仍停留在原位置，导致最左侧 `⌘1` 与当前系统剪贴板 `⌘V` 不一致。
- **根因**：
  1. SwiftUI 中将 `.onTapGesture(count: 1)` 链在 `.onTapGesture(count: 2)` 外层，导致单击手势抢先消费事件；同时富文本预览使用的 `NSTextField` 拦截了鼠标点击，且无焦点 `NSPanel` 内的 `NSHostingView` 未覆写 `acceptsFirstMouse`。
  2. 写入系统剪贴板时为防自循环跳过了监听采集，但未主动更新该条目在 SQLite 中的 `updated_at`。
- **修复方案**：
  - `Sources/OpenPaste/ClipCardView.swift`：合并为单 `.onTapGesture`，基于 `NSApp.currentEvent?.clickCount >= 2` 与 `NSEvent.doubleClickInterval` 精准识别双击（并支持 `⇧ + 双击` 纯文本粘贴）；新增 `PassiveTextField`（`hitTest` 返回 `nil`）确保富文本区域不拦截点击。
  - `Sources/OpenPaste/DrawerPanel.swift`：使用 `FirstMouseHostingView`（`acceptsFirstMouse = true`），首击直接响应。
  - `Sources/OpenPasteCore/DatabaseManager.swift` & `Sources/OpenPaste/AppState.swift`：新增 `promoteClipToTop(id:)`，粘贴或「仅复制」成功后立即刷新时间戳并置顶列表第一位。
  - `Sources/OpenPasteSelfTest/main.swift`：补充置顶重排单元测试。

---

### Fix #2 — 顶部分类 Filter 切换错位 (`db0c3fe`)

- **现象**：切换顶部标签（如点击「文本」或「富文本」）时，展示的列表结果错位为上一次选中的分类内容。
- **根因**：Combine 的 `@Published` 属性（`$selectedTab` / `$searchQuery`）会在 `willSet` 阶段同步触发 `.sink`，回调里调用 `reloadClips()` 读取到的仍是赋值前的旧值；此外 `.code` 与 `.color` 类型未归入任何分类标签。
- **修复方案**：
  - `Sources/OpenPaste/AppState.swift`：修改 `reloadClips(query:tab:preserveSelection:)`，在 `.sink` 中直接将新发射的 `newTab` / `newQuery` 显式传入，彻底避免读取 `willSet` 旧状态。
  - `Sources/OpenPasteCore/DatabaseManager.swift`：将 `fetchClips` 的单类型参数升级为 `kinds: [ClipKind]?`，让「文本」分类同时覆盖 `.text` / `.code` / `.color`。
  - `Sources/OpenPasteSelfTest/main.swift`：补充多类型筛选单元测试。

---

### Fix #1 — 仅安装 CommandLineTools 时单元测试无法编译 (`42832b9`)

- **现象**：本机仅安装 macOS CommandLineTools（未安装完整 Xcode.app），`swift test` 无法找到 `XCTest` / `Testing` 模块。
- **修复方案**：
  - `Package.swift` & `Sources/OpenPasteSelfTest/main.swift`：改用独立可执行测试目标 `OpenPasteSelfTest`，通过 `swift run OpenPasteSelfTest` 在纯 CommandLineTools 环境下零依赖运行核心逻辑断言。

---

### Feat — 初始版本核心实现 (`42832b9`)

- **核心能力**：
  - 纯原生 Swift + SwiftUI + AppKit，零第三方依赖，打包产物 `dist/OpenPaste.app`（约 1.9 MB）。
  - 无焦点全屏悬浮底部毛玻璃抽屉（`NonActivatingDrawerPanel`）+ Carbon 全局快捷键 `⇧⌘V` + `CGEvent` 私有事件源自动粘贴。
  - SQLite WAL + FTS5 混合中英文搜索，>32KB 大文本 / RTF / HTML / 原图自动冷热分离外置至 `BlobStorage`，`ImageIO` 高效缩略图。
  - 支持纯文本、富文本（双轨存储 + 深浅色对比度/字号规范化预览）、代码、链接、颜色卡片、图片、单/多文件（QuickLook 缩略图 + 失效提示）。
  - 支持来源 App 主色顶栏、相对/精确日期显示、Pinboards 固定分组、空格键全文/大图预览、隐私 App 与敏感标记自动过滤、菜单栏偏好设置。

---

## 待跟进 / 后续迭代清单

- [x] 设置页自定义快捷键录制器（已通过 `KeyboardShortcuts.Recorder` 实现）
- [x] 外接鼠标滚轮垂直滚动自动转为横向卡片滚动
- [ ] 支持拖拽卡片内容直接拖放到其他应用窗口
- [x] 打包自定义应用图标（`AppIcon.icns`，含 Holmes 定制设计）
