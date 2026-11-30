// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
#include "my_application.h"

#include <dlfcn.h>
#include <xcb/xcb.h>

namespace {

void ConfigureGtkStartup() {
  // Prefer X11 or XWayland before GTK initializes, honoring an explicit override.
  g_setenv("GDK_BACKEND", "x11,wayland", FALSE);

  const char* backends = g_getenv("GDK_BACKEND");
  const bool x11_first =
      backends != nullptr &&
      (g_str_equal(backends, "x11") || g_str_has_prefix(backends, "x11,"));
  if (!x11_first || g_getenv("GDK_RENDERING") != nullptr) {
    return;
  }

  // GTK reads GDK_RENDERING before it opens the display. Check X11 first so
  // the activation flicker fix leaves native Wayland fallback unaffected.
  xcb_connection_t* connection = xcb_connect(nullptr, nullptr);
  const bool x11_available = xcb_connection_has_error(connection) == 0;
  xcb_disconnect(connection);
  if (x11_available) {
    g_setenv("GDK_RENDERING", "image", FALSE);
  }
}

}  // namespace

int main(int argc, char** argv) {
  ConfigureGtkStartup();

  // The locked sqlite3 system asset requests this exact loader name. Resolve it
  // from the executable (whose RUNPATH contains $ORIGIN/lib), before Flutter's
  // indirect dlopen. RUNPATH is not inherited by callers in libflutter_linux.so.
  // Keep the handle until process exit so subsequent requests reuse this name.
  void* sqlite_runtime = dlopen("libsqlite3.so", RTLD_NOW | RTLD_LOCAL);
  if (sqlite_runtime == nullptr) {
    g_printerr("BusyBooks could not load its SQLite runtime: %s\n", dlerror());
    return 1;
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
