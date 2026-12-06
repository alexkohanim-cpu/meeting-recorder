// Media Foundation's Source Reader decodes the recording (m4a, mp3, aac, wav, wma, mp4) and, asked
// for 16 kHz mono 16-bit PCM, converts it with the system's resampler on the way.
#include "audio_decode.h"

#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <fstream>
#include <memory>
#include <string>

using Microsoft::WRL::ComPtr;

namespace {

std::wstring Widen(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), static_cast<int>(s.size()), &w[0], n);
  return w;
}

// Empty when done, else why not.
std::string Decode(const std::wstring& source, const std::wstring& out) {
  if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return "Media Foundation is not available";
  std::string error;
  {
    ComPtr<IMFSourceReader> reader;
    if (FAILED(MFCreateSourceReaderFromURL(source.c_str(), nullptr, &reader))) {
      error = "Windows cannot open this recording";
    } else {
      const DWORD audio = static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
      reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
      reader->SetStreamSelection(audio, TRUE);
      ComPtr<IMFMediaType> type;
      MFCreateMediaType(&type);
      type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
      type->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
      type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 1);
      type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, 16000);
      type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
      type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 2);
      type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 32000);
      type->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE);
      if (FAILED(reader->SetCurrentMediaType(audio, nullptr, type.Get()))) {
        error = "Windows cannot read the sound of this recording";
      } else {
        std::ofstream file(out, std::ios::binary | std::ios::trunc);
        if (!file) error = "cannot write the decoded sound";
        while (error.empty()) {
          DWORD flags = 0;
          ComPtr<IMFSample> sample;
          if (FAILED(reader->ReadSample(audio, 0, nullptr, &flags, nullptr, &sample))) {
            error = "Windows stopped reading the recording before its end";
            break;
          }
          if (sample) {
            ComPtr<IMFMediaBuffer> buffer;
            if (SUCCEEDED(sample->ConvertToContiguousBuffer(&buffer))) {
              BYTE* data = nullptr;
              DWORD length = 0;
              if (SUCCEEDED(buffer->Lock(&data, nullptr, &length))) {
                file.write(reinterpret_cast<const char*>(data), length);
                buffer->Unlock();
              }
            }
          }
          if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        }
      }
    }
  }
  MFShutdown();
  return error;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;

}  // namespace

void RegisterAudioDecoder(flutter::BinaryMessenger* messenger) {
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "meeting_recorder/decode", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const flutter::MethodCall<flutter::EncodableValue>& call,
                                   std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    if (call.method_name() != "decode") {
      result->NotImplemented();
      return;
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    const flutter::EncodableValue* source = nullptr;
    const flutter::EncodableValue* out = nullptr;
    if (args) {
      auto s = args->find(flutter::EncodableValue("source"));
      auto o = args->find(flutter::EncodableValue("out"));
      if (s != args->end()) source = &s->second;
      if (o != args->end()) out = &o->second;
    }
    if (!source || !out || !std::holds_alternative<std::string>(*source) || !std::holds_alternative<std::string>(*out)) {
      result->Error("decode", "source and out are needed");
      return;
    }
    // Runs on the window's thread: the window waits while a long recording decodes (seconds).
    std::string error = Decode(Widen(std::get<std::string>(*source)), Widen(std::get<std::string>(*out)));
    if (error.empty()) {
      result->Success();
    } else {
      result->Error("decode", "The system could not read the recording: " + error);
    }
  });
}
