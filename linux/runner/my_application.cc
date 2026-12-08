#include "my_application.h"

#include <errno.h>
#include <fcntl.h>
#include <flutter_linux/flutter_linux.h>
#include <gio/gunixsocketaddress.h>
#include <signal.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <unistd.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Flutter draws with Impeller by default, and media_kit's video textures still have open
// issues with it. WATCHER_RENDERER=skia, or an empty file named renderer-skia in Watcher's
// support folder (~/.local/share/dev.abhiman.watcher), starts with Skia instead: the fallback
// for black video or crashes while playing.
static gboolean use_skia() {
  const gchar* renderer = g_getenv("WATCHER_RENDERER");
  if (renderer != nullptr && g_ascii_strcasecmp(renderer, "skia") == 0) {
    return TRUE;
  }
  // path_provider's support folder: the application ID, or the older name if that exists.
  const gchar* folders[] = {APPLICATION_ID, "watcher"};
  for (const gchar* folder : folders) {
    g_autofree gchar* flag = g_build_filename(g_get_user_data_dir(), folder,
                                              "renderer-skia", nullptr);
    if (g_file_test(flag, G_FILE_TEST_EXISTS)) {
      return TRUE;
    }
  }
  return FALSE;
}

// "watcher/link": a room's link (watcher://join/<CODE>) handed over by a later Watcher, which
// Dart joins (room_link.dart). One Watcher started with a link has it as an argument instead.
static FlMethodChannel* link_channel = nullptr;

// Only its shape is looked at here; Dart checks the code.
static gboolean is_link(const gchar* said) {
  return said != nullptr && g_ascii_strncasecmp(said, "watcher:", 8) == 0 && strlen(said) <= 200 &&
         strpbrk(said, " \t\r\n") == nullptr;
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // Opened again while already open: the window there comes forward instead of a second one.
  GList* open = gtk_application_get_windows(GTK_APPLICATION(application));
  if (open != nullptr) {
    gtk_window_present(GTK_WINDOW(open->data));
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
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
    gtk_header_bar_set_title(header_bar, "Watcher");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Watcher");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  if (use_skia()) {
    fl_dart_project_set_enable_impeller(project, FALSE);
  }
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_clear_object(&link_channel);
  link_channel = fl_method_channel_new(fl_engine_get_binary_messenger(fl_view_get_engine(view)),
                                       "watcher/link", FL_METHOD_CODEC(codec));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// After the AppImage replaced itself, the new copy is started by the old one with
// "--after-update <pid>": it waits for that one to close first (30 seconds at most), or it would
// find it still open and hand itself over to it.
static void wait_for_updater(gchar** arguments) {
  for (gchar** a = arguments; *a != nullptr; a++) {
    if (g_strcmp0(*a, "--after-update") != 0 || a[1] == nullptr) {
      continue;
    }
    const pid_t old = static_cast<pid_t>(g_ascii_strtoll(a[1], nullptr, 10));
    for (int waited = 0; old > 0 && waited < 300 && kill(old, 0) == 0; waited++) {
      g_usleep(100000);
    }
    return;
  }
}

// One Watcher at a time, as on Windows: two would write the same lists and downloads over each
// other. The open one holds a lock (a file in the user's runtime folder, which the system lets go
// of when that Watcher exits, however it exits) and listens on a socket beside it. Opening
// Watcher again asks the open one to come forward. If its window is out of sight, it's closing
// (saving what the account hasn't got, then letting go of the player and the torrent helper,
// which can take several seconds) or still starting: this one waits, and opens in its place once
// the other has gone, or leaves once the other's window shows. Twenty seconds at most, so
// reopening Watcher just after closing it always opens it. No D-Bus is needed (many machines
// have none). The self-picturing development runs (WATCHER_TOUR) don't count.
static GSocketService* others = nullptr;

static gchar* instance_path(const gchar* suffix) {
  return g_strdup_printf("%s/%s.%s", g_get_user_runtime_dir(), APPLICATION_ID, suffix);
}

// In the open Watcher: a later one asked it to come forward ("show <token>", and after a tab
// the room's link it was opened with, if any). It does if its window is showing, and says so,
// handing the link to Dart; otherwise it says to wait.
static void answer_other(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(GSocketConnection) connection = G_SOCKET_CONNECTION(data);
  g_autoptr(GDataInputStream) in = G_DATA_INPUT_STREAM(source);
  g_autofree gchar* line =
      g_data_input_stream_read_line_finish(in, result, nullptr, nullptr);
  gboolean shown = FALSE;
  GApplication* application = g_application_get_default();
  if (line != nullptr && g_str_has_prefix(line, "show") && application != nullptr) {
    GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
    if (windows != nullptr && gtk_widget_get_visible(GTK_WIDGET(windows->data))) {
      GtkWindow* window = GTK_WINDOW(windows->data);
      gchar* rest = line + strlen("show");
      gchar* link = strchr(rest, '\t');
      if (link != nullptr) {
        *link++ = '\0';
      }
      // The desktop's token for the later launch, so the window may take the focus.
      const gchar* token = g_strstrip(rest);
      if (*token != '\0') {
        gtk_window_set_startup_id(window, token);
      }
      gtk_window_present(window);
      shown = TRUE;
      if (link != nullptr && is_link(link) && link_channel != nullptr) {
        g_autoptr(FlValue) said = fl_value_new_string(link);
        fl_method_channel_invoke_method(link_channel, "open", said, nullptr, nullptr, nullptr);
      }
    }
  }
  const gchar* reply = shown ? "shown\n" : "wait\n";
  g_output_stream_write_all(g_io_stream_get_output_stream(G_IO_STREAM(connection)), reply,
                            strlen(reply), nullptr, nullptr, nullptr);
  g_io_stream_close(G_IO_STREAM(connection), nullptr, nullptr);
}

static gboolean other_connected(GSocketService* service, GSocketConnection* connection,
                                GObject* source, gpointer data) {
  GDataInputStream* in =
      g_data_input_stream_new(g_io_stream_get_input_stream(G_IO_STREAM(connection)));
  g_data_input_stream_read_line_async(in, G_PRIORITY_DEFAULT, nullptr, answer_other,
                                      g_object_ref(connection));
  return TRUE;
}

static void listen_for_others(const gchar* socket_path) {
  // One left by a Watcher that didn't exit cleanly: the lock says none is open now.
  unlink(socket_path);
  g_autoptr(GSocketAddress) address = g_unix_socket_address_new(socket_path);
  others = g_socket_service_new();
  g_autoptr(GError) error = nullptr;
  if (!g_socket_listener_add_address(G_SOCKET_LISTENER(others), address, G_SOCKET_TYPE_STREAM,
                                     G_SOCKET_PROTOCOL_DEFAULT, nullptr, nullptr, &error)) {
    g_warning("Can't listen for Watcher opened again: %s", error->message);
    g_clear_object(&others);
    return;
  }
  g_signal_connect(others, "incoming", G_CALLBACK(other_connected), nullptr);
  g_socket_service_start(others);
}

// In a later Watcher: asks the open one to come forward, handing it [link] (a room's, or
// null). TRUE if its window is showing.
static gboolean ask_open_one(const gchar* socket_path, const gchar* link) {
  struct sockaddr_un address = {};
  address.sun_family = AF_UNIX;
  if (strlen(socket_path) >= sizeof(address.sun_path)) {
    return FALSE;
  }
  strcpy(address.sun_path, socket_path);
  const int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (s < 0) {
    return FALSE;
  }
  // An open Watcher too busy to answer is asked again on the next round.
  struct timeval wait = {2, 0};
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
  setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait));
  gboolean shown = FALSE;
  if (connect(s, reinterpret_cast<struct sockaddr*>(&address), sizeof(address)) == 0) {
    const gchar* token = g_getenv("XDG_ACTIVATION_TOKEN");
    if (token == nullptr) {
      token = g_getenv("DESKTOP_STARTUP_ID");
    }
    g_autofree gchar* request = g_strdup_printf("show %s%s%s\n", token != nullptr ? token : "",
                                                link != nullptr ? "\t" : "",
                                                link != nullptr ? link : "");
    const ssize_t length = static_cast<ssize_t>(strlen(request));
    char reply[16] = {};
    if (send(s, request, length, MSG_NOSIGNAL) == length &&
        recv(s, reply, sizeof(reply) - 1, 0) > 0) {
      shown = g_str_has_prefix(reply, "shown");
    }
  }
  close(s);
  return shown;
}

