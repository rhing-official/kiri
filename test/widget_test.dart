import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri/main.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kiri_test');
    Settings.fileOverride = File('${tmp.path}/settings.json');
  });

  tearDown(() {
    Settings.fileOverride = null;
    tmp.deleteSync(recursive: true);
  });

  test('ページ送りの方法は保存され、無い・不正な値は、キーのままになる', () {
    expect(SessionSettings().turnMethod, TurnMethod.key);
    final tap = SessionSettings.fromJson({'turnMethod': 'tap'});
    expect(tap.turnMethod, TurnMethod.tap);
    expect(SessionSettings.fromJson(tap.toJson()).turnMethod, TurnMethod.tap);
    expect(SessionSettings.fromJson({}).turnMethod, TurnMethod.key);
    expect(
      SessionSettings.fromJson({'turnMethod': 'bogus'}).turnMethod,
      TurnMethod.key,
    );
  });

  test('撮影後の待機秒数は、ページ送りの方法ごとに持ち、保存して読み戻せる', () {
    final d = SessionSettings();
    expect(d.turnMethod, TurnMethod.key);
    expect(d.afterShotWaitSec, 8);
    expect(d.afterShotWaitTapSec, 8);

    final s = SessionSettings()..afterShotWaitSec = 9; // キーの値
    s.turnMethod = TurnMethod.tap;
    expect(s.afterShotWaitSec, 8, reason: '端をタップの値は、別');
    s.afterShotWaitSec = 12;
    s.turnMethod = TurnMethod.key;
    expect(s.afterShotWaitSec, 9);

    expect(s.afterTapWaitSec, 4);
    s.afterTapWaitSec = 6;
    final r = SessionSettings.fromJson(s.toJson());
    expect(r.afterTapWaitSec, 6);
    expect(r.afterShotWaitKeySec, 9);
    expect(r.afterShotWaitTapSec, 12);

    // 方法ごとに分ける前の設定は、選んでいた方法の値として引き継ぐ
    final old = SessionSettings.fromJson({
      'turnMethod': 'tap',
      'afterShotWaitSec': 11,
    });
    expect(old.afterShotWaitTapSec, 11);
    expect(old.afterShotWaitKeySec, 8);
  });

  test('旧形式の設定は、1つ目のタブとして引き継がれる', () async {
    Settings.fileOverride!.writeAsStringSync(
      jsonEncode({
        'language': 'en',
        'mode': 'ipad',
        'repeat': 7,
        'startDelaySec': 0,
        'turnDirection': 'right',
        'afterShotWaitSec': 9,
        'serialPort': '/dev/ttyUSB3',
      }),
    );
    final s = await Settings.load();
    expect(s.language, AppLanguage.en);
    expect(s.tabs, hasLength(1));
    final t = s.tabs.single;
    expect(t.mode, CaptureMode.ipad);
    expect(t.repeat, 7);
    expect(t.startDelaySec, 0);
    expect(t.turnDirection, TurnDirection.right);
    expect(t.afterShotWaitSec, 9);
    expect(t.serialPort, '/dev/ttyUSB3');
  });

  test('タブごとの設定が保存され、読み戻せる', () async {
    final s = Settings();
    s.tabs = [
      SessionSettings()..mode = CaptureMode.pc,
      SessionSettings()
        ..mode = CaptureMode.ipad
        ..serialPort = '/dev/ttyUSB1'
        ..repeat = 3,
    ];
    s.currentTab = 1;
    await s.save();
    final r = await Settings.load();
    expect(r.tabs, hasLength(2));
    expect(r.currentTab, 1);
    expect(r.tabs[1].serialPort, '/dev/ttyUSB1');
    expect(r.tabs[1].repeat, 3);
    expect(r.tabs[0].mode, CaptureMode.pc);
  });

  test('壊れた設定・不正な値は既定値になる', () async {
    Settings.fileOverride!.writeAsStringSync(
      jsonEncode({
        'tabs': [
          {'repeat': -4, 'mode': 'nope', 'serialPort': ''},
          'x',
        ],
        'currentTab': 9,
      }),
    );
    final s = await Settings.load();
    expect(s.tabs, hasLength(1));
    expect(s.tabs.single.repeat, SessionSettings().repeat);
    expect(s.tabs.single.mode, CaptureMode.pc);
    expect(s.currentTab, 0);
    Settings.fileOverride!.writeAsStringSync('{broken');
    expect((await Settings.load()).tabs, hasLength(1));
  });

  group('同時実行の衝突', () {
    test('PC は、他の PC タブが実行中なら開始できない。モバイルは影響を受けない', () {
      final hub = SessionHub(Settings());
      hub.addTab(CaptureMode.pc);
      hub.addTab(CaptureMode.ipad);
      final pc1 = hub.controllers[0];
      final pc2 = hub.controllers[1];
      final mobile = hub.controllers[2];
      expect(pc1.blocker, isNull);
      pc1.running = true;
      expect(pc2.blocker, EspError.pcBusy);
      expect(hub.pcBusyFor(pc2), isTrue);
      expect(hub.pcBusyFor(pc1), isFalse);
      expect(mobile.blocker, isNull);
      pc1.running = false;
      hub.dispose();
    });

    test('同じシリアルポートは、同時に2つのタブで使えない', () {
      final hub = SessionHub(Settings());
      hub.addTab();
      final a = hub.controllers[0]..s.mode = CaptureMode.ipad;
      final b = hub.controllers[1];
      a.s.serialPort = '/dev/ttyUSB0';
      b.s.serialPort = '/dev/ttyUSB0';
      a.running = true;
      expect(b.blocker, EspError.portInUse);
      b.s.serialPort = '/dev/ttyUSB1';
      expect(b.blocker, isNull);
      a.running = false;
      hub.dispose();
    });

    test('最後の1枚は閉じられない。閉じると、選択中のタブが範囲内に収まる', () {
      final hub = SessionHub(Settings());
      hub.closeTab(0);
      expect(hub.controllers, hasLength(1));
      hub.addTab();
      hub.addTab();
      expect(hub.current, 2);
      hub.closeTab(2);
      expect(hub.current, 1);
      expect(hub.settings.tabs, hasLength(2));
      hub.dispose();
    });
  });

  testWidgets('トグルの面は、切り替えの時に、次の項目へ滑って動く', (tester) async {
    var value = 'a';
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Center(
            child: SlideToggle<String>(
              segments: const [
                ToggleSegment('a', Text('Alpha')),
                ToggleSegment('b', Text('Beta')),
              ],
              selected: value,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    final thumb = find.byKey(const ValueKey('slide-toggle-thumb'));
    final left0 = tester.getTopLeft(thumb).dx;
    await tester.tap(find.text('Beta'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final mid = tester.getTopLeft(thumb).dx;
    await tester.pumpAndSettle();
    final left1 = tester.getTopLeft(thumb).dx;
    expect(value, 'b');
    expect(left1, greaterThan(left0));
    // 途中の位置が、元と先の間に有る（瞬間移動ではない）
    expect(mid, greaterThan(left0));
    expect(mid, lessThan(left1));
    // 先では、面が右の項目に重なる
    expect(
      tester.getRect(thumb).center.dx,
      closeTo(tester.getRect(find.text('Beta')).center.dx, 1.0),
    );
  });

  testWidgets('Ctrl+T でタブが増え、Ctrl+W で閉じる。最後の1枚は閉じない', (tester) async {
    final settings = Settings();
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    Future<void> ctrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    expect(settings.tabs, hasLength(1));
    await ctrl(LogicalKeyboardKey.keyT);
    expect(settings.tabs, hasLength(2));
    expect(settings.currentTab, 1);
    // 数値の入力欄にフォーカスがあっても効く
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await ctrl(LogicalKeyboardKey.keyT);
    expect(settings.tabs, hasLength(3));
    await ctrl(LogicalKeyboardKey.keyW);
    expect(settings.tabs, hasLength(2));
    await ctrl(LogicalKeyboardKey.keyW);
    expect(settings.tabs, hasLength(1));
    await ctrl(LogicalKeyboardKey.keyW);
    expect(settings.tabs, hasLength(1));
  });

  testWidgets('Ctrl+Tab で右隣、Ctrl+Shift+Tab で左隣のタブへ移る。端では反対側へ戻る', (
    tester,
  ) async {
    final settings = Settings()
      ..tabs = [SessionSettings(), SessionSettings(), SessionSettings()]
      ..currentTab = 0;
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    Future<void> press({required bool shift}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await press(shift: false);
    expect(settings.currentTab, 1);
    await press(shift: false);
    expect(settings.currentTab, 2);
    await press(shift: false);
    expect(settings.currentTab, 0, reason: '右端から左端へ戻る');
    await press(shift: true);
    expect(settings.currentTab, 2, reason: '左端から右端へ戻る');
    await press(shift: true);
    expect(settings.currentTab, 1);
    // 数値の入力欄にフォーカスがあっても効く（Tab の標準の動き＝次の入力欄へ移る、には取られない）
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await press(shift: false);
    expect(settings.currentTab, 2);
  });

  testWidgets('タブが1つのときの Ctrl+Tab は、何も起きない', (tester) async {
    final settings = Settings();
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(settings.currentTab, 0);
    expect(settings.tabs, hasLength(1));
  });

  testWidgets('Tab でモードが入れ替わり、← で左送り、→ で右送りになる', (tester) async {
    final settings = Settings();
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    final s = settings.tabs[0];
    expect(s.mode, CaptureMode.pc);
    await key(LogicalKeyboardKey.tab);
    expect(s.mode, CaptureMode.ipad);
    await key(LogicalKeyboardKey.tab);
    expect(s.mode, CaptureMode.pc);

    expect(s.turnDirection, TurnDirection.left);
    await key(LogicalKeyboardKey.arrowRight);
    expect(s.turnDirection, TurnDirection.right);
    await key(LogicalKeyboardKey.arrowRight);
    expect(s.turnDirection, TurnDirection.right, reason: '同じ方向は、そのまま');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(s.turnDirection, TurnDirection.left);
  });

  testWidgets('数値の入力欄にフォーカスがある間、← → は文字カーソルの移動に使われ、送り方向は変わらない', (tester) async {
    final settings = Settings();
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(settings.tabs[0].turnDirection, TurnDirection.left);
  });

  test('実行中のタブは、Tab・← → でも、モードと送り方向が変わらない', () {
    final hub = SessionHub(Settings());
    final c = hub.controllers[0];
    c.running = true;
    hub.toggleMode();
    hub.setTurnDirection(TurnDirection.right);
    expect(c.s.mode, CaptureMode.pc);
    expect(c.s.turnDirection, TurnDirection.left);
    c.running = false;
    hub.toggleMode();
    expect(c.s.mode, CaptureMode.ipad);
    hub.dispose();
  });

  test('Tab・← → は、今選んでいるタブだけを変える', () {
    final hub = SessionHub(Settings());
    hub.addTab(CaptureMode.pc);
    hub.select(0);
    hub.toggleMode();
    expect(hub.controllers[0].s.mode, CaptureMode.ipad);
    expect(hub.controllers[1].s.mode, CaptureMode.pc);
    hub.dispose();
  });

  testWidgets('Space で開始する（開始ボタンと同じ）。入力欄の編集中は、無視する', (tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 存在しないポートへの開始は、接続待ちで続く。開始したかどうかを、ボタンの「停止」で見分ける
    Settings make() => Settings()
      ..language = AppLanguage.ja
      ..tabs = [
        SessionSettings()
          ..mode = CaptureMode.ipad
          ..serialPort = '/nonexistent/ttyUSB9'
          ..startDelaySec = 0,
      ];

    final a = make();
    await tester.pumpWidget(KiriApp(settings: a));
    await tester.pump();
    expect(find.text('停止'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('停止'), findsOneWidget);
    // もう一度 Space で、停止する。外部プロセス（stty）の終わりを、実時間と仮の時間の両方で進めて待つ
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    for (var k = 0; k < 10; k++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('停止'), findsNothing);

    // 入力欄にフォーカスがある間は、開始しない
    await tester.pumpWidget(const SizedBox());
    final b = make();
    await tester.pumpWidget(KiriApp(settings: b));
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('停止'), findsNothing);
  });

  test('toggleRun は、開始ボタンと同じ。別の PC タブが実行中の PC タブは、開始しない', () {
    final hub = SessionHub(Settings());
    hub.addTab(CaptureMode.pc);
    final pc1 = hub.controllers[0]; // PC
    final pc2 = hub.controllers[1]; // PC
    pc1.running = true;
    hub.select(1);
    hub.toggleRun();
    expect(pc2.running, isFalse);
    expect(pc2.error, isNull, reason: '開始自体を、しない');
    hub.select(0);
    hub.toggleRun(); // 実行中なら、停止
    expect(pc1.cancelRequested, isTrue);
    pc1.running = false;
    hub.dispose();
  });

  testWidgets('シリアルポートのプルダウン: 枠付きで、選択肢を出し、選ぶと設定が変わる。未接続の値には印が付く', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = Settings()
      ..language = AppLanguage.ja
      ..tabs = [
        SessionSettings()
          ..mode = CaptureMode.ipad
          ..serialPort = '/dev/ttyUSB9',
      ];
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(find.byIcon(Icons.usb), findsOneWidget);
    // 接続されていない、保存済みの値には、「未接続」が付く
    expect(find.text('未接続'), findsWidgets);
    await tester.tap(find.byType(MenuAnchor));
    await tester.pumpAndSettle();
    // 開いた一覧で、選択中の行にだけ、チェックが出る。他の行は、同じ幅の空きを確保する
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '一覧の行が溢れない');
  });

  testWidgets('モードの切り替えで作り直されても、接続中のポートに「未接続」が一瞬も付かない', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => debugSetLastSerialPorts(null));
    Settings make() => Settings()
      ..language = AppLanguage.ja
      ..tabs = [
        SessionSettings()
          ..mode = CaptureMode.ipad
          ..serialPort = '/dev/ttyUSB9',
      ];

    // 前回の一覧に、接続中のポートが有る。作り直した直後の最初の1コマで、印が出ない
    debugSetLastSerialPorts(['/dev/ttyUSB9']);
    await tester.pumpWidget(KiriApp(settings: make()));
    expect(find.byIcon(Icons.usb), findsOneWidget);
    expect(find.text('未接続'), findsNothing);

    // 一度も一覧を読んでいない間も、印は付けない
    await tester.pumpWidget(const SizedBox());
    debugSetLastSerialPorts(null);
    await tester.pumpWidget(KiriApp(settings: make()));
    expect(find.byIcon(Icons.usb), findsOneWidget);
    expect(find.text('未接続'), findsNothing);
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 200)),
    );
  });

  testWidgets('ページ送りの方法を切り替えると、撮影後の待機秒数の欄が、その方法の値になる', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = Settings()
      ..language = AppLanguage.ja
      ..tabs = [
        SessionSettings()
          ..mode = CaptureMode.ipad
          ..afterShotWaitKeySec = 8
          ..afterShotWaitTapSec = 5,
      ];
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    String waitField() => tester
        .widgetList<TextField>(find.byType(TextField))
        .elementAt(2)
        .controller!
        .text;
    expect(waitField(), '8');
    await tester.tap(find.text('端をタップ'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(waitField(), '5');
    await tester.tap(find.text('矢印キー'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(waitField(), '8');
  });
}
