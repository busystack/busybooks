# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "busybooks")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "io.busystack.busybooks")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)
pkg_check_modules(XCB REQUIRED IMPORTED_TARGET xcb)
pkg_check_modules(PANGOFONT REQUIRED IMPORTED_TARGET pangocairo>=1.48 pangoft2>=1.48 fontconfig>=2.13)
pkg_check_modules(HANDY REQUIRED IMPORTED_TARGET libhandy-1)
pkg_check_modules(WEBKIT REQUIRED IMPORTED_TARGET webkit2gtk-4.1)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

# Keep sqlite3's system-runtime strategy, including the exact locked hook name
# libsqlite3.so. Runtime-only Ubuntu has the SONAME but no development alias.
# Package the unchanged official runtime and an application-owned relative alias.
find_library(BUSYBOOKS_SQLITE_RUNTIME NAMES libsqlite3.so.0)
if(NOT BUSYBOOKS_SQLITE_RUNTIME)
  message(FATAL_ERROR "Install the SQLite 3 runtime (libsqlite3-0) to build BusyBooks")
endif()
get_filename_component(BUSYBOOKS_SQLITE_RUNTIME_REAL "${BUSYBOOKS_SQLITE_RUNTIME}" REALPATH)
install(FILES "${BUSYBOOKS_SQLITE_RUNTIME_REAL}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" RENAME "libsqlite3.so.0"
  COMPONENT Runtime)
install(CODE "
  execute_process(COMMAND \"${CMAKE_COMMAND}\" -E create_symlink
    \"libsqlite3.so.0\" \"${INSTALL_BUNDLE_LIB_DIR}/libsqlite3.so\"
    RESULT_VARIABLE busybooks_sqlite_alias_result)
  if(NOT busybooks_sqlite_alias_result EQUAL 0)
    message(FATAL_ERROR \"Could not create BusyBooks SQLite runtime alias\")
  endif()
  " COMPONENT Runtime)

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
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
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# BusyBooks-specific desktop identity; no BusyMark install or data paths.
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/io.busystack.busybooks.desktop" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/applications" COMPONENT Runtime)
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/io.busystack.busybooks.metainfo.xml" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/metainfo" COMPONENT Runtime)
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../assets/branding/busybooks_logo.svg" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/icons/hicolor/scalable/apps" RENAME "io.busystack.busybooks.svg" COMPONENT Runtime)
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE" "${CMAKE_CURRENT_SOURCE_DIR}/../NOTICE" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/licenses/busybooks" COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../README.md" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/doc/busybooks" COMPONENT Runtime)
install(PROGRAMS "${CMAKE_CURRENT_SOURCE_DIR}/../tools/install_linux_desktop.py"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/tools" COMPONENT Runtime)

install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../docs/" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/doc/busybooks/docs" COMPONENT Runtime)

add_subdirectory("../native/comic-decoder" "comic-decoder")
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/io.busystack.busybooks.mime.xml" DESTINATION "${CMAKE_INSTALL_PREFIX}/share/mime/packages" COMPONENT Runtime)
find_program(BUSYBOOKS_UPDATE_MIME_DATABASE update-mime-database)
if(NOT BUSYBOOKS_UPDATE_MIME_DATABASE)
  message(FATAL_ERROR "Install shared-mime-info (update-mime-database) to build BusyBooks")
endif()
install(CODE "
  # Compile the bundle's cache with its data directory visible to this process.
  # Keep the caller's environment and desktop registration unchanged.
  set(busybooks_xdg_data_dirs \"\$ENV{XDG_DATA_DIRS}\")
  if(busybooks_xdg_data_dirs STREQUAL \"\")
    set(busybooks_xdg_data_dirs \"/usr/local/share:/usr/share\")
  endif()
  execute_process(
    COMMAND \"${CMAKE_COMMAND}\" -E env
      \"XDG_DATA_DIRS=${CMAKE_INSTALL_PREFIX}/share:\${busybooks_xdg_data_dirs}\"
      \"${BUSYBOOKS_UPDATE_MIME_DATABASE}\" \"${CMAKE_INSTALL_PREFIX}/share/mime\"
    RESULT_VARIABLE busybooks_mime_result)
  if(NOT busybooks_mime_result EQUAL 0)
    message(FATAL_ERROR \"Could not compile BusyBooks MIME resources\")
  endif()
  " COMPONENT Runtime)
