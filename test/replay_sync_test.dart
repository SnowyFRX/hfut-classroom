import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/services/replay_sync.dart';

class FakePeer extends ReplayPeer {
  @override
  final String id;
  @override
  String get name => id;
  @override
  Duration position;
  @override
  Duration duration;
  @override
  bool playing = false;
  @override
  bool buffering = false;
  @override
  bool ready = true;
  @override
  double rate = 1;
  int seeks = 0;
  FakePeer(
    this.id, {
    this.position = Duration.zero,
    this.duration = const Duration(minutes: 60),
  });
  @override
  Future<void> seek(Duration value) async {
    seeks++;
    position = value;
  }

  @override
  Future<void> setPlaying(bool value) async {
    playing = value;
  }

  @override
  Future<void> setRate(double value) async {
    rate = value;
  }
}

void main() {
  late ReplaySync sync;
  late FakePeer teacher;
  late FakePeer ppt;
  setUp(() {
    sync = ReplaySync(onChanged: () {}, autoTick: false);
    teacher = FakePeer('teacher');
    ppt = FakePeer('ppt');
    sync.add(teacher, primary: true);
    sync.add(ppt);
  });
  tearDown(() => sync.close());
  test(
    'any linked replay controls seek, play, pause and rate for every peer',
    () async {
      await sync.seek(const Duration(seconds: 30), sourceId: 'ppt');
      expect(teacher.position, const Duration(seconds: 30));
      expect(ppt.position, teacher.position);
      await sync.setPlaying(true, sourceId: 'ppt');
      expect(teacher.playing && ppt.playing, isTrue);
      await sync.setRate(1.5, sourceId: 'teacher');
      expect(ppt.rate, 1.5);
      await sync.setPlaying(false, sourceId: 'teacher');
      expect(teacher.playing || ppt.playing, isFalse);
    },
  );
  test(
    'sync can be disabled, then re-enabled around the selected master',
    () async {
      await sync.setEnabled(false);
      await sync.seek(const Duration(seconds: 40), sourceId: 'ppt');
      await sync.setPlaying(true, sourceId: 'ppt');
      expect(teacher.position, Duration.zero);
      expect(teacher.playing, isFalse);
      await sync.selectMaster('ppt');
      await sync.setEnabled(true);
      expect(teacher.position, const Duration(seconds: 40));
      expect(teacher.playing, isTrue);
    },
  );
  test(
    'different recording start offsets affect seeks and clamp to media bounds',
    () async {
      await sync.setOffset('ppt', const Duration(seconds: 2));
      await sync.seek(const Duration(seconds: 10));
      expect(teacher.position, const Duration(seconds: 10));
      expect(ppt.position, const Duration(seconds: 12));
      await sync.seek(const Duration(seconds: 5), sourceId: 'ppt');
      expect(teacher.position, const Duration(seconds: 3));
      await sync.setOffset('ppt', const Duration(seconds: -2));
      await sync.seek(Duration.zero);
      expect(ppt.position, Duration.zero);
      expect(
        () => sync.setOffset('ppt', const Duration(minutes: 11)),
        throwsArgumentError,
      );
    },
  );
  test(
    'drift correction ignores small timing jitter and rate-limits corrective seeks',
    () async {
      teacher.position = const Duration(seconds: 10);
      ppt.position = const Duration(milliseconds: 9750);
      await sync.tick();
      expect(ppt.seeks, 0);
      ppt.position = const Duration(seconds: 8);
      await sync.tick();
      expect(ppt.position, teacher.position);
      expect(ppt.seeks, 1);
      ppt.position = const Duration(seconds: 9);
      await sync.tick();
      expect(ppt.seeks, 1);
    },
  );
  test(
    'buffering holds the group, resumes, and never overrides an explicit pause',
    () async {
      await sync.setPlaying(true);
      ppt.buffering = true;
      await sync.tick();
      expect(sync.waitingForBuffer, isTrue);
      expect(teacher.playing || ppt.playing, isFalse);
      ppt.buffering = false;
      await sync.tick();
      expect(teacher.playing && ppt.playing, isTrue);
      ppt.buffering = true;
      await sync.tick();
      await sync.setPlaying(false);
      ppt.buffering = false;
      await sync.tick();
      expect(teacher.playing || ppt.playing, isFalse);
    },
  );
  test(
    'shorter followers end without seek loops, while master ending pauses the group',
    () async {
      ppt.duration = const Duration(seconds: 5);
      ppt.position = ppt.duration;
      teacher.position = const Duration(seconds: 8);
      await sync.setPlaying(true);
      expect(ppt.playing, isFalse);
      await sync.tick();
      expect(ppt.seeks, 0);
      expect(ppt.playing, isFalse);
      expect(teacher.playing, isTrue);
      teacher.position = teacher.duration;
      await sync.tick();
      expect(teacher.playing, isFalse);
      expect(sync.desiredPlaying, isFalse);
    },
  );
  test(
    'negative offsets wait for the recording start before joining playback',
    () async {
      await sync.setOffset('ppt', const Duration(seconds: -2));
      await sync.setPlaying(true);
      expect(teacher.playing, isTrue);
      expect(ppt.playing, isFalse);
      teacher.position = const Duration(seconds: 3);
      await sync.tick();
      expect(ppt.playing, isTrue);
      expect(ppt.position, const Duration(seconds: 1));
      expect(teacher.position, const Duration(seconds: 3));
    },
  );
  test(
    'removing master selects a remaining peer and clearing invalidates queued work',
    () async {
      sync.remove('teacher');
      expect(sync.master?.id, 'ppt');
      final pending = sync.seek(const Duration(seconds: 30));
      sync.clear();
      await pending;
      expect(ppt.position, Duration.zero);
      expect(sync.peers, isEmpty);
    },
  );
}
