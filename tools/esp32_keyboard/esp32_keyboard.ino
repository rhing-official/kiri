// ESP32 を BLE キーボードにして iPad にキーを送るファームウェア。
//
// PC(kiri) --USBシリアル--> ESP32 --BLE HID--> iPad
//
// 必要なもの:
//   - Arduino IDE（ボード: ESP32 Dev Module 等）
//   - ライブラリ: ESP32-NimBLE-Keyboard（wakwak-koba 版。BleKeyboard.h を提供）。
//       マウスの送信を足すため、ble-mouse.patch を当てる（README の手順）
//       Arduino core 2.x 系なら T-vK の ESP32-BLE-Keyboard でも同じコードで動く想定
//
// シリアル仕様（115200bps、1行1コマンド、改行終端）:
//   right / left     矢印キー（ページ送り）
//   esc              Escape キー
//   shot             Cmd+Shift+3（iPadのスクリーンショット）
//   tapleft / tapright  画面の左端 / 右端を、BLE マウスでタップする
//                    （矢印キーを受け付けないアプリ用。BookWalker で必要だった）
//   release          全キーを離す
//   status           "connected" か "disconnected" を返す
// 各コマンドの完了後に "ok"、未接続なら "error: not connected"、
// 不明なコマンドなら "error: unknown" を1行で返す。

#include <BleKeyboard.h>
#include <NimBLEDevice.h>

// iPad の Bluetooth 一覧に出る名前。ESP32 を複数台つなぐ時は、台ごとに変えて書き込む
// （例: "kiri-kbd-2"）。同じ名前だと、iPad 側で、どの ESP32 か区別できない
#define KIRI_BLE_NAME "kiri-kbd"

BleKeyboard bleKeyboard(KIRI_BLE_NAME, "kiri", 100);

const unsigned long KEY_HOLD_MS = 60;

void tap(uint8_t key) {
  bleKeyboard.press(key);
  delay(KEY_HOLD_MS);
  bleKeyboard.releaseAll();
}

void screenshot() {
  bleKeyboard.press(KEY_LEFT_GUI);
  bleKeyboard.press(KEY_LEFT_SHIFT);
  bleKeyboard.press('3');
  delay(KEY_HOLD_MS);
  bleKeyboard.releaseAll();
}

// 画面の端をタップする。BLE マウスは相対移動しか送れないので、端の向きへ大きく動かし続けて
// ポインターを端に張り付かせ、その位置でクリックする。縦の位置は、ページ送りに影響しない。
// 理想は、端の座標を直接指定するタップ。だが、相対マウスでは指定できないため、この作りにした。
// 結果、ポインターが画面に出る。
const int EDGE_MOVE_STEPS = 60;   // 127 を 60 回 = 7620 カウント。iPad の画面幅より十分に大きい
const unsigned long EDGE_MOVE_GAP_MS = 8;
const unsigned long CLICK_HOLD_MS = 80;

void tapEdge(int8_t dir) {
  for (int i = 0; i < EDGE_MOVE_STEPS; i++) {
    bleKeyboard.mouseReport(0, dir * 127, 0);
    delay(EDGE_MOVE_GAP_MS);
  }
  bleKeyboard.mouseReport(1, 0, 0);
  delay(CLICK_HOLD_MS);
  bleKeyboard.mouseReport(0, 0, 0);
}

void handle(const String& cmd) {
  if (cmd == "status") {
    Serial.println(bleKeyboard.isConnected() ? "connected" : "disconnected");
    return;
  }
  if (cmd != "right" && cmd != "left" && cmd != "tapleft" && cmd != "tapright" && cmd != "esc" && cmd != "shot" && cmd != "release") {
    Serial.println("error: unknown");
    return;
  }
  if (!bleKeyboard.isConnected()) {
    Serial.println("error: not connected");
    return;
  }
  if (cmd == "right") tap(KEY_RIGHT_ARROW);
  else if (cmd == "left") tap(KEY_LEFT_ARROW);
  else if (cmd == "tapleft") tapEdge(-1);
  else if (cmd == "tapright") tapEdge(1);
  else if (cmd == "esc") tap(KEY_ESC);
  else if (cmd == "shot") screenshot();
  else bleKeyboard.releaseAll();
  Serial.println("ok");
}

void setup() {
  Serial.begin(115200);
  bleKeyboard.begin();

  // ライブラリ既定のアドバタイズには名前が入らず、iPad の Bluetooth 一覧に出ない。
  // 名前を含めて再開する。
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->stop();
  adv->enableScanResponse(true);
  adv->setName(KIRI_BLE_NAME);
  adv->start();
}

void loop() {
  static String line;
  while (Serial.available()) {
    char c = Serial.read();
    if (c == '\n') {
      line.trim();
      if (line.length() > 0) handle(line);
      line = "";
    } else if (c != '\r') {
      line += c;
    }
  }
}
