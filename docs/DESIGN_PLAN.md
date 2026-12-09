# OpenPaste — macOS 原生 Paste 复刻需求与架构设计文档

基于本机环境（**macOS 27.2.1 Apple Silicon** + **Swift 6.2.3 CommandLineTools**），使用 **纯原生 Swift + SwiftUI + AppKit** 构建一款零第三方依赖、轻量丝滑、纯本地存储的 Paste 风格剪贴板管理工具。

---

## 1. 背景与核心目标

- **目标**：复刻 Paste 的底部横向毛玻璃卡片 UI 与极速粘贴交互，无需云同步功能，完全本地运行、零订阅费用。
- **核心能力**：
  - 底部无焦点毛玻璃抽屉（支持全屏空间悬浮不切桌面）
  - 复制/粘贴与纯文本粘贴、历史日期显示、中英文即时搜索、快捷删除、Pinboards 固定分组
  - 富文本双轨存储与防排版崩坏展示、单/多文件引用与 QuickLook 预览、大文本/大图冷热分离防卡顿

---

## 2. 仓库结构与技术选型

采用 **Swift Package Manager (`Package.swift`) + 本地打包脚本**，无需打开 Xcode IDE 即可完成编译、签名和 `.app` 打包：

```text
OpenPaste/
├── Package.swift
├── README.md
├── CHANGELOG.md
├── docs/
│   └── DESIGN_PLAN.md           # 本设计需求文档
├── scripts/
│   └── build-app.sh             # 编译 release 并打包为 OpenPaste.app（含 Info.plist & ad-hoc 签名）
└── Sources/
    ├── OpenPasteCore/           # 核心引擎库（可独立测试）
    │   ├── Models.swift             # ClipItem、ClipKind、FileEntry、Pinboard 模型
    │   ├── BlobStorage.swift        # 大文本/RTF/HTML/原图/缩略图本地文件存储与清理
    │   ├── DatabaseManager.swift    # 原生 SQLite3 + FTS5 全文搜索 + 事务管理
    │   ├── ContentClassifier.swift  # 内容识别（颜色/链接/富文本/代码/图片/文件）
    │   ├── RichTextNormalizer.swift # 富文本智能规范化渲染与深浅色对比度修正
    │   ├── AppColorExtractor.swift  # 来源 App 图标获取 & 顶栏主色调提取（带缓存）
    │   ├── SettingsStore.swift      # 偏好设置（快捷键、保留上限、隐私黑名单、开机自启）
    │   ├── ClipboardMonitor.swift   # 剪贴板轮询、防自循环、隐私过滤、异步解析
    │   ├── HotKeyManager.swift      # Carbon RegisterEventHotKey 全局快捷键
    │   └── PasteEngine.swift        # 写回剪贴板 + 隐藏面板 + CGEvent 模拟 ⌘V + 权限检测
    ├── OpenPaste/               # macOS 应用与 UI 层
    │   ├── OpenPasteApp.swift       # 入口：LSUIElement 菜单栏应用、生命周期协调
    │   ├── AppState.swift           # 全局状态（历史列表、搜索词、分组筛选、选中项）
    │   ├── DrawerPanel.swift        # 自定义无焦点 NSPanel（全屏悬浮、底部滑入/滑出动画）
    │   ├── DrawerView.swift         # 毛玻璃抽屉主界面（顶部栏、搜索、分组、横向虚拟列表）
    │   ├── ClipCardView.swift       # Paste 风格卡片（App 色条、日期、类型预览、底栏元信息）
    │   ├── QuickPreviewPopover.swift # 空格键全文/大图/文件列表预览弹窗
    │   └── SettingsView.swift       # 菜单栏偏好设置窗口
    └── OpenPasteSelfTest/
        └── main.swift               # 零依赖核心逻辑自测套件（兼容纯 CommandLineTools）
```

### 依赖选型策略（核心体验自研 + 通用底层成熟库）

