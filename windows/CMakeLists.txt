# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(watcher LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "watcher")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# media_kit_libs_windows_video bundles all of the ANGLE package it downloads, including three
# files nothing loads: a 2022 developer build of the Vulkan loader, SwiftShader (found only
# through a vk_swiftshader_icd.json that isn't shipped) and zlib 1.2.12 built against the debug
# runtime. They stay out, and copies left by older builds are removed. So does its 2022 copy of
# d3dcompiler_47.dll (4.9 MB): ANGLE (media_kit's, and the one inside flutter_windows.dll) takes
# a copy already loaded or loads it by name, Windows 10 and 11 have it in System32, and Flutter
# itself ships none. The gamepads package's plugin, from builds before it was dropped, goes too
# (the SDL controller list it read went with the assets folder, which is copied afresh below).
list(FILTER PLUGIN_BUNDLED_LIBRARIES EXCLUDE REGEX "/(vulkan-1|vk_swiftshader|zlib|d3dcompiler_47)\\.dll$")
install(CODE "
  file(REMOVE \"${INSTALL_BUNDLE_LIB_DIR}/vulkan-1.dll\" \"${INSTALL_BUNDLE_LIB_DIR}/vk_swiftshader.dll\"
    \"${INSTALL_BUNDLE_LIB_DIR}/zlib.dll\" \"${INSTALL_BUNDLE_LIB_DIR}/d3dcompiler_47.dll\"
    \"${INSTALL_BUNDLE_LIB_DIR}/gamepads_windows_plugin.dll\")
  " COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# The Visual C++ runtime that watcher.exe and the plugins are linked against, from the
# redistributable folder of the Visual Studio that builds them, so Watcher starts on a PC that
# has never installed it. Only the release runtime: debug builds use the debug one installed
# with Visual Studio. tool/package-windows.ps1 refuses to package if any DLL a file imports is
# missing, so a plugin that needs another runtime DLL (msvcp140_1.dll, ...) shows up there.
if(MSVC)
  string(REGEX REPLACE "/Tools/MSVC/.*$" "" WATCHER_VC_DIR "${CMAKE_CXX_COMPILER}")
  set(WATCHER_REDIST_VERSION_FILE
    "${WATCHER_VC_DIR}/Auxiliary/Build/Microsoft.VCRedistVersion.default.txt")
  set(WATCHER_CRT_DIR "")
  if(EXISTS "${WATCHER_REDIST_VERSION_FILE}")
    file(STRINGS "${WATCHER_REDIST_VERSION_FILE}" WATCHER_REDIST_VERSION LIMIT_COUNT 1)
    string(STRIP "${WATCHER_REDIST_VERSION}" WATCHER_REDIST_VERSION)
    file(GLOB WATCHER_CRT_DIR LIST_DIRECTORIES true
      "${WATCHER_VC_DIR}/Redist/MSVC/${WATCHER_REDIST_VERSION}/x64/Microsoft.VC*.CRT")
  endif()
  if(WATCHER_CRT_DIR)
    list(GET WATCHER_CRT_DIR 0 WATCHER_CRT_DIR)
  endif()
  foreach(runtime msvcp140.dll vcruntime140.dll vcruntime140_1.dll)
    if(WATCHER_CRT_DIR AND EXISTS "${WATCHER_CRT_DIR}/${runtime}")
      install(FILES "${WATCHER_CRT_DIR}/${runtime}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
        CONFIGURATIONS Profile;Release COMPONENT Runtime)
    else()
      message(WARNING "No ${runtime} found in ${WATCHER_VC_DIR}/Redist/MSVC")
    endif()
  endforeach()
endif()

# Our own engine (see engine/), in place of the trimmed one media_kit downloads.
set(WATCHER_ENGINE "${CMAKE_CURRENT_SOURCE_DIR}/../engine/out/windows/libmpv-2.dll")
if(EXISTS "${WATCHER_ENGINE}")
  install(FILES "${WATCHER_ENGINE}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
else()
  # Not fatal, so a debug build works without it; tool/package-windows.ps1 refuses to package.
  message(WARNING "No ${WATCHER_ENGINE}: this build has no libmpv-2.dll and can't be packaged")
endif()

# The legal-torrent helper (see torrent/), built with `cargo build --release` there.
set(WATCHER_TORRENT "${CMAKE_CURRENT_SOURCE_DIR}/../torrent/target/release/watcher-torrent.exe")
if(EXISTS "${WATCHER_TORRENT}")
  install(PROGRAMS "${WATCHER_TORRENT}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
else()
  # Not fatal, so a debug build works without it; tool/package-windows.ps1 refuses to package.
  message(WARNING "No ${WATCHER_TORRENT}: run cargo build --release in torrent/ (this build can't be packaged)")
endif()
