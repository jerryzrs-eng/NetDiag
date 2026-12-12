# DNS 和应用连接探测

`lib/probes/transport.dart` 中的 `TransportProbe` 每次调用建立独立测量上下文。所有阶段均用同一个单调时钟，起点 `Sample.at` 用 UTC 墙上时间。每次调用只测一个目标。重试与并发限制由调度器控制。

## 读数

| 字段 | 测量边界 | 解读限制 |
| --- | --- | --- |
| `dns` | 系统解析从调用到返回。指定服务器从准备套接字到收到完整响应，TCP DNS 包含建连 | 系统解析可能使用 hosts 或缓存，也可能合并多个查询。数字 IP 连接无此阶段 |
| `tcp` | 开始连接数字地址到完成连接 | 仅包含本次 TCP 连接，未计入域名解析 |
| `tls` | 对已有连接启动 TLS 到握手完成 | 校验证书链及主机名。无法从当前接口独立确认会话恢复 |
| `send` | 准备写入到套接字接受完整 HEAD 请求 | 本机提交耗时，无法确认服务端收齐请求的时刻 |
| `ttfb` | 本机写入完成到应用读到首块非空响应 | 包含网络传输、服务端处理及本机调度等因素。若收到 1xx，首字节来自临时响应 |
| `download` | 首块响应到解析出最终响应头结束符 | HEAD 只接收响应头，无法衡量正文吞吐量 |
| `total` | HTTP(S) 探测开始到最终响应头解析完成 | 包含本地准备工作与阶段之间的开销，独立实测 |

单位为毫秒，按微秒计数换算。`Sample.ms` 对单项 DNS、TCP、TLS 取相应阶段，对 HTTP(S) 取 `total`。失败、取消、访问受限时该值均为空。已完成阶段仍可单独分析，例如收到 NXDOMAIN 时保留 DNS 耗时，TLS 握手失败时保留 TCP 耗时。没有测得的字段在 `stages` 中缺省。

`Sample.failedStage` 表示出错时正在执行的阶段。它可取 `dns`、`tcp`、`tls`、`send`、`ttfb` 或 `download`。若完整收到 HTTP 响应但状态码表示访问受限或应用异常，则记为 `http`，保留状态码和所有实测阶段。成功、主动取消或无法确定阶段时该字段为空。阶段只定位故障现象，不能单凭它确定问题源头。

## DNS

- 默认使用 [InternetAddress.lookup](https://api.dart.dev/dart-io/InternetAddress/lookup.html)，按地址族筛选。自动模式可返回两种地址。系统 API 无法可靠区分所有 DNS 返回码。系统解析抛出套接字异常或返回空地址列表时记为 `dnsError`，可识别的系统超时及到达探测截止时间记为 `timeout`。这两类结果都会标明 `failedStage = dns`，包括 TCP、TLS、HTTP 和 HTTPS 的前置解析。底层系统查询没有取消句柄，超时后丢弃晚到结果，每个 isolate 最多允许 16 个未完成系统查询。
- 指定 DNS 仅用于 DNS 目标。服务器须填写数字 IP，默认端口 53。UDP 和 TCP 都发送一个递归查询，自动或 IPv4 选择 A，IPv6 选择 AAAA。此时样本地址族表示查询的记录类型，服务器地址族由服务器 IP 决定。
- 校验随机事务 ID、响应标志、问题名称、类型及类别。UDP 额外核对源地址和端口。TCP 按两字节长度前缀接收分片。答案只保留与问题或其 CNAME 链匹配的 IN 地址记录。域名压缩跳转有长度和深度限制。仅接受 ASCII 域名，国际化域名请用 Punycode。
- 分别处理 NXDOMAIN、SERVFAIL、REFUSED、空答案、超时及报文错误。UDP 截断时提示改用 TCP，不在同一样本内混合两种传输。指定服务器查询绕过本机解析缓存，仍可能命中递归服务器缓存。缓存状态标为未知。不会根据 TTL 或地址段推断污染。
- 没有实现 DoH、DoT、DNSSEC 验证或强制清除缓存。指定 DNS 的答复只用于本次测量，不写入系统解析器，也不驱动后续 HTTP 连接。

## 连接、权限和隐私

TCP、TLS 和 HTTP(S) 使用系统解析返回的首个匹配地址，并在 `addresses` 中记录实际尝试的 IP。单个 IP 失败时，结果只描述这一次连接。可建立独立的 IPv4、IPv6 目标进行对照。没有浏览器的多地址竞速与故障回退。

选择 [RawSocket.startConnect](https://api.dart.dev/dart-io/RawSocket/startConnect.html) 建连，再用 [RawSecureSocket.secure](https://api.dart.dev/dart-io/RawSecureSocket/secure.html) 对同一套接字协商 TLS，便于分开测量和取消。生产路径使用默认信任库。每次新建连接，不使用连接池，不发送登录凭据。使用操作系统路由，未主动使用应用层代理或 PAC。透明代理、旁路由及隧道仍可能影响路径，默认记录为 `unknown`。

HTTP/1.1 发送 HEAD，请求关闭连接。路径限 ASCII，禁止换行、查询参数、片段和双斜线开头。请勿把令牌或个人信息放入路径。累计解析上限 16 KiB 响应头，跳过临时响应，拒绝协议升级。样本不保存 Cookie、响应头、正文或操作系统错误文本。

| HTTP 响应 | 结果 |
| --- | --- |
| 2xx | 本次请求成功 |
| 3xx | 收到有效响应，不跟随跳转，最终页面可用性未知 |
| 401、403、407 | 已收到 HTTP 响应，访问受限。单独记录为 `denied` |
| 405、501 | 服务器可能不支持 HEAD，记为应用层异常 |
| 其他 4xx、5xx | 收到应用层错误，保留状态码 |

取消或超时时，终止连接任务或关闭当前套接字。依据操作系统错误码区分连接被拒、不可达和超时。例如 Windows 可返回 [Win32 1225](https://learn.microsoft.com/en-us/windows/win32/debug/system-error-codes--1000-1299-) 或 [Winsock 10061](https://learn.microsoft.com/en-us/windows/win32/winsock/windows-sockets-error-codes-2)，两者都表示连接被拒。

## 离线验证

`flutter test test/probes` 使用回环套接字与确定的报文夹具。测试通过 `TransportProbe.lookup` 注入解析失败、空响应、超时及晚到响应，验证未进入建连的 HTTPS 样本保留 DNS 失败阶段，主动取消不产生解析故障。TLS 测试用 OpenSSL 临时生成仅适用于 localhost 的证书，在独立客户端信任库验证可信、未受信任和名称不符三种情况，随后删除临时文件。Windows 可使用 Git for Windows 附带的 OpenSSL，其他系统需在 PATH 中提供 openssl 命令。测试不会向系统安装根证书。回环结果仅用于验证实现，不能替代真实互联网和用户网络验收。
