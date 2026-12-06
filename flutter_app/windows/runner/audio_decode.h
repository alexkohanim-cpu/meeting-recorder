#ifndef RUNNER_AUDIO_DECODE_H_
#define RUNNER_AUDIO_DECODE_H_

#include <flutter/binary_messenger.h>

// The "meeting_recorder/decode" channel (lib/ui/decoder.dart): a recording as raw 16 kHz mono
// 16-bit samples, decoded by Media Foundation, for computers without ffmpeg.
void RegisterAudioDecoder(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_AUDIO_DECODE_H_
