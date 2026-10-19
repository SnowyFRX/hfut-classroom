import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/live_playback.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';

void main() {
  test(
    'live policies retain renderer refresh frames and bound sparse stream probing',
    () {
      for (final strategy in LivePlaybackStrategy.values) {
        final options = strategy.nativeOptions('rtmp://localhost/live/ppt');
        expect(options['demuxer-seekable-cache'], 'yes');
        expect(options['demuxer-max-back-bytes'], '4MiB');
        expect(options['demuxer-lavf-analyzeduration'], '1');
        expect(options['demuxer-lavf-o'], contains('fpsprobesize=0'));
        expect(options['vd-lavc-threads'], '0');
      }
    },
  );
  const hls = 'http://172.31.241.177:81/live/a.m3u8?sig=a%2Fb';
  const rtmp = 'rtmp://172.31.241.177/live/a';
  test(
    'keeps both API protocols through proxy rewriting and window serialization',
    () {
      final settings = AppSettings(external: true);
      final source = HfutApi.liveSources({
        'itemList': [
          {
            'id': 'a',
            'name': 'PPT',
            'playUrl': hls,
            'url': rtmp,
            'httpUrl': rtmp,
          },
        ],
      }, resolve: settings.rewriteUrl).single;
      expect(source.alternativeUrls, hasLength(1));
      final restored = MediaSource.fromJson(source.toJson());
      expect(
        liveCandidates(
          restored,
          LivePlaybackStrategy.lowLatency,
          LiveTransport.auto,
        ),
        [settings.rewriteUrl(rtmp), settings.rewriteUrl(hls)],
      );
      expect(
        liveCandidates(
          restored,
          LivePlaybackStrategy.smooth,
          LiveTransport.auto,
        ),
        [settings.rewriteUrl(hls), settings.rewriteUrl(rtmp)],
      );
    },
  );
  test(
    'forced transports do not silently revert and replays retain original source',
    () {
      const source = MediaSource(id: 'a', name: 'PPT', url: hls, live: true);
      expect(
        liveCandidates(
          source,
          LivePlaybackStrategy.lowLatency,
          LiveTransport.rtmp,
        ),
        isEmpty,
      );
      expect(
        liveCandidates(
          source,
          LivePlaybackStrategy.lowLatency,
          LiveTransport.auto,
        ),
        [hls],
      );
      const replay = MediaSource(
        id: 'r',
        name: '录像',
        url: 'https://host/a.mp4',
        alternativeUrls: [rtmp],
      );
      expect(
        liveCandidates(
          replay,
          LivePlaybackStrategy.lowLatency,
          LiveTransport.rtmp,
        ),
        [replay.url],
      );
    },
  );
  test('saved settings migrate and preserve strategy and transport', () {
    expect(
      AppSettings.fromJson({}).liveStrategy,
      LivePlaybackStrategy.lowLatency,
    );
    expect(
      AppSettings.fromJson({'liveStrategy': 'invalid'}).liveTransport,
      LiveTransport.auto,
    );
    final original = AppSettings(
      liveStrategy: LivePlaybackStrategy.smooth,
      liveTransport: LiveTransport.hls,
    );
    final restored = AppSettings.fromJson(original.toJson());
    expect(restored.liveStrategy, original.liveStrategy);
    expect(restored.liveTransport, original.liveTransport);
  });
}
