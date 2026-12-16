<p align="center">
  <img src="assets/icon-1024.png" width="120" alt="FileGent 图标">
</p>

<h1 align="center">FileGent</h1>

<p align="center">macOS 原生文件管理器：多窗格、标签页、Ctrl 框选、压缩包浏览与内置播放器。</p>

<p>
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey">
  <img alt="version" src="https://img.shields.io/badge/version-1.0.13-blue">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-brightgreen">
</p>

> Swift + AppKit，原生 arm64，不依赖 Electron；除你主动连接的 WebDAV / SFTP 外不联网。

---

## 为什么是 FileGent

Finder 一次只能认真看一个目录。想把「源目录」和「目标目录」并排、把常用文件夹固定在手边、在同一个窗口里完成挑选 / 对比 / 复制 / 移动，往往要开好几个窗口来回切。

FileGent 把这件事收进一个窗口：左右窗格并排、每个窗格独立标签页、列表 / 图标 / 分栏三种视图，右侧检查器补上文件概览与中转站。它不接管系统文件关联，也不改 Finder 的设置，只提供一个更顺手的并行工作台。

## 界面

![FileGent 主界面](assets/screenshots/main-1.0.10.png)

> 实机截图：左侧多窗格与标签页，中间文件列表，右侧检查器与文件中转站。

## 功能

**丝滑与动效**
- 列目录改为后台扫描 + 过期结果丢弃，切换大目录不再卡住主线程
- 图标与 Quick Look 缩略图统一缓存；列表 / 图标视图滚动 120Hz 逐帧跟手，触控板 1:1 精确滚动，越过边界带橡皮筋回弹
- 目录前进 / 后退、标签切换、视图切换与窗格激活带方向感的原生过渡；所有窗口出场淡入；尊重「减弱动态效果」

**窗格与标签**
- 单窗格、双窗格、三窗格（三列）、四窗格（2×2 井字），`⌃1` / `⌃2` / `⌃3` / `⌃4` 一键切换
- 每个窗格独立标签栏，支持新建 / 切换 / 关闭、拖拽换位；主窗口重启后恢复各窗格标签
- 每个窗格可单独选强调色；窗口顶部动作条可切外观、窗格数、配色、隐藏文件、侧栏与检查器

**浏览与选择**
- 列表 / 图标 / 分栏三种视图；列表列头可点名称 / 大小 / 创建日期 / 修改日期排序
- 在列表 / 图标视图按住 `Ctrl` 直接拖矩形框选，不必先切「框选模式」；拖到上下边缘自动滚动，框碰过的行只增不减，一次可以拖完整段
- `Shift` / `Command` 起框做并集；`Esc` 取消；`Ctrl` + 单击不拖仍保留右键菜单
- 路径面包屑每一段可点直达；`⌘L` 输入路径；支持递归搜索与名称过滤

**文件操作**
- 复制 / 移动 / 删除 / 撤销 / 冲突处理；跨窗格拖拽复制，按 `⌥` 拖拽移动
- 批量 / 规则改名，支持日期、EXIF、序号等占位符；新建文件夹、新建空文件
- 星标 / 置顶 / 锁定防误删；废纸篓清空与还原
- 文件夹大小后台统计；锁定状态、标记与文件类型角标直接显示在行内

**压缩包与播放器**
- 双击 `.zip` / `.tar` / `.tar.gz` 等归档进入只读浏览窗口，可进子目录；支持「解压全部…」
- 内置播放器与选集，远程视频也可直接播放；播放器倍速 / 窗口尺寸可调

**网盘与远程**
- 115 网盘走官方 WebDAV；百度 / 夸克走本机 OpenList 的 WebDAV 桥
- SFTP / WebDAV 书签与 Keychain 保存；远程上传 / 下载、暂停 / 续传 / 限速
- 不内置任何网盘开发者凭据，不抓网页 Cookie，账号与文件列表不经过开发者服务器

