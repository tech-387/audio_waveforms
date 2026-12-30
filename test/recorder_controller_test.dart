import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:audio_waveforms/src/base/constants.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(Constants.methodChannelName);

  /// Native method that fails.
  String? failingMethod;

  setUp(() {
    failingMethod = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == failingMethod) {
            throw PlatformException(code: 'failed');
          }
          return switch (call.method) {
            Constants.pauseRecording => false,
            Constants.stopRecording => <Object?, Object?>{},
            _ => true,
          };
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('a failed start leaves the recorder stopped', () async {
    final controller = RecorderController();

    failingMethod = Constants.startRecording;
    await expectLater(
      controller.record(path: '/first.m4a'),
      throwsA(isA<PlatformException>()),
    );
    expect(controller.recorderState, RecorderState.stopped);

    failingMethod = null;
    await controller.record(path: '/second.m4a');
    expect(controller.recorderState, RecorderState.recording);
  });

  for (final isPaused in [false, true]) {
    test('can record again after a failed stop, paused: $isPaused', () async {
      final controller = RecorderController();
      await controller.record(path: '/first.m4a');
      if (isPaused) await controller.pause();

      failingMethod = Constants.stopRecording;
      await expectLater(controller.stop(), throwsA(isA<PlatformException>()));
      expect(controller.recorderState, RecorderState.stopped);
      expect(controller.isRecording, isFalse);

      failingMethod = null;
      await controller.record(path: '/second.m4a');
      expect(controller.recorderState, RecorderState.recording);
    });
  }
}
