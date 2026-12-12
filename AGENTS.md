# NetDiag 协作约定

## 边界

- core 只含模型和契约。probes 执行网络测量，platforms 封装原生能力，scheduler 负责并发、取消和超时。
- statistics、diagnostics 及 simulation 仅依赖纯 Dart。统计序列按目标、协议、地址族及路径隔离。失败不填零，缺失阶段保持未知。
- monitoring 组织采样和事件，storage 管理 SQLite 和迁移，reporting 生成脱敏报告。ui 只调用应用控制器。
- Windows C++ 负责 IP Helper 等本地接口和窗口行为。能力不可用时返回未知或不支持。未来 Apple 实现遵循相同契约。
- 开工前约定文件所有权和接口变更。各 Agent 独立完成指定模块与测试，主开发者负责跨模块集成，禁止覆盖他人的未提交内容。

## 集成和隐私

从 main 分出 feature/* 或 fix/*，小步提交，使用 PR 审查，禁止强推、改写共享历史或直接发布未验证构建。保持依赖锁文件同步。重要取舍记录在 docs。
提交前执行 dart format、flutter analyze、flutter test，涉及原生代码还要 Windows 构建并运行原生测试。新增规则必须包含正常、故障和反例。模拟、本地回环、原生接口、真实互联网和用户验收分别记录，CI 不依赖外部探测目标。
只检测明确配置的目标，保持证书校验。不修改系统网络设置，不扫描网段，不提交私密配置、凭据、日志、数据库、真实网络样本或真机截图。报告默认脱敏。
