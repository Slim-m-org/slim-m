// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_AUDIO_FACTS_CHANNEL_H_
#define RUNNER_AUDIO_FACTS_CHANNEL_H_

#include <flutter/binary_messenger.h>

// Answers `slimm/audio_facts` `read` with the active capture and render endpoints; reads only, opens no stream.
void RegisterAudioFactsChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_AUDIO_FACTS_CHANNEL_H_
