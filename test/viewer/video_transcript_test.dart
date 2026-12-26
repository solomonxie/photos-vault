import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/viewer/video_transcript.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the text file is one phrase per line', () {
    expect(
      transcriptText(const [
        TranscriptLine(0, 2, 'Hello there'),
        TranscriptLine(2, 4, 'Second line'),
      ]),
      'Hello there\nSecond line\n',
    );
  });

  test('made once, then read from the cache; failure is null', () async {
    final dir = Directory.systemTemp.createTempSync('pv_tr_');
    addTearDown(() => dir.deleteSync(recursive: true));
    const channel = MethodChannel('test/transcript');
    var calls = 0;
    var fail = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls++;
          if (fail) throw PlatformException(code: 'failed');
          await TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .handlePlatformMessage(
                channel.name,
                channel.codec.encodeMethodCall(
                  const MethodCall('line', {
                    'start': 1.5,
                    'end': 3.0,
                    'text': 'Hi',
                  }),
                ),
                (_) {},
              );
          return null;
        });
    final service = VideoTranscript(channel: channel, cache: () async => dir);

    final live = <String>[];
    final first = await service.load(
      'a',
      '/v.mov',
      onLine: (l) => live.add(l.text),
    );
    final second = await service.load('a', '/v.mov');
    fail = true;
    final other = await service.load('b', '/w.mov');

    expect(first!.single.text, 'Hi');
    expect(second!.single.start, 1.5);
    expect(live, ['Hi']);
    expect(calls, 2);
    expect(other, isNull);
  });
}
