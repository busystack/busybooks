#ifndef RUNNER_ANNOTATION_POPOVER_H_
#define RUNNER_ANNOTATION_POPOVER_H_

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <array>
#include <functional>
#include <memory>
#include <string>

class AnnotationPopover {
 public:
  AnnotationPopover(HWND parent, flutter::BinaryMessenger* messenger,
                    std::function<void()> restore_focus);
  ~AnnotationPopover();
  void Dismiss(bool restore_focus, bool notify = true);
  void Reposition();
  bool visible() const { return popup_ != nullptr; }

 private:
  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;
  void Handle(const flutter::MethodCall<Value>& call,
              std::unique_ptr<flutter::MethodResult<Value>> result);
  bool Open(const Map& args);
  void Position();
  void UpdateFont(UINT dpi);
  void ScrollTo(int offset);
  void RevealControl(HWND control);
  void SetEditing(bool editing);
  void Send(const char* action, const std::wstring* value = nullptr);
  HWND Button(const Map& args, const char* label, int command);
  static LRESULT CALLBACK WindowProc(HWND, UINT, WPARAM, LPARAM);
  static LRESULT CALLBACK ControlProc(HWND, UINT, WPARAM, LPARAM, UINT_PTR,
                                     DWORD_PTR);

  HWND parent_;
  std::function<void()> restore_focus_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
  HWND popup_ = nullptr;
  HWND title_ = nullptr;
  HWND text_ = nullptr;
  HWND edit_ = nullptr;
  HWND delete_note_ = nullptr;
  HWND status_ = nullptr;
  HWND retry_ = nullptr;
  HWND discard_ = nullptr;
  HWND close_ = nullptr;
  HWND delete_annotation_ = nullptr;
  std::array<HWND, 4> colors_{};
  HFONT font_ = nullptr;
  HBRUSH background_brush_ = nullptr;
  COLORREF background_ = 0;
  COLORREF foreground_ = 0;
  std::array<double, 4> anchor_{}, viewport_{};
  std::wstring note_, add_label_, edit_label_;
  int64_t id_ = 0;
  int64_t input_revision_ = 0;
  UINT font_dpi_ = 0;
  int content_height_ = 0;
  int client_height_ = 0;
  int scroll_offset_ = 0;
  bool editing_ = false;
  bool syncing_ = false;
  bool failed_ = false;
  bool has_note_ = false;
  bool suspended_ = false;
  bool reposition_pending_ = false;
};

#endif  // RUNNER_ANNOTATION_POPOVER_H_
