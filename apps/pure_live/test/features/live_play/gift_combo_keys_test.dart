// D07.6 stage 1 (docs/D-弹幕/D07-礼物和付费消息/D07.6-已有样本的平台补礼物): the platforms'
// combo keys (Huya `lComboSeqId`, Missevan `combo`, KilaKila `no`) through
// the real adapters and the recorded frames, as the app shows them: D07.1
// makes one line of a combo, and the A08.11 gift line shows its count and
// value.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:pure_live/features/live_play/danmaku/gift_line.dart';

import 'platform_gift_support.dart';

const String _fixtures = '../../fixtures';

List<Map<String, Object?>> _lines(String path) => [
  for (final line in File('$_fixtures/$path/frames.jsonl').readAsLinesSync())
    if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, Object?>,
];

/// Huya S18-gift (room 60066): every gift push.
List<LiveMessage> _huya() => [
  for (final frame in _lines('huya/danmaku/S18-gift'))
    ...HuyaDanmakuProtocol.decode(base64Decode(frame['b64']! as String)).messages,
];

void main() {
  useGiftLineTests();

  testWidgets("Huya: 观众2's 虎粮 combo (18 packets, one lComboSeqId) is one line ×19", (tester) async {
    final gifts = _huya();
    final lines = combinedGiftLines(gifts);
    // 27 packets: 8 combos with a sequence id, and two 虎粮 ×10 without one
    // (one sender each, so merged by sender and gift only with their own).
    expect(lines, hasLength(10));
    final combo = lines[1].message!;
    expect((combo.userName, combo.gift!.comboKey), ('观众2', '7482778489185:1790800575070'));
    await pumpGiftLine(tester, combo, room: const GiftLineRoom(platform: SiteIds.huya));
    expect(giftLineCount(tester), '×19');
    expect(giftLineText(tester), contains('虎粮'));
    expect(giftLineValue(tester), isNull, reason: '虎粮 is free; lPayTotal has no unit');
    // 观众3's two 虎粮 sends (×10, then ×5) are two combos, two lines.
    expect([for (final line in lines.sublist(2, 4)) line.message!.gift!.count], [10, 5]);
  });
}
