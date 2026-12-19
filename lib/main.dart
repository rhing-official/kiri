import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

// ─────────────────────────────────────────
//  エントリポイント
// ─────────────────────────────────────────
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  // 標準のタイトルバーは隠し、自前の上部バー（_WindowBar）にする。
  // 垂直タブ帯を、最小化などのアイコンの列まで伸ばして、画面の上端から下端まで使う為。dolce と同じ作り
  await windowManager.waitUntilReadyToShow(
    const WindowOptions(titleBarStyle: TitleBarStyle.hidden),
    () async {
      await windowManager.show();
      await windowManager.focus();
    },
  );
  await _ensureYdotoold();
  final settings = await Settings.load();
  runApp(KiriApp(settings: settings));
}

Future<void> _ensureYdotoold() async {
  final check = await Process.run('pgrep', ['ydotoold']);
  if (check.stdout.toString().trim().isEmpty) {
    await Process.start('ydotoold', []);
    await Future.delayed(const Duration(milliseconds: 500));
  }
}

// ─────────────────────────────────────────
//  保存先パス
// ─────────────────────────────────────────
Future<String> _screenshotDir() async {
  final home = Platform.environment['HOME'] ?? '/tmp';
  final dir = Directory(p.join(home, 'ピクチャ', 'スクリーンショット'));
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir.path;
}

final _kiriFileRegExp = RegExp(r'^kiri-(\d+)\.png$');

Future<String> _nextScreenshotPath(String dir) async {
  var maxIndex = 0;
  await for (final entity in Directory(dir).list()) {
    if (entity is! File) continue;
    final match = _kiriFileRegExp.firstMatch(p.basename(entity.path));
    if (match == null) continue;
    final n = int.parse(match.group(1)!);
    if (n > maxIndex) maxIndex = n;
  }
  return p.join(dir, 'kiri-${maxIndex + 1}.png');
}

// ─────────────────────────────────────────
//  スクリーンショット取得（ウィンドウ単位）
// ─────────────────────────────────────────
Future<String?> takeScreenshot({
  VoidCallback? onHide,
  VoidCallback? onShow,
}) async {
  final dir = await _screenshotDir();
  final path = await _nextScreenshotPath(dir);

  // kiriを隠すと、直前まで裏にあったウィンドウへフォーカスが自動的に移る。
  // その状態で -w(アクティブウィンドウ) を撮ることで対象ウィンドウの自動選択を実現する。
  onHide?.call();
  await Future.delayed(const Duration(milliseconds: 300));

  final result = await Process.run('gnome-screenshot', ['-w', '-f', path]);

  await Future.delayed(const Duration(milliseconds: 100));
  onShow?.call();

  return result.exitCode == 0 ? path : null;
}

// ─────────────────────────────────────────
//  設定（~/.config/kiri/settings.json に保存）
// ─────────────────────────────────────────
enum CaptureMode { pc, ipad }

enum TurnDirection { left, right }

// モバイルのページ送りの方法。key は矢印キー、tap は画面の端のタップ。
// BookWalker は矢印キーも PageDown も Space も受け付けず、端のタップだけでめくれる
enum TurnMethod { key, tap }

enum AppLanguage { ja, en }

// ESP32 通信のエラー種別（表示文言は Strings 側で言語ごとに決める）
enum EspError {
  portOpen,
  notConnected,
  reply,
  // 以下の2つは ESP32 との通信ではなく、タブ同士の同時実行の衝突を表す。
  // 例外の運び方（種別だけ投げて、文言は Strings が決める）を揃えるため、同じ型を使う
  pcBusy,
  portInUse,
}

class EspException implements Exception {
  final EspError kind;
  final String detail;
  EspException(this.kind, [this.detail = '']);
  @override
  String toString() => 'EspException($kind, $detail)';
}

// 画面の文言（日本語 / English）。新規パッケージを使わない簡易ローカライズ
class Strings {
  final AppLanguage language;
  final bool _en;
  const Strings(this.language) : _en = language == AppLanguage.en;

  String get modePc => _en ? 'Computer' : 'コンピューター';
  String get modeMobile => _en ? 'Mobile' : 'モバイル';
  String get repeat => _en ? 'Repeat count' : 'リピート回数';
  String get startDelay => _en ? 'Start delay (sec)' : '開始までの秒数';
  String get afterShotWait => _en ? 'Wait after shot (sec)' : '撮影後の待機秒数';
  String get afterShotNote => _en
      ? 'The device ignores page turns unless you wait 7+ seconds after a shot'
      : 'モバイル端末は撮影後 7 秒以上空けないとページ送りが効きません';
  String get afterTapWait => _en ? 'Wait after tap (sec)' : 'タップ後の待機秒数';
  String get turnByKey => _en ? 'Arrow key' : '矢印キー';
  String get turnByTap => _en ? 'Tap edge' : '端をタップ';
  String get turnLeft => _en ? 'Turn left' : '左送り';
  String get turnRight => _en ? 'Turn right' : '右送り';
  String get serialPort => _en ? 'Serial port' : 'シリアルポート';
  String get portMissing => _en ? 'Not connected' : '未接続';
  String get addTab => _en ? 'Add tab' : 'タブを追加';
  String get pcBusyNote => _en
      ? 'Another Computer tab is running. Only one can run at a time'
      : '別のコンピューターのタブが実行中です。同時に動かせるのは1つだけです';
  String tabTitle(CaptureMode mode, int number, int total) {
    final name = mode == CaptureMode.pc ? modePc : modeMobile;
    return total > 1 ? '$name $number' : name;
  }

  String get start => _en ? 'Start' : '開始';
  String get stop => _en ? 'Stop' : '停止';
  String progress(int done, int total) =>
      _en ? '$done / $total shots' : '$done / $total 枚';

  String error(Object e) {
    if (e is EspException) {
      switch (e.kind) {
        case EspError.portOpen:
          return _en
              ? 'Cannot open serial port: ${e.detail} (check the ESP32 connection)'
              : 'シリアルポートを開けません: ${e.detail}（ESP32 の接続を確認してください）';
        case EspError.notConnected:
          return _en
              ? 'ESP32 is not connected to the mobile device (check Bluetooth pairing on the device)'
              : 'ESP32 がモバイル端末に接続されていません（端末の Bluetooth とペアリングを確認）';
        case EspError.reply:
          return 'ESP32: ${e.detail}';
        case EspError.pcBusy:
          return _en ? 'Another Computer tab is running' : '別のコンピューターのタブが実行中です';
        case EspError.portInUse:
          return _en
              ? 'Another tab is using this serial port: ${e.detail}'
              : '別のタブがこのシリアルポートを使用中です: ${e.detail}';
      }
    }
    if (e is TimeoutException) {
      return _en ? 'No response from the ESP32' : 'ESP32 から応答がありません';
    }
    return '$e';
  }
}

// 1タブ分の設定。タブごとに、モード・回数・待機・送り方向・ESP32 のポートを持つ
class SessionSettings {
  CaptureMode mode = CaptureMode.pc;
  int repeat = 100;
  int startDelaySec = 3;
  TurnDirection turnDirection = TurnDirection.left; // 日本の書籍は左送りで進む
  TurnMethod turnMethod = TurnMethod.key;
  // 撮影後の待機秒数は、ページ送りの方法ごとに持つ。iPad は撮影後7秒以上空けないと
  // キーが効かない。端のタップ（BLE マウス）にも、同じ余裕を取る。
  int afterShotWaitKeySec = 8;
  int afterShotWaitTapSec = 8;

