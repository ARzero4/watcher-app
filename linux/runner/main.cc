#include "my_application.h"

#include <limits.h>
#include <stdlib.h>
#include <unistd.h>

#include <chrono>
#include <string>
#include <thread>

// media_kit opens libmpv by name, which could find a copy the system has. This points it at
// the engine shipped in lib/, the one the video plugin is linked to.
static void use_own_engine() {
  char exe[PATH_MAX];
  ssize_t length = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (length <= 0) return;
  exe[length] = '\0';
  std::string engine(exe);
  engine = engine.substr(0, engine.rfind('/')) + "/lib/libmpv.so.2";
  if (access(engine.c_str(), R_OK) == 0) {
    setenv("LIBMPV_LIBRARY_PATH", engine.c_str(), 1);
  }
}

int main(int argc, char** argv) {
  use_own_engine();
  g_autoptr(MyApplication) app = my_application_new();
  const int status = g_application_run(G_APPLICATION(app), argc, argv);
  // As on Windows: Watcher keeps what it needs before it asks to quit (window_bar.dart), and the
  // window has gone. Shutting the players and the engine down after that can take seconds; past
  // 3 s the rest is cut short, so opening Watcher again isn't held up by one still closing.
  std::thread([status] {
    std::this_thread::sleep_for(std::chrono::seconds(3));
    _exit(status);
  }).detach();
  return status;
}
