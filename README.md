# IProg

macOS 14+ 原生菜单栏工具，用于查看当前进程在系统代理或 TUN 规则下访问 [IP111](https://ip111.cn/) 三个测试目标时的实际公网出口 IP 与归属地。

## 主要特性

- **三栏独立检测**：并发查询「从国内测试」「从国外测试」「从谷歌测试」，支持 IPv4 与完整 IPv6；任意一栏返回后立即更新，点击已成功行可直接复制纯 IP。
- **事件驱动、零后台轮询**：仅在应用启动、Mac 唤醒、系统网络路径或系统代理配置变更（300ms 合并防抖）、展开面板以及点击「刷新」时发起检测，静置期间不产生后台请求。
- **安全与资源约束**：启用 App Sandbox（仅声明 `Outgoing Connections (Client)`），首页与子页请求及重定向全程校验 `https`，单请求限制 `10s` 超时与 `256KB` 流式响应上限。
- **原生轻量体验**：`LSUIElement` 常驻顶部菜单栏（无 Dock 图标），单色模板菜单栏图标自动适配深浅色模式，支持系统「减少动态效果」与「登录时启动」（`SMAppService`）。

## 环境要求

- macOS 14.0+
- Xcode 16+（仅依赖 macOS 系统框架，无第三方依赖）

## 构建与测试

在仓库根目录执行：

```bash
# 构建并运行单元测试（菜单栏交互测试需要已登录的 macOS 图形会话）
xcodebuild -project IProg.xcodeproj -scheme IProg -destination 'platform=macOS' -derivedDataPath .build test

# 构建 Release 应用
xcodebuild -project IProg.xcodeproj -scheme IProg -configuration Release -destination 'platform=macOS' -derivedDataPath .build build

# 安装到应用程序目录
ditto .build/Build/Products/Release/IProg.app /Applications/IProg.app
```

## 目录结构

- `IProg/`：应用源码（菜单栏入口、SwiftUI 面板、探测解析、状态机与系统事件监听）及 `Assets.xcassets` 图标资源
- `IProgTests/`：探测解析、刷新状态机、系统代理监听与菜单栏交互单元测试
- `plans/PLAN_INIT.md`：首版实现方案与验收约定
- `prototype/v3-instrument.html`：面板交互与视觉原型
