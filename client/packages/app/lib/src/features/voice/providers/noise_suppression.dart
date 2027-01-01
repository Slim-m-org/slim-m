// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which noise suppression the microphone uses on a host with the native
/// capture chain: libwebrtc's own (standard), rnnoise in its place (strong),
/// or DeepFilterNet with rnnoise beside it (strongest, Linux and Windows).
/// [NoiseSuppressionChoice.spaceDefault] is what a member who has not chosen
/// is saved as: it follows the Space's choice on `/version`, only ever Standard
/// or Strong, and no picker lists it.
/// [NoiseSuppressionChoice.studio] turns every voice step off and is saved in its
/// own flag, so the choice under it is still there when it is left (decision 0185).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart'
    show supportsStrongestNoiseSuppression, supportsStudioMicrophone;

import '../../../providers/providers.dart';
import 'voice_controller.dart';

import 'package:slimm_api/api.dart' show LogTag, reportFailure;

enum NoiseSuppressionChoice {
  spaceDefault('space'),
  standard('standard'),
  strong('strong'),
  strongest('strongest'),
  studio('studio');

  const NoiseSuppressionChoice(this.wire);

  final String wire;

  static NoiseSuppressionChoice parse(String? raw) => values.firstWhere(
    (choice) => choice.wire == raw,
    orElse: () => spaceDefault,
  );

  /// Whether this choice means rnnoise runs, given the Space's default.
  bool isStrong({required bool spaceStrong}) => switch (this) {
    spaceDefault => spaceStrong,
    standard || studio => false,
    strong || strongest => true,
  };

  /// Whether DeepFilterNet is asked for. A host that cannot run it gets
  /// Strong instead, so a saved Strongest never leaves a call with less.
  bool isStrongest({required bool supported}) => this == strongest && supported;

  /// The listed choice the Space's default is, or null until the server has said.
  static NoiseSuppressionChoice? defaultFor({required bool? spaceStrong}) =>
      switch (spaceStrong) {
        null => null,
        true => strong,
        false => standard,
      };

  /// The listed choice a picker shows as selected; Strongest where it cannot run shows as Strong.
  /// A Space not read yet is Standard, as it is for a call.
  NoiseSuppressionChoice selectedFor({
    required bool? spaceStrong,
    required bool supported,
  }) => switch (this) {
    spaceDefault => defaultFor(spaceStrong: spaceStrong) ?? standard,
    strongest when !supported => strong,
    _ => this,
  };

  /// What picking a listed choice saves: the default one goes on following the Space.
  /// With the default unknown nothing is marked, so every choice is saved as itself.
  NoiseSuppressionChoice savedFor({required bool? spaceStrong}) =>
      this == defaultFor(spaceStrong: spaceStrong) ? spaceDefault : this;

  /// What the picker offers: Strongest and Studio only where they can run.
  static List<NoiseSuppressionChoice> offered({
    required bool supported,
    required bool studioSupported,
  }) => [
    for (final choice in values)
      if (choice != spaceDefault &&
          (choice != strongest || supported) &&
          (choice != studio || studioSupported))
        choice,
  ];
}

/// A choice's plain name.
String noiseSuppressionName(NoiseSuppressionChoice choice) => switch (choice) {
  NoiseSuppressionChoice.spaceDefault => 'Space default',
  NoiseSuppressionChoice.standard => 'Standard',
  NoiseSuppressionChoice.strong => 'Strong',
  NoiseSuppressionChoice.strongest => 'Strongest',
  NoiseSuppressionChoice.studio => 'Studio',
};

/// Whether this host can run Strongest; a provider so tests can override it.
final strongestSupportedProvider = Provider<bool>(
  (ref) => supportsStrongestNoiseSuppression,
);

/// Whether this host can run Studio; a provider so tests can override it.
final studioSupportedProvider = Provider<bool>(
  (ref) => supportsStudioMicrophone,
);

/// Whether Studio is on, which covers the other voice switches.
final studioMicrophoneProvider = Provider<bool>(
  (ref) => ref.watch(noiseSuppressionProvider) == NoiseSuppressionChoice.studio,
);

/// Said under every switch Studio covers.
const offWhileStudio = 'Off while Studio is on.';

const noiseSuppressionKey = 'slimm.voice.noise_suppression';
const studioMicrophoneKey = 'slimm.voice.studio';

/// The persisted choice, for `VoiceInputSettings.restoreNoiseSuppression`.
Future<NoiseSuppressionChoice> loadNoiseSuppressionChoice(Ref ref) async {
  final prefs = await ref.read(preferencesProvider.future);
  if ((prefs.getBool(studioMicrophoneKey) ?? false) &&
      ref.read(studioSupportedProvider)) {
    return NoiseSuppressionChoice.studio;
  }
  return NoiseSuppressionChoice.parse(prefs.getString(noiseSuppressionKey));
}

/// Whether the Space defaults to strong suppression, or null when the server
/// cannot say, so a caller keeps what it last knew rather than guessing.
Future<bool?> fetchSpaceStrongNoiseSuppression(Ref ref) async {
  // Signed out there is no Space yet, only the placeholder address.
  if (!ref.read(sessionProvider).isSignedIn) return null;
  try {
    return (await ref.read(apiProvider).version()).strongNoiseSuppression;
  } on Object catch (error, stack) {
    reportFailure(
      LogTag.voice,
      "read the server's noise suppression default",
      error,
      stack,
    );
    return null;
  }
}

class NoiseSuppressionController extends StateNotifier<NoiseSuppressionChoice> {
  NoiseSuppressionController(this._ref)
    : super(NoiseSuppressionChoice.spaceDefault) {
    _load();
  }

  final Ref _ref;

  Future<void> _load() async {
    final loaded = await loadNoiseSuppressionChoice(_ref);
    if (mounted) state = loaded;
  }

  /// Persists the choice and applies it live.
  Future<void> set(NoiseSuppressionChoice choice) async {
    state = choice;
    final prefs = await _ref.read(preferencesProvider.future);
    if (choice == NoiseSuppressionChoice.studio) {
      await prefs.setBool(studioMicrophoneKey, true);
    } else {
      await prefs.remove(studioMicrophoneKey);
      await prefs.setString(noiseSuppressionKey, choice.wire);
    }
    _ref
        .read(voiceControllerProvider.notifier)
        .input
        .setNoiseSuppression(choice);
  }
}

final noiseSuppressionProvider =
    StateNotifierProvider<NoiseSuppressionController, NoiseSuppressionChoice>(
      NoiseSuppressionController.new,
    );

/// The Space's default, for the settings card to mark it; what was last read when
/// the server does not answer, null when it never has.
final spaceStrongNoiseSuppressionProvider = FutureProvider.autoDispose<bool?>((
  ref,
) async {
  final lastRead = ref
      .read(voiceControllerProvider.notifier)
      .input
      .spaceStrongNoiseSuppression;
  return await fetchSpaceStrongNoiseSuppression(ref) ?? lastRead.value;
});