| 能力 | 选型方案 | 优势 |
| :--- | :--- | :--- |
| 全局快捷键与录制器 | `sindresorhus/KeyboardShortcuts` (`1.15.0`) | 自带 SwiftUI `Recorder` 控件、系统快捷键冲突拦截与键帽本地化，锁定 `1.15.0` 兼容纯 CommandLineTools 环境 |
| 跨键盘布局粘贴映射 | `Clipy/Sauce` (`2.5.2`) | 动态解析当前键盘布局对应的 `V` 键码，避免 Dvorak/特殊布局模拟 `⌘V` 失效 |
| 持久化与全文搜索 | `groue/GRDB.swift` (`7.12.1`) + SQLite FTS5 | `DatabasePool` WAL 并发读写、`Codable` 映射与 `DatabaseMigrator` 安全版本迁移 |
| 文件缩略图 | 原生 `QuickLookThumbnailing` | PDF、视频、图片、文档均可生成原生高清预览图 |
| 开机自启 | 原生 `ServiceManagement` (`SMAppService.mainApp`) | macOS 14+ 官方 API，十余行代码足够稳定 |
| 窗口与视觉 | 原生 `AppKit` (`NSPanel` / `NSVisualEffectView`) + `SwiftUI` | 完美支持全屏空间悬浮、不抢焦点、原生毛玻璃 |

> **收益**：在纯 CommandLineTools 环境下离线增量秒级编译，兼顾代码可维护性与轻量体积。

---

## 3. 核心技术难点与解决方案

### 难点 ①：底部弹出不抢焦点 + 全屏空间悬浮 + 无感粘贴
- **窗口机制**：
  - 应用启动后设为 `NSApp.setActivationPolicy(.accessory)`（无 Dock 图标、不切换顶部系统菜单栏）。
  - 底部面板继承 `NSPanel`，样式包含 `.nonactivatingPanel` 与 `.borderless`，设置：
    - `level = statusWindow + 1`（确保盖住 Dock 和全屏工具栏）
    - `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]`
    - 覆写 `canBecomeKey = true`、`canBecomeMain = false`
    - 使用 `FirstMouseHostingView`（`acceptsFirstMouse = true`）保证首击响应不丢失
  - **效果**：面板从当前活跃屏幕（多显示器跟随鼠标所在屏）底部平滑滑出，可直接打字搜索、方向键切换，但**不会激活 App、不会把全屏窗口切回桌面**。
- **自动粘贴时序**：
  1. 唤起面板前记录 `previousApp = NSWorkspace.shared.frontmostApplication`。
  2. 用户按 `Enter` / 双击 / `⌘1–9` 时：标记 `markInternalWrite()` → 将内容写回 `NSPasteboard.general` → 刷新该项时间戳并置顶列表 → 立即关闭面板。
  3. 延迟 ~50ms 后，使用独立私有 `CGEventSource(.privateState)` 发送一次 `⌘V`（避免 `⇧Enter` 时的物理 Shift 键串扰）。
  4. 检测 `AXIsProcessTrusted()`：未授权辅助功能时自动降级为「写回剪贴板并轻提示」，并在抽屉右上角提供一键跳转系统设置入口。

### 难点 ②：富文本（RTF / HTML）如何存储与展示？
- **双轨存储**：
  - 复制时同时抓取 `public.utf8-plain-text`（用于搜索、字数统计、纯文本粘贴）与原始 `public.rtf` / `public.html`（保存为独立 blob，保证粘贴回 Word / Notion / 微信 / 邮件时**保留原有排版**）。
- **卡片内预览（解决白底白字 / 字号爆炸 / 排版崩坏）**：
  - 将 RTF/HTML 解析为 `NSAttributedString`，进行**样式安全规范化**：
    - 保留粗体、斜体、下划线、删除线、等宽字体和可读的高亮色；
    - 钳制字号范围（`11pt ~ 14.5pt`），避免网页超大标题撑爆卡片；
    - 检测前景色与当前深/浅背景的对比度，过低时自动重置为系统主文字色；
    - 仅渲染前 ~420 字符用于卡片展示，超出省略，按空格键看完整预览。
- **双模式粘贴**：
  - `Enter` / 双击：**原样粘贴**（恢复完整 RTF/HTML + 纯文本）；
  - `⇧Enter` / `⇧ + 双击`：**纯文本粘贴**（仅写入 `plainText`，彻底清除格式）。

### 难点 ③：文件复制（单文件 & 多文件）怎么处理？
- **只存引用，绝不拷贝原文件本体**（防止复制几个 GB 视频撑爆磁盘）：
  - 遍历 `pasteboard.pasteboardItems` 提取所有 `.fileURL`，保存路径列表、文件名、UTI 类型与文件大小。
