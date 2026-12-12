import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../monitoring/monitor.dart';
import 'style.dart';

const _capacity = 64;

class TargetsPage extends StatefulWidget {
  const TargetsPage(this.monitor, {super.key});
  final Monitor monitor;

  @override
  State<TargetsPage> createState() => _TargetsPageState();
}

class _TargetsPageState extends State<TargetsPage> {
  Monitor get monitor => widget.monitor;
  String? _inspecting;

  Future<void> _edit([Target? item]) async {
    final next = await showDialog<Target>(
      context: context,
      builder: (_) => _Editor(item, monitor.targets),
    );
    if (!mounted || next == null) return;
    if (item == null && monitor.targets.length >= _capacity) {
      toast(context, '最多可添加 $_capacity 个目标');
      return;
    }
    monitor.update(next);
  }

  Future<void> _remove(Target item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除检测目标？'),
        content: Text('将停止检测“${item.name}”，已保存的历史记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) monitor.remove(item);
  }

  Future<void> _inspect(Target item) async {
    if (_inspecting != null || monitor.busy) return;
    Sample? latest() => monitor.samples.reversed
        .where((s) => s.target.id == item.id)
        .firstOrNull;
    final before = latest();
    setState(() => _inspecting = item.id);
    try {
      await monitor.inspect(item);
      if (!mounted) return;
      final sample = latest();
      if (sample == null || identical(sample, before)) {
        toast(context, '${item.name} · 未收到新样本');
        return;
      }
      toast(
        context,
        [
          item.name,
          status(sample),
          if (sample.ms != null) time(sample.ms),
          if (item.protocol == Protocol.dns && sample.addresses.isNotEmpty)
            '${sample.addresses.length} 个地址',
        ].join(' · '),
      );
    } catch (_) {
      if (mounted) toast(context, '本次探测未完成');
    } finally {
      if (mounted) setState(() => _inspecting = null);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: monitor,
    builder: (context, _) {
      final items = monitor.targets;
      final groups = <String, List<Target>>{};
      for (final item in items) {
        (groups[item.group] ??= []).add(item);
      }
      final enabled = items.where((item) => item.enabled).length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '已启用 $enabled / ${items.length}',
                  style: TextStyle(color: context.muted),
                ),
              ),
              if (items.length >= _capacity)
                Text(
                  '已达 $_capacity 个上限',
                  style: TextStyle(color: context.muted),
                )
              else
                FilledButton.icon(
                  onPressed: () => _edit(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('添加目标'),
                ),
            ],
          ),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Center(
                child: Text('还没有检测目标', style: TextStyle(color: context.muted)),
              ),
            ),
          for (final group in groups.entries) ...[
            gap(16),
            Container(
              decoration: BoxDecoration(
                color: context.rail,
                borderRadius: BorderRadius.circular(6),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      group.key,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                    '${group.value.length}',
                    style: TextStyle(color: context.muted),
                  ),
                ],
              ),
            ),
            for (final item in group.value) ...[
              _row(item),
              if (item != group.value.last) const Divider(),
            ],
          ],
        ],
      );
    },
  );

  Widget _row(Target item) {
    final busy = _inspecting == item.id;
    final blank = item.host.isEmpty;
    final usesPort =
        item.protocol != Protocol.icmp &&
        (item.protocol != Protocol.dns || item.dnsMode != DnsMode.system);
    final endpoint = item.host == '@gateway'
        ? monitor.network['gateway'] as String? ?? '尚未识别默认网关'
        : blank
        ? '请先设置地址'
        : item.host;
    final protocol = item.protocol == Protocol.dns
        ? 'DNS · ${_dnsLabel(item.dnsMode)}'
        : item.protocol.name.toUpperCase();
    final interval = '每 ${item.intervalSec} 秒';
    final muted = TextStyle(color: context.muted, fontSize: 12);
    final toggle = Tooltip(
      message: item.enabled ? '停用' : '启用',
      child: Switch(
        value: item.enabled,
        onChanged: (value) {
          final next = item.withChanges({'enabled': value});
          if (blank && value) {
            _edit(next);
          } else {
            monitor.update(next);
          }
        },
      ),
    );
    Widget pair(String top, String bottom, {bool bold = false}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          top,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
            color: item.enabled ? null : context.muted,
          ),
        ),
        gap(3),
        Tooltip(
          message: bottom,
          child: Text(
            bottom,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          ),
        ),
      ],
    );
    final label = pair(
      item.name,
      [
        endpoint,
        if (item.dnsServer != null && item.dnsMode != DnsMode.system)
          '经 ${item.dnsServer}',
        if (usesPort) '端口 ${item.effectivePort}',
      ].join(' · '),
      bold: true,
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!blank)
          IconButton(
            tooltip: '单次探测',
            color: context.accent,
            onPressed: monitor.busy || _inspecting != null
                ? null
                : () => _inspect(item),
            icon: busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow_rounded, size: 21),
          ),
        IconButton(
          tooltip: '编辑目标',
          onPressed: () => _edit(item),
          icon: const Icon(Icons.edit_outlined, size: 18),
        ),
        IconButton(
          tooltip: '删除目标',
          onPressed: () => _remove(item),
          icon: const Icon(Icons.delete_outline, size: 19),
        ),
      ],
    );
    return Padding(
      key: ValueKey(item.id),
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
      child: LayoutBuilder(
        builder: (context, limits) {
          if (limits.maxWidth < 640) {
            return Column(
              children: [
                Row(
                  children: [
                    Expanded(child: label),
                    gap(8),
                    toggle,
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$protocol · ${familyName(item.family)}\n$interval · 超时 ${time(item.timeoutMs.toDouble())}',
                        style: muted,
                      ),
                    ),
                    actions,
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              toggle,
              gap(12),
              Expanded(flex: 5, child: label),
              gap(8),
              Expanded(flex: 3, child: pair(protocol, familyName(item.family))),
              Expanded(
                flex: 3,
                child: pair(interval, '超时 ${time(item.timeoutMs.toDouble())}'),
              ),
              SizedBox(
                width: 144,
                child: Align(alignment: Alignment.centerRight, child: actions),
              ),
            ],
          );
        },
      ),
    );
  }
}

