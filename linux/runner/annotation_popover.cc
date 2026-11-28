#include "annotation_popover.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
bool Flag(FlValue* args, const char* key) {
  auto* value = fl_value_lookup_string(args, key);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
         fl_value_get_bool(value);
}
const char* String(FlValue* data, const char* key) {
  auto* value = fl_value_lookup_string(data, key);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : "";
}

gint64 Identity(FlValue* data) {
  auto* value = fl_value_lookup_string(data, "id");
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(value)
             : 0;
}

std::string Color(FlValue* data, const char* key, const char* fallback) {
  auto* value = fl_value_lookup_string(data, key);
  if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_INT) return fallback;
  char css[8];
  g_snprintf(css, sizeof css, "#%06x",
             static_cast<unsigned>(fl_value_get_int(value) & 0xffffff));
  return css;
}

bool Rectangle(FlValue* data, const char* key, GdkRectangle* rect) {
  auto* value = fl_value_lookup_string(data, key);
  if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_LIST ||
      fl_value_get_length(value) != 4) return false;
  int numbers[4];
  for (size_t i = 0; i < 4; ++i) {
    auto* part = fl_value_get_list_value(value, i);
    if (fl_value_get_type(part) != FL_VALUE_TYPE_FLOAT) return false;
    double number = fl_value_get_float(part);
    if (!std::isfinite(number) || std::abs(number) > 32000) return false;
    numbers[i] = static_cast<int>(std::round(number));
  }
  *rect = {numbers[0], numbers[1], std::max(1, numbers[2]),
           std::max(1, numbers[3])};
  return numbers[2] >= 0 && numbers[3] >= 0;
}
}  // namespace

AnnotationPopover::AnnotationPopover(GtkOverlay* overlay, GtkWidget* reader,
                                     GtkWidget* chrome,
                                     FlBinaryMessenger* messenger)
    : overlay_(overlay), reader_(reader), chrome_(chrome) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel_ = fl_method_channel_new(messenger, "busybooks/annotation_popover",
                                   FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel_, +[](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        static_cast<AnnotationPopover*>(data)->Handle(call);
      }, this, nullptr);
  g_signal_connect(overlay_, "get-child-position",
      G_CALLBACK(+[](GtkOverlay*, GtkWidget* child, GdkRectangle* position,
                     gpointer data) -> gboolean {
        auto* self = static_cast<AnnotationPopover*>(data);
        if (child != self->panel_) return FALSE;
        *position = self->bounds_;
        return TRUE;
      }), this);
  for (auto* widget : {reader_, chrome_}) {
    g_signal_connect(widget, "button-press-event",
        G_CALLBACK(+[](GtkWidget*, GdkEventButton*, gpointer data) -> gboolean {
          auto* self = static_cast<AnnotationPopover*>(data);
          if (!self->suspended_) self->Dismiss(false);
          return FALSE;
        }), this);
  }
}

AnnotationPopover::~AnnotationPopover() {
  Dismiss(false, false);
  g_signal_handlers_disconnect_by_data(overlay_, this);
  g_signal_handlers_disconnect_by_data(reader_, this);
  g_signal_handlers_disconnect_by_data(chrome_, this);
  fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
  g_object_unref(channel_);
}

