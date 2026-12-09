# OpenPaste 更新与问题追踪日志

用于持续记录已实现功能、已修复问题（含根因与改动文件）以及后续待优化项。

---

## 2026-12-09

### Feat & Fix #5 — 搜索框 `⌘A` 等编辑快捷键修复 + 定制 Holmes macOS 应用图标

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

### Feat — 初始版本发布 v1.0.0 (`42832b9`)

- **核心能力**：
  - 纯原生 Swift + SwiftUI + AppKit，零第三方依赖，打包产物 `dist/OpenPaste.app`（约 1.9 MB）。
  - 无焦点全屏悬浮底部毛玻璃抽屉（`NonActivatingDrawerPanel`）+ Carbon 全局快捷键 `⇧⌘V` + `CGEvent` 私有事件源自动粘贴。
  - SQLite WAL + FTS5 混合中英文搜索，>32KB 大文本 / RTF / HTML / 原图自动冷热分离外置至 `BlobStorage`，`ImageIO` 高效缩略图。
  - 支持纯文本、富文本（双轨存储 + 深浅色对比度/字号规范化预览）、代码、链接、颜色卡片、图片、单/多文件（QuickLook 缩略图 + 失效提示）。
  - 支持来源 App 主色顶栏、相对/精确日期显示、Pinboards 固定分组、空格键全文/大图预览、隐私 App 与敏感标记自动过滤、菜单栏偏好设置。

---

## 待跟进 / 后续迭代清单

- [x] 设置页自定义快捷键录制器（已通过 `KeyboardShortcuts.Recorder` 实现）
- [ ] 外接鼠标滚轮垂直滚动自动转为横向卡片滚动（可选体验增强）
- [ ] 支持拖拽卡片内容直接拖放到其他应用窗口
- [x] 打包自定义应用图标（`AppIcon.icns`，含 Holmes 定制设计）
