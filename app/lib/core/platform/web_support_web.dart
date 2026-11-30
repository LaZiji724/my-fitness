import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// 浏览器下载一个文本文件（用于导出备份）。
Future<void> downloadTextFile(String fileName, String content, {String mime = 'application/json'}) async {
  final bytes = utf8.encode(content);
  final blob = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: '$mime;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  final a = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = url
    ..download = fileName
    ..style.display = 'none';
  web.document.body?.append(a);
  a.click();
  a.remove();
  web.URL.revokeObjectURL(url);
}

/// 刷新页面，拿到最新版网页。
void reloadPage() => web.window.location.reload();

web.AudioContext? _ctx;

/// 用 Web Audio 放两声短促的「叮」。浏览器要求先有过点击/触摸才允许出声，
/// 训练中肯定点过按钮，所以休息结束时能响。失败静默。
Future<void> playWebBeep() async {
  try {
    final ctx = _ctx ??= web.AudioContext();
    if (ctx.state == 'suspended') {
      await ctx.resume().toDart;
    }
    final t0 = ctx.currentTime;
    for (var i = 0; i < 2; i++) {
      final start = t0 + i * 0.22;
      final osc = ctx.createOscillator()
        ..type = 'sine'
        ..frequency.value = i == 0 ? 880 : 1175;
      final gain = ctx.createGain();
      gain.gain.setValueAtTime(0.0001, start);
      gain.gain.exponentialRampToValueAtTime(0.25, start + 0.02);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + 0.2);
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc.start(start);
      osc.stop(start + 0.22);
    }
  } catch (_) {}
}
