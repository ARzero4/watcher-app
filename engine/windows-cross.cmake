# The CMake twin of windows-cross.ini, for the libraries that build with CMake (nghttp2, curl).
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER x86_64-w64-mingw32-gcc)
set(CMAKE_CXX_COMPILER x86_64-w64-mingw32-g++)
set(CMAKE_RC_COMPILER x86_64-w64-mingw32-windres)
set(PKG_CONFIG_EXECUTABLE /usr/local/bin/x86_64-w64-mingw32-pkg-config)
# Libraries and headers only from our own prefix, never the build machine's.
set(CMAKE_FIND_ROOT_PATH /opt/w64)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
