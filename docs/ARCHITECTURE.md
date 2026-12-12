# 架构及决策

## 数据流

```text
Windows runner + 托盘 ── MethodChannel ── Tray ──┐
Flutter 界面 ───────────────────────────────── Monitor
                                                 ├─ ProbeScheduler → LiveProbe → WindowsNetwork / TransportProbe
                                                 ├─ History → SQLite
                                                 └─ Stats → diagnose → 本机 JSON 报告
虚拟时钟 + SimulationProbe ── 独立样本 ── 同一组统计与规则
```

| 路径 | 职责与边界 |
| --- | --- |
| lib/core | Target、Sample、Probe、NetworkPlatform、CancelToken 及扩展契约 |
| native、lib/platforms | 原生动态库、内存释放、隔离执行与能力降级。Windows runner 另负责托盘 |
| lib/probes | 系统解析、DNS 线协议、TCP、TLS、HTTP 的真实测量与错误分类 |
| lib/scheduler | 并发上限、去重、超时兜底、取消和有限重试 |
| lib/statistics、lib/diagnostics | 输入样本，输出统计、可解释的证据和建议。无 UI 或 Win32 依赖 |
| lib/monitoring | 生命周期、目标、内存窗口、网络切换、操作意图和标记 |
| lib/storage、lib/reporting | 本机持久化、迁移、保留策略、报告字段白名单 |
| lib/simulation | 虚拟时钟、固定种子、故障参数，独立模拟探测器 |
| lib/ui | 概览、实时、深度、回放、配置及模拟视图。只通过控制器取数和发起操作 |
| test、tool、bin | 离线回归，Windows 集成及性能脚本，命令行调试 |

## 关键决策

1. Flutter 使用 SDK 配套的 material_ui，中文和系统主题优先。平台组装放在 main，UI 不持有网络套接字。监控控制器使用 ChangeNotifier，诊断和协议仍能从命令行执行。
2. IP Helper 和 WinHTTP 走 C ABI。相较解析命令行文本，结构化返回值能保留错误与未知值，语言环境不会影响解析。阻塞式回显在后台 isolate 执行，调用结束释放响应与 DLL 引用。托盘单独使用 Flutter 窗口消息循环。
3. HTTPS 每次以独立连接发 HEAD，以便计时且减少下载。与浏览器长连接、HTTP/2 和显式代理路径有差异。系统解析和 TLS 会话是否复用均无法确认。只观察，不替用户改变网络条件。
4. 单机 SQLite 使用 Win11 提供的 winsqlite3，Dart 包锁定兼容的 2.9 系列。避免依赖额外数据库服务。以事务写入样本与小时计数，WAL 支持异常退出后的恢复。v1 建 samples、events、settings，v2 新增 hourly、environment、findings。旧记录没有环境编号时使用空值，不伪造旧小时聚合。
5. 切换默认网关或接口时取消旧任务并开始独立观察段。新进程也开启新段，因此跨重启的短期对照偏保守。无法识别同一网关背后的分流变化。路径未知与环境编号分开存储。
6. 内存最多保留一小时、3600 条记录。事件详情和导出使用数据库时间范围查询，窗口内上限 3000 条，历史单小时页最多 10000 条，事件列表显示最近 100 条。高频配置可能提前截断窗口。按启动和每小时清理过期记录。暂用前台同步 SQLite 短事务，长查询和大库清理的 UI 响应需继续验证。
7. 数据库不可用、版本超前或配置无法加载时，回退到暂停的临时内存库并提示风险。手动恢复才使用默认目标。若运行中写入失败，保留实时显示并告警。

## 扩展

新探测器实现 Probe，可替换构造参数中的真实探测器。新增平台实现 NetworkPlatform 并提供相应 UI 生命周期适配器。AdvancedProbe 仅为主动测试、路由追踪与代理比较预留，尚未注册实现。离线引擎直接接受序列，无需调用原生层或网络服务。