void AnnotationPopover::Handle(FlMethodCall* call) {
  auto* args = fl_method_call_get_args(call);
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    fl_method_call_respond_error(call, "annotation-popover", "Invalid arguments",
                                 nullptr, nullptr);
    return;
  }
  const char* method = fl_method_call_get_name(call);
  if (strcmp(method, "show") == 0) {
    Open(args);
    g_autoptr(FlValue) result = fl_value_new_bool(id_ == Identity(args) && id_ != 0);
    fl_method_call_respond_success(call, result, nullptr);
    return;
  }
  if (Identity(args) == id_ && id_ != 0) {
    if (strcmp(method, "dismiss") == 0) {
      auto* restore = fl_value_lookup_string(args, "restoreFocus");
      Dismiss(restore && fl_value_get_type(restore) == FL_VALUE_TYPE_BOOL &&
              fl_value_get_bool(restore), false);
    } else if (strcmp(method, "anchor") == 0) {
      if (Rectangle(args, "anchor", &anchor_) &&
          Rectangle(args, "viewport", &viewport_)) Position();
    } else if (strcmp(method, "suspend") == 0) {
      suspended_ = true;
      gtk_widget_hide(panel_);
    } else if (strcmp(method, "resume") == 0 && suspended_) {
      suspended_ = false;
      gtk_widget_show(panel_);
      gtk_widget_grab_focus(editing_ ? text_ : edit_);
    } else if (strcmp(method, "restoreEditor") == 0) {
      auto* revision = fl_value_lookup_string(args, "inputRevision");
      const bool restored_revision =
          revision && fl_value_get_type(revision) == FL_VALUE_TYPE_INT &&
          fl_value_get_int(revision) == input_revision_;
      if (restored_revision) {
        const std::string restored = String(args, "note");
        has_note_ = Flag(args, "hasNote");
        if (restored != note_) {
          note_ = restored;
          SyncNote();
        }
        SetEditing(Flag(args, "editing"));
      }
      g_autoptr(FlValue) result = fl_value_new_bool(restored_revision);
      fl_method_call_respond_success(call, result, nullptr);
      return;
    } else if (strcmp(method, "status") == 0) {
      const auto* message = String(args, "message");
      gtk_label_set_text(GTK_LABEL(status_), message);
      for (auto* widget : {status_, retry_, discard_})
        gtk_widget_set_visible(widget, *message != '\0');
      const auto* note = fl_value_lookup_string(args, "note");
      has_note_ = Flag(args, "hasNote");
      if (note && !editing_) {
        const std::string updated = String(args, "note");
        if (updated != note_) {
          note_ = updated;
          SyncNote();
        }
        gtk_widget_set_visible(remove_note_, has_note_);
        gtk_widget_set_visible(scroll_, has_note_);
        gtk_button_set_label(GTK_BUTTON(edit_),
                             has_note_ ? edit_label_.c_str() : add_label_.c_str());
      }
      Position();
    }
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

GtkWidget* AnnotationPopover::Button(const char* label, const char* action,
                                     GtkWidget* box) {
  auto* button = gtk_button_new_with_label(label);
  g_object_set_data_full(G_OBJECT(button), "action", g_strdup(action), g_free);
  gtk_box_pack_start(GTK_BOX(box), button, FALSE, FALSE, 0);
  g_signal_connect(button, "clicked",
      G_CALLBACK(+[](GtkButton* button, gpointer data) {
        auto* self = static_cast<AnnotationPopover*>(data);
        const auto* action = static_cast<const char*>(
            g_object_get_data(G_OBJECT(button), "action"));
        if (strcmp(action, "edit") == 0) {
          self->SetEditing(!self->editing_);
          self->Send(self->editing_ ? "edit" : "read");
        } else if (strcmp(action, "deleteNote") == 0) {
          self->note_.clear();
          self->has_note_ = false;
          self->SetEditing(false);
          self->SyncNote();
          self->Send(action);
        } else if (strcmp(action, "dismiss") == 0) {
          self->Dismiss(true);
        } else {
          self->Send(action);
        }
      }), this);
  return button;
}

void AnnotationPopover::Open(FlValue* args) {
  const auto id = Identity(args);
  GdkRectangle anchor, viewport, visible;
  const char* note = String(args, "note");
  auto* unavailable = fl_value_lookup_string(args, "unavailable");
  const bool recovery = unavailable && fl_value_get_type(unavailable) == FL_VALUE_TYPE_BOOL &&
                        fl_value_get_bool(unavailable);
  if (id <= 0 || std::strlen(note) > 4000000 ||
      !Rectangle(args, "anchor", &anchor) ||
      !Rectangle(args, "viewport", &viewport) ||
      !gdk_rectangle_intersect(&viewport, &anchor, &visible) ||
      viewport.width <= 64 || viewport.height <= 80 ||
      !gtk_widget_get_mapped(recovery ? chrome_ : reader_)) return;
  Dismiss(false, false);
  id_ = id;
  input_revision_ = 0;
  suspended_ = false;
  has_note_ = Flag(args, "hasNote");
  editing_ = false;
  note_ = note;
  anchor_ = anchor;
  viewport_ = viewport;
  add_label_ = String(args, "add");
  edit_label_ = String(args, "edit");

  panel_ = gtk_event_box_new();
  auto* panel_style = gtk_widget_get_style_context(panel_);
  gtk_style_context_add_class(panel_style, "popover");
  gtk_style_context_add_class(panel_style, "busybooks-annotation-popover");
  const auto background = Color(args, "background", "#ffffff");
  const auto foreground = Color(args, "foreground", "#242424");
  const auto border = Color(args, "border", "#c0c0c0");
  const auto css = ".busybooks-annotation-popover {background: " + background +
      "; color: " + foreground + "; border: 1px solid " + border +
      "; border-radius: 8px;} .busybooks-annotation-popover textview, "
      ".busybooks-annotation-popover textview text, .busybooks-annotation-popover label "
      "{background-color: transparent; color: " + foreground + ";}";
  styles_ = gtk_css_provider_new();
  gtk_css_provider_load_from_data(styles_, css.c_str(), -1, nullptr);
  gtk_style_context_add_provider_for_screen(gtk_widget_get_screen(reader_),
      GTK_STYLE_PROVIDER(styles_), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  // The overlay position handler already allocates the bounded rectangle.
  // Fill that allocation so the scroller's small natural size cannot shrink it.
  gtk_widget_set_halign(panel_, GTK_ALIGN_FILL);
  gtk_widget_set_valign(panel_, GTK_ALIGN_FILL);
  gtk_widget_set_no_show_all(panel_, TRUE);
  auto* content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6);
  content_ = content;
  gtk_container_set_border_width(GTK_CONTAINER(content), 12);
  auto* outer_scroll = gtk_scrolled_window_new(nullptr, nullptr);
  gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(outer_scroll),
                                GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC);
  gtk_container_add(GTK_CONTAINER(outer_scroll), content);
  auto* viewport_widget = gtk_bin_get_child(GTK_BIN(outer_scroll));
  gtk_container_set_focus_vadjustment(GTK_CONTAINER(viewport_widget),
      gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(outer_scroll)));
  gtk_container_set_focus_hadjustment(GTK_CONTAINER(viewport_widget),
      gtk_scrolled_window_get_hadjustment(GTK_SCROLLED_WINDOW(outer_scroll)));
  gtk_container_add(GTK_CONTAINER(panel_), outer_scroll);
  auto* title = gtk_label_new(String(args, "title"));
  gtk_label_set_xalign(GTK_LABEL(title), 0);
  gtk_label_set_ellipsize(GTK_LABEL(title), PANGO_ELLIPSIZE_END);
  gtk_box_pack_start(GTK_BOX(content), title, FALSE, FALSE, 0);

  scroll_ = gtk_scrolled_window_new(nullptr, nullptr);
  gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll_), GTK_POLICY_NEVER,
                                  GTK_POLICY_AUTOMATIC);
  gtk_box_pack_start(GTK_BOX(content), scroll_, FALSE, FALSE, 0);
  text_ = gtk_text_view_new();
  gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(text_), GTK_WRAP_WORD_CHAR);
  gtk_text_view_set_accepts_tab(GTK_TEXT_VIEW(text_), FALSE);
  gtk_widget_set_name(text_, "busybooks-annotation-note");
  atk_object_set_name(gtk_widget_get_accessible(text_), String(args, "noteLabel"));
  gtk_container_add(GTK_CONTAINER(scroll_), text_);
  g_signal_connect(gtk_text_view_get_buffer(GTK_TEXT_VIEW(text_)), "changed",
      G_CALLBACK(+[](GtkTextBuffer* buffer, gpointer data) {
        auto* self = static_cast<AnnotationPopover*>(data);
        if (self->syncing_ || !self->editing_) return;
        GtkTextIter start;
        GtkTextIter end;
        gtk_text_buffer_get_bounds(buffer, &start, &end);
        g_autofree char* note = gtk_text_buffer_get_text(buffer, &start, &end, FALSE);
        self->note_ = note;
        ++self->input_revision_;
        self->Send("change", note);
        self->Position();
      }), this);

  auto* actions = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
  gtk_box_pack_start(GTK_BOX(content), actions, FALSE, FALSE, 0);
  edit_ = Button(add_label_.c_str(), "edit", actions);
  remove_note_ = Button(String(args, "deleteNote"), "deleteNote", actions);
  Button(String(args, "close"), "dismiss", actions);
  auto* colors = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
  gtk_box_pack_start(GTK_BOX(content), colors, FALSE, FALSE, 0);
  for (const char* color : {"yellow", "green", "blue", "pink"}) {
    const auto action = std::string("color:") + color;
    Button(String(args, color), action.c_str(), colors);
  }
  auto* remove = Button(String(args, "deleteAnnotation"), "deleteAnnotation",
                         content);
  gtk_style_context_add_class(gtk_widget_get_style_context(remove),
                              GTK_STYLE_CLASS_DESTRUCTIVE_ACTION);
  status_ = gtk_label_new(String(args, "message"));
  gtk_label_set_xalign(GTK_LABEL(status_), 0);
  gtk_label_set_line_wrap(GTK_LABEL(status_), TRUE);
  gtk_box_pack_start(GTK_BOX(content), status_, FALSE, FALSE, 0);
  auto* save_actions = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
  gtk_box_pack_start(GTK_BOX(content), save_actions, FALSE, FALSE, 0);
  retry_ = Button(String(args, "retry"), "retry", save_actions);
  discard_ = Button(String(args, "discard"), "discard", save_actions);
  g_signal_connect(panel_, "key-press-event",
      G_CALLBACK(+[](GtkWidget*, GdkEventKey* event, gpointer data) -> gboolean {
        if (event->keyval != GDK_KEY_Escape) return FALSE;
        auto* self = static_cast<AnnotationPopover*>(data);
        if (self->editing_) {
          self->SetEditing(false);
          self->Send("read");
        } else {
          self->Dismiss(true);
        }
        return TRUE;
      }), this);
  gtk_overlay_add_overlay(overlay_, panel_);
  gtk_widget_show_all(outer_scroll);
  gtk_widget_show(panel_);
  for (auto* widget : {status_, retry_, discard_})
    gtk_widget_set_visible(widget, *String(args, "message") != '\0');
  SyncNote();
  SetEditing(Flag(args, "editing"));
}

