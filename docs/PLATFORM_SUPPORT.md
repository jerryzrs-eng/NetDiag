# 平台能力

| 能力 | Windows 11 x64 | iOS / iPadOS | 其他平台 |
| --- | --- | --- | --- |
| Dart 统计、诊断、模拟 | 可用 | 计划复用 | Linux CI 覆盖共享逻辑 |
| DNS、TCP、TLS、HTTP | 可用 | 计划以 Network.framework 和 URLSessionTaskMetrics 补充 | 未验收 |
| ICMP、默认网关、接口、DNS 配置 | 原生 API，按权限降级 | 需验证 ICMP 可行性和系统访问边界 | 未适配 |
| 系统代理 | 仅当前用户 WinHTTP 配置类型 | 未实现 | 未实现 |
| 网络切换、流量 | 低频轮询、默认接口字节差 | 计划前台状态监控 | 未实现 |
| SQLite、历史、报告 | 本机使用 | 需适配应用沙盒 | 测试中使用内存库 |
| 托盘、后台监控 | 有 Explorer 桌面时可用 | 普通应用以系统允许的前台和有限后台能力为限 | 未实现 |
| Wi-Fi 信号、路由追踪、带宽 | 暂未实现 | 待权限及平台评估 | 未实现 |

当前只有 Windows runner。缺失原生 DLL 时基础应用层连接与离线分析仍可工作。Linux CI 不是 Linux 桌面应用验收。Apple 原生开发需在 macOS/Xcode 环境验证，移动端无常驻承诺。
