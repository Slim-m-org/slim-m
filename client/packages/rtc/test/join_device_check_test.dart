// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join looks for the chosen devices beside its token request, and not at all when none was chosen.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/voice_audio_devices.dart';

import 'support/session_fakes.dart';

class _Listed extends NoDevices {
  int lists = 0;

  @override
  Future<List<AudioDevice>> inputs() async {
    lists++;
    return const [AudioDevice(id: 'desk', label: 'Desk')];
  }
}

class _Asked extends NoDevices {
  _Asked(this.onList);
  final void Function() onList;

  @override
  Future<List<AudioDevice>> inputs() async {
    onList();
    return const [AudioDevice(id: 'desk', label: 'Desk')];
  }
}

/// A headset that was chosen and is no longer plugged in.
class _Unplugged extends NoDevices {
  static const builtIn = AudioDevice(id: 'built-in', label: 'Built in');
  static const desk = AudioDevice(id: 'desk', label: 'Desk');

  @override
  Future<List<AudioDevice>> inputs() async => const [desk];
  @override
  Future<List<AudioDevice>> outputs() async => const [builtIn];
}

/// Notes what the capture was asked to open with.
class _OpenedMic extends CountingMic {
  final devices = <String?>[];

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) {
    if (enabled) devices.add(options?.deviceId);
    return super.setEnabled(enabled, options);
  }
}

/// Notes how often the devices had been listed when the connect began.
class _Room extends InstantRoom {
  _Room(this.devices);

  final _Listed devices;
  int? listedBefore;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      listedBefore = devices.lists;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Listed devices;
  late VoiceSession session;
  late _Room room;

  setUp(() {
    devices = _Listed();
    session = VoiceSession(
      roomFactory: () => room = _Room(devices),
      micPort: CountingMic(),
      audioDevices: devices,
      liveOutput: (room, device) async {},
      inputGate: InputGateMonitor.disabled(),
    );
    addTearDown(session.dispose);
  });

  Future<void> join() => session.join(url: 'wss://a.invalid', token: 't');

  Future<void> choose() async {
    await session.selectAudioInputDevice(
      const AudioDevice(id: 'desk', label: 'Desk'),
    );
    devices.lists = 0;
  }

  test('nothing is looked up when neither device was chosen', () async {
    session.prepareJoin();
    await join();

    expect(room.listedBefore, 0);
  });

  test('a chosen device is looked for once, from the moment of the ask',
      () async {
    await choose();

    session.prepareJoin();

    expect(devices.lists, 1);
    await join();
    expect(room.listedBefore, 1);
  });

  test('a join nothing prepared still looks', () async {
    await choose();

    await join();

    expect(room.listedBefore, 1);
  });

  for (final prepared in [false, true]) {
    final how = prepared ? 'a prepared join' : 'a join nothing prepared';

    test('$how uses the defaults for devices that are unplugged', () async {
      const usb = AudioDevice(id: 'usb', label: 'USB headset');
      final mic = _OpenedMic();
      final unplugged = VoiceSession(
        roomFactory: InstantRoom.new,
        micPort: mic,
        audioDevices: _Unplugged(),
        liveOutput: (room, device) async {},
        inputGate: InputGateMonitor.disabled(),
      );
      addTearDown(unplugged.dispose);
      Future<void> enter() async {
        if (prepared) {
          unplugged.prepareJoin();
          // The token request a join waits for.
          await pumpEventQueue();
        }
        await unplugged.join(url: 'wss://a.invalid', token: 't');
      }

      await unplugged.selectAudioInputDevice(usb);
      await unplugged.selectAudioOutputDevice(usb);

      await enter();
      expect(unplugged.audioOutputInUse, isNull);
      expect(mic.devices, [null]);

      // A rejoin puts a call-only fallback back to the choice first.
      await enter();
      expect(unplugged.audioOutputInUse, isNull);
      expect(mic.devices, [null, null]);
    });
  }

  test('a list made ahead is not used by a later join', () async {
    await choose();
    session.prepareJoin();
    await join();
    await join();

    expect(devices.lists, greaterThan(1));
  });

  test('only a join that opens the microphone lets a list open it', () async {
    final shut = <bool>[];
    late final VoiceAudioDevices owner;
    owner = VoiceAudioDevices(
      VoiceAudioDevicesHost(
        room: () => null,
        noteError: (_) {},
        supportsInputGate: () => false,
        applyInputGate: () async {},
        diag: (line, {level = LogLevel.info}) {},
      ),
      CountingMic(),
      devices: _Asked(() => shut.add(owner.keepsMicShut)),
      liveOutput: (room, device) async {},
    );
    await owner.switching.selectInput(
      null,
      const AudioDevice(id: 'desk', label: 'Desk'),
    );
    shut.clear();

    await owner.readyToJoin(opensMic: false);
    await owner.readyToJoin(opensMic: true);

    expect(shut, [true, false]);
    expect(owner.keepsMicShut, isFalse);
  });

  test('Windows waits for the join, since its list can open the microphone',
      () {
    bool opens(lk.PlatformType platform) =>
        AudioDeviceSwitching(NoDevices(), platform: () => platform)
            .listingMayOpenMic;

    expect(opens(lk.PlatformType.windows), isTrue);
    expect(opens(lk.PlatformType.linux), isFalse);
    expect(opens(lk.PlatformType.web), isFalse);
  });
}
