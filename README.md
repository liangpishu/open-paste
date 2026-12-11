# OpenPaste

一款纯本地、零订阅、轻量原生的 macOS 卡片式剪贴板历史工具，基于 Swift + SwiftUI + AppKit 构建，提供底部全宽毛玻璃横向抽屉与极速键盘工作流。

## 核心特性

- **底部毛玻璃卡片抽屉**：原生 `NSVisualEffectView` 毛玻璃、无焦点 `NSPanel`（支持在全屏应用上方平滑滑出不切桌面）、来源应用主色调顶栏与图标、相对/精确日期显示。
- **全类型识别与展示**：纯文本、富文本（双轨存储保留原格式粘贴，卡片预览自动规范化字号与深浅色对比度）、代码、链接（结合苹果原生 `LinkPresentation` 与轻量 `<head>` OpenGraph 解析，自动展示网页标题、`og:description` 摘要、Favicon 站点图标与右置 `56×56` `og:image` 封面缩略图，支持全文检索、浏览器打开与右键刷新）、颜色（`#HEX`/`rgb()` 实色块卡片）、图片（`ImageIO` 高效缩略图，粘贴还原无损原图）、单/多文件（仅存引用路径 + QuickLook 缩略图 + 失效提醒）。
- **一键收藏 & 备注标题**：卡片支持一键星标收藏到「常用收藏」分组（首次自动创建、永久保留），支持为任意卡片（如测试账号、常用链接）添加自定义备注标题并在搜索框直接检索；新建分组支持预设色点与内嵌 HSB 自定义取色器。
- **操作音效反馈**：任意应用 `⌘C` 复制、`⌘V` / `⌥⇧⌘V` 粘贴以及抽屉自动粘贴均提供清脆短促的音效确认；内置 4 套风格（默认苹果经典气泡、苹果起落双音、系统清脆短响、极简木琴轻击），支持音量调节、试听与一键开关。
- **大文本与大图防卡顿**：基于 `GRDB.swift`（SQLite WAL + FTS5 混合中英文搜索），超过 32 KB 的大文本、RTF/HTML 和原图自动冷热分离外置至 `~/Library/Application Support/OpenPaste/blobs/`，列表懒加载仅渲染截断预览与缩略图。
- **高效键盘与滚轮流**：
  - `⇧⌘V`：全局唤起 / 收起（设置页支持直接点击录制任意组合键）
  - 直接打字：自动聚焦搜索框即时过滤（支持中英文、来源应用名、文件名，支持 `⌘A/C/V/X/Z`）
  - 鼠标滚轮 / 触控板：支持 120Hz 顺滑惯性横向滚动，重新唤起自动回到首条，支持点击 **「第一条」** 或 `⌘←` / `Home` 一键返回最新条目
  - `←` / `→`：切换卡片
  - `Enter` / 双击：自动粘贴到原窗口并置顶；`⇧Enter` / `⇧ + 双击`：纯文本粘贴
  - `⌘1` ~ `⌘9`：极速粘贴前 9 项（`⇧⌘1`~`9` 纯文本速贴）
  - `Space`：快速预览完整全文 / 高清大图 / 文件列表
  - `⌫`（或 `⌘⌫`）：快速删除选中项
  - `Esc`：关闭预览 → 清空搜索 → 收起抽屉
- **Pinboards 固定分组与自动清理**：自定义彩色分组永久保留，普通未固定历史支持按保留时长（默认 **14 天 / 2 周**，可在偏好设置调整或设为永久）及最大条数自动清理并回收磁盘缓存。
- **隐私与联网说明**：所有剪贴板历史仅存储在本机 SQLite + `blobs/`，无云同步、不上传任何数据到第三方服务器；自动忽略密码管理器及 `org.nspasteboard.ConcealedType` / `TransientType` 敏感内容。开启「自动获取链接网页标题与站点图标」时，会由本机直接访问复制的公网 `http/https` 页面提取元数据（自动跳过 `localhost` / 内网 IP / `.local` / 带凭据或一次性 token 的链接），如需完全零联网可在偏好设置中一键关闭。收录超限或失败时通过无焦点悬浮 HUD 轻提示。

## 直接下载安装（推荐）

前往 [GitHub Releases](https://github.com/liangpishu/open-paste/releases/latest) 直接下载通用版 `.dmg`（同时支持 Apple Silicon 与 Intel Mac），双击打开后将 **OpenPaste.app** 拖入 **Applications** 文件夹即可。

> **首次打开说明**：云端 Release 为免费开源 Ad-hoc 签名包（未做 Apple 公证），首次从浏览器下载打开若提示「无法验证开发者 / 已损坏」，执行一行命令放行即可：
> ```bash
> xattr -cr /Applications/OpenPaste.app
> ```

## 从源码构建与打包 DMG

- **系统要求**：macOS 14.0+（仅需 Apple Command Line Tools 即可编译，无需完整 Xcode）

```bash
# 运行核心逻辑自测
swift run OpenPasteSelfTest

# 编译并打包成标准 OpenPaste.app（输出在 dist/OpenPaste.app）
chmod +x scripts/build-app.sh scripts/build-dmg.sh
./scripts/build-app.sh

# 打包通用架构（Apple Silicon + Intel）安装包 .dmg
./scripts/build-dmg.sh

# 启动应用
open dist/OpenPaste.app

# 安装到「应用程序」目录
cp -R dist/OpenPaste.app /Applications/
```

### 权限与签名说明

1. **自动粘贴权限**：首次使用回车/双击自动粘贴时，请在 **系统设置 → 隐私与安全性 → 辅助功能（设备控制和数据访问）** 中勾选 `OpenPaste`。未授权时将自动降级为「写回剪贴板，手动 `⌘V`」。
2. **避免本地重编后权限失效**：可在「钥匙串访问 → 证书助理 → 创建证书」创建一个名为 `OpenPaste Dev` 的自签名「代码签名」证书并设为始终信任，`scripts/build-app.sh` 会自动使用它签名。
3. **在其他 Mac 上打开自签名包**：如因下载隔离标记提示无法验证开发者，可运行 `xattr -cr /Applications/OpenPaste.app` 放行。

## 文档与问题追踪

- 需求与架构设计文档：[docs/DESIGN_PLAN.md](./docs/DESIGN_PLAN.md)
- 更新日志与问题修复追踪：[CHANGELOG.md](./CHANGELOG.md)

## 致谢（MIT 开源依赖）

- [GRDB.swift](https://github.com/groue/GRDB.swift) — SQLite 并发读写、迁移与 FTS5 支持
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) — macOS 全局快捷键注册与原生录制控件
- [Sauce](https://github.com/Clipy/Sauce) — 跨键盘布局虚拟键码映射

## License

[MIT](./LICENSE)
