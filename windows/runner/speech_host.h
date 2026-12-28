#ifndef BUSYBOOKS_WINDOWS_SPEECH_HOST_H_
#define BUSYBOOKS_WINDOWS_SPEECH_HOST_H_

#include <windows.h>
#include <sapi.h>
#include <wrl/client.h>

#include <cstdint>
#include <string>
#include <vector>

// SAPI owns stream numbers. Only the current stream can complete the
// corresponding Flutter utterance, even when a purge queues a late event.
class SpeechHost {
 public:
  static constexpr UINT kNotification = WM_APP + 49;

  explicit SpeechHost(HWND window) : window_(window) {}
  ~SpeechHost();
  static HRESULT Voices(std::vector<std::wstring>* names);
  HRESULT Speak(int64_t utterance, const std::wstring& text,
                const std::wstring& name, double speed);
  HRESULT SetPaused(bool paused);
  HRESULT Stop();
  int64_t TakeCompletion();

 private:
  HRESULT Initialize();
  HWND window_;
  Microsoft::WRL::ComPtr<ISpVoice> voice_;
  ULONG stream_ = 0;
  int64_t utterance_ = 0;
  bool paused_ = false;
};

#endif  // BUSYBOOKS_WINDOWS_SPEECH_HOST_H_