**外观**
- 纯黑（默认）、炫彩、白色薄纱玻璃、浅色四套外观，侧栏 / 检查器 / 列表文字统一
- 侧栏「收藏 / 常用 / 位置 / 网络与云盘」分组可折叠；窗口中转站用于跨目录暂存文件
- 顶部动作条一键恢复所有窗口原尺寸；「在新窗口中打开」沿用当前窗格排布并向右下错开

## 快捷键

| 操作 | 快捷键 |
|---|---|
| 新建标签页 | `⌘T` |
| 关闭标签页 | `⌘⇧W` |
| 新建文件夹 | `⇧⌘N` |
| 新建空文件 | `⌥⌘N` |
| 批量 / 规则改名 | `⌥⌘R` |
| 在 Finder 中显示 | `⇧⌘R` |
| 快速预览 | `空格` |
| 连接服务器 | `⌘K` |
| 前往文件夹（地址栏） | `⌘L` |
| 刷新 | `⌘R` |
| 单 / 双 / 三 / 四窗格 | `⌃1` / `⌃2` / `⌃3` / `⌃4` |
| 切换外观 | `⌥⌘A` |
| 显示 / 隐藏文件 | `⇧⌘.` |
| 应用程序列表 | `⇧⌘A` |
| 框选 | 按住 `Ctrl` 拖矩形；或点底栏「框选」进入一次性模式，`Esc` 取消 |

## 下载

到 [Releases](https://github.com/baikaylyn/filegent/releases/latest) 下载 `FileGent-1.0.13.dmg`，打开后把 `FileGent.app` 拖进「应用程序」。

首次打开可能被 Gatekeeper 拦一下：右键 App →「打开」，或到「系统设置 → 隐私与安全性」里点「仍要打开」。

## 构建与安装

需要 macOS 14+、Xcode Command Line Tools（`swiftc`）。仓库自带 `.toolchain-shim`，用于本机 Swift 工具链的模块映射。

```bash
./build.sh          # 编译到 build/FileGent.app
./install.sh        # 安装到 /Applications
./make-dmg.sh       # 生成 build/FileGent-<version>.dmg
```

- 当前版本 **1.0.13（build 25）**
- 签名：ad-hoc（`codesign -s -`），未做 Apple 公证
- 构建产物 `build/`、`FileGent.app`、`*.dmg` 已在 `.gitignore` 中排除

## 目录

```
src/                Swift / AppKit 源码（控制器、视图、文件操作、远程客户端）
assets/             App 图标、图标源文件与截图
build/              编译产物与 DMG（不入库）
.toolchain-shim/    本机 Swift 工具链模块映射
Info.plist          Bundle 信息与版本号
build.sh            编译脚本
install.sh          安装到 /Applications
make-dmg.sh         打 DMG
```

## 已知限制

- 未做 Apple 公证，首次打开会被 Gatekeeper 拦截一次；介意可自行 `codesign` 后重装。
- 首次主动进入桌面 / 文稿 / 下载 / 音乐 / 图片等系统保护目录时，macOS 会按 TCC 规则请求授权；FileGent 启动不先扫家目录，受保护目录只显示占位行、大小显示为「—」，避免启动即弹授权框。
- 侧栏显示外接磁盘时，首次启动 / 首次插拔磁盘可能请求「可移除卷」授权，用于读取磁盘容量；拒绝后不影响浏览本机目录。
- 115 的 WebDAV 账号需在 115 网页版「设置 → 账号安全 → WebDAV 服务」单独开启；百度 / 夸克需先在本机运行 [OpenList](https://github.com/OpenListTeam/OpenList) 并开启 WebDAV。
- 不内置百度 / 夸克 AppKey、SecretKey 或 Cookie，不提供跨盘搬运。

## 许可

[MIT](LICENSE)。可以自由使用、修改、分发，包括商用；保留版权声明即可。

## 反馈

- Bug / 建议：GitHub Issues
- 作者：[@baikaylyn](https://github.com/baikaylyn)