String _dnsLabel(DnsMode mode) => switch (mode) {
  DnsMode.system => '系统',
  DnsMode.udp => 'UDP',
  DnsMode.tcp => 'TCP',
};

Family? _ipFamily(String value) {
  try {
    if (value.contains(':')) {
      Uri.parseIPv6Address(value);
      return Family.ipv6;
    }
    Uri.parseIPv4Address(value);
    return Family.ipv4;
  } on FormatException {
    return null;
  }
}

bool _singleAddress(String value, Family? family) {
  if (family == null || !RegExp(r'^[0-9a-fA-F:.]+$').hasMatch(value)) {
    return false;
  }
  if (family == Family.ipv4) {
    final ip = Uri.parseIPv4Address(value);
    return ip.join('.') == value && ip.first > 0 && ip.first < 224;
  }
  final ip = Uri.parseIPv6Address(value);
  return ip.first != 0xff && ip.any((n) => n != 0);
}

class _Editor extends StatefulWidget {
  const _Editor(this.item, this.all);
  final Target? item;
  final List<Target> all;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final _form = GlobalKey<FormState>();
  Target? get _item => widget.item;
  late final _name = TextEditingController(text: _item?.name);
  late final _group = TextEditingController(text: _item?.group ?? '自定义');
  late final _host = TextEditingController(
    text: _item?.host == '@gateway' ? '' : _item?.host,
  );
  late final _resolver = TextEditingController(text: _item?.dnsServer);
  late final _port = TextEditingController(
    text: '${_item?.effectivePort ?? 443}',
  );
  late final _interval = TextEditingController(
    text: '${_item?.intervalSec ?? 30}',
  );
  late final _timeout = TextEditingController(
    text: '${_item?.timeoutMs ?? 4000}',
  );
  late Protocol _protocol = _item?.protocol ?? Protocol.https;
  late Family _family = _item?.family ?? Family.auto;
  late Region _region = _item?.region ?? Region.custom;
  late DnsMode _dns = _item?.dnsMode ?? DnsMode.system;
  late bool _enabled = _item?.enabled ?? true;
  bool get _gateway => _region == Region.gateway;
  bool get _customDns => _protocol == Protocol.dns && _dns != DnsMode.system;
  bool get _usesPort =>
      _protocol != Protocol.icmp && (_protocol != Protocol.dns || _customDns);