void AnnotationPopover::SyncNote() {
  syncing_ = true;
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(text_)),
                           note_.c_str(), -1);
  syncing_ = false;
  gtk_button_set_label(GTK_BUTTON(edit_),
                       has_note_ ? edit_label_.c_str() : add_label_.c_str());
  gtk_widget_set_visible(remove_note_, has_note_ && !editing_);
  gtk_widget_set_visible(scroll_, editing_ || has_note_);
}

void AnnotationPopover::SetEditing(bool editing) {
  editing_ = editing;
  gtk_text_view_set_editable(GTK_TEXT_VIEW(text_), editing);
  gtk_text_view_set_cursor_visible(GTK_TEXT_VIEW(text_), editing);
  gtk_widget_set_visible(scroll_, editing_ || has_note_);
  gtk_widget_set_visible(remove_note_, has_note_ && !editing_);
  gtk_button_set_label(GTK_BUTTON(edit_),
                       has_note_ ? edit_label_.c_str() : add_label_.c_str());
  Position();
  if (panel_ && !suspended_) gtk_widget_grab_focus(editing_ ? text_ : edit_);
}

void AnnotationPopover::Position() {
  GdkRectangle visible;
  if (!gdk_rectangle_intersect(&viewport_, &anchor_, &visible)) {
    Dismiss(true);
    return;
  }
  const int inset = 8;
  const int width = std::min(360, viewport_.width - 2 * inset);
  if (width <= 48 || viewport_.height <= 80) {
    Dismiss(true);
    return;
  }
  if (gtk_widget_get_visible(scroll_)) {
    const auto* shown = note_.empty() ? " " : note_.c_str();
    int height = 138;
    if (note_.size() < 4096) {
      g_autoptr(PangoLayout) layout = gtk_widget_create_pango_layout(text_, shown);
      pango_layout_set_width(layout, (width - 32) * PANGO_SCALE);
      pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
      pango_layout_get_pixel_size(layout, nullptr, &height);
    }
    const int limit = std::clamp(viewport_.height / 2, 24, 138);
    gtk_widget_set_size_request(scroll_, -1, std::clamp(height + 6, 24, limit));
  }
  int natural = 0;
  gtk_widget_get_preferred_height_for_width(content_, width, nullptr, &natural);
  const int height = std::clamp(natural + 2, 1, viewport_.height - 2 * inset);
  const int min_y = viewport_.y + inset;
  const int max_y = viewport_.y + viewport_.height - height - inset;
  const int below = visible.y + visible.height + inset;
  const int above = visible.y - height - inset;
  const int y = below <= max_y ? below : std::clamp(above, min_y, max_y);
  const int x = std::clamp(visible.x + visible.width / 2 - width / 2,
      viewport_.x + inset, viewport_.x + viewport_.width - width - inset);
  bounds_ = {x, y, width, height};
  gtk_widget_queue_resize(GTK_WIDGET(overlay_));
}

