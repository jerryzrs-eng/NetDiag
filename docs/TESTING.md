# 验证与独立验收

在 Windows PowerShell 7 中使用与 CI 一致的 Flutter 3.50.3。TLS 回环套件需要 PATH 中的 OpenSSL 或 Git for Windows 附带的 openssl.exe。依赖下载需要联网，普通测试不以任何公网探测是否成功为判断依据。

```powershell
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib bin test
flutter analyze --no-pub
flutter test --no-pub -r expanded
flutter build windows --release --no-pub
$release = (Resolve-Path build/windows/x64/runner/Release).Path
pwsh -File tool/test_native.ps1 -Dll "$release/netdiag_native.dll" -CompareSystem
pwsh -File tool/test_tray.ps1 -Exe "$release/netdiag.exe"
```

| 层级 | 检查范围 | 不能推断 |
| --- | --- | --- |
| 纯逻辑 | test/engine，分组、窗口、阈值、24 场景、交叠和反例 | 真实故障发生概率或归因准确率 |
| 受控服务 | test/probes，注入解析器、UDP/TCP DNS、回环 TCP、临时信任库 TLS、HEAD、超时和取消 | 实际 ISP、代理或互联网表现 |
| 调度和存储 | test/scheduler_test.dart、history_test.dart、monitor_test.dart，容量、去重、重试、迁移、清理、暂停、手动事件、跨段和脱敏 | 长时负载、突然断电后的完整性 |
| UI | shell_test.dart、targets_test.dart，桌面、窄窗、深色、表单和事件详情 | 不同显示设备或辅助工具的全部行为 |
| Windows | C++ ABI、回环、地址类型、非法输入、可选系统表对比。托盘测试用回环独立库并发送真实菜单命令 | 肉眼点选菜单、Explorer 重启、无桌面环境 |
| 联网抽查 | 手动运行 README 中的 `--live`。只使用默认启用的 6 项，核对网关、公共地址、系统 DNS 及 HTTPS 阶段 | 其他网络、所有候选站点或全天可用性 |

GitHub Actions 在 Linux 和 Windows 运行全部离线套件。Windows 再构建、测试 DLL，并在有 Explorer 时走托盘测试，无桌面会明确跳过此项。工件为解压运行的开发版。**不要把原始真机日志、数据库、配置、地址或截图上传到 CI。**

## 独立 Agent 验收单

- [ ] 用干净的 Windows 11 普通用户账户从工件解压启动，验证无 Flutter SDK 的机器可用。分别检查 100%、125%、150%、200% 缩放，浅深主题、缩窗、拖选与键盘操作。
- [ ] 在测试环境核对接口、路由和 DNS 选择，覆盖仅 IPv6、隧道无下一跳、多默认路由及 Wi-Fi 到有线切换。不得修改用户网络配置。
- [ ] 在用户已出现症状或受控环境中观察 ICMP 静默、DNS 缓慢和系统解析失败、TCP 拒绝、TLS 证书错误、HTTP 403/503。核对反例，确认未把未测阶段填成零。
- [ ] 人工右键托盘、双击恢复、暂停、退出、重启，检查没有遗留任务。关闭隐藏后标记卡顿并等待三分钟，检查前后样本、时区、切换段和导出。
- [ ] 检查默认报告无实际地址、用户名称、接口及自由文本，清空历史后设置保留。模拟不落库。用副本验证高版本库、无写权限、程序异常终止和数据库恢复。
- [ ] 按[性能说明](PERFORMANCE.md)做 8 小时连续运行，再做 24 小时测试，分别记录可见与托盘状态，独立测量线路总字节。记录睡眠中断，避免将暂停时长算作持续运行。

未完成独立验收前不发布稳定版。
