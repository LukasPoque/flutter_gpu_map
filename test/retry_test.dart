import 'dart:async';

import 'package:flutter_gpu_map/src/render/retry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the delay doubles up to half a minute', () {
    expect(
      [for (var i = 1; i <= 8; i++) retryDelay(i)],
      [1, 2, 4, 8, 16, 32, 32, 32],
    );
  });

  group('RetryClock', () {
    testWidgets('wakes the map when a retry is due, without frames', (
      tester,
    ) async {
      var woken = 0;
      final clock = RetryClock(() => woken++);
      final at = clock.retryAt(2);
      expect(clock.now, lessThan(at));
      await tester.pump(const Duration(milliseconds: 1900));
      expect(woken, 0);
      await tester.pump(const Duration(milliseconds: 200));
      expect(woken, 1);
      expect(clock.now, greaterThanOrEqualTo(at));
    });

    testWidgets('goes by the frames while the map draws', (tester) async {
      var woken = 0;
      final clock = RetryClock(() => woken++);
      final at = clock.retryAt(1);
      clock.advance(0.5);
      expect(woken, 0);
      clock.advance(0.6);
      expect(woken, 1);
      expect(clock.now, greaterThanOrEqualTo(at));
      // The timer has nothing more to say, and is not left behind.
      await tester.pump(const Duration(seconds: 2));
      expect(woken, 1);
    });

    testWidgets('leaves no timer behind', (tester) async {
      final clock = RetryClock(() => fail('disposed'));
      clock
        ..retryAt(1)
        ..dispose()
        // An answer that comes late.
        ..retryAt(1);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('RetryingLoad', () {
    late List<String> loaded;
    late List<Object> errors;
    late int settled;
    late RetryClock clock;
    late RetryingLoad<String> load;

    setUp(() {
      loaded = [];
      errors = [];
      settled = 0;
      clock = RetryClock(() {});
      load = RetryingLoad(
        clock: clock,
        onLoaded: loaded.add,
        onFailed: errors.add,
        onSettled: () => settled++,
      );
    });
    tearDown(() => clock.dispose());

    test('gives what was loaded and asks for a frame', () async {
      load.start(() async => 'a');
      expect(load.isLoading, isTrue);
      await pumpEventQueue();
      expect(load.value, 'a');
      expect(load.isLoading, isFalse);
      expect(loaded, ['a']);
      expect(settled, 1);
    });

    test('reports the first failure once and tries again when due', () async {
      var attempts = 0;
      load.start(() async {
        if (++attempts < 3) throw StateError('$attempts');
        return 'a';
      });
      await pumpEventQueue();
      expect(load.failures, 1);
      expect(load.isLoading, isFalse);
      expect(settled, 1);

      load.retry();
      expect(attempts, 1, reason: 'not yet');
      clock.advance(1);
      load.retry();
      expect(load.isLoading, isTrue);
      await pumpEventQueue();
      expect(attempts, 2);
      expect(errors, hasLength(1));
      expect(settled, 2);

      clock.advance(1);
      load.retry();
      expect(attempts, 2, reason: 'the delay has grown');
      clock.advance(1);
      load.retry();
      await pumpEventQueue();
      expect(load.value, 'a');
      expect(load.failures, 0);
    });

    test('loads what is wanted now, whatever answers late', () async {
      final first = Completer<String>(), second = Completer<String>();
      load
        ..start(() => first.future)
        ..start(() => second.future);
      first.complete('old');
      await pumpEventQueue();
      expect(load.value, isNull);
      expect(load.isLoading, isTrue);
      second.complete('new');
      await pumpEventQueue();
      expect(loaded, ['new']);
      expect(settled, 1);
    });

    test('the late failure of an old load is no failure', () async {
      final first = Completer<String>();
      load
        ..start(() => first.future)
        ..start(() async => 'new');
      first.completeError(StateError('old'));
      await pumpEventQueue();
      expect(errors, isEmpty);
      expect(load.value, 'new');
    });

    test('nothing comes after it was stopped', () async {
      load
        ..start(() async => 'a')
        ..stop();
      await pumpEventQueue();
      expect(loaded, isEmpty);
      expect(settled, 0);
      load.retry();
      expect(load.isLoading, isFalse);
    });
  });
}
