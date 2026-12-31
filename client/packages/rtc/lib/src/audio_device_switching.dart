// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking a microphone or speaker, `camera_switching.dart`'s own shape for
/// audio: the room is handed in per call rather than held here, so this
/// stays a plain, test-friendly class with no LiveKit connection of its own.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'audio_devices.dart';
import 'audio_publish_options.dart';
import 'screen_share_audio_options.dart';
import 'pulse_audio.dart';
import 'held_capture.dart';
import 'mic_capture_options.dart';
import 'replaced_captures.dart';
import 'voice_log.dart';
import 'voice_models.dart';
import 'voice_processing.dart';
import 'web_capture_chain.dart';

/// Points a live [lk.Room]'s capture at [device]. A seam so tests can see
/// what a mid-call pick sends without a native audio stack.
typedef LiveInputSwitch = Future<void> Function(
  lk.Room room,
  lk.MediaDevice device,
);

/// Points a live [lk.Room]'s playback at [device]; a seam like [LiveInputSwitch].
typedef LiveOutputSwitch = Future<void> Function(
  lk.Room room,
  lk.MediaDevice device,
);

/// One look at what is plugged in.
typedef ListedAudioDevices = ({
  List<AudioDevice> inputs,
  List<AudioDevice> outputs,
});

class AudioDeviceSwitching {
  AudioDeviceSwitching(
    this._devices, {
    LiveInputSwitch? liveInput,
    LiveOutputSwitch? liveOutput,
    PulseAudio? pulse,
    lk.PlatformType Function()? platform,
    this.log,
  })  : _platform = platform ?? lk.lkPlatform,
        _liveInput = liveInput ?? switchLiveInput,
        _liveOutput = liveOutput ?? _switchLiveOutput,
        _pulse = pulse ?? PulseAudio();

  /// Where the effective capture options are written when they change.
  final VoiceLog? log;

  String? _loggedOptions;

  /// Which of libwebrtc's filters the next capture opens with.
  VoiceProcessing processing = const VoiceProcessing();

  /// Whether one of our own filters cleans and levels the microphone right
  /// now, in which case libwebrtc's auto gain and noise suppression stay off
  /// however [processing] reads: both run before our filter and spoil it.
  bool Function() levelsNatively = _never;

  /// Whether the person picked Studio, which opens the capture with every filter off.
  bool Function() studio = _never;

  /// Whether the answer sets the microphone's rate, so it is published with room up to Studio's.
  bool soundInAnswer = false;

  /// [processing] as the next capture opens with it.
  VoiceProcessing get effectiveProcessing {
    if (studio()) return const VoiceProcessing.none();
    if (!levelsNatively()) return processing;
    return processing.copyWith(
      autoGainControl: false,
      noiseSuppression:
          processing.noiseSuppression && !suppressionStandsAlone(_platform()),
    );
  }

  static bool _never() => false;

  final AudioDevices _devices;
  final lk.PlatformType Function() _platform;
  final LiveInputSwitch _liveInput;
  final LiveOutputSwitch _liveOutput;

  /// Applies a pick that came from the sound server's list rather than
  /// libwebrtc's; see `pulse_audio_io.dart`.
  final PulseAudio _pulse;

  // What the person chose, kept even while that device is unplugged.
  String? _chosenInputId;
  String? _chosenOutputId;

  // What is in use now: the choice while it is plugged in, otherwise the system default (null).
  String? _preferredInputId;
  String? _preferredOutputId;

  // Set while a call-only fallback has moved the live input off the choice.
  bool _inputOnFallback = false;
  bool _chosenInputWentMissing = false;

  /// Whether picking a specific microphone actually changes the live call.
  /// False on mobile: `Hardware.selectAudioInput` (livekit_client 2.13.2,
  /// the pinned version) warns and returns without doing anything for iOS
  /// and Android, so offering a picker there would be a control that
  /// quietly does nothing.
  bool get supportsInputSelection => !lk.lkPlatformIsMobile();

