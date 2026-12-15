// 数値入力欄: 入力中の文字を、勝手に書き換えない。0 のままカーソルを外したら、空欄にする
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri/main.dart';

void main() {
  late Settings settings;

  Future<void> pumpApp(WidgetTester tester) async {
    final tmp = Directory.systemTemp.createTempSync('kiri_num');
    Settings.fileOverride = File('${tmp.path}/settings.json');
    addTearDown(() {
      Settings.fileOverride = null;
      tmp.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    settings = Settings()
      ..language = AppLanguage.ja
      ..tabs = [
        SessionSettings()
          ..repeat = 100
          ..startDelaySec = 3,
      ];
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
  }

  String textOf(WidgetTester tester, int i) =>
      tester.widget<TextField>(find.byType(TextField).at(i)).controller!.text;

  // 0 番目がリピート回数、1 番目が開始までの秒数
  testWidgets('100 の先頭の 1 を消すと、00 のまま残り、勝手に 1 へ戻らない', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '00');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(textOf(tester, 0), '00');
    // 最小値（1）未満は、設定へ書かない。直前の有効な値が残る
    expect(settings.tabs[0].repeat, 100);
  });

  testWidgets('入力中に、画面が再描画されても、文字は書き換わらない', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '00');
    await tester.pump();
    // 同じ設定で、アプリ全体を再描画する。入力欄は、フォーカスを持ったまま
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(textOf(tester, 0), '00');
  });

  testWidgets('0 のままカーソルを外すと、空欄になる', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '00');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(textOf(tester, 0), '');
  });

  testWidgets('全て消してカーソルを外しても、空欄のまま', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(textOf(tester, 0), '');
  });

  testWidgets('有効な数字は、そのまま設定へ入り、外しても残る', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '7');
    await tester.pump();
    expect(settings.tabs[0].repeat, 7);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(textOf(tester, 0), '7');
  });

  testWidgets('最小値が 0 の欄（開始までの秒数）は、0 が有効で、外しても空欄にならない', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(1));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(1), '0');
    await tester.pump();
    expect(settings.tabs[0].startDelaySec, 0);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(textOf(tester, 1), '0');
  });

  testWidgets('空欄でも、矢印を押すと、数字が入る', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(TextField).at(0));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(textOf(tester, 0), '');
    await tester.tap(find.byIcon(Icons.arrow_drop_up).at(0));
    await tester.pump();
    expect(textOf(tester, 0), '101'); // 直前の有効な値 100 に 1 を足す
    expect(settings.tabs[0].repeat, 101);
  });
}