  // 「端をタップ」の後、次の撮影までの待機秒数。iPad のポインターは、最後の操作から
  // 数秒、画面に出たままで、次の撮影に写り込む。理想は、ポインターを出さずにタップすること。
  // だが、BLE マウスは相対移動しか送れず、出た後に消すことも出来ない。ポインタコントロール
  // の色を「なし」にしても灰色のポインターが写り、自動非表示の秒数も設定で変えられない。
  // そのため、消えるまで待つ作りにした。結果、タップで送る時は、1枚あたり、矢印キーより長くなる。
  // 4秒は実測した値ではないので、写り込みが残る、または余る時は、各自で調整する。
  int afterTapWaitSec = 4;

  // いま選んでいるページ送りの方法の秒数。画面と撮影は、こちらを読み書きする
  int get afterShotWaitSec => turnMethod == TurnMethod.tap
      ? afterShotWaitTapSec
      : afterShotWaitKeySec;
  set afterShotWaitSec(int v) {
    if (turnMethod == TurnMethod.tap) {
      afterShotWaitTapSec = v;
    } else {
      afterShotWaitKeySec = v;
    }
  }
  String serialPort = '/dev/ttyUSB0';

  SessionSettings();

  // 値が不正な項目は既定値のまま（読み込み側が壊れた設定で落ちないようにする）
  factory SessionSettings.fromJson(Map json) {
    final s = SessionSettings();
    s.mode = CaptureMode.values.asNameMap()[json['mode']] ?? s.mode;
    s.turnDirection =
        TurnDirection.values.asNameMap()[json['turnDirection']] ??
        s.turnDirection;
    s.turnMethod =
        TurnMethod.values.asNameMap()[json['turnMethod']] ?? s.turnMethod;
    int? positive(String key, int min) {
      final v = json[key];
      return v is num && v >= min ? v.toInt() : null;
    }

    s.repeat = positive('repeat', 1) ?? s.repeat;
    s.startDelaySec = positive('startDelaySec', 0) ?? s.startDelaySec;
    // 方法ごとに分ける前の設定は、1つの値だった。選んでいた方法の値として引き継ぐ
    s.afterShotWaitSec = positive('afterShotWaitSec', 0) ?? s.afterShotWaitSec;
    s.afterShotWaitKeySec =
        positive('afterShotWaitKeySec', 0) ?? s.afterShotWaitKeySec;
    s.afterShotWaitTapSec =
        positive('afterShotWaitTapSec', 0) ?? s.afterShotWaitTapSec;
    s.afterTapWaitSec = positive('afterTapWaitSec', 0) ?? s.afterTapWaitSec;
    final port = json['serialPort'];
    if (port is String && port.isNotEmpty) s.serialPort = port;
    return s;
  }

  Map<String, Object> toJson() => {
    'mode': mode.name,
    'repeat': repeat,
    'startDelaySec': startDelaySec,
    'turnDirection': turnDirection.name,
    'turnMethod': turnMethod.name,
    'afterShotWaitKeySec': afterShotWaitKeySec,
    'afterShotWaitTapSec': afterShotWaitTapSec,
    'afterTapWaitSec': afterTapWaitSec,
    'serialPort': serialPort,
  };
}

class Settings {
  // 設定ファイルが無い初回は、OS の言語が日本語なら日本語、それ以外は English
  AppLanguage language = Platform.localeName.startsWith('ja')
      ? AppLanguage.ja
      : AppLanguage.en;
  List<SessionSettings> tabs = [SessionSettings()];
  int currentTab = 0;

  /// 保存先を差し替えたい時（テスト）に使う。null なら既定の場所
  static File? fileOverride;

  static File _file() {
    if (fileOverride != null) return fileOverride!;
    final env = Platform.environment;
    final base =
        env['XDG_CONFIG_HOME'] ?? p.join(env['HOME'] ?? '/tmp', '.config');
    return File(p.join(base, 'kiri', 'settings.json'));
  }

  // ファイルが無い・壊れている場合は既定値で起動する
  static Future<Settings> load() async {
    final s = Settings();
    try {
      final json = jsonDecode(await _file().readAsString());
      if (json is! Map) return s;
      s.language =
          AppLanguage.values.asNameMap()[json['language']] ?? s.language;
      final tabs = json['tabs'];
      if (tabs is List) {
        final parsed = [
          for (final t in tabs)
            if (t is Map) SessionSettings.fromJson(t),
        ];
        if (parsed.isNotEmpty) s.tabs = parsed;
      } else {
        // タブ導入前の旧形式は、最上位のキーを1つ目のタブとして引き継ぐ
        s.tabs = [SessionSettings.fromJson(json)];
      }
      final cur = json['currentTab'];
      if (cur is int && cur >= 0 && cur < s.tabs.length) s.currentTab = cur;
    } catch (_) {}
    return s;
  }

  Future<void> save() async {
    try {
      final file = _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'language': language.name,
          'currentTab': currentTab,
          'tabs': [for (final t in tabs) t.toJson()],
        }),
      );
    } catch (_) {}
  }
}

// 開始ボタンと、選択中のトグルが共有する緑。両者の色が食い違わないよう、1か所で持つ
const _kStartGreen = Color(0xFF2A4A2A);

// ボタンのホバー時の重ね色だけを消す。IconButton は、color を渡すと、その色から
// ホバーの重ね色を自分で作り、テーマより優先する。そのため、color を渡す所では style にも渡す。ほかの状態（押す・フォーカス）は null で標準に任せる
final _noHoverStyle = ButtonStyle(
  overlayColor: WidgetStateProperty.resolveWith(
    (states) =>
        states.contains(WidgetState.hovered) ? Colors.transparent : null,
  ),
);

// 固定シーケンス設定（書籍撮影を想定：撮影→待機→ページめくり）
const _fixedWaitMs = 300;
const _ipadAfterTurnMs = 1000; // ページ送り後の描画待ち

