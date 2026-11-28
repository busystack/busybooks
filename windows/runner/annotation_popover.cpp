#include "annotation_popover.h"

#include <commctrl.h>

#include <algorithm>
#include <cmath>
#include <utility>

namespace {
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
constexpr UINT kClose = WM_APP + 1;
enum Command { kEdit = 1, kDeleteNote, kDismiss, kYellow, kGreen, kBlue,
               kPink, kDeleteAnnotation, kRetry, kDiscard, kText };
constexpr const char* kColorKeys[] = {"yellow", "green", "blue", "pink"};

const EncodableValue* Field(const EncodableMap& args, const char* key) {
  const auto it = args.find(EncodableValue(key));
  return it == args.end() ? nullptr : &it->second;
}

int64_t Identity(const EncodableMap& args) {
  const auto* field = Field(args, "id");
  if (!field) return 0;
  if (const auto* small = std::get_if<int32_t>(field)) return *small;
  if (const auto* large = std::get_if<int64_t>(field)) return *large;
  return 0;
}

COLORREF Color(const EncodableMap& args, const char* key, int fallback) {
  const auto* field = Field(args, key);
  if (!field) return GetSysColor(fallback);
  uint32_t color;
  if (const auto* value = std::get_if<int64_t>(field)) {
    color = static_cast<uint32_t>(*value);
  } else if (const auto* value = std::get_if<int32_t>(field)) {
    color = static_cast<uint32_t>(*value);
  } else {
    return GetSysColor(fallback);
  }
  return RGB((color >> 16) & 0xff, (color >> 8) & 0xff, color & 0xff);
}

std::wstring Label(const EncodableMap& args, const char* key) {
  const auto* field = Field(args, key);
  const auto* text = field ? std::get_if<std::string>(field) : nullptr;
  if (!text || text->empty() || text->size() > 4000000) return {};
  const int bytes = static_cast<int>(text->size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        text->data(), bytes, nullptr, 0);
  std::wstring result(length, L'\0');
  if (length) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text->data(),
                                 bytes, result.data(), length);
  return result;
}

bool Rectangle(const EncodableMap& args, const char* key,
               std::array<double, 4>& out) {
  const auto* field = Field(args, key);
  const auto* parts = field ? std::get_if<EncodableList>(field) : nullptr;
  if (!parts || parts->size() != 4) return false;
  for (size_t i = 0; i < 4; ++i) {
    const auto* number = std::get_if<double>(&(*parts)[i]);
    if (!number || !std::isfinite(*number) || std::abs(*number) > 32000) {
      return false;
    }
    out[i] = *number;
  }
  return out[2] > 0 && out[3] > 0;
}

std::wstring WindowText(HWND window) {
  const int length = GetWindowTextLengthW(window);
  std::wstring text(static_cast<size_t>(length) + 1, L'\0');
  const int copied = GetWindowTextW(window, text.data(), length + 1);
  text.resize(copied);
  return text;
}
}  // namespace

AnnotationPopover::AnnotationPopover(HWND parent,
                                     flutter::BinaryMessenger* messenger,
                                     std::function<void()> restore_focus)
    : parent_(parent), restore_focus_(std::move(restore_focus)) {
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, "busybooks/annotation_popover",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
}

AnnotationPopover::~AnnotationPopover() {
  channel_->SetMethodCallHandler(nullptr);
  Dismiss(false, false);
}

void AnnotationPopover::Handle(const flutter::MethodCall<Value>& call,
                               std::unique_ptr<flutter::MethodResult<Value>> result) {
  const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
  if (!args) {
    result->Error("annotation-popover", "Invalid arguments");
    return;
  }
  const auto& method = call.method_name();
  if (method == "show") {
    result->Success(Value(Open(*args)));
    return;
  }
  if (popup_ && Identity(*args) == id_) {
    if (method == "dismiss") {
      const auto* restore = Field(*args, "restoreFocus");
      const auto* focus = restore ? std::get_if<bool>(restore) : nullptr;
      Dismiss(focus && *focus, false);
    } else if (method == "anchor") {
      if (Rectangle(*args, "anchor", anchor_) &&
          Rectangle(*args, "viewport", viewport_)) Position();
    } else if (method == "status") {
      const auto message = Label(*args, "message");
      failed_ = !message.empty();
      SetWindowTextW(status_, message.c_str());
      if (!editing_ && Field(*args, "note")) {
        note_ = Label(*args, "note");
        SetWindowTextW(text_, note_.c_str());
        SetWindowTextW(edit_, note_.empty() ? add_label_.c_str() : edit_label_.c_str());
      }
      Position();
    }
  }
  result->Success();
}