  /// Whether picking a specific speaker actually changes playback. False on
  /// web and iOS: `Room.setAudioOutputDevice` falls through to
  /// `Hardware.selectAudioOutput`, which explicitly excludes both, and
  /// browser support for the web-only alternative (`setSinkId`) is not
  /// consistent enough across this app's targets to offer a picker that
  /// would work on some of the fleet and silently not on the rest.
  bool get supportsOutputSelection =>
      !lk.lkPlatformIs(lk.PlatformType.web) &&
      !lk.lkPlatformIs(lk.PlatformType.iOS);

  Future<List<AudioDevice>> inputs() => _devices.inputs();
  Future<List<AudioDevice>> outputs() => _devices.outputs();
  Stream<void> get onChange => _devices.onChange;

  Future<ListedAudioDevices> list() async {
    final [inputs, outputs] =
        await Future.wait([this.inputs(), this.outputs()]);
    return (inputs: inputs, outputs: outputs);
  }

  /// The [lk.RoomOptions] a fresh join should carry, layering whatever is
  /// currently preferred onto [base], so a device chosen before joining
  /// takes effect from the very first published track rather than only
  /// after a live switch; see [selectInput]/[selectOutput] for the mid-call
  /// path.
  lk.RoomOptions roomOptions(lk.RoomOptions base) => base.copyWith(
        defaultAudioPublishOptions: soundInAnswer
            ? microphonePublishOptions(upTo: kStudioMicrophoneBitrate)
            : null,
        defaultAudioCaptureOptions: captureOptions(),
        defaultAudioOutputOptions: lk.AudioOutputOptions(
          deviceId:
              isPulseDeviceId(_preferredOutputId) ? null : _preferredOutputId,
        ),
      );

  /// Opens with [effectiveProcessing]; a browser runs the same chain in a worklet [processor].
  MicCaptureOptions captureOptions() {
    // libwebrtc cannot open a sound server node; [applyServerRouting] moves the stream instead.
    final deviceId =
        isPulseDeviceId(_preferredInputId) ? null : _preferredInputId;
    final opened = effectiveProcessing;
    final why = studio()
        ? ' (studio: unprocessed)'
        : '${opened.autoGainControl != processing.autoGainControl ? ' (agc off: the chain levels)' : ''}'
            '${opened.noiseSuppression != processing.noiseSuppression ? ' (ns off: the chain filters)' : ''}';
    final line =
        'voice-ns: capture options device=${deviceId == null ? 'default' : 'picked'} ${opened.summary}$why';
    if (line != _loggedOptions) {
      _loggedOptions = line;
      log?.call(line);
    }
    return MicCaptureOptions(
      deviceId: deviceId,
      echoCancellation: opened.echoCancellation,
      autoGainControl: opened.autoGainControl,
      noiseSuppression: opened.noiseSuppression,
      processor: webCaptureProcessor(),
      // The session releases a muted capture after a grace period; reopening on every unmute flips Bluetooth profiles and clips the first syllable.
      stopAudioCaptureOnMute: false,
    );
  }

  /// Whether both devices are the system's own, so no list can change what is used.
  bool get nothingChosen =>
      _chosenInputId == null &&
      _chosenOutputId == null &&
      _preferredInputId == null &&
      _preferredOutputId == null;

  /// Windows lists nothing until something opened audio, so a listing there may; see [HardwareAudioDevices].
  bool get listingMayOpenMic => _platform() == lk.PlatformType.windows;

  /// The microphone the person chose, kept while it is unplugged.
  String? get chosenInput => _chosenInputId;

  /// The microphone in use now, or null for the system default.
  String? get inputInUse => _preferredInputId;

  /// The speaker in use now, or null for the system default.
  String? get outputInUse => _preferredOutputId;

  /// Whether the capture rides whatever the system default microphone is.
  bool get followsSystemDefaultInput => _preferredInputId == null;

  /// Whether playback rides whatever the system default speaker is.
  bool get followsSystemDefaultOutput => _preferredOutputId == null;

  /// The microphone in use now, or the system default's entry; null when neither is listed.
  Future<AudioDevice?> inputDeviceInUse() async {
    final id = _preferredInputId;
    if (id == null) return _devices.systemDefaultInput();
    return resolveAudioDevice(await inputs(), id);
  }

