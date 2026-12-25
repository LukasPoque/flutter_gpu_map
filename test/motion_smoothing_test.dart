import 'package:flutter_gpu_map/src/widgets/motion_smoothing.dart';
import 'package:flutter_test/flutter_test.dart';

/// A map on a graphics chip that needs [smooth] seconds for a picture with
/// multisampling and [rough] seconds for one without.
class _Chip {
  _Chip({required this.smooth, required this.rough});

  double smooth, rough;
  final motion = MotionSmoothing();

  /// Whether the pictures of the last [move] or [rest] were drawn without.
  final drawnWithout = <bool>[];

  void _run(double seconds, {required bool moved, bool isSmoothed = true}) {
    drawnWithout.clear();
    for (var time = 0.0; time < seconds;) {
      final delta = motion.isOff ? rough : smooth;
      motion.frame(delta, moved: moved, isNew: true, isSmoothed: isSmoothed);
      drawnWithout.add(motion.isOff);
      time += delta;
    }
  }

  void move(double seconds, {bool isSmoothed = true}) =>
      _run(seconds, moved: true, isSmoothed: isSmoothed);

  void rest([double seconds = 1]) => _run(seconds, moved: false);

  double get shareWithout =>
      drawnWithout.where((each) => each).length / drawnWithout.length;
}

void main() {
  test('a chip that is fast enough always draws with multisampling', () {
    final chip = _Chip(smooth: 1 / 60, rough: 1 / 120)..move(20);
    expect(chip.shareWithout, 0);
  });

  test('a slow chip goes without in a motion, and in the next ones', () {
    final chip = _Chip(smooth: 0.08, rough: 0.03)..move(3);
    expect(chip.shareWithout, greaterThan(0.8));
    chip.rest();
    expect(chip.motion.isOff, isFalse);
    // At once this time.
    chip.move(2);
    expect(chip.shareWithout, 1);
  });

  test('a map at rest is drawn in full quality after a moment', () {
    final chip = _Chip(smooth: 0.08, rough: 0.03)
      ..move(3)
      ..rest(MotionSmoothing.rest - 0.05);
    expect(chip.motion.isOff, isTrue, reason: 'the finger may go on');
    chip.rest(0.1);
    expect(chip.motion.isOff, isFalse);
    expect(chip.motion.isMoving, isFalse);
  });

  test('goes back where it does not help, and does not ask again soon', () {
    final chip = _Chip(smooth: 0.05, rough: 0.049)..move(3);
    expect(chip.drawnWithout, contains(true), reason: 'tried');
    expect(chip.motion.isOff, isFalse);
    chip.move(10);
    expect(chip.shareWithout, 0);
    chip.move(20);
    expect(chip.drawnWithout, contains(true), reason: 'tried once more');
    expect(chip.shareWithout, lessThan(0.1));
  });

  test('takes multisampling back when the map got lighter', () {
    final chip = _Chip(smooth: 0.08, rough: 0.03)..move(15);
    expect(chip.motion.isOff, isTrue);
    chip
      ..smooth = 0.01
      ..rough = 0.005
      ..move(1);
    expect(chip.motion.isOff, isTrue, reason: 'not in the middle of a motion');
    chip
      ..rest()
      ..move(5);
    expect(chip.shareWithout, 0);
  });

  test('looks again less and less often where it stays slow', () {
    final chip = _Chip(smooth: 0.08, rough: 0.03);
    // The motions that began with multisampling, of 200 with two seconds each.
    final looked = <int>[];
    for (var i = 0; i < 200; i++) {
      chip
        ..move(2)
        ..rest()
        ..move(0.1);
      if (chip.drawnWithout.contains(false)) looked.add(i);
    }
    printOnFailure('$looked');
    expect(looked.length, inInclusiveRange(3, 6));
    for (var i = 2; i < looked.length; i++) {
      expect(
        looked[i] - looked[i - 1],
        greaterThan(looked[i - 1] - looked[i - 2]),
      );
    }
  });

  test('a single slow picture changes nothing', () {
    final motion = MotionSmoothing();
    for (var i = 0; i < 300; i++) {
      motion.frame(
        i % 20 == 0 ? 0.09 : 0.008,
        moved: true,
        isNew: true,
        isSmoothed: true,
      );
      expect(motion.isOff, isFalse);
    }
  });

  test('counts pictures, not frames that show the last one again', () {
    final motion = MotionSmoothing();
    for (var i = 0; i < 100 && !motion.isOff; i++) {
      motion.frame(0.01, moved: true, isNew: i % 4 == 0, isSmoothed: true);
    }
    expect(motion.isOff, isTrue);
  });

  test('a map that needs no multisampling is left alone', () {
    final chip = _Chip(smooth: 0.08, rough: 0.03)..move(5, isSmoothed: false);
    expect(chip.shareWithout, 0);
  });

  test('the pause before a motion is not the time of a picture', () {
    final motion = MotionSmoothing();
    for (var i = 0; i < 40; i++) {
      // A tap on a button moves the map for one frame, then it stands still
      // and draws nothing, for as long as a second.
      motion
        ..frame(0, moved: true, isNew: true, isSmoothed: true)
        ..frame(0.008, moved: false, isNew: true, isSmoothed: true)
        ..frame(1, moved: false, isNew: true, isSmoothed: true);
      expect(motion.isOff, isFalse);
    }
  });
}