  @override
  void dispose() {
    for (final controller in [
      _name,
      _group,
      _host,
      _resolver,
      _port,
      _interval,
      _timeout,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  String? _address(String? input) {
    final value = input!.trim();
    final family = _ipFamily(value);
    if (family != null) {
      if (_protocol == Protocol.dns) return 'DNS 检测需要域名';
      if (!_singleAddress(value, family)) return '请输入单播地址';
      if (_family != Family.auto && family != _family) return '地址与所选地址族不符';
      return null;
    }
    final labels = value.replaceFirst(RegExp(r'\.$'), '').split('.');
    if (value.length > 253 ||
        RegExp(r'^[0-9.]+$').hasMatch(value) ||
        labels.any(
          (text) =>
              !RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$')
                  .hasMatch(text),
        )) {
      return '仅填单个 IP 或域名';
    }
    return null;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    var serial = DateTime.now().microsecondsSinceEpoch;
    while (widget.all.any((item) => item.id == 'custom-$serial')) {
      serial++;
    }
    Navigator.pop(
      context,
      Target(
        id: _item?.id ?? 'custom-$serial',
        name: _name.text.trim(),
        host: _gateway ? '@gateway' : _host.text.trim().toLowerCase(),
        protocol: _gateway ? Protocol.icmp : _protocol,
        group: _group.text.trim(),
        region: _region,
        family: _gateway ? Family.auto : _family,
        port: _usesPort && !_gateway ? int.parse(_port.text) : null,
        dnsMode: !_gateway && _protocol == Protocol.dns ? _dns : DnsMode.system,
        dnsServer: !_gateway && _customDns ? _resolver.text.trim() : null,
        intervalSec: int.parse(_interval.text),
        timeoutMs: int.parse(_timeout.text),
        enabled: _enabled,
      ),
    );
  }

  Widget _choice<T>(
    String label,
    T value,
    Iterable<T> options,
    String Function(T) text,
    void Function(T) update,
  ) => DropdownButtonFormField<T>(
    key: ValueKey(label),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final item in options)
        DropdownMenuItem(value: item, child: Text(text(item))),
    ],
    onChanged: (next) {
      if (next != null) setState(() => update(next));
    },
  );

  Widget _input(
    String label,
    TextEditingController controller, {
    Widget? suffix,
    String? Function(String?)? validate,
    (int, int)? range,
  }) => TextFormField(
    key: ValueKey(label),
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    keyboardType: range == null ? TextInputType.text : TextInputType.number,
    decoration: InputDecoration(
      labelText: label,
      suffixIcon: suffix,
      errorMaxLines: 2,
    ),
    validator:
        validate ??
        (input) {
          final value = input!.trim();
          if (range != null) {
            final n = int.tryParse(value, radix: 10);
            if (n == null || n < range.$1 || n > range.$2) {
              return '范围 ${range.$1}–${range.$2}';
            }
          } else if (value.isEmpty ||
              value.length > 32 ||
              RegExp(r'[\x00-\x1f\x7f@?#:/\\=&]').hasMatch(value)) {
            return '请输入 1–32 字的名称';
          }
          return null;
        },
  );

  @override
  Widget build(BuildContext context) {
    final groups = widget.all.map((t) => t.group).toSet();
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              title(_item == null ? '添加目标' : '编辑目标'),
              gap(8),
              Flexible(
                child: SingleChildScrollView(
                  child: Form(
                    key: _form,
                    child: LayoutBuilder(
                      builder: (context, limits) {
                        final width = limits.maxWidth;
                        final half = width < 400 ? width : (width - 12) / 2;
                        Widget sized(Widget child, {bool full = false}) =>
                            SizedBox(width: full ? width : half, child: child);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 16,
                            children: [
                              sized(_input('目标名称', _name)),
                              sized(
                                _input(
                                  '分组',
                                  _group,
                                  suffix: groups.isEmpty
                                      ? null
                                      : PopupMenuButton<String>(
                                          tooltip: '选择已有分组',
                                          icon: const Icon(
                                            Icons.arrow_drop_down,
                                          ),
                                          onSelected: (value) =>
                                              _group.text = value,
                                          itemBuilder: (_) => [
                                            for (final group in groups)
                                              PopupMenuItem(
                                                value: group,
                                                child: Text(group),
                                              ),
                                          ],
                                        ),
                                ),
                              ),
                              sized(
                                _choice(
                                  '目标类型',
                                  _region,
                                  Region.values,
                                  regionName,
                                  (value) => _region = value,
                                ),
                              ),
                              if (_gateway)
                                sized(const Text('自动识别系统默认网关，使用 ICMP 检测。'))
                              else ...[
                                sized(
                                  _choice(
                                    '协议',
                                    _protocol,
                                    Protocol.values,
                                    (p) => p.name.toUpperCase(),
                                    (value) {
                                      if (_protocol == value) return;
                                      _protocol = value;
                                      _port.text = switch (value) {
                                        Protocol.http => '80',
                                        Protocol.dns => '53',
                                        _ => '443',
                                      };
                                    },
                                  ),
                                ),
                                sized(
                                  _input('IP 或域名', _host, validate: _address),
                                  full: true,
                                ),
                                if (_protocol == Protocol.dns)
                                  sized(
                                    _choice(
                                      '解析方式',
                                      _dns,
                                      DnsMode.values,
                                      _dnsLabel,
                                      (value) => _dns = value,
                                    ),
                                  ),
                                sized(
                                  _choice(
                                    '地址族',
                                    _family,
                                    Family.values,
                                    familyName,
                                    (value) => _family = value,
                                  ),
                                  full: _protocol == Protocol.icmp,
                                ),
                                if (_customDns)
                                  sized(
                                    _input(
                                      'DNS 服务器 IP',
                                      _resolver,
                                      validate: (value) {
                                        final ip = value!.trim();
                                        return _singleAddress(ip, _ipFamily(ip))
                                            ? null
                                            : '请输入单个 DNS 服务器 IP';
                                      },
                                    ),
                                  ),
                                if (_usesPort)
                                  sized(_input('端口', _port, range: (1, 65535))),
                              ],
                              sized(
                                _input('间隔（秒）', _interval, range: (2, 86400)),
                              ),
                              sized(
                                _input('超时（毫秒）', _timeout, range: (100, 30000)),
                              ),
                              Row(
                                children: [
                                  const Expanded(child: Text('启用持续监控')),
                                  Switch(
                                    value: _enabled,
                                    onChanged: (value) =>
                                        setState(() => _enabled = value),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              gap(8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  gap(8),
                  FilledButton(onPressed: _save, child: const Text('保存')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
