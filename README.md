# NetDiag

Windows 11 网络质量监控与故障诊断工具。v0.1.0 是供验证的开发版本，尚未发布稳定版。

当视频突然停住或网页久久没有响应时，点击 **刚才卡了一下**。NetDiag 会保存标记时的判断、触发一轮已启用目标的补测，并在历史记录中对比标记前后各 3 分钟的样本。刚启动或恢复监控时可能没有足够的前置数据。暂停时只记录标记。

## Windows 快速启动

1. 从通过 CI 的开发 PR 下载 Windows x64 构建产物，完整解压到可写目录。保留 exe、所有 DLL 和 data 目录的相对位置。
2. 打开 `netdiag.exe`。默认进行低频真实探测，会向配置内的地址发出请求。若只想运行离线模拟，请使用下方 CLI。
3. 在 **检测目标** 中调整启用项、地址族、协议、间隔、超时和分组。建议先保留网关、至少两个公网目标、一项 DNS 和一项 HTTPS。旁路由项需要先填写单个地址。
4. 在 **实时监控** 切换协议和时间窗口，点击图例隐藏目标，悬停读取实际时间和耗时，拖选区间放大。进入 **深度诊断** 查看分阶段耗时、证据与反例。
5. 在 **历史记录** 查看事件。标记后等待数分钟再刷新可看到后续样本。JSON 报告默认脱敏，保存到本地 reports 目录。

**关闭窗口后默认留在系统托盘。** 可在设置取消该行为。暂停会停止周期调度并取消进行中的探测，暂停状态在重启后保留。明确点击单次检测仍会执行。左下角电源按钮或托盘菜单的“退出”会结束进程。不开启自启动。

## 从源码运行

需要 Flutter 3.50.3、Dart 3.14、Visual Studio 2022 C++ 桌面生成工具、CMake、Windows SDK 和 Git。使用 PowerShell 在项目根目录执行。

```powershell
flutter doctor -v
flutter pub get --enforce-lockfile
flutter run -d windows
flutter build windows --release
.\build\windows\x64\runner\Release\netdiag.exe
```

## 测试与 CLI

```powershell
dart format --output=none --set-exit-if-changed lib bin test
flutter analyze --no-pub
flutter test --no-pub
dart run bin/netdiag.dart
```

CLI 默认仅运行离线模拟。下列命令需要已经构建 Windows 应用，会对默认启用的真实目标各探测一次，打印脱敏 JSON，不读写桌面端数据库。

```powershell
$dllDir = (Resolve-Path build/windows/x64/runner/Release).Path
dart run "-DNETDIAG_NATIVE_DIR=$dllDir" bin/netdiag.dart --live
```

## 当前边界

- 可达评分按主机等权计算。单次超时、HTTP 403 或只有一个网站异常都不足以推断全网中断。
- 使用操作系统路由和直接套接字，不能确定透明代理或 TUN 路径。不会自动应用浏览器 PAC、修改系统代理或切换节点。
- 模拟实验室只生成内存样本，已开启的真实后台监控仍独立运行。可先暂停真实监控。
- 原始记录默认保留 7 天。数据库路径为 `%LOCALAPPDATA%\NetDiag\netdiag.db`。本地库未加密，清除历史不会删除已导出的文件。
- 暂无安装器、开机启动、完整自动故障生命周期、Wi-Fi 详情、主动带宽测试和移动端可执行文件。

## 工程文档

[架构](docs/ARCHITECTURE.md) · [探测规范](docs/PROBE_SPEC.md) · [传输细节](docs/TRANSPORT.md) · [统计口径](docs/STATISTICS.md) · [诊断规则](docs/DIAGNOSTICS.md) · [平台支持](docs/PLATFORM_SUPPORT.md) · [测试与验收](docs/TESTING.md) · [性能](docs/PERFORMANCE.md) · [隐私](docs/PRIVACY.md) · [路线图](docs/ROADMAP.md) · [变更记录](CHANGELOG.md) · [贡献规范](CONTRIBUTING.md) · [Agent 协作](AGENTS.md)