void AnnotationPopover::Send(const char* action, const char* value) {
  if (!id_) return;
  g_autoptr(FlValue) event = fl_value_new_map();
  fl_value_set_string_take(event, "id", fl_value_new_int(id_));
  fl_value_set_string_take(event, "action", fl_value_new_string(action));
  fl_value_set_string_take(event, "inputRevision", fl_value_new_int(input_revision_));
  if (value) fl_value_set_string_take(event, "value", fl_value_new_string(value));
  fl_method_channel_invoke_method(channel_, "event", event, nullptr, nullptr,
                                  nullptr);
}

void AnnotationPopover::Dismiss(bool restore_focus, bool notify) {
  if (!panel_) return;
  if (notify) Send("dismiss");
  id_ = 0;
  gtk_widget_destroy(panel_);
  panel_ = nullptr;
  if (styles_) {
    gtk_style_context_remove_provider_for_screen(gtk_widget_get_screen(reader_),
                                                GTK_STYLE_PROVIDER(styles_));
    g_clear_object(&styles_);
  }
  note_.clear();
  if (restore_focus && gtk_widget_get_mapped(reader_)) {
    auto* window = gtk_widget_get_toplevel(reader_);
    if (GTK_IS_WINDOW(window) && gtk_window_is_active(GTK_WINDOW(window)))
      gtk_widget_grab_focus(reader_);
  }
}
