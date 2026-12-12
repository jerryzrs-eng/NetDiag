# 探测契约

`Probe.run(Target, CancelToken)` 返回 `Future<Sample>`。时间戳为 UTC 开始时间。Duration 和 Stopwatch 测耗时，Win32 回显采用系统报告的整数 RTT。界面转换到本地时间。成功值单位为毫秒，失败留空。阶段允许部分成功，只有完成测量的字段进入 stages。超时与拒绝连接不同，未授权响应也不归为 ICMP 丢包。

| 项目 | 策略 |
| --- | --- |
| 原生快照 | 启动时及监控中每 15 秒轮询，默认接口累计字节差除以单调时间差。切换后首次读数或计数器回退显示未知 |
| ICMP | 默认网关、两个公网候选各 5 秒一次，2 秒超时。IPv4 优先，在有效默认路由中使用接口与路由成本之和。无可探测下一跳则不可用 |
| DNS | 每 30 秒进行系统查询。可分别选择 A、AAAA、指定 UDP 或 TCP 服务器 |
| HTTPS | 两个候选各 180 秒一次，5.5 秒超时。初始频率以减少握手流量为先，按需一键补测 |
| 可调范围 | 总计最多 64 个配置目标，2 至 86400 秒间隔，100 至 30000 毫秒超时。仅支持单一地址或域名 |
| 调度 | 每秒检查应到任务，4 路并发，最多 64 条运行及等待任务，同一目标不重叠，错过的节拍不回补。默认不重试，可配置至多 2 次短暂错误重试，分别记录每次尝试 |

[默认目标清单](../assets/targets.json) 独立于规则。初次启动读取预设，用户编辑后优先使用本地数据库。预设未启用的候选不保证可达或适合匿名 HEAD。实际网络可能禁用回显或改变 DNS 响应。

## 原生边界

DLL 为 `netdiag_native.dll`，所有函数均使用 C ABI。`nd_snapshot()` 返回 UTF-8 JSON，含 interfaces、gateway、defaultIndex、dns、gatewayFamily、proxy、adapterCode 和 routeCode。`nd_ping(const char*, int)` 接收单个数字地址和毫秒超时，返回状态、成功时的 ms 和可获得的 payloadBytes，系统失败可带数字 code。每个非空返回指针由调用方调用一次 `nd_free`。不可用时 Dart 回退到空快照或 unsupported。

`netdiag/tray` 的 init 返回托盘是否可用，paused 和 closeToTray 接受布尔值，exit 请求销毁窗口。反向通知为 toggle、mark、quit 和 hidden。托盘不可用时关闭窗口走退出流程。

## 计时和停止

探测器自行执行截止时间，调度层另留 100 毫秒用于接收带阶段信息的超时结果，防止两个计时器竞争。取消先撤销未开始任务，通知正在运行的套接字，丢弃迟到结果。已交给系统的 DNS 和同步 ICMP 操作可能持续到系统调用返回。强制退出时不承诺最后一个未提交样本可恢复。

`payloadBytes` 只计实际读写的 HTTP 明文字节、显式 DNS 数据或成功 IPv4 回显的数据区。未知字段为 null，不能据此计算完整线路流量。详见[传输协议](TRANSPORT.md)、[统计计算](STATISTICS.md)和[性能说明](PERFORMANCE.md)。