HWND AnnotationPopover::Button(const Map& args, const char* label, int command) {
  auto control = CreateWindowExW(0, L"BUTTON", Label(args, label).c_str(),
      WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON, 0, 0, 0, 0, popup_,
      reinterpret_cast<HMENU>(static_cast<INT_PTR>(command)),
      GetModuleHandleW(nullptr), nullptr);
  SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(font_), FALSE);
  SetWindowSubclass(control, ControlProc, 1, reinterpret_cast<DWORD_PTR>(this));
  return control;
}

bool AnnotationPopover::Open(const Map& args) {
  const auto identity = Identity(args);
  std::array<double, 4> anchor, viewport;
  if (identity <= 0 || !Rectangle(args, "anchor", anchor) ||
      !Rectangle(args, "viewport", viewport) || viewport[2] < 80 ||
      viewport[3] < 100 || !IsWindowVisible(parent_)) return false;
  Dismiss(false, false);
  id_ = identity;
  anchor_ = anchor;
  viewport_ = viewport;
  editing_ = false;
  note_ = Label(args, "note");
  add_label_ = Label(args, "add");
  edit_label_ = Label(args, "edit");

  static const wchar_t* kClass = L"BusyBooksAnnotationPopover";
  static const ATOM registered = [] {
    WNDCLASSW spec{};
    spec.lpfnWndProc = WindowProc;
    spec.hInstance = GetModuleHandleW(nullptr);
    spec.lpszClassName = kClass;
    spec.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    spec.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    return RegisterClassW(&spec);
  }();
  if (!registered) return false;
  popup_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_CONTROLPARENT, kClass,
      Label(args, "title").c_str(), WS_POPUP | WS_BORDER | WS_CLIPCHILDREN,
      0, 0, 0, 0, GetAncestor(parent_, GA_ROOT), nullptr,
      GetModuleHandleW(nullptr), this);
  if (!popup_) return false;
  background_ = Color(args, "background", COLOR_WINDOW);
  foreground_ = Color(args, "foreground", COLOR_WINDOWTEXT);
  background_brush_ = CreateSolidBrush(background_);
  const auto dpi = GetDpiForWindow(parent_);
  font_ = CreateFontW(-MulDiv(13, dpi, 96), 0, 0, 0, FW_NORMAL, FALSE, FALSE,
      FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
      CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
  const auto create = [&](const wchar_t* type, const std::wstring& label,
                          DWORD style, int command = 0) {
    const auto control = CreateWindowExW(0, type, label.c_str(), WS_CHILD | style,
        0, 0, 0, 0, popup_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(command)),
        GetModuleHandleW(nullptr), nullptr);
    SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(font_), FALSE);
    return control;
  };
  title_ = create(L"STATIC", Label(args, "title"), SS_ENDELLIPSIS);
  text_ = create(L"EDIT", note_,
      WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_READONLY,
      kText);
  SendMessageW(text_, EM_SETLIMITTEXT, 1000000, 0);
  SetWindowSubclass(text_, ControlProc, 1, reinterpret_cast<DWORD_PTR>(this));
  edit_ = Button(args, note_.empty() ? "add" : "edit", kEdit);
  delete_note_ = Button(args, "deleteNote", kDeleteNote);
  close_ = Button(args, "close", kDismiss);
  for (size_t i = 0; i < colors_.size(); ++i) {
    colors_[i] = Button(args, kColorKeys[i], kYellow + static_cast<int>(i));
  }
  delete_annotation_ = Button(args, "deleteAnnotation", kDeleteAnnotation);
  const auto message = Label(args, "message");
  failed_ = !message.empty();
  status_ = create(L"STATIC", message, SS_ENDELLIPSIS);
  retry_ = Button(args, "retry", kRetry);
  discard_ = Button(args, "discard", kDiscard);
  Position();
  if (!popup_) return false;
  ShowWindow(popup_, SW_SHOW);
  SetFocus(edit_);
  return true;
}

