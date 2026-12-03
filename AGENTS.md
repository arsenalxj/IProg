# IProg

macOS 14+ 菜单栏工具，检测当前进程访问 IP111 三个测试目标时的出口 IP。实现约定见 [首版方案](plans/PLAN_INIT.md)，面板设计参照 [交互原型](prototype/v3-instrument.html)。

工程使用 Xcode 和系统框架。在项目根目录运行 `xcodebuild -project IProg.xcodeproj -scheme IProg -destination 'platform=macOS' -derivedDataPath .build test` 构建并运行测试。菜单栏交互测试需要已登录的 macOS 图形会话。
