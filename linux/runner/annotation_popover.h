#ifndef BUSYBOOKS_ANNOTATION_POPOVER_H_
#define BUSYBOOKS_ANNOTATION_POPOVER_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <string>

class AnnotationPopover {
 public:
  AnnotationPopover(GtkOverlay* overlay, GtkWidget* reader, GtkWidget* chrome,
                    FlBinaryMessenger* messenger);
  ~AnnotationPopover();
  void Dismiss(bool restore_focus, bool notify = true);
  bool visible() const { return panel_ != nullptr; }

 private:
  void Handle(FlMethodCall* call);
  void Open(FlValue* args);
  void SetEditing(bool editing);
  void Position();
  void Send(const char* action, const char* value = nullptr);
  GtkWidget* Button(const char* label, const char* action, GtkWidget* box);
  void SyncNote();

  GtkOverlay* overlay_;
  GtkWidget* reader_;
  GtkWidget* chrome_;
  FlMethodChannel* channel_;
  GtkCssProvider* styles_ = nullptr;
  GtkWidget* panel_ = nullptr;
  GtkWidget* content_ = nullptr;
  GtkWidget* text_ = nullptr;
  GtkWidget* scroll_ = nullptr;
  GtkWidget* edit_ = nullptr;
  GtkWidget* remove_note_ = nullptr;
  GtkWidget* retry_ = nullptr;
  GtkWidget* discard_ = nullptr;
  GtkWidget* status_ = nullptr;
  GdkRectangle anchor_{}, viewport_{}, bounds_{};
  gint64 id_ = 0;
  gint64 input_revision_ = 0;
  bool editing_ = false;
  bool syncing_ = false;
  bool has_note_ = false;
  bool suspended_ = false;
  std::string note_, add_label_, edit_label_;
};

#endif  // BUSYBOOKS_ANNOTATION_POPOVER_H_
