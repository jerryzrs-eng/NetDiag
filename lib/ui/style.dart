import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../diagnostics/diagnostics.dart';

String clock(DateTime t, {bool date = false}) {
  final d = t.toLocal().toIso8601String();
  return date
      ? '${d.substring(5, 10)}  ${d.substring(11, 19)}'
      : d.substring(11, 19);
}

String number(double? n) =>
    n == null ? '—' : n.toStringAsFixed(n % 1 == 0 || n >= 100 ? 0 : 1);
String time(double? n) => n == null ? '—' : '${number(n)} ms';
String rate(double? k) => k == null
    ? '—'
    : k >= 1048576
    ? '${number(k / 1048576)} MB/s'
    : '${number(k / 1024)} KB/s';
String percent(double? p) => p == null ? '—' : '${number(100 * p)}%';
String status(Sample s) => switch (s.outcome) {
  Outcome.ok => s.statusCode?.toString() ?? '正常',
  Outcome.timeout => '超时',
  Outcome.refused => '拒绝连接',
  Outcome.unreachable => '无法到达',
  Outcome.denied => '访问受限 ${s.statusCode ?? ""}',
  Outcome.tlsError => '握手失败',
  Outcome.httpError => 'HTTP ${s.statusCode ?? "异常"}',
  Outcome.nxdomain => '域名不存在',
  Outcome.dnsError => '系统解析失败',
  Outcome.servfail => '解析服务异常',
  Outcome.unsupported => '不可用',
  Outcome.cancelled => '已取消',
  Outcome.error => '探测失败',
};
String regionName(Region r) => ['默认网关', '局域网', '国内', '国际', '自定义'][r.index];
String familyName(Family f) => ['自动', 'IPv4', 'IPv6'][f.index];
const tones = [
  Color(0xff008576),
  Color(0xff396bdf),
  Color(0xffa46ace),
  Color(0xffc2672b),
  Color(0xff008da6),
  Color(0xff9a7354),
];

extension Palette on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  bool get dark => colors.brightness == Brightness.dark;
  Color get line => dark ? const Color(0xff343e47) : const Color(0xffe0e6eb);
  Color get muted => dark ? const Color(0xffaab8c3) : const Color(0xff596a79);
  Color get rail => dark ? const Color(0xff151d25) : const Color(0xfff4f7fa);
  Color get accent => colors.primary;
  Color get warn => dark ? const Color(0xffffbd70) : const Color(0xff9d570d);
  Color get good => dark ? const Color(0xff68d9b9) : const Color(0xff08765f);
  Color severity(Severity s) => [muted, good, warn, colors.error][s.index];
}

ThemeData theme(Brightness b) {
  final dark = b == Brightness.dark;
  final color =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff006f68),
        brightness: b,
      ).copyWith(
        primary: dark ? const Color(0xff65dccb) : const Color(0xff00766c),
        surface: dark ? const Color(0xff10171d) : Colors.white,
        onSurface: dark ? const Color(0xffe0e9ed) : const Color(0xff172936),
        outline: dark ? const Color(0xff52626a) : const Color(0xffcdd8df),
      );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  return ThemeData(
    useMaterial3: true,
    colorScheme: color,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const [
      'Microsoft YaHei UI',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
    ],
    textTheme: const TextTheme(
      bodyMedium: TextStyle(
        fontSize: 14,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
    scaffoldBackgroundColor: color.surface,
    dividerColor: dark ? const Color(0xff343e47) : const Color(0xffe0e6eb),
    dividerTheme: DividerThemeData(
      space: 1,
      color: dark ? const Color(0xff343e47) : const Color(0xffe0e6eb),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: color.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: shape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: BorderSide(color: color.outline),
        foregroundColor: color.onSurface,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
    ),
  );
}

Widget title(String text) => Text(
  text,
  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
);
Widget gap([double h = 16]) => SizedBox(height: h, width: h);
Widget dot(Color color, {double size = 8}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(shape: BoxShape.circle, color: color),
);
Widget header(String label, Widget action) => Row(
  children: [
    Expanded(child: title(label)),
    action,
  ],
);
Widget field(String name, String value, BuildContext context) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 6),
  child: Row(
    children: [
      SizedBox(
        width: 100,
        child: Text(name, style: TextStyle(color: context.muted)),
      ),
      Expanded(child: SelectableText(value)),
    ],
  ),
);
void toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
}
