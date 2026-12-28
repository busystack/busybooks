#include "speech_host.h"

// The SDK's SAPI helpers call deprecated GetVersionExW internally.
#ifdef _MSC_VER
#pragma warning(push)
#pragma warning(disable : 4996)
#endif
#include <sphelper.h>
#ifdef _MSC_VER
#pragma warning(pop)
#endif

#include <algorithm>
#include <cmath>
#include <utility>

using Microsoft::WRL::ComPtr;

namespace {
template <typename Visitor>
HRESULT VisitVoices(Visitor visit) {
  ComPtr<IEnumSpObjectTokens> tokens;
  HRESULT hr = SpEnumTokens(SPCAT_VOICES, nullptr, nullptr, &tokens);
  if (FAILED(hr)) return hr;
  ComPtr<ISpObjectToken> token;
  while ((hr = tokens->Next(1, &token, nullptr)) == S_OK) {
    wchar_t* description = nullptr;
    hr = SpGetDescription(token.Get(), &description);
    if (FAILED(hr)) return hr;
    std::wstring name(description);
    CoTaskMemFree(description);
    if (!visit(name, token.Get())) return S_OK;
    token.Reset();
  }
  return FAILED(hr) ? hr : S_OK;
}
}  // namespace

SpeechHost::~SpeechHost() { Stop(); }

HRESULT SpeechHost::Initialize() {
  if (voice_) return S_OK;
  ComPtr<ISpVoice> voice;
  HRESULT hr = CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&voice));
  if (FAILED(hr)) return hr;
  hr = voice->SetNotifyWindowMessage(window_, kNotification, 0, 0);
  if (FAILED(hr)) return hr;
  const auto events = SPFEI(SPEI_END_INPUT_STREAM);
  hr = voice->SetInterest(events, events);
  if (SUCCEEDED(hr)) voice_ = std::move(voice);
  return hr;
}

HRESULT SpeechHost::Voices(std::vector<std::wstring>* names) {
  return VisitVoices([names](const std::wstring& name, ISpObjectToken*) {
    names->push_back(name);
    return true;
  });
}

HRESULT SpeechHost::Speak(int64_t utterance, const std::wstring& text,
                          const std::wstring& name, double speed) {
  if (utterance <= 0 || text.empty() || !std::isfinite(speed)) return E_INVALIDARG;
  HRESULT hr = Initialize();
  if (FAILED(hr)) return hr;
  hr = Stop();
  if (FAILED(hr)) return hr;

  ComPtr<ISpObjectToken> selected;
  if (!name.empty()) {
    hr = VisitVoices([&](const std::wstring& candidate, ISpObjectToken* token) {
      if (candidate != name) return true;
      selected = token;
      return false;
    });
    if (FAILED(hr)) return hr;
  }
  // A null token restores the system voice, also when a voice disappeared.
  hr = voice_->SetVoice(selected.Get());
  if (FAILED(hr)) return hr;
  hr = voice_->SetRate(std::lround(std::clamp((speed - 1) * 5, -10.0, 10.0)));
  if (FAILED(hr)) return hr;
  hr = voice_->Speak(text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML, &stream_);
  if (SUCCEEDED(hr)) utterance_ = utterance;
  return hr;
}

HRESULT SpeechHost::SetPaused(bool paused) {
  if (!voice_ || paused == paused_ || (paused && !utterance_)) return S_OK;
  const HRESULT hr = paused ? voice_->Pause() : voice_->Resume();
  if (SUCCEEDED(hr)) paused_ = paused;
  return hr;
}

HRESULT SpeechHost::Stop() {
  if (!voice_) return S_OK;
  if (utterance_) {
    const HRESULT hr = voice_->Speak(
        nullptr, SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
    if (FAILED(hr)) return hr;
    utterance_ = 0;
  }
  return SetPaused(false);
}

int64_t SpeechHost::TakeCompletion() {
  if (!voice_) return 0;
  int64_t completed = 0;
  SPEVENT event{};
  ULONG fetched = 0;
  while (voice_->GetEvents(1, &event, &fetched) == S_OK && fetched) {
    if (utterance_ && event.eEventId == SPEI_END_INPUT_STREAM &&
        event.ulStreamNum == stream_) {
      completed = std::exchange(utterance_, 0);
    }
    SpClearEvent(&event);
  }
  return completed;
}