void AnnotationPopover::Position() {
  // WebView2 and the popover use the same parent client coordinates and DPI.
  const double scale = GetDpiForWindow(parent_) / 96.0;
  const auto pixels = [scale](double value) {
    return static_cast<int>(std::lround(value * scale));
  };
  const int width = pixels(std::min(360.0, viewport_[2] - 16));
  const int pad = pixels(12), gap = pixels(4), row = pixels(27);
  const int body = width - 2 * pad;
  int y = pad;
  auto place = [&](HWND control, int left, int top, int w, int h, bool visible) {
    SetWindowPos(control, nullptr, left, top, std::max(w, 1), h,
                 SWP_NOACTIVATE | SWP_NOZORDER);
    ShowWindow(control, visible ? SW_SHOWNOACTIVATE : SW_HIDE);
  };
  place(title_, pad, y, body, row, true);
  y += row + gap;
  const bool has_text = !note_.empty() || editing_;
  int lines = static_cast<int>(SendMessageW(text_, EM_GETLINECOUNT, 0, 0));
  const int text_height = pixels(std::clamp(lines, 1, 7) * 18 + 6);
  place(text_, pad, y, body, text_height, has_text);
  if (has_text) y += text_height + gap;
  const int column = (body - 2 * gap) / 3;
  place(edit_, pad, y, column, row, true);
  place(delete_note_, pad + column + gap, y, column, row,
        !note_.empty() && !editing_);
  place(close_, pad + (column + gap) * 2, y, column, row, true);
  y += row + gap;
  const int swatch = (body - 3 * gap) / 4;
  for (size_t i = 0; i < colors_.size(); ++i) {
    place(colors_[i], pad + static_cast<int>(i) * (swatch + gap), y, swatch,
          row, true);
  }
  y += row + gap;
  place(delete_annotation_, pad, y, body, row, true);
  y += row + gap;
  place(status_, pad, y, body, row, failed_);
  if (failed_) y += row + gap;
  place(retry_, pad, y, column, row, failed_);
  place(discard_, pad + column + gap, y, column, row, failed_);
  if (failed_) y += row + gap;
  const int height = y + pad;
  const int low_y = pixels(viewport_[1] + 8);
  const int high_y = pixels(viewport_[1] + viewport_[3] - 8) - height;
  if (high_y < low_y || anchor_[0] >= viewport_[0] + viewport_[2] ||
      anchor_[1] >= viewport_[1] + viewport_[3] ||
      anchor_[0] + anchor_[2] <= viewport_[0] ||
      anchor_[1] + anchor_[3] <= viewport_[1]) {
    Dismiss(true);
    return;
  }
  const int x = std::clamp(pixels(anchor_[0] + anchor_[2] / 2) - width / 2,
      pixels(viewport_[0] + 8),
      std::max(pixels(viewport_[0] + 8), pixels(viewport_[0] + viewport_[2] - 8) - width));
  const int below = pixels(anchor_[1] + anchor_[3] + 8);
  const int above = pixels(anchor_[1] - 8) - height;
  POINT position{x, below <= high_y ? below : std::clamp(above, low_y, high_y)};
  ClientToScreen(parent_, &position);
  SetWindowPos(popup_, HWND_TOP, position.x, position.y, width + 2, height + 2,
               SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

void AnnotationPopover::SetEditing(bool editing) {
  editing_ = editing;
  SendMessageW(text_, EM_SETREADONLY, !editing, 0);
  Position();
  if (!popup_) return;
  SetFocus(editing ? text_ : edit_);
  if (editing) SendMessageW(text_, EM_SETSEL, -1, -1);
}

void AnnotationPopover::Send(const char* action, const std::wstring* value) {
  if (!id_) return;
  Map event{{Value("id"), Value(id_)}, {Value("action"), Value(action)}};
  if (value) {
    const int count = static_cast<int>(value->size());
    const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
        value->data(), count, nullptr, 0, nullptr, nullptr);
    std::string text(bytes, '\0');
    if (bytes) WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
        value->data(), count, text.data(), bytes, nullptr, nullptr);
    event[Value("value")] = Value(text);
  }
  channel_->InvokeMethod("event", std::make_unique<Value>(event));
}

