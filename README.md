# BarNest · 小栏

自用的原生 macOS 菜单栏管理工具。使用 Swift、AppKit 和 SwiftUI，支持 Apple Silicon 与 Intel。

开发目标：普通折叠、聚合浮窗、临时显示与延迟归位、三组图标布局、拖动排序、菜单栏间距、自定义入口图标、全局快捷键和开机启动。

## 开发

需要 macOS 14 或以上，以及 Xcode Command Line Tools：

```sh
./scripts/build.sh
open build/BarNest.app
```

代码仅在本地运行，不含分析统计和网络服务。图标移动需要辅助功能权限，实际菜单栏图像需要屏幕录制权限；权限由应用设置页按需申请。

项目正在实现，详细功能状态和验证说明将随代码一并更新。系统菜单栏接口在不同 macOS 版本上有差异，编译通过不代表已完成跨系统兼容性验证。

## 许可

GPL-3.0。事件投递及离屏截图技术参考 Ice；详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