- **卡片视觉展示**：
  - 后台调用 `QLThumbnailGenerator` 为首个文件异步生成缩略图；生成失败则回退到 `NSWorkspace.shared.icon(forFile:)` 系统文件图标；
  - 多文件时展示主文件名 +「等共 N 个项目」与总大小。
- **粘贴与失效兜底**：
  - 粘贴前校验文件是否仍存在，重新写入 `NSURL` 数组至 `NSPasteboard`；
  - 若原文件已移动或删除，卡片温和提示「原文件不存在」，避免空粘贴或崩溃。

### 难点 ④：大文本 & 大图复制如何彻底防卡顿？
- **冷热数据分离（DB 元数据 + Blob 文件存储）**：
  - SQLite 主表只存轻量字段、`previewText`（截断至前 500 字）和 blob 相对路径；
  - 超过 32KB 的完整文本、所有 RTF/HTML 载荷、所有图片原图，异步落盘到 `~/Library/Application Support/OpenPaste/blobs/`；删除记录或自动清理时同步删除 blob 文件。
- **后台并发处理**：
  - 主线程仅做极轻量 `changeCount` 轮询（250ms 一次），解析、SHA-256 去重、ImageIO 低内存缩略图生成、落盘与入库全部在后台队列执行。
- **单条体积熔断**：
  - 默认保护上限：纯文本 10MB、图片 50MB。
- **UI 懒加载与分页**：
  - 横向列表采用 `LazyHStack` + `NSCache` 缩略图缓存 + 按页加载（每页 60 条），卡片只渲染截断后的 `previewText`。

### 难点 ⑤：隐私保护与去重
- 自动跳过携带 `org.nspasteboard.ConcealedType`、`TransientType`、`AutoGeneratedType` 等隐藏标记的剪贴板内容（兼容 1Password、Bitwarden、系统密码等）。
- 内置隐私 App 黑名单（钥匙串访问、1Password 等），支持在设置页自定义增删。
- 相同内容通过 SHA-256 哈希去重：重复复制或再次粘贴/复制靠后项时，均直接更新时间戳并顶置到最左侧。

---

## 4. Paste 风格 UI 与交互清单

1. **底部毛玻璃抽屉**：紧贴活跃屏幕底部全宽弹出（高度 `348pt`），原生 `NSVisualEffectView` 背景 + 底部平滑滑入/滑出动画；点击面板外或按 `Esc` 收起。
2. **顶部控制栏**：即时搜索框（FTS5 + 中文子串 + 来源应用名 + 文件名）+ 分类标签（`剪贴板历史` / `文本` / `富文本` / `图片` / `链接` / `文件`）+ 自定义 Pinboards + 辅助功能权限引导 + 设置入口。
3. **Paste 风格卡片（`256 × 236pt`）**：
   - 顶栏：来源 App 主色调渐变条 + 图标 + 类型与来源应用名 + 友好相对时间（悬停显示精确时间）；
   - 内容区：纯文本 / 规范化富文本 / 等宽代码 / 域名高亮链接 / 实色块颜色卡 / 缩略图图片 / QuickLook 文件卡；
   - 底栏：字符数/分辨率/大小 + 固定点标记 + 悬停删除按钮 + `⌘1`–`⌘9` 快捷键角标。
4. **键盘与鼠标高效交互**：
   - `⇧⌘V`：全局唤起 / 隐藏；直接打字自动聚焦搜索；
   - `←` / `→`：切换卡片并平滑居中滚动；
   - `Enter` / 双击：自动粘贴并置顶；`⇧Enter` / `⇧ + 双击`：纯文本粘贴；
   - `⌘1` ~ `⌘9`：极速粘贴前 9 项（`⇧⌘1`–`9` 纯文本速贴）；
   - `Space`：预览完整全文 / 高清大图 / 文件列表；
   - `⌫` / `⌘⌫`：删除选中卡片；`Esc`：关闭预览 → 清空搜索 → 收起抽屉。

---

## 5. 已确认决策记录

1. **仓库路径 & 应用名称**：`/Users/holmes/projects/OpenPaste`，应用名 `OpenPaste`，Bundle ID `com.openpaste.app`。
2. **默认唤起快捷键**：`⇧⌘V`（Shift + Command + V），支持在设置页切换。
3. **开发进度**：阶段 1~4 已全部完成并发布 `v1.0.0`，后续问题追踪见 [CHANGELOG.md](../CHANGELOG.md)。
