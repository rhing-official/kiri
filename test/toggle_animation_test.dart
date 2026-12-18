import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri/main.dart';

void main() {
  // 実アプリの3つのトグル（言語・モード・送り方向）で、面が、急に動かず、滑って見える進み方をする。
  // 80ms で 30% 未満、210ms で 30〜70%。以前の easeOutCubic 220ms は 80ms で 75% 進み、一瞬に見えた
  testWidgets('実アプリで、トグルの面が滑る', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('kiri_anim');
    Settings.fileOverride = File('${tmp.path}/settings.json');
    addTearDown(() {
      Settings.fileOverride = null;
      tmp.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = Settings()..language = AppLanguage.ja;
    await tester.pumpWidget(KiriApp(settings: settings));
    await tester.pump();
    final thumbs = find.byKey(const ValueKey('slide-toggle-thumb'));
    expect(thumbs, findsNWidgets(3));
    for (final i in [1, 2, 0]) {
      // モバイルのモードでは、ページ送りの方法のトグルが、送り方向の手前に入る（3番目が方法、4番目が方向）
      final thumb = i == 2 ? thumbs.at(3) : thumbs.at(i);
      final before = tester.getTopLeft(thumb).dx;
      // 各トグルの、未選択の項目をタップする
      final labels = [
        find.text('English'),
        find.text('モバイル'),
        find.text('右送り'),
      ];
      await tester.tap(labels[i]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final early = tester.getTopLeft(thumb).dx;
      await tester.pump(const Duration(milliseconds: 130));
      final mid = tester.getTopLeft(thumb).dx;
      await tester.pumpAndSettle();
      final after = tester.getTopLeft(thumb).dx;
      expect((early - before) / (after - before), lessThan(0.3));
      expect((mid - before) / (after - before), inInclusiveRange(0.3, 0.7));
    }
  });

  // 実機（この PC の GNOME は enable-animations が false）では、Flutter が「アニメーション無効」と受け取り、
  // AnimationController の時間を 0.05 倍にして、420ms が 1 フレームになった。
  // テストでも、その設定を再現して、トグルが滑ることを確かめる
  testWidgets('OS がアニメーション無効でも、トグルの面は滑る', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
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
    final before = tester.getTopLeft(thumb).dx;
    await tester.tap(find.text('Beta'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final early = tester.getTopLeft(thumb).dx;
    await tester.pump(const Duration(milliseconds: 130));
    final mid = tester.getTopLeft(thumb).dx;
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(thumb).dx;
    expect((early - before) / (after - before), lessThan(0.3));
    expect((mid - before) / (after - before), inInclusiveRange(0.3, 0.7));
  });

  // 押している間も、トグルは白くならない。以前は InkWell の押下効果が、押した項目を白く塗った
  testWidgets('押している間も、トグルの見た目は変わらない', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: key,
          child: Scaffold(
            body: Center(
              child: SlideToggle<String>(
                segments: const [
                  ToggleSegment('a', Text('Alpha')),
                  ToggleSegment('b', Text('Beta')),
                ],
                selected: 'a',
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    Future<List<int>> pixels() async {
      late List<int> bytes;
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        bytes = data!.buffer.asUint8List().toList();
      });
      return bytes;
    }

    final base = await pixels();
    final press = await tester.startGesture(
      tester.getCenter(find.text('Beta')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(await pixels(), base, reason: '押している間に見た目が変わった');
    await press.cancel();
  });

  // モードの切り替えで出入りする範囲（撮影後の待機・ポート）が、滑って出入りする。
  // OS がアニメーションを無効にしていても動く。見えない間は、中身を作らない
  testWidgets('モードの切り替えで、出入りする範囲が滑る', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final tmp = Directory.systemTemp.createTempSync('kiri_reveal');
    Settings.fileOverride = File('${tmp.path}/settings.json');
    addTearDown(() {
      Settings.fileOverride = null;
      tmp.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      KiriApp(settings: Settings()..language = AppLanguage.ja),
    );
    await tester.pump();

    final turn = find.text('左送り');
    expect(find.text('撮影後の待機秒数'), findsNothing); // PC のとき、中身は無い
    final y0 = tester.getCenter(turn).dy;

    // PC → モバイル: 範囲が広がり、下の項目が、押し下げられる
    await tester.tap(find.text('モバイル').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final early = tester.getCenter(turn).dy;
    await tester.pump(const Duration(milliseconds: 120));
    final mid = tester.getCenter(turn).dy;
    final blurredMid = find
        .descendant(
          of: find.byType(SlideReveal),
          matching: find.byType(ImageFiltered),
        )
        .evaluate()
        .length;
    await tester.pumpAndSettle();
    final y1 = tester.getCenter(turn).dy;
    expect(find.text('撮影後の待機秒数'), findsOneWidget);
    expect(y1, greaterThan(y0 + 50));
    expect(early, inExclusiveRange(y0, y1), reason: '動き出している');
    expect(mid, inExclusiveRange(early, y1), reason: '途中で、止まらずに進む');
    expect((mid - y0) / (y1 - y0), inInclusiveRange(0.2, 0.8));
    // 出入りの途中は、中身がぼやけている。終わると、ぼかしは無い
    expect(blurredMid, 1, reason: '途中は、ぼやけている');
    expect(
      find.descendant(
        of: find.byType(SlideReveal),
        matching: find.byType(ImageFiltered),
      ),
      findsNothing,
      reason: '終わると、ぼかしは無い',
    );

    // モバイル → PC: 逆に、収まる
    await tester.tap(find.text('コンピューター').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final back = tester.getCenter(turn).dy;
    expect(
      find.descendant(
        of: find.byType(SlideReveal),
        matching: find.byType(ImageFiltered),
      ),
      findsOneWidget,
      reason: '収納の途中も、ぼやけている',
    );
    expect(back, inExclusiveRange(y0, y1), reason: '収納も、滑る');
    await tester.pumpAndSettle();
    expect(tester.getCenter(turn).dy, closeTo(y0, 0.5));
    expect(find.text('撮影後の待機秒数'), findsNothing);
  });

  // 言語やモードの切り替えで書き換わる文字は、滲んで入れ替わる。OS がアニメーションを無効にしていても動く
  group('滲んで書き換わる文字', () {
    Widget host(String text, Object? key) => MaterialApp(
      home: Scaffold(
        body: Center(child: BleedText(text, bleedKey: key)),
      ),
    );

    testWidgets('bleedKey が変わると、新旧の文字が重なって、やがて新しい文字だけになる', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(host('リピート回数', 'ja'));
      expect(find.text('リピート回数'), findsOneWidget);
      await tester.pumpWidget(host('Repeat count', 'en'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('リピート回数'), findsOneWidget, reason: '古い文字が、まだ残る');
      expect(
        find.text('Repeat count'),
        findsOneWidget,
        reason: '新しい文字が、もう出ている',
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('リピート回数'), findsOneWidget, reason: '420ms の間は、残る');
      await tester.pumpAndSettle();
      expect(find.text('リピート回数'), findsNothing);
      expect(find.text('Repeat count'), findsOneWidget);
    });

    testWidgets('bleedKey が同じなら、数字の増える進捗などは、すぐに入れ替わる', (tester) async {
      await tester.pumpWidget(host('1 / 10 枚', 'ja'));
      await tester.pumpWidget(host('2 / 10 枚', 'ja'));
      await tester.pump();
      expect(find.text('1 / 10 枚'), findsNothing);
      expect(find.text('2 / 10 枚'), findsOneWidget);
    });

    testWidgets('bleedKey が null なら、いつもすぐに入れ替わる', (tester) async {
      await tester.pumpWidget(host('a', null));
      await tester.pumpWidget(host('b', null));
      await tester.pump();
      expect(find.text('a'), findsNothing);
    });

    testWidgets('実アプリ: 言語を切り替えると、全ての文言が滲み、終わると新しい言語だけになる', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final tmp = Directory.systemTemp.createTempSync('kiri_bleed');
      Settings.fileOverride = File('${tmp.path}/settings.json');
      addTearDown(() {
        Settings.fileOverride = null;
        tmp.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(900, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = Settings()
        ..language = AppLanguage.ja
        ..tabs = [SessionSettings()..mode = CaptureMode.ipad];
      await tester.pumpWidget(KiriApp(settings: settings));
      await tester.pump();

      const jaTexts = [
        'リピート回数',
        '開始までの秒数',
        '撮影後の待機秒数',
        'シリアルポート',
        '左送り',
        '右送り',
        '開始',
        'タブを追加',
        'コンピューター',
        'モバイル',
      ];
      const enTexts = [
        'Repeat count',
        'Start delay (sec)',
        'Wait after shot (sec)',
        'Serial port',
        'Turn left',
        'Turn right',
        'Start',
        'Add tab',
        'Computer',
        'Mobile',
      ];
      for (final s in jaTexts) {
        expect(find.text(s), findsWidgets, reason: s);
      }
      await tester.tap(find.text('English'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      for (var i = 0; i < jaTexts.length; i++) {
        expect(
          find.text(jaTexts[i]),
          findsWidgets,
          reason: '${jaTexts[i]}: 古い文字が残る',
        );
        expect(
          find.text(enTexts[i]),
          findsWidgets,
          reason: '${enTexts[i]}: 新しい文字が出る',
        );
      }
      await tester.pumpAndSettle();
      for (var i = 0; i < jaTexts.length; i++) {
        expect(find.text(jaTexts[i]), findsNothing, reason: jaTexts[i]);
        expect(find.text(enTexts[i]), findsWidgets, reason: enTexts[i]);
      }
    });

    testWidgets('実アプリ: モードを切り替えると、タブの名前だけが滲んで書き換わる', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final tmp = Directory.systemTemp.createTempSync('kiri_bleed2');
      Settings.fileOverride = File('${tmp.path}/settings.json');
      addTearDown(() {
        Settings.fileOverride = null;
        tmp.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(900, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        KiriApp(settings: Settings()..language = AppLanguage.ja),
      );
      await tester.pump();
      // PC のタブ名と、モードのトグルの「コンピューター」で、2つ
      expect(find.text('コンピューター'), findsNWidgets(2));
      await tester.tap(find.text('モバイル').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      // 切り替え中は、古いタブ名が残る（トグルの文字は、変わらないので1つ）
      expect(find.text('コンピューター'), findsNWidgets(2));
      await tester.pumpAndSettle();
      expect(find.text('コンピューター'), findsNWidgets(1));
    });
  });
}
