#include "annotation_popover.h"

#include <commctrl.h>

#include <algorithm>
#include <cmath>
#include <utility>
#include <vector>

namespace {
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
constexpr UINT kClose = WM_APP + 1;
constexpr UINT kReposition = WM_APP + 2;
enum Command { kEdit = 1, kDeleteNote, kDismiss, kYellow, kGreen, kBlue,
               kPink, kDeleteAnnotation, kRetry, kDiscard, kText };
constexpr const char* kColorKeys[] = {"yellow", "green", "blue", "pink"};

const EncodableValue* Field(const EncodableMap& args, const char* key) {
  const auto it = args.find(EncodableValue(key));
  return it == args.end() ? nullptr : &it->second;
}

int64_t Integer(const EncodableMap& args, const char* key) {
  const auto* field = Field(args, key);
  if (!field) return -1;
  if (const auto* narrow_value = std::get_if<int32_t>(field)) return *narrow_value;
  if (const auto* large = std::get_if<int64_t>(field)) return *large;
  return -1;
}

bool Flag(const EncodableMap& args, const char* key) {
  const auto* field = Field(args, key);
  const auto* value = field ? std::get_if<bool>(field) : nullptr;
  return value && *value;
}

COLORREF Color(const EncodableMap& args, const char* key, int fallback) {
  const auto* field = Field(args, key);
  if (!field) return GetSysColor(fallback);
  uint32_t color;
  if (const auto* wide_value = std::get_if<int64_t>(field)) {
    color = static_cast<uint32_t>(*wide_value);
  } else if (const auto* narrow_value = std::get_if<int32_t>(field)) {
    color = static_cast<uint32_t>(*narrow_value);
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
  if (popup_ && Integer(*args, "id") == id_) {
    if (method == "dismiss") {
      const auto* restore = Field(*args, "restoreFocus");
      const auto* focus = restore ? std::get_if<bool>(restore) : nullptr;
      Dismiss(focus && *focus, false);
    } else if (method == "anchor") {
      if (Rectangle(*args, "anchor", anchor_) &&
          Rectangle(*args, "viewport", viewport_)) Position();
    } else if (method == "suspend") {
      suspended_ = true;
      ShowWindow(popup_, SW_HIDE);
    } else if (method == "resume" && suspended_) {
      suspended_ = false;
      ShowWindow(popup_, SW_SHOW);
      SetFocus(editing_ ? text_ : edit_);
    } else if (method == "restoreEditor") {
      if (Integer(*args, "inputRevision") != input_revision_) {
        result->Success(Value(false));
        return;
      }
      has_note_ = Flag(*args, "hasNote");
      auto restored = Label(*args, "note");
      if (restored != note_) {
        note_ = std::move(restored);
        syncing_ = true;
        SetWindowTextW(text_, note_.c_str());
        syncing_ = false;
      }
      if (editing_ != Flag(*args, "editing")) {
        SetEditing(Flag(*args, "editing"));
      } else {
        Position();
      }
      result->Success(Value(true));
      return;
    } else if (method == "status") {
      const auto message = Label(*args, "message");
      failed_ = !message.empty();
      has_note_ = Flag(*args, "hasNote");
      SetWindowTextW(status_, message.c_str());
      if (!editing_ && Field(*args, "note")) {
        auto updated = Label(*args, "note");
        if (updated != note_) {
          note_ = std::move(updated);
          SetWindowTextW(text_, note_.c_str());
        }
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
  const auto identity = Integer(args, "id");
  std::array<double, 4> anchor, viewport;
  if (identity <= 0 || !Rectangle(args, "anchor", anchor) ||
      !Rectangle(args, "viewport", viewport) || !IsWindowVisible(parent_)) return false;
  Dismiss(false, false);
  id_ = identity;
  anchor_ = anchor;
  viewport_ = viewport;
  editing_ = Flag(args, "editing");
  has_note_ = Flag(args, "hasNote");
  input_revision_ = 0;
  scroll_offset_ = 0;
  suspended_ = false;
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
      Label(args, "title").c_str(), WS_POPUP | WS_BORDER | WS_CLIPCHILDREN | WS_VSCROLL,
      0, 0, 0, 0, GetAncestor(parent_, GA_ROOT), nullptr,
      GetModuleHandleW(nullptr), this);
  if (!popup_) return false;
  background_ = Color(args, "background", COLOR_WINDOW);
  foreground_ = Color(args, "foreground", COLOR_WINDOWTEXT);
  background_brush_ = CreateSolidBrush(background_);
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
      WS_TABSTOP | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL |
          (editing_ ? 0 : ES_READONLY),
      kText);
  SendMessageW(text_, EM_SETLIMITTEXT, 1000000, 0);
  SetWindowSubclass(text_, ControlProc, 1, reinterpret_cast<DWORD_PTR>(this));
  edit_ = Button(args, has_note_ ? "edit" : "add", kEdit);
  delete_note_ = Button(args, "deleteNote", kDeleteNote);
  close_ = Button(args, "close", kDismiss);
  for (size_t i = 0; i < colors_.size(); ++i) {
    colors_[i] = Button(args, kColorKeys[i], kYellow + static_cast<int>(i));
  }
  delete_annotation_ = Button(args, "deleteAnnotation", kDeleteAnnotation);
  const auto message = Label(args, "message");
  failed_ = !message.empty();
  status_ = create(L"STATIC", message, SS_NOPREFIX);
  retry_ = Button(args, "retry", kRetry);
  discard_ = Button(args, "discard", kDiscard);
  Position();
  if (!popup_) return false;
  ShowWindow(popup_, SW_SHOW);
  SetFocus(editing_ ? text_ : edit_);
  return true;
}

void AnnotationPopover::UpdateFont(UINT dpi) {
  if (font_ && font_dpi_ == dpi) return;
  NONCLIENTMETRICSW metrics{};
  metrics.cbSize = sizeof(metrics);
  const auto found = SystemParametersInfoForDpi(
      SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0, dpi);
  const auto font = found ? CreateFontIndirectW(&metrics.lfMessageFont) : nullptr;
  if (!font) return;
  auto old = std::exchange(font_, font);
  font_dpi_ = dpi;
  for (HWND child = GetWindow(popup_, GW_CHILD); child;
       child = GetWindow(child, GW_HWNDNEXT)) {
    SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(font_), TRUE);
  }
  if (old) DeleteObject(old);
}

void AnnotationPopover::Reposition() {
  if (popup_ && !reposition_pending_) {
    reposition_pending_ = PostMessageW(popup_, kReposition, 0, 0) != FALSE;
  }
}

void AnnotationPopover::Position() {
  const auto parent_dpi = GetDpiForWindow(parent_);
  const auto parent_px = [parent_dpi](double value) {
    return static_cast<int>(std::lround(value * parent_dpi / 96.0));
  };
  POINT origin{};
  ClientToScreen(parent_, &origin);
  RECT available{origin.x + parent_px(viewport_[0]),
                 origin.y + parent_px(viewport_[1]),
                 origin.x + parent_px(viewport_[0] + viewport_[2]),
                 origin.y + parent_px(viewport_[1] + viewport_[3])};
  RECT client{};
  if (GetClientRect(parent_, &client)) {
    OffsetRect(&client, origin.x, origin.y);
    IntersectRect(&available, &available, &client);
  }
  RECT anchor{origin.x + parent_px(anchor_[0]), origin.y + parent_px(anchor_[1]),
              origin.x + parent_px(anchor_[0] + anchor_[2]),
              origin.y + parent_px(anchor_[1] + anchor_[3])};
  RECT visible{};
  if (!IntersectRect(&visible, &available, &anchor)) {
    Dismiss(true);
    return;
  }
  MONITORINFO monitor{sizeof(MONITORINFO)};
  if (GetMonitorInfoW(MonitorFromRect(&visible, MONITOR_DEFAULTTONEAREST), &monitor)) {
    IntersectRect(&available, &available, &monitor.rcWork);
  }
  if (!IntersectRect(&visible, &available, &anchor)) {
    Dismiss(true);
    return;
  }

  const UINT dpi = GetDpiForWindow(popup_);
  UpdateFont(dpi);
  const auto pixels = [dpi](int value) { return MulDiv(value, dpi, 96); };
  const int inset = pixels(8);
  InflateRect(&available, -inset, -inset);
  RECT chrome{};
  const DWORD style = WS_POPUP | WS_BORDER | WS_VSCROLL;
  AdjustWindowRectExForDpi(&chrome, style, FALSE, WS_EX_TOOLWINDOW, dpi);
  const int frame_height = chrome.bottom - chrome.top;
  const int max_height = available.bottom - available.top - frame_height;
  const int outer_width = std::min(pixels(360), static_cast<int>(available.right - available.left));
  const int body_width = outer_width - (chrome.right - chrome.left);
  if (body_width <= pixels(40) || max_height <= pixels(24)) {
    Dismiss(true);
    return;
  }
  const int pad = pixels(12), gap = pixels(4);
  const int body = std::max(1, body_width - 2 * pad);
  const int row = pixels(28);
  const bool stacked = body < pixels(275);
  SetWindowTextW(edit_, has_note_ ? edit_label_.c_str() : add_label_.c_str());

  // Apply today's width before reading the edit control's wrapped line count.
  RECT editor{};
  GetWindowRect(text_, &editor);
  if (editor.right - editor.left != body) {
    SetWindowPos(text_, nullptr, 0, 0, body,
                 std::max(1L, editor.bottom - editor.top),
                 SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER);
  }
  const auto dc = GetDC(text_);
  const auto previous_font = font_ ? SelectObject(dc, font_) : nullptr;
  TEXTMETRICW metrics{};
  GetTextMetricsW(dc, &metrics);
  RECT message{0, 0, body, 0};
  if (failed_) {
    const auto value = WindowText(status_);
    DrawTextW(dc, value.c_str(), -1, &message, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX);
  }
  if (previous_font) SelectObject(dc, previous_font);
  ReleaseDC(text_, dc);
  const int line = std::max(1, static_cast<int>(metrics.tmHeight + metrics.tmExternalLeading));
  const int lines = std::clamp(static_cast<int>(SendMessageW(text_, EM_GETLINECOUNT, 0, 0)), 1, 7);
  const int minimum_text = line + pixels(6);
  const int text_height = std::min(lines * line + pixels(6),
                                   std::max(minimum_text, max_height / 2));

  struct Placement { HWND control; int x, y, width, height; };
  std::vector<Placement> layout;
  int y = pad;
  auto place = [&](HWND control, int left, int top, int w, int h) {
    layout.push_back({control, left, top, std::max(w, 1), h});
  };
  auto full = [&](HWND control, int height) {
    place(control, pad, y, body, height);
    y += height + gap;
  };
  auto group = [&](std::initializer_list<HWND> controls) {
    if (stacked) {
      for (auto control : controls) full(control, row);
      return;
    }
    const int count = static_cast<int>(controls.size());
    const int width = (body - (count - 1) * gap) / count;
    int x = pad;
    for (auto control : controls) {
      place(control, x, y, width, row);
      x += width + gap;
    }
    y += row + gap;
  };

  full(title_, row);
  if (has_note_ || editing_) full(text_, text_height);
  if (has_note_ && !editing_) group({edit_, delete_note_, close_});
  else group({edit_, close_});
  group({colors_[0], colors_[1], colors_[2], colors_[3]});
  full(delete_annotation_, row);
  if (failed_) {
    full(status_, std::max(row, static_cast<int>(message.bottom)));
    group({retry_, discard_});
  }
  content_height_ = y + pad - gap;
  client_height_ = std::min(content_height_, max_height);
  scroll_offset_ = std::clamp(scroll_offset_, 0, content_height_ - client_height_);
  const int height = client_height_ + frame_height;
  const int x = std::clamp(static_cast<int>((visible.left + visible.right - outer_width) / 2),
                           static_cast<int>(available.left),
                           static_cast<int>(available.right) - outer_width);
  const int low_y = available.top, high_y = available.bottom - height;
  const int below = visible.bottom + inset, above = visible.top - height - inset;
  // Keeping the scrollbar's width in the layout avoids changing line wrapping
  // when a save error or a new note line first makes scrolling necessary.
  ShowScrollBar(popup_, SB_VERT, content_height_ > client_height_);
  SCROLLINFO scroll{sizeof(SCROLLINFO), SIF_RANGE | SIF_PAGE | SIF_POS,
                    0, content_height_ - 1, static_cast<UINT>(client_height_), scroll_offset_, 0};
  SetScrollInfo(popup_, SB_VERT, &scroll, TRUE);
  SetWindowPos(popup_, HWND_TOP, x, below <= high_y ? below : std::clamp(above, low_y, high_y),
               outer_width, height, SWP_NOACTIVATE | SWP_NOOWNERZORDER);
  for (HWND child = GetWindow(popup_, GW_CHILD); child;
       child = GetWindow(child, GW_HWNDNEXT)) {
    const auto item = std::find_if(layout.begin(), layout.end(),
                                   [child](const Placement& p) { return p.control == child; });
    if (item == layout.end()) {
      ShowWindow(child, SW_HIDE);
    } else {
      SetWindowPos(child, nullptr, item->x, item->y - scroll_offset_,
                   item->width, item->height, SWP_NOZORDER | SWP_NOACTIVATE);
      ShowWindow(child, SW_SHOWNOACTIVATE);
    }
  }
  const auto focused = GetFocus();
  if (focused && IsChild(popup_, focused) && IsWindowVisible(focused)) {
    RevealControl(focused);
  }
}

void AnnotationPopover::ScrollTo(int offset) {
  const int next = std::clamp(offset, 0, std::max(0, content_height_ - client_height_));
  if (next == scroll_offset_) return;
  const int delta = scroll_offset_ - next;
  scroll_offset_ = next;
  for (HWND child = GetWindow(popup_, GW_CHILD); child;
       child = GetWindow(child, GW_HWNDNEXT)) {
    RECT bounds{};
    GetWindowRect(child, &bounds);
    MapWindowPoints(nullptr, popup_, reinterpret_cast<POINT*>(&bounds), 2);
    SetWindowPos(child, nullptr, bounds.left, bounds.top + delta, 0, 0,
                 SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  }
  InvalidateRect(popup_, nullptr, TRUE);
  SetScrollPos(popup_, SB_VERT, next, TRUE);
}

void AnnotationPopover::RevealControl(HWND control) {
  RECT bounds{};
  GetWindowRect(control, &bounds);
  MapWindowPoints(nullptr, popup_, reinterpret_cast<POINT*>(&bounds), 2);
  if (bounds.top < 0) ScrollTo(scroll_offset_ + bounds.top);
  else if (bounds.bottom > client_height_) {
    ScrollTo(scroll_offset_ + std::min(static_cast<int>(bounds.top),
                                      static_cast<int>(bounds.bottom) - client_height_));
  }
}

void AnnotationPopover::SetEditing(bool editing) {
  editing_ = editing;
  SendMessageW(text_, EM_SETREADONLY, !editing, 0);
  Position();
  if (!popup_) return;
  if (!suspended_) SetFocus(editing ? text_ : edit_);
}

void AnnotationPopover::Send(const char* action, const std::wstring* value) {
  if (!id_) return;
  Map event{{Value("id"), Value(id_)}, {Value("action"), Value(action)},
            {Value("inputRevision"), Value(input_revision_)}};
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
  reposition_pending_ = false;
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
  if (message == WM_SETFOCUS) self->RevealControl(window);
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
    if (message == WM_ACTIVATE && LOWORD(wparam) == WA_INACTIVE && !self->suspended_) {
      PostMessageW(window, kClose, 0, 0);
    } else if (message == kClose) {
      if (!self->suspended_ && GetForegroundWindow() != window) self->Dismiss(false);
      return 0;
    } else if (message == WM_VSCROLL && !lparam) {
      int offset = self->scroll_offset_;
      switch (LOWORD(wparam)) {
        case SB_LINEUP: offset -= MulDiv(28, self->font_dpi_, 96); break;
        case SB_LINEDOWN: offset += MulDiv(28, self->font_dpi_, 96); break;
        case SB_PAGEUP: offset -= self->client_height_; break;
        case SB_PAGEDOWN: offset += self->client_height_; break;
        case SB_TOP: offset = 0; break;
        case SB_BOTTOM: offset = self->content_height_; break;
        case SB_THUMBPOSITION:
        case SB_THUMBTRACK: {
          SCROLLINFO info{sizeof(SCROLLINFO), SIF_TRACKPOS};
          if (GetScrollInfo(window, SB_VERT, &info)) offset = info.nTrackPos;
          break;
        }
      }
      self->ScrollTo(offset);
      return 0;
    } else if (message == WM_MOUSEWHEEL) {
      self->ScrollTo(self->scroll_offset_ -
          MulDiv(GET_WHEEL_DELTA_WPARAM(wparam), MulDiv(42, self->font_dpi_, 96), WHEEL_DELTA));
      return 0;
    } else if (message == WM_DPICHANGED) {
      self->Reposition();
      return 0;
    } else if (message == kReposition) {
      self->reposition_pending_ = false;
      self->Position();
      return 0;
    } else if (message == WM_COMMAND) {
      const int command = LOWORD(wparam);
      if (command == kText && HIWORD(wparam) == EN_CHANGE &&
          self->editing_ && !self->syncing_) {
        self->note_ = WindowText(self->text_);
        ++self->input_revision_;
        self->Send("change", &self->note_);
        self->Position();
      } else if (HIWORD(wparam) == BN_CLICKED) {
        if (command == kEdit) {
          self->SetEditing(!self->editing_);
          self->Send(self->editing_ ? "edit" : "read");
        } else if (command == kDeleteNote) {
          self->note_.clear();
          self->has_note_ = false;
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