// 100ms刻みで isCancelled を確認しながら待つ。最後まで待てたら true、中断されたら false
Future<bool> _sleepCancellable(
  Duration duration,
  bool Function() isCancelled,
) async {
  final deadline = DateTime.now().add(duration);
  while (DateTime.now().isBefore(deadline)) {
    if (isCancelled()) return false;
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return !isCancelled();
}

// ─────────────────────────────────────────
//  連続撮影シーケンス（screenshot → wait → key を repeat 回）
// ─────────────────────────────────────────
Future<void> runCaptureSequence({
  required int repeat,
  required String sendKey, // ydotool のキー名（'Left' / 'Right'）
  int startDelaySec = 0,
  required bool Function() isCancelled,
  VoidCallback? onHide,
  VoidCallback? onShow,
  void Function(int index)? onShot,
}) async {
  // 開始までの待機。kiriを隠して撮影対象を操作できるようにする
  if (startDelaySec > 0) {
    onHide?.call();
    if (!await _sleepCancellable(
      Duration(seconds: startDelaySec),
      isCancelled,
    )) {
      onShow?.call();
      return;
    }
  }

  for (var i = 0; i < repeat; i++) {
    if (isCancelled()) return;

    await takeScreenshot(onHide: onHide, onShow: onShow);
    onShot?.call(i + 1);

    if (isCancelled()) return;
    await Future.delayed(const Duration(milliseconds: _fixedWaitMs));

    if (isCancelled()) return;
    await Process.run('ydotool', ['key', sendKey]);
  }
}

// ─────────────────────────────────────────
//  ESP32（BLEキーボード）とのシリアル通信
//  命令: status / right / left / tapleft / tapright / shot / release / esc（1行1コマンド）
//  返答: ok / error: ... / connected / disconnected（1行）
// ─────────────────────────────────────────
class EspSerial {
  final String port;
  EspSerial(this.port);

  RandomAccessFile? _out;
  StreamSubscription<List<int>>? _sub;
  final _lines = StreamController<String>.broadcast();
  var _buf = '';

  Future<void> open() async {
    if (_out != null) return;
    final r = await Process.run('stty', [
      '-F',
      port,
      '115200',
      'raw',
      '-echo',
      '-hupcl',
      'clocal',
      'cread',
    ]);
    if (r.exitCode != 0) {
      throw EspException(EspError.portOpen, port);
    }
    final file = File(port);
    _sub = file.openRead().listen(_onData, onError: (_) {});
    _out = file.openSync(mode: FileMode.writeOnly); // ttyはシーク不可なので append は使えない
  }

  void _onData(List<int> data) {
    _buf += utf8.decode(data, allowMalformed: true);
    var i = _buf.indexOf('\n');
    while (i >= 0) {
      final line = _buf.substring(0, i).trim();
      _buf = _buf.substring(i + 1);
      if (line.isNotEmpty) _lines.add(line);
      i = _buf.indexOf('\n');
    }
  }

  static bool _isReply(String l) =>
      l == 'ok' ||
      l == 'connected' ||
      l == 'disconnected' ||
      l.startsWith('error');

  // 命令を送り、返答の1行を返す。error 返答は例外、返答なしは TimeoutException
  Future<String> send(
    String cmd, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    await open();
    final reply = _lines.stream.firstWhere(_isReply).timeout(timeout);
    try {
      _out!.writeStringSync('$cmd\n');
    } catch (_) {
      reply.ignore();
      rethrow;
    }
    final line = await reply;
    if (line.startsWith('error')) throw EspException(EspError.reply, line);
    return line;
  }

  // ポートを開くと ESP32 が再起動して iPad に再接続するため、connected になるまで待つ
  Future<void> ensureConnected(bool Function() isCancelled) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(deadline)) {
      if (isCancelled()) return;
      try {
        final r = await send(
          'status',
          timeout: const Duration(milliseconds: 800),
        );
        if (r == 'connected') return;
      } on TimeoutException {
        // 起動直後は返答がないので再試行する
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
    throw EspException(EspError.notConnected);
  }

  // 読み取り待ちのストリームは cancel の完了を待つと戻らないので、待たずに閉じる
  void close() {
    _sub?.cancel();
    _out?.closeSync();
    _lines.close();
    _sub = null;
    _out = null;
  }
}

// ─────────────────────────────────────────
//  iPad 連続撮影（shot → 待機 → ページ送り を repeat 回）
//  撮影後は 7 秒以上空けないと iPad がキーを受け付けない（実機で確認）
// ─────────────────────────────────────────
Future<void> runIpadSequence({
  required EspSerial esp,
  required int repeat,
  required TurnDirection turn,
  TurnMethod turnMethod = TurnMethod.key,
  required int afterShotWaitSec,
  int afterTapWaitSec = 4,
  int startDelaySec = 0,
  required bool Function() isCancelled,
  void Function(int index)? onShot,
}) async {
  await esp.ensureConnected(isCancelled);
  if (isCancelled()) return;

  if (!await _sleepCancellable(Duration(seconds: startDelaySec), isCancelled)) {
    return;
  }

  for (var i = 0; i < repeat; i++) {
    if (isCancelled()) return;

    await esp.send('shot');
    onShot?.call(i + 1);

    // 最後の1枚の後は、待機もページ送りも不要
    if (i == repeat - 1) return;
    if (!await _sleepCancellable(
      Duration(seconds: afterShotWaitSec),
      isCancelled,
    )) {
      return;
    }

    final byTap = turnMethod == TurnMethod.tap;
    await esp.send(byTap ? 'tap${turn.name}' : turn.name);
    if (!await _sleepCancellable(
      byTap
          ? Duration(seconds: afterTapWaitSec)
          : const Duration(milliseconds: _ipadAfterTurnMs),
      isCancelled,
    )) {
      return;
    }
  }
}

// ─────────────────────────────────────────
//  セッション（1タブ＝1つの撮影の流れ）と、タブ全体の管理
// ─────────────────────────────────────────

// PC モードの撮影は kiri 自身を隠して行う。モバイルのタブは、最小化中は見えないが、
// 裏で動き続け、進捗は復元後に見える
void _hide() => windowManager.minimize();

void _show() async {
  await Future.delayed(const Duration(milliseconds: 200));
  windowManager.restore();
}

/// 1タブ分の実行状態。画面（Widget）の外に持つので、タブを切り替えても、
/// 実行中の撮影は止まらず、進捗も保たれる
class SessionController extends ChangeNotifier {
  SessionController(this.s, this.hub);

  final SessionSettings s;
  final SessionHub hub;
  EspSerial? _esp;
  bool running = false;
  bool cancelRequested = false;
  int progress = 0;
  Object? error;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 開始できない理由。無ければ null
  EspError? get blocker => hub.blockerFor(this);

  Future<void> start() async {
    if (running) return;
    final b = blocker;
    if (b != null) {
      error = EspException(b, s.serialPort);
      _notify();
      return;
    }
    running = true;
    cancelRequested = false;
    progress = 0;
    error = null;
    _notify();

    void onShot(int index) {
      progress = index;
      _notify();
    }

    try {
      if (s.mode == CaptureMode.ipad) {
        if (_esp?.port != s.serialPort) {
          _esp?.close();
          _esp = EspSerial(s.serialPort);
        }
        await runIpadSequence(
          esp: _esp!,
          repeat: s.repeat,
          turn: s.turnDirection,
          turnMethod: s.turnMethod,
          afterShotWaitSec: s.afterShotWaitSec,
          afterTapWaitSec: s.afterTapWaitSec,
          startDelaySec: s.startDelaySec,
          isCancelled: () => cancelRequested,
          onShot: onShot,
        );
      } else {
        await runCaptureSequence(
          repeat: s.repeat,
          sendKey: s.turnDirection == TurnDirection.left ? 'Left' : 'Right',
          startDelaySec: s.startDelaySec,
          isCancelled: () => cancelRequested,
          onHide: _hide,
          onShow: _show,
          onShot: onShot,
        );
      }
    } catch (e) {
      error = e;
    } finally {
      running = false;
      _notify();
    }
  }

  void stop() {
    cancelRequested = true;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelRequested = true; // 閉じたタブの撮影は、次の確認で止まる
    _esp?.close();
    super.dispose();
  }
}

/// タブ全体。設定・タブの増減・同時実行の衝突の判定を持つ
class SessionHub extends ChangeNotifier {
  SessionHub(this.settings) {
    for (final s in settings.tabs) {
      _attach(SessionController(s, this));
    }
  }

  final Settings settings;
  final List<SessionController> controllers = [];

  void _attach(SessionController c) {
    c.addListener(notifyListeners);
    controllers.add(c);
  }

  int get current => settings.currentTab;

  /// 設定を変更して即保存する
  void update(VoidCallback change) {
    change();
    settings.save();
    notifyListeners();
  }

  void select(int index) {
    if (index == current) return;
    update(() => settings.currentTab = index);
  }

  /// 開始・停止。画面の開始ボタンと同じ動き（実行中なら停止、そうでなければ開始）。
  /// 別の PC タブが実行中の PC タブは、ボタンが押せないのと同じく、開始しない
  void toggleRun() {
    final c = controllers[current];
    if (c.running) {
      c.stop();
    } else if (!(c.s.mode == CaptureMode.pc && pcBusyFor(c))) {
      c.start();
    }
  }

  /// 今のタブの、コンピューター／モバイルを入れ替える。実行中は、画面のトグルと同じく、変えない
  void toggleMode() {
    final c = controllers[current];
    if (c.running) return;
    update(
      () => c.s.mode = c.s.mode == CaptureMode.pc
          ? CaptureMode.ipad
          : CaptureMode.pc,
    );
  }

  /// 今のタブの、送り方向を選ぶ。実行中は、画面のトグルと同じく、変えない
  void setTurnDirection(TurnDirection d) {
    final c = controllers[current];
    if (c.running || c.s.turnDirection == d) return;
    update(() => c.s.turnDirection = d);
  }

  /// 右隣のタブへ。右端からは、左端へ戻る（dolce の nextTab と同じ）
  void nextTab() => select((current + 1) % controllers.length);

  /// 左隣のタブへ。左端からは、右端へ戻る
  void previousTab() =>
      select((current - 1 + controllers.length) % controllers.length);

  void addTab([CaptureMode mode = CaptureMode.ipad]) {
    final s = SessionSettings()..mode = mode;
    update(() {
      settings.tabs.add(s);
      _attach(SessionController(s, this));
      settings.currentTab = settings.tabs.length - 1;
    });
  }

  void closeTab(int index) {
    if (controllers.length <= 1) return; // 最後の1枚は閉じない
    update(() {
      final c = controllers.removeAt(index);
      settings.tabs.removeAt(index);
      c.removeListener(notifyListeners);
      c.dispose();
      if (settings.currentTab > index ||
          settings.currentTab >= controllers.length) {
        settings.currentTab = (settings.currentTab - 1).clamp(
          0,
          controllers.length - 1,
        );
      }
    });
  }

  /// 他のタブが実行中の PC モードか。PC は画面もキーボードも1つなので、同時に動かせない
  bool pcBusyFor(SessionController c) =>
      controllers.any((o) => o != c && o.running && o.s.mode == CaptureMode.pc);

  EspError? blockerFor(SessionController c) {
    if (c.s.mode == CaptureMode.pc) {
      return pcBusyFor(c) ? EspError.pcBusy : null;
    }
    final clash = controllers.any(
      (o) =>
          o != c &&
          o.running &&
          o.s.mode == CaptureMode.ipad &&
          o.s.serialPort == c.s.serialPort,
    );
    return clash ? EspError.portInUse : null;
  }

  @override
  void dispose() {
    for (final c in controllers) {
      c.dispose();
    }
    super.dispose();
  }
}

// ─────────────────────────────────────────
//  App
// ─────────────────────────────────────────
class KiriApp extends StatefulWidget {
  final Settings settings;
  const KiriApp({super.key, required this.settings});

  @override
  State<KiriApp> createState() => _KiriAppState();
}

class _KiriAppState extends State<KiriApp> {
  late final SessionHub _hub = SessionHub(widget.settings);

  @override
  void dispose() {
    _hub.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'kiri',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        // 無彩色（グレースケール）の配色。既定の seed 配色は青緑がかるため使わない
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2D2D2D),
          brightness: Brightness.dark,
          dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
        ),
        useMaterial3: true,
        // ホバーでは、何も変えない。吹き出しの文字（Tooltip）は使わず、面が半透明に変わる
        // 効果（ホバーの重ね色）も出さない。押した時と、フォーカスの効果は、標準のまま
        hoverColor: Colors.transparent,
        iconButtonTheme: IconButtonThemeData(style: _noHoverStyle),
        filledButtonTheme: FilledButtonThemeData(style: _noHoverStyle),
      ),
      home: KiriShell(hub: _hub),
    );
  }
}