// TRUE if another Watcher is open (and was brought forward, or didn't close in time): this one
// then leaves. FALSE if this one is the Watcher now, holding the lock and listening.
static gboolean already_open(const gchar* link) {
  if (g_getenv("WATCHER_TOUR") != nullptr) {
    return FALSE;
  }
  g_mkdir_with_parents(g_get_user_runtime_dir(), 0700);
  g_autofree gchar* lock_path = instance_path("lock");
  g_autofree gchar* socket_path = instance_path("socket");
  // Kept open for the life of this process, and not handed to the programs it starts (the
  // torrent helper), so the lock goes when Watcher does.
  const int lock = open(lock_path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (lock < 0) {
    // Can't tell: opens as before.
    return FALSE;
  }
  const gint64 until = g_get_monotonic_time() + 20 * G_USEC_PER_SEC;
  while (g_get_monotonic_time() < until) {
    if (flock(lock, LOCK_EX | LOCK_NB) == 0) {
      listen_for_others(socket_path);
      return FALSE;
    }
    if (errno != EWOULDBLOCK) {
      // A folder that can't hold locks: opens as before.
      close(lock);
      return FALSE;
    }
    if (ask_open_one(socket_path, link)) {
      break;
    }
    g_usleep(250000);
  }
  close(lock);
  return TRUE;
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  wait_for_updater(*arguments);
  const gchar* link = nullptr;
  for (gchar** a = *arguments + 1; *a != nullptr; a++) {
    if (is_link(*a)) {
      link = *a;
      break;
    }
  }
  if (already_open(link)) {
    *exit_status = 0;
    return TRUE;
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&link_channel);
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
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // One Watcher at a time is kept by already_open() (above), not by GApplication's own D-Bus
  // name: that hands a later launch to the open Watcher even while it's closing, and the
  // launch then does nothing.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
