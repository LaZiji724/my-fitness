import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:my_fitness/app/web_frame.dart';

void main() {
  test('竖屏列宽度：iPad 竖屏略宽，电脑 500', () {
    expect(WebFrame.columnWidth(820), 560);
    expect(WebFrame.columnWidth(1400), 500);
  });

  test('手机横屏才算「请竖屏」，电脑窗口不算', () {
    expect(WebFrame.isPhoneLandscape(const Size(844, 390)), isTrue);
    expect(WebFrame.isPhoneLandscape(const Size(390, 844)), isFalse);
    expect(WebFrame.isPhoneLandscape(const Size(1400, 850)), isFalse);
    expect(WebFrame.isPhoneLandscape(const Size(820, 1180)), isFalse);
  });

  testWidgets('手机 App（非网页）上原样显示内容', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: WebFrame(child: Text('内容'))));
    expect(find.text('内容'), findsOneWidget);
  });
}