// ─────────────────────────────────────────
//  メイン画面（垂直タブ帯＋タブごとの撮影画面）
//  タブの作りは dolce の垂直タブ帯（_VerticalTabStrip）に倣う。左端にタブを縦一列に並べ、
//  末尾に追加の行、各タブに閉じるボタン、中ボタンでも閉じる。本体は IndexedStack で、
//  切り替えても各タブの入力と実行状態を保つ
// ─────────────────────────────────────────
const double _kVerticalTabWidth = 176;

/// 文字を編集する欄（数値の入力欄）にフォーカスがあるか
bool _isEditingText() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  return ctx != null &&
      ctx.findAncestorWidgetOfExactType<EditableText>() != null;
}

class KiriShell extends StatelessWidget {
  final SessionHub hub;
  const KiriShell({super.key, required this.hub});

  @override
  Widget build(BuildContext context) {
    // Ctrl+T でタブを追加、Ctrl+W で今のタブを閉じる、Ctrl+Tab・Ctrl+Shift+Tab で隣のタブへ移る、
    // Tab でモードを入れ替え、← → で送り方向を選ぶ。ボタン（タブを追加・×）と同じ
    // SessionHub の addTab / closeTab を呼ぶので、動きは一致する（最後の1枚が閉じないことも同じ）。
    // 数値の入力欄にフォーカスがあっても、この2つは入力欄が使わないので、ここまで届く
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyT, control: true):
            hub.addTab,
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () =>
            hub.closeTab(hub.current),
        // Tab でコンピューター／モバイルを入れ替え、← で左送り、→ で右送り。
        // 数値の入力欄にフォーカスがある間、← → は、文字カーソルの移動に使う。カーソルが端にあると、
        // 入力欄は、その押下を使わずに、ここまで届くので、_isEditingText() で見分けて、無視する。
        // Tab は、入力欄でも、モードの入れ替えに使う（標準の、次の入力欄へ移る動きは、使えなくなる）
        const SingleActivator(LogicalKeyboardKey.tab): hub.toggleMode,
        // Space で、開始ボタンと同じ操作（開始・停止）。文字の入力欄の編集中は、無視する
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (!_isEditingText()) hub.toggleRun();
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (!_isEditingText()) hub.setTurnDirection(TurnDirection.left);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (!_isEditingText()) hub.setTurnDirection(TurnDirection.right);
        },
        // Ctrl+Tab で右隣、Ctrl+Shift+Tab で左隣のタブへ。dolce と同じキー
        const SingleActivator(LogicalKeyboardKey.tab, control: true):
            hub.nextTab,
        const SingleActivator(
          LogicalKeyboardKey.tab,
          control: true,
          shift: true,
        ): hub.previousTab,
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: hub,
          builder: (context, _) {
            final t = Strings(hub.settings.language);
            return Scaffold(
              backgroundColor: const Color(0xFF1C1C1C),
              body: SafeArea(
                child: Row(
                  children: [
                    _VerticalTabStrip(hub: hub, t: t),
                    Expanded(
                      child: Column(
                        children: [
                          const _WindowBar(),
                          Expanded(
                            child: IndexedStack(
                              index: hub.current,
                              children: [
                                for (final c in hub.controllers)
                                  _SessionView(
                                    key: ObjectKey(c),
                                    controller: c,
                                    hub: hub,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 上部のバー。空き部分をドラッグして窓を動かし、右端に最小化・最大化・閉じるを並べる。
/// 垂直タブ帯は、この列の左まで（画面の上端から）伸びている
class _WindowBar extends StatelessWidget {
  const _WindowBar();

  static Future<void> _toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 空き部分のドラッグ領域を全面に敷き、その上に、ボタンを右端へ寄せて重ねる。
    // 横並び（Row）で Expanded と Flexible を並べると、余白を等分して、ボタンが中央へ寄る
    return SizedBox(
      height: 38,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
            ),
          ),
          // 極端に狭い窓でも溢れないよう、3つのボタンだけ縮小して収める
          Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.remove,
                      size: 18,
                      color: Colors.white70,
                    ),
                    onPressed: () => windowManager.minimize(),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.crop_square,
                      size: 16,
                      color: Colors.white70,
                    ),
                    onPressed: _toggleMaximize,
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      size: 18,
                      color: Colors.white70,
                    ),
                    onPressed: () => windowManager.close(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VerticalTabStrip extends StatelessWidget {
  final SessionHub hub;
  final Strings t;
  const _VerticalTabStrip({required this.hub, required this.t});

  @override
  Widget build(BuildContext context) {
    final count = hub.controllers.length;
    final seen = <CaptureMode, int>{};
    final total = <CaptureMode, int>{};
    for (final c in hub.controllers) {
      total[c.s.mode] = (total[c.s.mode] ?? 0) + 1;
    }
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: _kVerticalTabWidth,
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFF3A3A3A))),
        ),
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 8),
                // 末尾に「タブを追加」の行を1件足して表示する
                itemCount: count + 1,
                itemBuilder: (context, i) {
                  if (i == count) {
                    return _AddTabRow(
                      label: t.addTab,
                      bleedKey: t.language,
                      onTap: hub.addTab,
                    );
                  }
                  final c = hub.controllers[i];
                  final n = seen[c.s.mode] = (seen[c.s.mode] ?? 0) + 1;
                  return _VerticalTab(
                    title: t.tabTitle(c.s.mode, n, total[c.s.mode]!),
                    // 言語か、タブのモードが変わった時だけ、滲んで書き換わる
                    bleedKey: (t.language, c.s.mode),
                    active: i == hub.current,
                    progress: c.running ? '${c.progress}/${c.s.repeat}' : null,
                    closable: count > 1,
                    onTap: () => hub.select(i),
                    onClose: () => hub.closeTab(i),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: SlideToggle<AppLanguage>(
                segments: const [
                  ToggleSegment(AppLanguage.ja, Text('日本語')),
                  ToggleSegment(AppLanguage.en, Text('English')),
                ],
                selected: hub.settings.language,
                onChanged: (v) => hub.update(() => hub.settings.language = v),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 垂直タブ帯の末尾（開いているタブの下）に表示する、タブ追加の行
class _AddTabRow extends StatelessWidget {
  final String label;
  final Object? bleedKey;
  final VoidCallback onTap;
  const _AddTabRow({
    required this.label,
    required this.bleedKey,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 36,
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            const Icon(Icons.add, size: 18, color: Colors.white70),
            const SizedBox(width: 8),
            BleedText(
              label,
              bleedKey: bleedKey,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white70,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VerticalTab extends StatelessWidget {
  final String title;
  final Object? bleedKey;
  final bool active;
  final String? progress;
  final bool closable;
  final VoidCallback onTap;
  final VoidCallback onClose;
  const _VerticalTab({
    required this.title,
    required this.bleedKey,
    required this.active,
    required this.progress,
    required this.closable,
    required this.onTap,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : Colors.white54;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (e.buttons == kTertiaryButton && closable) onClose();
      },
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 36,
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: active ? const Color(0xFF4A4A4A) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF3A3A3A)),
          ),
          child: Row(
            children: [
              Expanded(
                child: BleedText(
                  title,
                  bleedKey: bleedKey,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: fg,
                    fontWeight: active ? FontWeight.bold : FontWeight.w500,
                  ),
                ),
              ),
              if (progress != null) ...[
                const SizedBox(width: 4),
                Text(
                  progress!,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF8FBF8F),
                  ),
                ),
              ],
              if (closable) ...[
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: onClose,
                  child: Icon(Icons.close, size: 13, color: fg),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionView extends StatelessWidget {
  final SessionController controller;
  final SessionHub hub;
  const _SessionView({super.key, required this.controller, required this.hub});

  SessionSettings get _s => controller.s;

  // 設定を変更して即保存する
  void _update(VoidCallback change) => hub.update(change);

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final running = c.running;
    final ipad = _s.mode == CaptureMode.ipad;
    final pcBusy = !running && _s.mode == CaptureMode.pc && hub.pcBusyFor(c);
    final t = Strings(hub.settings.language);
    return Padding(
      padding: const EdgeInsets.all(24),
      // 「開始までの秒数」を画面の縦中央に固定する。上半分は下寄せ・下半分は上寄せで並べるので、
      // モード切替で iPad 用の項目が増えても、中央より上は動かず、下に追加される。
      // 狭い窓では各半分を縮小して収める（FittedBox）
      child: Column(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SlideToggle<CaptureMode>(
                      segments: [
                        ToggleSegment(
                          CaptureMode.pc,
                          BleedText(
                            t.modePc,
                            bleedKey: t.language,
                            align: Alignment.center,
                          ),
                        ),
                        ToggleSegment(
                          CaptureMode.ipad,
                          BleedText(
                            t.modeMobile,
                            bleedKey: t.language,
                            align: Alignment.center,
                          ),
                        ),
                      ],
                      selected: _s.mode,
                      onChanged: running
                          ? null
                          : (v) => _update(() => _s.mode = v),
                    ),
                    const SizedBox(height: 16),
                    _NumberStepper(
                      label: t.repeat,
                      bleedKey: t.language,
                      value: _s.repeat,
                      min: 1,
                      enabled: !running,
                      onChanged: (v) => _update(() => _s.repeat = v),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
          // 垂直タブ帯の分だけ本体が狭くなるので、他の半分と同じく、収まらない時は縮小する
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _NumberStepper(
              label: t.startDelay,
              bleedKey: t.language,
              value: _s.startDelaySec,
              enabled: !running,
              onChanged: (v) => _update(() => _s.startDelaySec = v),
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // モバイルのモードだけの項目。切り替えで、上から滑って出入りする
                    SlideReveal(
                      visible: ipad,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 8),
                          _NumberStepper(
                            label: t.afterShotWait,
                            bleedKey: t.language,
                            value: _s.afterShotWaitSec,
                            enabled: !running,
                            onChanged: (v) =>
                                _update(() => _s.afterShotWaitSec = v),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: BleedText(
                              t.afterShotNote,
                              bleedKey: t.language,
                              align: Alignment.center,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white38,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          _PortPicker(
                            label: t.serialPort,
                            missingLabel: t.portMissing,
                            bleedKey: t.language,
                            value: _s.serialPort,
                            enabled: !running,
                            onChanged: (v) => _update(() => _s.serialPort = v),
                          ),
                          const SizedBox(height: 8),
                          // ページ送りの方法。キーが効かないアプリは、端のタップにする
                          SlideToggle<TurnMethod>(
                            segments: [
                              ToggleSegment(
                                TurnMethod.key,
                                BleedText(
                                  t.turnByKey,
                                  bleedKey: t.language,
                                  align: Alignment.center,
                                ),
                              ),
                              ToggleSegment(
                                TurnMethod.tap,
                                BleedText(
                                  t.turnByTap,
                                  bleedKey: t.language,
                                  align: Alignment.center,
                                ),
                              ),
                            ],
                            selected: _s.turnMethod,
                            onChanged: running
                                ? null
                                : (v) => _update(() => _s.turnMethod = v),
                          ),
                          const SizedBox(height: 8),
                          // 端をタップの時だけ使う値。矢印キーの間は、薄くして、押せない。
                          // 出し入れすると、設定の部分の高さが変わって縮尺が動くので、常に出す
                          _NumberStepper(
                            label: t.afterTapWait,
                            bleedKey: t.language,
                            value: _s.afterTapWaitSec,
                            enabled:
                                !running && _s.turnMethod == TurnMethod.tap,
                            onChanged: (v) =>
                                _update(() => _s.afterTapWaitSec = v),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    // 矢印は送る向きに合わせて、左送りは文字の左、右送りは文字の右に置く
                    SlideToggle<TurnDirection>(
                      segments: [
                        ToggleSegment(
                          TurnDirection.left,
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.arrow_back, size: 18),
                              const SizedBox(width: 8),
                              BleedText(
                                t.turnLeft,
                                bleedKey: t.language,
                                align: Alignment.center,
                              ),
                            ],
                          ),
                        ),
                        ToggleSegment(
                          TurnDirection.right,
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              BleedText(
                                t.turnRight,
                                bleedKey: t.language,
                                align: Alignment.center,
                              ),
                              const SizedBox(width: 8),
                              const Icon(Icons.arrow_forward, size: 18),
                            ],
                          ),
                        ),
                      ],
                      selected: _s.turnDirection,
                      onChanged: running
                          ? null
                          : (v) => _update(() => _s.turnDirection = v),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: 160,
                      height: 96,
                      child: FilledButton.icon(
                        onPressed: running
                            ? c.stop
                            : pcBusy
                            ? null
                            : c.start,
                        icon: Icon(running ? Icons.stop : Icons.play_arrow),
                        label: BleedText(
                          running ? t.stop : t.start,
                          bleedKey: t.language,
                          align: Alignment.center,
                        ),
                        style:
                            FilledButton.styleFrom(
                              backgroundColor: running
                                  ? const Color(0xFF4A2A2A)
                                  : _kStartGreen,
                              foregroundColor: Colors.white70,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ).copyWith(
                              // ホバーの重ね色と、ホバーで影（高さ）が付く標準の動きを止める。
                              // merge は、呼び出し側の値が優先されて上書きにならないので、copyWith を使う
                              overlayColor: _noHoverStyle.overlayColor,
                              elevation: const WidgetStatePropertyAll(0.0),
                            ),
                      ),
                    ),
                    if (pcBusy)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: BleedText(
                          t.pcBusyNote,
                          bleedKey: t.language,
                          align: Alignment.center,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    if (running)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: BleedText(
                          t.progress(c.progress, _s.repeat),
                          bleedKey: t.language,
                          align: Alignment.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                      ),
                    if (c.error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: BleedText(
                          t.error(c.error!),
                          bleedKey: t.language,
                          align: Alignment.center,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Color(0xFFE57373)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 滲み。ぼかしの強さ sigma と、不透明度 opacity をかけた層。sigma が 0 なら、ぼかさない
Widget _bleedLayer(Widget child, double opacity, double sigma) {
  final blurred = sigma < 0.05
      ? child
      : ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.decal,
          ),
          child: child,
        );
  return Opacity(opacity: opacity.clamp(0.0, 1.0), child: blurred);
}

// 滲みの最大のぼかし。BleedText と SlideReveal で揃える
const double _kBleedMaxSigma = 5.0;

// ─────────────────────────────────────────
//  滲んで書き換わる文字
//  言語やモードの切り替えで文字が変わる時、古い文字は、ぼやけながら薄くなり、新しい文字は、
//  ぼやけた状態から、はっきりしながら濃くなる。二つは、途中で重なる。
//  bleedKey が変わった時だけ、この動きをする。数字が増える進捗のように、切り替えとは関係なく
//  変わる文字は、bleedKey が同じなので、すぐに入れ替わる。null なら、いつもすぐに入れ替わる。
//  動きは、SlideToggle と同じ理由で、AnimationBehavior.preserve の自前コントローラーで動かす。
//  新しい文字の大きさで、領域が決まる。古い文字は、その上に重なって、はみ出してよい。
//  理想は、領域の大きさも、滑らかに変えること。だが、周りの配置（トグルの幅の揃え、
//  縮小して収める処理）に波及するため、大きさは切り替えの瞬間に変わり、文字だけが滲む。
// ─────────────────────────────────────────
class BleedText extends StatefulWidget {
  final String text;
  final Object? bleedKey;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextOverflow? overflow;

  /// 古い文字を、新しい領域のどこに重ねるか
  final Alignment align;

  const BleedText(
    this.text, {
    super.key,
    this.bleedKey,
    this.style,
    this.textAlign,
    this.overflow,
    this.align = Alignment.centerLeft,
  });

  static const duration = Duration(milliseconds: 420);

  @override
  State<BleedText> createState() => _BleedTextState();
}

class _BleedTextState extends State<BleedText>
    with SingleTickerProviderStateMixin {
  // initState で作る。滲まないまま破棄される文字が多く、late final の遅延初期化だと、
  // dispose の中で初めて作ることになり、破棄中の祖先を引いてエラーになる
  late final AnimationController _controller;
  String? _old;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: BleedText.duration,
      animationBehavior: AnimationBehavior.preserve,
    )..addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _old = null);
    }
  }

  @override
  void didUpdateWidget(BleedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text &&
        widget.bleedKey != null &&
        oldWidget.bleedKey != widget.bleedKey) {
      _old = oldWidget.text;
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Text _text(String text) => Text(
    text,
    style: widget.style,
    textAlign: widget.textAlign,
    overflow: widget.overflow,
  );

  @override
  Widget build(BuildContext context) {
    final old = _old;
    if (old == null) return _text(widget.text);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        // 古い文字は、前半で消え、新しい文字は、少し遅れて現れる。中ほどで、二つが重なる
        final out = const Interval(0, 0.6, curve: Curves.easeOut).transform(t);
        final into = const Interval(0.3, 1, curve: Curves.easeIn).transform(t);
        return Stack(
          alignment: widget.align,
          clipBehavior: Clip.none,
          children: [
            _bleedLayer(_text(widget.text), into, _kBleedMaxSigma * (1 - into)),
            Positioned.fill(
              child: OverflowBox(
                alignment: widget.align,
                minWidth: 0,
                minHeight: 0,
                maxWidth: double.infinity,
                maxHeight: double.infinity,
                child: _bleedLayer(_text(old), 1 - out, _kBleedMaxSigma * out),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ─────────────────────────────────────────
//  スライドするトグル
//  選択中を示す緑の面が、切り替えの時に、次の項目へ滑って動く。
//  標準の SegmentedButton は面が滑らず、色が切り替わるだけなので、自前で作った。
//  理想は、項目ごとの幅を内容に合わせたまま滑らせること。だが、面の位置と幅を
//  項目ごとに測る必要があり、狭い窓での縮小（FittedBox）と相性が悪い。
//  そのため、全項目を最も広い項目の幅に揃え、面の位置を等分で決めた。
//  利用者に見える違いは、モードのトグルなどが、以前より少し広く、項目が等幅になること。
//  また、選択中のチェックマークは付けない。面そのものが選択を示す。
//
//  押した時の効果（InkWell の白いハイライトとスプラッシュ）は付けない。左のタブ（_VerticalTab）と
//  同じく、GestureDetector だけで受ける。InkWell は、押している間、未選択の項目を白く塗った。
//
//  動きは、AnimatedAlign などの暗黙のアニメーションでなく、自前の AnimationController で動かす。
//  OS が「アニメーションを無効」にしていると（GNOME の enable-animations が false）、Flutter は、
//  標準の挙動（AnimationBehavior.normal）のコントローラーの時間を 0.05 倍にする。暗黙のアニメーションは、
//  コントローラーを内部で作り、この挙動を指定できないので、420ms が約 21ms（1フレーム）になり、
//  面が瞬時に切り替わった。実機で録画して分かった。
//  ユーザーが、このトグルに、滑る動きを明示的に求めたので、このコントローラーだけ
//  AnimationBehavior.preserve にして、OS の設定に関わらず動かす。他の部品の動きは、OS の設定に従う。
// ─────────────────────────────────────────
class ToggleSegment<T> {
  final T value;
  final Widget label;
  const ToggleSegment(this.value, this.label);
}

class SlideToggle<T> extends StatefulWidget {
  final List<ToggleSegment<T>> segments;
  final T selected;

  /// null なら操作できない（実行中など）
  final ValueChanged<T>? onChanged;

  const SlideToggle({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  // 滑る様子が見えるよう、420ms かけ、始まりと終わりを緩やかにする（easeInOutCubic）。
  // 最初は、220ms の easeOutCubic だった。急に動き出し、80ms で 75% 進んで、一瞬で切り替わったように見えた
  static const duration = Duration(milliseconds: 420);
  static const curve = Curves.easeInOutCubic;

  @override
  State<SlideToggle<T>> createState() => _SlideToggleState<T>();
}

class _SlideToggleState<T> extends State<SlideToggle<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SlideToggle.duration,
    animationBehavior: AnimationBehavior.preserve,
    value: 1,
  );
  late double _from = _index.toDouble();
  late double _to = _index.toDouble();

  int get _index {
    final i = widget.segments.indexWhere((s) => s.value == widget.selected);
    return i < 0 ? 0 : i;
  }

  // 面の今の位置（項目の番号。小数）
  double get _position {
    final t = SlideToggle.curve.transform(_controller.value);
    return _from + (_to - _from) * t;
  }

  @override
  void didUpdateWidget(SlideToggle<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index != _to) {
      // 動いている途中で切り替わっても、今の位置から滑らせる
      _from = _position;
      _to = _index.toDouble();
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.segments.length;
    final enabled = widget.onChanged != null;
    return Container(
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF3A3A3A)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        // 全項目を、最も広い項目の幅に揃える
        child: IntrinsicWidth(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final pos = _position;
              return Stack(
                children: [
                  Positioned.fill(
                    child: Align(
                      alignment: Alignment(
                        n > 1 ? -1 + 2 * pos / (n - 1) : 0,
                        0,
                      ),
                      child: FractionallySizedBox(
                        key: const ValueKey('slide-toggle-thumb'),
                        widthFactor: 1 / n,
                        heightFactor: 1,
                        child: Opacity(
                          opacity: enabled ? 1 : 0.4,
                          child: const ColoredBox(color: _kStartGreen),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < n; i++)
                        Expanded(
                          child: MouseRegion(
                            cursor: enabled
                                ? SystemMouseCursors.click
                                : MouseCursor.defer,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: enabled
                                  ? () => widget.onChanged!(
                                      widget.segments[i].value,
                                    )
                                  : null,
                              child: SizedBox(
                                height: double.infinity,
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                    ),
                                    child: _label(
                                      widget.segments[i],
                                      i,
                                      pos,
                                      enabled,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // 文字とアイコンの色は、面が近づくほど白くなる。面の位置から決めるので、面と同じ動きで変わる
  Widget _label(ToggleSegment<T> seg, int i, double pos, bool enabled) {
    final near = (1 - (pos - i).abs()).clamp(0.0, 1.0);
    final color = enabled
        ? Color.lerp(Colors.white54, Colors.white, near)
        : Colors.white24;
    return DefaultTextStyle.merge(
      style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w500),
      child: IconTheme(
        data: IconThemeData(color: color),
        child: seg.label,
      ),
    );
  }
}

// ─────────────────────────────────────────
//  出入りする範囲（モードの切り替えで出る項目など）
//  表示の切り替えで、高さが 0 から広がり、中身が上から滑り下りながら、ぼやけた状態から
//  はっきりしてくる（滲み）。消える時は逆。
//  SlideToggle と同じ理由で、OS がアニメーションを無効にしていても動くよう、
//  AnimationBehavior.preserve の自前コントローラーで動かす。
//  見えない間は、中身を作らない。
// ─────────────────────────────────────────
class SlideReveal extends StatefulWidget {
  final bool visible;
  final Widget child;
  const SlideReveal({super.key, required this.visible, required this.child});

  static const duration = Duration(milliseconds: 360);
  static const curve = Curves.easeInOutCubic;

  @override
  State<SlideReveal> createState() => _SlideRevealState();
}

class _SlideRevealState extends State<SlideReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SlideReveal.duration,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.visible ? 1 : 0,
  );

  @override
  void didUpdateWidget(SlideReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      // 動いている途中で向きが変わっても、今の位置から戻る
      widget.visible ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        if (_controller.value == 0) return const SizedBox.shrink();
        final t = SlideReveal.curve.transform(_controller.value);
        // 下端を基準に、高さを t 倍だけ見せる。中身の上側から切れて、下りてくるように見える
        return ClipRect(
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: t,
            // 出る時は、ぼやけた状態からはっきりし、消える時は、ぼやけながら薄くなる
            child: _bleedLayer(widget.child, t, _kBleedMaxSigma * (1 - t)),
          ),
        );
      },
    );
  }
}

// ─────────────────────────────────────────
//  シリアルポートの選択（/dev/ttyUSB* と /dev/ttyACM* を列挙）
// ─────────────────────────────────────────
Future<List<String>> listSerialPorts() async {
  try {
    final ports = <String>[];
    await for (final e in Directory('/dev').list()) {
      final name = p.basename(e.path);
      if (name.startsWith('ttyUSB') || name.startsWith('ttyACM')) {
        ports.add(e.path);
      }
    }
    ports.sort();
    return ports;
  } catch (_) {
    return [];
  }
}

// 直近に読んだポートの一覧。SlideReveal は、隠れている間、中身を作らないので、モードを
// 切り替えるたびに、_PortPicker は作り直される。一覧が空から始まると、読み込みが終わる
// までの間、選択中のポートに「未接続」の印が一瞬だけ付くので、前回の一覧から始める。
// 一度も読んでいない間は null で、印を付けない。
List<String>? _lastSerialPorts;

@visibleForTesting
void debugSetLastSerialPorts(List<String>? ports) => _lastSerialPorts = ports;

class _PortPicker extends StatefulWidget {
  final String label;
  final String missingLabel;
  final Object? bleedKey;
  final String value;
  final bool enabled;
  final ValueChanged<String> onChanged;
  const _PortPicker({
    required this.label,
    required this.missingLabel,
    required this.bleedKey,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  @override
  State<_PortPicker> createState() => _PortPickerState();
}

class _PortPickerState extends State<_PortPicker> {
  List<String>? _ports = _lastSerialPorts;
  final _fieldKey = GlobalKey();
  final _menu = MenuController();
  // 開いた一覧の幅と位置。開く時に、枠と押した場所を画面上の座標で測って決める。
  // 窓が低いと、設定の部分が縮小されるので、枠の寸法をそのまま使うと、一覧とずれる
  double _menuWidth = 200;
  Offset _menuOffset = const Offset(-36, 6);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final ports = await listSerialPorts();
    _lastSerialPorts = ports;
    if (mounted) setState(() => _ports = ports);
  }

  // ポート名の行。いま接続されていないポート（保存済みの値だけが残っている）には、薄く「未接続」を添える
  Widget _portRow(
    String port, {
    bool selected = false,
    bool check = false,
    bool expand = false,
  }) {
    final missing = _ports != null && !_ports!.contains(port);
    // 開いた一覧の幅は、画面上の寸法で測る。設定の部分が縮小されると、一覧も狭くなるが、
    // 文字は縮まないので、一覧の行だけは、ポート名が縮んで、溢れを防ぐ。
    // Flexible と Spacer を並べると、空きを半分ずつ分け合い、名前が必要以上に切れるので、
    // 名前と印の組を Expanded に入れ、右端の選択中の印だけを、その外に置く
    final name = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            port,
            maxLines: 1,
            softWrap: false,
            overflow: expand ? TextOverflow.ellipsis : TextOverflow.visible,
            style: TextStyle(
              fontSize: 14,
              color: selected || check ? Colors.white : Colors.white70,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (missing) ...[
          const SizedBox(width: 8),
          Text(
            widget.missingLabel,
            style: const TextStyle(fontSize: 12, color: Color(0xFFB88A5A)),
          ),
        ],
      ],
    );
    // 選択中の印は、場所だけ、全ての行で確保する。印の分だけ、一覧の行が、ボタンより広くなって溢れるのを防ぐ
    final mark = check
        ? const Icon(Icons.check, size: 16, color: Color(0xFF8FBF8F))
        : const SizedBox(width: 16);
    return Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (expand) Expanded(child: name) else name,
        if (!expand) const SizedBox(width: 12),
        mark,
      ],
    );
  }

  // 見た目は、トグル（SlideToggle）に揃える。高さ 40、枠 0xFF3A3A3A、角丸 8。
  // 以前は、下線だけの標準のプルダウンで、他の部品と見た目が合わなかった。
  // 左に USB のアイコン、右に再検出のボタンを、同じ枠の中に置く
  @override
  Widget build(BuildContext context) {
    // 保存済みの値が、いま接続されていなくても選択肢に残す
    final items = {...?_ports, widget.value}.toList()..sort();
    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.4,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BleedText(
            widget.label,
            bleedKey: widget.bleedKey,
            style: const TextStyle(color: Colors.white54),
          ),
          const SizedBox(width: 12),
          Container(
            key: _fieldKey,
            height: 40,
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF3A3A3A)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.usb, size: 16, color: Colors.white38),
                const SizedBox(width: 8),
                // 一覧は、標準のプルダウンではなく MenuAnchor で出す。標準のプルダウンは、
                // 枠も影も付けられず、ボタンの上に重なって開くため、枠と揃った見た目に出来なかった。
                // 枠の真下に、枠と同じ幅・同じ縁・同じ角丸で開く
                MenuAnchor(
                  controller: _menu,
                  alignmentOffset: _menuOffset,
                  style: MenuStyle(
                    backgroundColor: const WidgetStatePropertyAll(
                      Color(0xFF262626),
                    ),
                    surfaceTintColor: const WidgetStatePropertyAll(
                      Colors.transparent,
                    ),
                    // ダークでは影が見えにくいので、浮かせるのは、縁で行う
                    elevation: const WidgetStatePropertyAll(0),
                    side: const WidgetStatePropertyAll(
                      BorderSide(color: Color(0xFF3A3A3A)),
                    ),
                    shape: WidgetStatePropertyAll(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(vertical: 4),
                    ),
                    minimumSize: WidgetStatePropertyAll(Size(_menuWidth, 0)),
                    maximumSize: WidgetStatePropertyAll(
                      Size(_menuWidth, double.infinity),
                    ),
                  ),
                  menuChildren: [
                    for (final port in items)
                      MenuItemButton(
                        onPressed: () => widget.onChanged(port),
                        style: ButtonStyle(
                          minimumSize: const WidgetStatePropertyAll(
                            Size.fromHeight(40),
                          ),
                          padding: const WidgetStatePropertyAll(
                            EdgeInsets.symmetric(horizontal: 12),
                          ),
                          // 選択中の行は、薄い面で示す。ホバーと押下の重ね色は出さない
                          backgroundColor: WidgetStatePropertyAll(
                            port == widget.value
                                ? const Color(0xFF303030)
                                : Colors.transparent,
                          ),
                          overlayColor: const WidgetStatePropertyAll(
                            Colors.transparent,
                          ),
                          shape: WidgetStatePropertyAll(
                            RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                        ),
                        // MenuStyle の最小幅は、この版では一覧の幅に効かなかったので、中身の幅で、枠の幅に揃える
                        child: SizedBox(
                          width: _menuWidth - 24,
                          child: _portRow(
                            port,
                            check: port == widget.value,
                            expand: true,
                          ),
                        ),
                      ),
                  ],
                  builder: (context, controller, _) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: !widget.enabled
                        ? null
                        : () {
                            if (controller.isOpen) {
                              controller.close();
                              return;
                            }
                            final field =
                                _fieldKey.currentContext?.findRenderObject()
                                    as RenderBox?;
                            final anchor =
                                context.findRenderObject() as RenderBox?;
                            if (field != null && anchor != null) {
                              final f = MatrixUtils.transformRect(
                                field.getTransformTo(null),
                                Offset.zero & field.size,
                              );
                              final a = MatrixUtils.transformRect(
                                anchor.getTransformTo(null),
                                Offset.zero & anchor.size,
                              );
                              setState(() {
                                _menuWidth = f.width;
                                _menuOffset = Offset(
                                  f.left - a.left,
                                  f.bottom - a.bottom + 6,
                                );
                              });
                            }
                            controller.open();
                          },
                    child: SizedBox(
                      height: 38,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _portRow(widget.value, selected: true),
                          const SizedBox(width: 8),
                          // 開閉の向きは、すぐに切り替える。暗黙のアニメーションは、OS の設定で一瞬になるため使わない
                          RotatedBox(
                            quarterTurns: controller.isOpen ? 2 : 0,
                            child: const Icon(
                              Icons.expand_more,
                              size: 18,
                              color: Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Container(width: 1, height: 20, color: const Color(0xFF3A3A3A)),
                IconButton(
                  iconSize: 18,
                  color: Colors.white54,
                  style: _noHoverStyle,
                  onPressed: widget.enabled ? _refresh : null,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────
//  数値ステッパー（入力欄＋上下矢印）
// ─────────────────────────────────────────
class _NumberStepper extends StatefulWidget {
  final String label;
  final Object? bleedKey;
  final int value;
  final int min;
  final bool enabled;
  final ValueChanged<int> onChanged;

  const _NumberStepper({
    required this.label,
    required this.bleedKey,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.enabled = true,
  });

  @override
  State<_NumberStepper> createState() => _NumberStepperState();
}

class _NumberStepperState extends State<_NumberStepper> {
  late final _controller = TextEditingController(text: '${widget.value}');
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  // 欄の文字が、最小値以上の数字として読めるか
  bool get _textIsValid {
    final v = int.tryParse(_controller.text);
    return v != null && v >= widget.min;
  }

  // カーソルを外した時、最小値未満（0 など）の数字は、空欄にする。設定の値は、直前の有効な値のまま。
  // 空欄のままの欄は、そのまま空欄
  void _onFocusChange() {
    if (!_focus.hasFocus && _controller.text.isNotEmpty && !_textIsValid) {
      _controller.clear();
    }
  }

  // 入力中の文字は書き換えない。以前は、入力のたびに、最小値へ丸めて設定へ書き、
  // 設定の値と欄の文字の食い違いを見つけて、文字を書き換えた。100 の先頭の 1 を消すと、
  // 00（= 0 は最小値 1 未満）になった直後に、1 へ戻り、打ち直せなかった。
  // 外から値が変わった時（矢印など）だけ、文字を書き換える。ただし、文字が既にその値を表すなら
  // （入力で変わった時）触らない
  @override
  void didUpdateWidget(_NumberStepper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value &&
        int.tryParse(_controller.text) != widget.value) {
      _controller.text = '${widget.value}';
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  // 矢印。空欄や 0 でも、直前の有効な値から、1 ずつ増減し、欄にも書く
  void _step(int delta) {
    var v = widget.value + delta;
    if (v < widget.min) v = widget.min;
    _controller.text = '$v';
    widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.4,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BleedText(
            widget.label,
            bleedKey: widget.bleedKey,
            style: const TextStyle(color: Colors.white54),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 80,
            child: TextField(
              enabled: widget.enabled,
              textAlign: TextAlign.center,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: const TextStyle(color: Colors.white70),
              controller: _controller,
              focusNode: _focus,
              decoration: const InputDecoration(isDense: true),
              // 最小値以上の数字だけを、設定へ書く。それ以外は、文字をそのまま残す
              onChanged: (text) {
                final v = int.tryParse(text);
                if (v != null && v >= widget.min) widget.onChanged(v);
              },
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                iconSize: 18,
                color: Colors.white54,
                style: _noHoverStyle,
                onPressed: widget.enabled ? () => _step(1) : null,
                icon: const Icon(Icons.arrow_drop_up),
              ),
              IconButton(
                iconSize: 18,
                color: Colors.white54,
                style: _noHoverStyle,
                onPressed: widget.enabled ? () => _step(-1) : null,
                icon: const Icon(Icons.arrow_drop_down),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
