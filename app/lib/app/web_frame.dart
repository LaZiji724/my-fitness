import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'package:my_fitness/core/theme/app_theme.dart';

/// 网页版的外框：软件是竖屏设计，所以电脑 / iPad 上打开时，中间放一条比手机略宽的竖屏，
/// 两边留白（颜色跟浅色 / 深色主题搭配）；手机浏览器本来就是竖屏，直接铺满。
/// 手机横过来时（网页没法锁屏幕方向）盖一层提示，请竖屏使用。
/// 手机 App 上什么也不做。
class WebFrame extends StatelessWidget {
  const WebFrame({super.key, required this.child});
  final Widget child;

  /// 竖屏列的宽度：电脑 / 大屏 500，iPad 竖屏这一档（宽 < 900）略宽一点 560。
  static double columnWidth(double windowWidth) => windowWidth < 900 ? 560 : 500;

  /// 小于这个宽度当作手机，直接铺满。
  static const phoneMaxWidth = 600.0;

  /// 横着拿手机：又宽又矮。
  static bool isPhoneLandscape(Size s) => s.width > s.height && s.height < 500;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final landscape = isPhoneLandscape(size);
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;

    Widget content;
    if (size.width <= phoneMaxWidth && !landscape) {
      content = child;
    } else {
      final w = landscape ? (size.height * 9 / 16).clamp(260.0, 420.0) : columnWidth(size.width);
      final column = MediaQuery(
        data: mq.copyWith(size: Size(w, size.height)),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border.symmetric(vertical: BorderSide(color: c.border)),
          ),
          child: ClipRect(child: child),
        ),
      );
      content = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? const [Color(0xFF050506), Color(0xFF111114)]
                : const [Color(0xFFE9E6E0), Color(0xFFDAD6CE)],
          ),
        ),
        child: Center(
          child: Container(
            width: w,
            decoration: BoxDecoration(
              color: c.bg,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.6 : 0.16),
                  blurRadius: 48,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: column,
          ),
        ),
      );
    }

    if (!landscape) return content;
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        Positioned.fill(child: content),
        Positioned.fill(
          child: ColoredBox(
            color: c.bg,
            child: Center(
              child: Text(
                '请竖屏使用',
                style: TextStyle(color: c.text2, fontSize: 18, fontWeight: FontWeight.w600, decoration: TextDecoration.none),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
