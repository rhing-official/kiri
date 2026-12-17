// 画面を描いて PNG に書き出す。見た目を自分の目で確かめる為のテスト。
// 出力先は /tmp/kiri_render/。日本語フォントは、システムの Noto Sans CJK を読み込む
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri/main.dart';

Future<List<int>> _pixels(WidgetTester tester, GlobalKey key) async {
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

Future<void> _snap(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory('/tmp/kiri_render').createSync(recursive: true);
    File(
      '/tmp/kiri_render/$name.png',
    ).writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  const fontFile = '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc';
  final hasFont = File(fontFile).existsSync();

  Future<void> loadFont() async {
    final bytes = File(fontFile).readAsBytesSync();
    final loader = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    final icons = File(
      '/home/rhing/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    ).readAsBytesSync();
    final il = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(icons)));
    await il.load();
  }

  Future<void> pump(
    WidgetTester tester,
    SessionHub hub,
    GlobalKey key,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: KiriApp(settings: hub.settings),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('ホバーしても、吹き出しの文字も、半透明の重ね色も出ない', (tester) async {
    if (hasFont) await tester.runAsync(loadFont);
    addTearDown(tester.view.reset);
    Settings.fileOverride = File('/tmp/kiri_render/settings.json');
    final settings = Settings()..language = AppLanguage.ja;
    settings.tabs = [
      SessionSettings()..mode = CaptureMode.pc,
      SessionSettings()..mode = CaptureMode.ipad,
      SessionSettings()..mode = CaptureMode.ipad,
    ];
    settings.currentTab = 1;
    final hub = SessionHub(settings);
    final key = GlobalKey();
    await pump(tester, hub, key, const Size(520, 640));
    final base = await _pixels(tester, key);

    final targets = <String, Finder>{
      '最小化': find.byIcon(Icons.remove),
      '閉じる': find.byIcon(Icons.close).first,
      '未選択のトグル': find.text('English'),
      '未選択のタブ': find.text('モバイル 2'),
      'タブの×': find.byIcon(Icons.close).at(1),
      'タブを追加': find.text('タブを追加'),
      '数値の矢印': find.byIcon(Icons.arrow_drop_up).first,
      'ポート更新': find.byIcon(Icons.refresh),
      '開始ボタン': find.byIcon(Icons.play_arrow),
    };
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final e in targets.entries) {
      expect(e.value, findsWidgets, reason: e.key);
      await mouse.moveTo(tester.getCenter(e.value.first));
      // ホバーの反映には、1フレーム進めてから、アニメーションと吹き出しが出る時間を越えて待つ。
      // 先に1フレーム進めないと、ホバー効果が有っても画素が変わらず、検出できない
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Tooltip), findsNothing, reason: '${e.key}: 吹き出し');
      final now = await _pixels(tester, key);
      expect(now, base, reason: '${e.key}: ホバーで見た目が変わった');
    }
    expect(tester.takeException(), isNull);
    Settings.fileOverride = null;
  });

  for (final size in const [Size(520, 640), Size(300, 480)]) {
    testWidgets('タブ画面を描く ${size.width.toInt()}x${size.height.toInt()}', (
      tester,
    ) async {
      if (hasFont) await tester.runAsync(loadFont);
      addTearDown(tester.view.reset);
      Settings.fileOverride = File('/tmp/kiri_render/settings.json');
      final settings = Settings()..language = AppLanguage.ja;
      settings.tabs = [
        SessionSettings()..mode = CaptureMode.pc,
        SessionSettings()..mode = CaptureMode.ipad,
        SessionSettings()..mode = CaptureMode.ipad,
      ];
      settings.currentTab = 1;
      final hub = SessionHub(settings);
      final key = GlobalKey();
      await pump(tester, hub, key, size);
      await _snap(tester, key, 'mobile_${size.width.toInt()}');
      expect(find.text('モバイル 1'), findsWidgets);
      expect(find.text('モバイル 2'), findsWidgets);
      expect(find.text('コンピューター'), findsWidgets);
      expect(find.byType(MenuAnchor), findsOneWidget);
      // トグルの選択中に、チェックアイコンは付けない（滑る面が選択を示す）
      expect(find.byIcon(Icons.check), findsNothing);
      // 上部バーのアイコンは、窓の右端に寄っている。閉じるボタン（幅48、アイコンは中央）の
      // 右端が、窓の右端に一致する
      final close = tester.getRect(
        find.ancestor(
          of: find.byIcon(Icons.close).last,
          matching: find.byType(IconButton),
        ),
      );
      expect(close.right, closeTo(size.width, 0.5));
      expect(close.top, closeTo(0, 8)); // タブ帯と同じ、窓の上端の列
      expect(tester.takeException(), isNull);
      Settings.fileOverride = null;
    });
  }

  testWidgets('ポートの一覧を開いた画面を描く', (tester) async {
    if (hasFont) await tester.runAsync(loadFont);
    addTearDown(tester.view.reset);
    Settings.fileOverride = File('/tmp/kiri_render/settings.json');
    final settings = Settings()
      ..language = AppLanguage.ja
      ..tabs = [SessionSettings()..mode = CaptureMode.ipad];
    final hub = SessionHub(settings);
    final key = GlobalKey();
    await pump(tester, hub, key, const Size(520, 1000));
    await tester.tap(find.byType(MenuAnchor));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // 開いた一覧は、枠と、左端も幅も一致する（窓が低く、設定の部分が縮小されていても）
    final field = tester.getRect(
      find
          .ancestor(
            of: find.byIcon(Icons.usb),
            matching: find.byType(Container),
          )
          .first,
    );
    final item = tester.getRect(find.byType(MenuItemButton));
    expect(item.left, closeTo(field.left, 1));
    expect(item.width, closeTo(field.width, 1));
    await _snap(tester, key, 'port_open');
    expect(tester.takeException(), isNull, reason: '一覧の行が溢れない');
    Settings.fileOverride = null;
  });
}