void AnnotationPopover::Dismiss(bool restore_focus, bool notify) {
  if (!popup_) return;
  if (notify) Send("dismiss");
  id_ = 0;
  const HWND popup = std::exchange(popup_, nullptr);
  DestroyWindow(popup);
  if (font_) DeleteObject(std::exchange(font_, nullptr));
  if (background_brush_) DeleteObject(std::exchange(background_brush_, nullptr));
  note_.clear();
  if (restore_focus) restore_focus_();
}

LRESULT CALLBACK AnnotationPopover::ControlProc(HWND window, UINT message,
    WPARAM wparam, LPARAM lparam, UINT_PTR, DWORD_PTR data) {
  auto* self = reinterpret_cast<AnnotationPopover*>(data);
  if (message == WM_KEYDOWN && wparam == VK_ESCAPE) {
    if (self->editing_) {
      self->SetEditing(false);
      self->Send("read");
    } else {
      self->Dismiss(true);
    }
    return 0;
  }
  if (message == WM_KEYDOWN && wparam == VK_TAB) {
    SetFocus(GetNextDlgTabItem(self->popup_, window, GetKeyState(VK_SHIFT) < 0));
    return 0;
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

LRESULT CALLBACK AnnotationPopover::WindowProc(HWND window, UINT message,
                                               WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* spec = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(window, GWLP_USERDATA,
                       reinterpret_cast<LONG_PTR>(spec->lpCreateParams));
  }
  auto* self = reinterpret_cast<AnnotationPopover*>(
      GetWindowLongPtrW(window, GWLP_USERDATA));
  if (self && self->popup_ == window) {
    if (self->background_brush_ && message == WM_ERASEBKGND) {
      RECT area{};
      GetClientRect(window, &area);
      FillRect(reinterpret_cast<HDC>(wparam), &area, self->background_brush_);
      return 1;
    }
    if (self->background_brush_ &&
        (message == WM_CTLCOLORSTATIC || message == WM_CTLCOLOREDIT)) {
      auto dc = reinterpret_cast<HDC>(wparam);
      SetBkColor(dc, self->background_);
      SetTextColor(dc, self->foreground_);
      return reinterpret_cast<LRESULT>(self->background_brush_);
    }
    if (message == WM_ACTIVATE && LOWORD(wparam) == WA_INACTIVE) {
      PostMessageW(window, kClose, 0, 0);
    } else if (message == kClose) {
      if (GetForegroundWindow() != window) self->Dismiss(false);
      return 0;
    } else if (message == WM_DPICHANGED) {
      self->Position();
      return 0;
    } else if (message == WM_COMMAND) {
      const int command = LOWORD(wparam);
      if (command == kText && HIWORD(wparam) == EN_CHANGE &&
          self->editing_ && !self->syncing_) {
        self->note_ = WindowText(self->text_);
        self->Send("change", &self->note_);
        self->Position();
      } else if (HIWORD(wparam) == BN_CLICKED) {
        if (command == kEdit) {
          self->SetEditing(!self->editing_);
          self->Send(self->editing_ ? "edit" : "read");
        } else if (command == kDeleteNote) {
          self->note_.clear();
          self->syncing_ = true;
          SetWindowTextW(self->text_, L"");
          self->syncing_ = false;
          self->SetEditing(false);
          self->Send("deleteNote");
        } else if (command == kDismiss) {
          self->Dismiss(true);
        } else if (command >= kYellow && command <= kPink) {
          const auto action = std::string("color:") + kColorKeys[command - kYellow];
          self->Send(action.c_str());
        } else if (command == kDeleteAnnotation) {
          self->Send("deleteAnnotation");
        } else if (command == kRetry) {
          self->Send("retry");
        } else if (command == kDiscard) {
          self->Send("discard");
        }
      }
      return 0;
    }
  }
  return DefWindowProcW(window, message, wparam, lparam);
}
