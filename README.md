# OpenPaste

纯本地、零订阅的 macOS 原生 Swift 剪贴板历史工具，复刻 Paste 的底部横向毛玻璃卡片抽屉与极速工作流（底层采用 `GRDB.swift` + `KeyboardShortcuts` + `Sauce` 成熟生态库）。

## 核心特性

- **Paste 风格底部抽屉**：原生 `NSVisualEffectView` 毛玻璃、无焦点 `NSPanel`（支持覆盖全屏空间不切桌面）、来源应用主色顶栏与图标、友好相对时间与悬停精确日期。
- **全类型识别与展示**：纯文本、富文本（保留原格式粘贴，卡片内智能规范化字号与深浅色对比度）、代码、链接（域名徽章）、颜色（`#HEX`/`rgb()` 色块卡片）、图片（ImageIO 高效缩略图）、单/多文件（仅存引用 + QuickLook 缩略图 + 失效提醒）。
- **大文本与大图防卡顿**：SQLite WAL + FTS5 全文搜索；超过 32KB 的大文本、RTF/HTML 和原图自动外置到 `~/Library/Application Support/OpenPaste/blobs/`，卡片列表懒加载仅渲染截断预览。
- **高效键盘流**：
  - `⇧⌘V`：全局唤起 / 收起（设置页可改）
  - 直接打字：自动聚焦搜索框即时过滤（支持中英文、来源应用名、文件名）
  - `←` / `→`：切换卡片
  - `Enter` / 双击：自动粘贴到原窗口；`⇧Enter`：纯文本粘贴
  - `⌘1` ~ `⌘9`：极速粘贴前 9 项（`⇧⌘1`~`9` 纯文本速贴）
  - `Space`：预览完整全文 / 高清大图 / 文件列表
  - `⌫`（或 `⌘⌫`）：快速删除选中项
  - `Esc`：关闭预览 → 清空搜索 → 收起抽屉
- **Pinboards 固定分组**：自定义彩色分组，固定项不受历史保留上限自动清理影响。
- **隐私保护**：自动忽略密码管理器及 `org.nspasteboard.ConcealedType` / `TransientType` 敏感内容。

## 编译与打包

```bash
# 运行核心逻辑测试
swift run OpenPasteSelfTest

# 编译并打包成标准 OpenPaste.app（输出在 dist/OpenPaste.app）
chmod +x scripts/build-app.sh
./scripts/build-app.sh

# 启动应用
open dist/OpenPaste.app
```

> 首次使用「回车自动粘贴」时，请在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选 `OpenPaste`。未授权时将自动降级为「写回剪贴板，手动 ⌘V」。

## 文档与问题追踪

- 需求与架构设计文档：[docs/DESIGN_PLAN.md](./docs/DESIGN_PLAN.md)
- 更新日志与问题修复追踪：[CHANGELOG.md](./CHANGELOG.md)

## 文档与问题追踪

- 需求与架构设计文档：[docs/DESIGN_PLAN.md](./docs/DESIGN_PLAN.md)
- 更新日志与问题修复追踪：[CHANGELOG.md](./CHANGELOG.md)
