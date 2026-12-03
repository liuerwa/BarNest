# BarNest · 小栏

自用的原生 macOS 菜单栏管理工具，使用 Swift、AppKit 和 SwiftUI。可以在原菜单栏展开折叠图标，也可以把它们收进刘海下方的聚合浮窗。

## 安装与更新

登录有仓库访问权限的 GitHub 账号，在 [Releases](https://github.com/liuerwa/BarNest/releases/latest) 下载 `BarNest.dmg`。退出已运行的小栏，双击 DMG，将 `BarNest.app` 拖到同一窗口中的「Applications（应用程序）」文件夹，再从访达的「应用程序」打开小栏。支持 macOS 14 或更高版本。此个人发行版使用临时签名，未经 Apple 公证，替换开发版或升级后可能需要重新授权辅助功能和屏幕录制。

应用启动时及运行期间每 24 小时检查一次新版本。「关于小栏 → 软件更新」也可手动检查。应用内更新需要本机已安装 GitHub CLI 并通过 `gh auth login` 登录有仓库权限的账号。点「安装新版本并重新打开」后，应用会下载 ZIP、验证 Ed25519 发布签名并替换当前程序。安装路径和用户偏好会保留。

## 发布新版本

在 `Resources/Info.plist` 递增 `CFBundleShortVersionString`（三段式版本号）和 `CFBundleVersion`。运行 `./scripts/package-release.sh` 生成拖放安装用的 DMG、应用内更新用的 ZIP 及其签名、SHA256SUMS。提交并推送对应的源代码，创建与版本匹配的 `vX.Y.Z` GitHub Release，在同一个正式 Release 中上传这四个附件。应用从 GitHub 的 latest 正式版本检查更新。

发布签名私钥保存在发布机的 `~/Library/Application Support/BarNestRelease/ed25519.key`，请单独备份并保密。仓库中仅包含公钥。迁移发布机时使用原私钥，以便已安装的客户端继续验证更新。

## 本机试用

使用 macOS 14 或以上及 Xcode Command Line Tools，在仓库目录运行：

```sh
./scripts/build.sh debug
open build/BarNest.app --args --show-settings
```

仅重新打开已编译的开发版时，运行第二行即可。右键菜单栏的小栏图标可以随时打开设置。

1. 在「权限与启动」检查辅助功能与屏幕录制权限。前者用于移动图标和打开菜单，后者用于读取真实菜单栏图标。授权后点击「重新检查权限」，如系统提示则退出并重新打开小栏。
2. 在「常规」选择「聚合浮窗」，点击窗口右下角的「启用收纳」。
3. 在「菜单栏布局」找一个有菜单的第三方应用，用右侧分组选项将它移到「收纳图标」。按 **⌃⌥B** 打开浮窗，点击该应用，确认它的原生菜单出现在菜单栏。
4. 关闭菜单后，图标应在归位延迟到期后回到收纳区。默认延迟为 15 秒，可在「常规」调整。把图标改为「始终隐藏」后，浮窗也会隐藏它。

布局页支持拖动排序、跨组移动和恢复全部显示。右键入口选择「暂停收纳」可临时显示所有图标并保留布局。「外观」可更换入口图标（含透明入口）、调整浮窗样式和系统图标间距。间距改动在重新登录或重启后生效，可以恢复首次改动前的值。

## 验证

运行 `./scripts/test.sh` 可检查图标分组、排序和偏好恢复。要验证实际的 macOS 菜单交互，先退出小栏及其他菜单栏管理器，在一个终端运行 `./scripts/fixture.sh`，然后在另一个终端运行 `./scripts/integration.sh`。测试使用独立偏好和专用菜单栏图标，需要辅助功能和屏幕录制权限。测试结束后在第一个终端按 Ctrl-C 退出测试图标。

端到端测试已在 Apple Silicon、macOS 26.6.2 双屏环境运行。其他系统版本、Intel 和各第三方应用的菜单行为仍需实机验证。

## 许可

GPL-3.0。事件投递及离屏截图技术参考 Ice，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
