// 擬似の ESP32（疑似端末）を2つ使い、2つのモバイルタブが並行して進むことを確かめる。
// 擬似 ESP32 は、手元で次のスクリプトを2つ起動して用意する。無ければテストは飛ばす。
//   /tmp/kiri_fake/fake_esp.py <リンク> <ログ>   リンクは /tmp/kiri_fake/ttyA と ttyB
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiri/main.dart';

List<String> _lines(String path) =>
    File(path).existsSync() ? File(path).readAsLinesSync() : [];

void main() {
  final present =
      File('/tmp/kiri_fake/ttyA').existsSync() &&
      File('/tmp/kiri_fake/ttyB').existsSync();

  test('2つのモバイルタブが、別々のポートで並行して撮影できる', () async {
    final hub = SessionHub(Settings());
    hub.addTab();
    final a = hub.controllers[0];
    final b = hub.controllers[1];
    for (final c in [a, b]) {
      c.s
        ..mode = CaptureMode.ipad
        ..repeat = 3
        ..startDelaySec = 0
        ..afterShotWaitSec = 0;
    }
    a.s.serialPort = '/tmp/kiri_fake/ttyA';
    b.s.serialPort = '/tmp/kiri_fake/ttyB';
    File('/tmp/kiri_fake/a.log').writeAsStringSync('');
    File('/tmp/kiri_fake/b.log').writeAsStringSync('');

    final sw = Stopwatch()..start();
    final fa = a.start();
    final fb = b.start();
    // 同じポートを、実行中の別タブが使おうとすると拒まれる
    final c3 = SessionController(
      SessionSettings()..mode = CaptureMode.ipad,
      hub,
    )..s.serialPort = '/tmp/kiri_fake/ttyA';
    hub.controllers.add(c3);
    await c3.start();
    expect(c3.error, isA<EspException>());
    expect((c3.error as EspException).kind, EspError.portInUse);
    hub.controllers.remove(c3);

    await Future.wait([fa, fb]);
    final total = sw.elapsed;
    expect(a.error, isNull);
    expect(b.error, isNull);
    expect(a.progress, 3);
    expect(b.progress, 3);
    expect(
      _lines('/tmp/kiri_fake/a.log').where((l) => l.endsWith(' shot')),
      hasLength(3),
    );
    expect(
      _lines('/tmp/kiri_fake/b.log').where((l) => l.endsWith(' shot')),
      hasLength(3),
    );
    // 直列なら、1台あたり約2秒（ページ送り後の待機1秒×2）の2倍以上かかる。並行なら、1台分に近い
    // ignore: avoid_print
    print('2タブ並行の所要: ${total.inMilliseconds} ms');
    expect(total, lessThan(const Duration(seconds: 8)));
    hub.dispose();
  }, skip: present ? false : '擬似 ESP32 が無い');
}
