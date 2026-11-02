#include "my_application.h"

#include <limits.h>
#include <stdlib.h>
#include <unistd.h>

#include <string>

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
  return g_application_run(G_APPLICATION(app), argc, argv);
}
