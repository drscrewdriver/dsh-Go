#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr char kWindowTitle[] = "DSH Go";
constexpr gint kDefaultWindowWidth = 1180;
constexpr gint kDefaultWindowHeight = 760;
constexpr gint kMinWindowWidth = 880;
constexpr gint kMinWindowHeight = 600;
// Match DshPalette.night (#1C1F28) and DshPalette.mist (#F0F4FD) so startup
// never flashes pure black or pure white before Flutter paints frame 1.
constexpr char kDarkBackdropHex[] = "#1C1F28";
constexpr char kLightBackdropHex[] = "#F0F4FD";

gboolean has_argument(char** arguments, const char* flag) {
  if (arguments == nullptr) {
    return FALSE;
  }
  for (char** arg = arguments; *arg != nullptr; ++arg) {
    if (g_strcmp0(*arg, flag) == 0) {
      return TRUE;
    }
  }
  return FALSE;
}

gboolean prefers_dark_theme() {
  GtkSettings* settings = gtk_settings_get_default();
  if (settings == nullptr) {
    return FALSE;
  }
  gboolean prefer_dark = FALSE;
  g_object_get(settings, "gtk-application-prefer-dark-theme", &prefer_dark,
               nullptr);
  if (prefer_dark) {
    return TRUE;
  }
  g_autofree gchar* theme_name = nullptr;
  g_object_get(settings, "gtk-theme-name", &theme_name, nullptr);
  if (theme_name != nullptr) {
    g_autofree gchar* lowered = g_ascii_strdown(theme_name, -1);
    if (g_str_has_suffix(lowered, "-dark") ||
        g_str_has_suffix(lowered, ":dark")) {
      return TRUE;
    }
  }
  return FALSE;
}

void apply_window_background(GtkWindow* window, const char* color_hex) {
  g_autofree gchar* css =
      g_strdup_printf("window { background-color: %s; }", color_hex);
  g_autoptr(GtkCssProvider) provider = gtk_css_provider_new();
  g_autoptr(GError) error = nullptr;
  if (!gtk_css_provider_load_from_data(provider, css, -1, &error)) {
    g_warning("Failed to apply startup window backdrop: %s",
              error != nullptr ? error->message : "unknown error");
    return;
  }
  // Stay one priority below GTK_STYLE_PROVIDER_PRIORITY_APPLICATION so
  // window_manager.setBackgroundColor() overrides this cleanly if invoked.
  gtk_style_context_add_provider(
      gtk_widget_get_style_context(GTK_WIDGET(window)),
      GTK_STYLE_PROVIDER(provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION - 1);
}

void load_window_icon(GtkWindow* window) {
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
  if (exe_path == nullptr) {
    return;
  }
  g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
  g_autofree gchar* icon_path = g_build_filename(
      exe_dir, "data", "flutter_assets", "desktop", "app_icon.png", nullptr);
  if (!g_file_test(icon_path, G_FILE_TEST_IS_REGULAR)) {
    return;
  }
  g_autoptr(GError) error = nullptr;
  if (!gtk_window_set_default_icon_from_file(icon_path, &error)) {
    g_warning("Failed to set default window icon from %s: %s", icon_path,
              error != nullptr ? error->message : "unknown error");
    g_clear_error(&error);
  }
  if (!gtk_window_set_icon_from_file(window, icon_path, &error)) {
    g_warning("Failed to set window icon from %s: %s", icon_path,
              error != nullptr ? error->message : "unknown error");
  }
}

}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  gboolean start_minimized;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  // Respect XDG autostart `dsh_go --minimized`: DesktopWindow.init() owns
  // visibility and only brings the window forward if no system tray is ready.
  if (self->start_minimized) {
    return;
  }
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    // Single-instance handoff: a second launch brings the primary window back
    // (including when hidden to the tray) instead of opening a duplicate window
    // that shares and would tear down the same local agent host on quit.
    GtkWindow* existing = GTK_WINDOW(windows->data);
    if (!gtk_widget_get_visible(GTK_WIDGET(existing))) {
      gtk_widget_show(GTK_WIDGET(existing));
    }
    gtk_window_deiconify(existing);
    gtk_window_present(existing);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Keep a GtkHeaderBar on GNOME/Wayland so window_manager's
  // TitleBarStyle.hidden hides the bar while preserving CSD shadow and resize
  // borders; on non-GNOME X11 WMs skip the header bar so window_manager clears
  // native decorations cleanly.
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, kWindowTitle);
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  }
  // Always set the GtkWindow title: window_manager 0.5.2 only strips X11
  // decorations on TitleBarStyle.hidden when gtk_window_get_title() is non-null.
  gtk_window_set_title(window, kWindowTitle);

  gtk_window_set_default_size(window, kDefaultWindowWidth,
                              kDefaultWindowHeight);
  GdkGeometry geometry = {};
  geometry.min_width = kMinWindowWidth;
  geometry.min_height = kMinWindowHeight;
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);

  load_window_icon(window);

  const char* backdrop_hex =
      prefers_dark_theme() ? kDarkBackdropHex : kLightBackdropHex;
  apply_window_background(window, backdrop_hex);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, backdrop_hex);
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Realize without showing the window so DesktopWindow.init() can apply
  // TitleBarStyle.hidden, saved bounds, and --minimized before first map.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  self->start_minimized =
      has_argument(self->dart_entrypoint_arguments, "--minimized");

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  if (g_application_get_is_remote(application) && self->start_minimized) {
    *exit_status = 0;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file (StartupWMClass=io.github.ccch1mneyyy.dsh_go).
  g_set_prgname(APPLICATION_ID);

#if GLIB_CHECK_VERSION(2, 74, 0)
  constexpr GApplicationFlags kApplicationFlags = G_APPLICATION_DEFAULT_FLAGS;
#else
  constexpr GApplicationFlags kApplicationFlags = G_APPLICATION_FLAGS_NONE;
#endif
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     kApplicationFlags, nullptr));
}