  /// [inputDeviceInUse]'s counterpart for the speaker.
  Future<AudioDevice?> outputDeviceInUse() async {
    final id = _preferredOutputId;
    if (id == null) return _devices.systemDefaultOutput();
    return resolveAudioDevice(await outputs(), id);
  }

  /// Changes whenever a microphone appears, goes, or becomes the system
  /// default, so a capture on the old default can be told to move.
  Future<String> inputSignature() async {
    final ids = [for (final d in await inputs()) d.id]..sort();
    final fallback = (await _devices.systemDefaultInput())?.id ??
        await _pulse.defaultNode(capture: true) ??
        '';
    return '$fallback|${ids.join(',')}';
  }

  /// [inputId] while that microphone is plugged in, otherwise null (the system
  /// default): a browser refuses an unknown id outright and a desktop engine
  /// keeps whatever it last used, so the preview must not ask for it.
  Future<String?> pluggedInputId(String? inputId) async {
    if (inputId == null) return null;
    try {
      return resolveAudioDevice(await inputs(), inputId)?.id;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not list microphones; keeping the chosen one',
        error,
        stack,
      );
      return inputId;
    }
  }

  /// A capture that opens [inputId] without a call, for the level preview.
  lk.AudioCaptureOptions previewCaptureOptions(String? inputId) => studio()
      ? rawCaptureOptions(inputId)
      : lk.AudioCaptureOptions(
          deviceId: isPulseDeviceId(inputId) ? null : inputId,
          stopAudioCaptureOnMute: false,
        );

  /// A capture with every libwebrtc processing stage off, for a raw sample.
  lk.AudioCaptureOptions rawCaptureOptions(String? inputId) =>
      lk.AudioCaptureOptions(
        deviceId: isPulseDeviceId(inputId) ? null : inputId,
        noiseSuppression: false,
        echoCancellation: false,
        autoGainControl: false,
        highPassFilter: false,
        voiceIsolation: false,
        typingNoiseDetection: false,
        stopAudioCaptureOnMute: false,
      );

  /// Moves a just-opened preview capture onto a sound-server node.
  Future<void> routePreviewInput(String? inputId) async {
    if (inputId == null) {
      final serverDefault = await _pulse.defaultNode(capture: true);
      if (serverDefault != null) {
        await _pulse.moveOwnStreams(capture: true, deviceId: serverDefault);
      }
      return;
    }
    if (isPulseDeviceId(inputId)) {
      await _pulse.moveOwnStreams(capture: true, deviceId: inputId);
    }
  }

  /// Whether the chosen microphone is absent from a list that names others.
  /// An empty list says nothing, and one read can be partial mid-change.
  Future<bool> chosenInputMissing() async {
    final chosen = _chosenInputId;
    if (chosen == null) return false;
    final listed = await inputs();
    return listed.isNotEmpty && resolveAudioDevice(listed, chosen) == null;
  }

  /// Falls back to the system default for a chosen microphone or speaker that
  /// is not plugged in, so the next [roomOptions] does not ask the browser for
  /// a device it would refuse. True when the microphone in use was the one
  /// dropped, so a live capture on it needs reopening.
  Future<bool> forgetUnpluggedPreferences({ListedAudioDevices? listed}) async =>
      (await reconcilePreferences(null, listed: listed)).inputDropped;

  /// [forgetUnpluggedPreferences], and the other way too: a chosen device that
  /// is plugged in again is used again, so a headset that blinks off Bluetooth
  /// does not leave the call on the default while Settings still shows it.
  /// A returned speaker is applied to [room] when one is given, and [listed]
  /// saves a look that was made already.
  Future<({bool inputDropped, bool inputRestored})> reconcilePreferences(
    lk.Room? room, {
    ListedAudioDevices? listed,
  }) async {
    final (:inputs, :outputs) = listed ?? await list();
    // An empty list is a platform that has not enumerated yet, not an unplugged headset.
    final input = inputs.isEmpty ? _preferredInputId : _inputToUse(inputs);
    final output = outputs.isEmpty
        ? _preferredOutputId
        : resolveAudioDevice(outputs, _chosenOutputId)?.id;
    final result = (
      inputDropped: _preferredInputId != null && input == null,
      inputRestored: input != null && _preferredInputId != input,
    );
    final outputRestored = _preferredOutputId == null && output != null;
    _preferredInputId = input;
    _preferredOutputId = output;
    if (outputRestored && room != null) {
      await selectOutput(room, resolveAudioDevice(outputs, output));
    }
    return result;
  }

  /// The choice, unless a call-only fallback is still plugged in and the
  /// choice has not come back from being unplugged.
  String? _inputToUse(List<AudioDevice> inputs) {
    final chosen = resolveAudioDevice(inputs, _chosenInputId)?.id;
    if (!_inputOnFallback) return chosen;
    final fallbackPlugged = _preferredInputId == null ||
        resolveAudioDevice(inputs, _preferredInputId) != null;
    if (chosen == null) {
      _chosenInputWentMissing = _chosenInputId != null;
      return fallbackPlugged ? _preferredInputId : null;
    }
    if (!_chosenInputWentMissing && fallbackPlugged) return _preferredInputId;
    _inputOnFallback = false;
    return chosen;
  }

  /// Puts the choice back after a call-only fallback, so the next call uses it.
  void endFallback() {
    if (_inputOnFallback) _preferredInputId = _chosenInputId;
    _inputOnFallback = false;
    _chosenInputWentMissing = false;
    _preferredOutputId = _chosenOutputId;
  }

  /// Applies [device] to [room]'s live input when one exists and this
  /// platform honours it, and remembers it either way for the next
  /// [roomOptions].
  ///
  /// Null means the system default. Mid-call, that selects the platform's
  /// own default entry, and changes nothing live where it lists none: the
  /// first physical device is not the system default.
  ///
  /// With [remember] false only the live capture moves: the choice stays, for
  /// a call-only fallback.
  ///
  /// True when the live capture was reopened on the new device.
  Future<bool> selectInput(
    lk.Room? room,
    AudioDevice? device, {
    bool remember = true,
  }) async {
    _preferredInputId = device?.id;
    if (remember) {
      _chosenInputId = device?.id;
      _inputOnFallback = false;
    } else {
      _inputOnFallback = true;
      _chosenInputWentMissing = false;
    }
    if (room == null || !supportsInputSelection) return false;
    final target = device ?? await _devices.systemDefaultInput();
    if (target == null) {
      // libwebrtc knows no default here; the sound server's own one is the system default.
      final serverDefault = await _pulse.defaultNode(capture: true);
      if (serverDefault != null) {
        await _pulse.moveOwnStreams(capture: true, deviceId: serverDefault);
      }
      return false;
    }
    if (isPulseDeviceId(target.id)) {
      await _pulse.moveOwnStreams(capture: true, deviceId: target.id);
      return false;
    }
    _holdLiveInput(room);
    await _liveInput(room, _asMediaDevice(target, 'audioinput'));
    return true;
  }

  /// Where a call's replaced captures wait for its end; null outside a session.
  ReplacedCaptures? replaced;

  /// A new device restarts the published capture, which lets go of the old one.
  void _holdLiveInput(lk.Room room) {
    final held = replaced;
    if (held == null) return;
    final publications =
        voiceSourced<lk.LocalTrackPublication<lk.LocalAudioTrack>>(
      room.localParticipant?.audioTrackPublications ?? const [],
      (p) => p.source,
    );
    for (final publication in publications) {
      final track = publication.track;
      if (track is lk.LocalAudioTrack) holdCapture(track, held);
    }
  }

  Future<void>? _routing;
  bool _routeAgain = false;

  /// Re-points this process's streams at the preferred sound server nodes;
  /// a new stream (a join, a restarted capture) starts on the server default.
  /// Asks that land while one runs share it and earn one more pass, not one each.
  Future<void> applyServerRouting() {
    if (_routing case final running?) {
      _routeAgain = true;
      return running;
    }
    final run = _routeUntilSettled().whenComplete(() => _routing = null);
    return _routing = run;
  }

  Future<void> _routeUntilSettled() async {
    do {
      _routeAgain = false;
      final input = _preferredInputId;
      final output = _preferredOutputId;
      if (isPulseDeviceId(input)) {
        await _pulse.moveOwnStreams(capture: true, deviceId: input!);
      }
      if (isPulseDeviceId(output)) {
        await _pulse.moveOwnStreams(capture: false, deviceId: output!);
      }
    } while (_routeAgain);
  }

  /// Keeps new playback streams of this process on the chosen speaker; the
  /// caller cancels the subscription when the call ends.
  StreamSubscription<void> followPlaybackStarts() =>
      _pulse.ownPlaybackStarts.listen((_) => unawaited(_reroute()));

  Future<void> _reroute() async {
    try {
      await applyServerRouting();
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice,
          'Could not move a new call stream to the chosen device',
          error,
          stack);
    }
  }

  /// `Room.setAudioInputDevice` only sets the native device and room default on desktop, so the published track kept capturing the old microphone and re-opened it on restart.
  /// On web it restarts every audio publication, share audio included, so there only the microphone is touched.
  static Future<void> switchLiveInput(
    lk.Room room,
    lk.MediaDevice device, {
    bool? web,
    void Function(lk.MediaDevice device)? select,
  }) async {
    if (web ?? lk.lkPlatformIs(lk.PlatformType.web)) {
      (select ?? _selectHardwareInput)(device);
    } else {
      await room.setAudioInputDevice(device);
    }
    final publications =
        voiceSourced<lk.LocalTrackPublication<lk.LocalAudioTrack>>(
      room.localParticipant?.audioTrackPublications ?? const [],
      (p) => p.source,
    );
    for (final publication in publications) {
      final track = publication.track;
      if (track is lk.LocalAudioTrack) await track.setDeviceId(device.deviceId);
    }
  }

  static void _selectHardwareInput(lk.MediaDevice device) =>
      lk.Hardware.instance.selectedAudioInput = device;

  /// [selectInput]'s counterpart for output.
  Future<void> selectOutput(
    lk.Room? room,
    AudioDevice? device, {
    bool remember = true,
  }) async {
    _preferredOutputId = device?.id;
    if (remember) _chosenOutputId = device?.id;
    if (room == null || !supportsOutputSelection) return;
    final target = device ?? await _defaultOutput();
    if (target == null) {
      // libwebrtc knows no default here; the sound server's own one is the system default.
      final serverDefault = await _pulse.defaultNode(capture: false);
      if (serverDefault != null) {
        await _pulse.moveOwnStreams(capture: false, deviceId: serverDefault);
      }
      return;
    }
    if (isPulseDeviceId(target.id)) {
      await _pulse.moveOwnStreams(capture: false, deviceId: target.id);
      return;
    }
    await _liveOutput(room, _asMediaDevice(target, 'audiooutput'));
  }

  /// Opening the microphone makes the native plugin select the default
  /// speaker again, and a device change can shift the list under a stored
  /// pick, so the pick is applied once more after each. A call that follows
  /// the system default asks Windows for the current default instead.
  /// Server nodes are moved by [applyServerRouting] instead.
  Future<void> reapplyOutput(lk.Room? room) async {
    final id = _preferredOutputId;
    if (room == null || isPulseDeviceId(id)) return;
    if (!supportsOutputSelection) return;
    final device = id == null
        ? _windowsDefaultOutput
        : resolveAudioDevice(await outputs(), id);
    if (device != null) {
      await _liveOutput(room, _asMediaDevice(device, 'audiooutput'));
    }
  }

  /// The id the Windows plugin resolves to the current default speaker, since
  /// its list names none.
  static const _windowsDefaultSpeaker =
      AudioDevice(id: 'default', label: 'System default');

  AudioDevice? get _windowsDefaultOutput =>
      _platform() == lk.PlatformType.windows ? _windowsDefaultSpeaker : null;

  Future<AudioDevice?> _defaultOutput() async =>
      await _devices.systemDefaultOutput() ?? _windowsDefaultOutput;

  static Future<void> _switchLiveOutput(lk.Room room, lk.MediaDevice device) =>
      room.setAudioOutputDevice(device);

  lk.MediaDevice _asMediaDevice(AudioDevice device, String kind) =>
      lk.MediaDevice(device.id, device.label, kind, device.groupId);
}
