cmake_minimum_required(VERSION 3.20)
project(zerkit_core CXX)

# The audio core: platform-neutral C++, built and tested on Linux, linked into the Mac app.
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

option(ZK_SANITIZE "Build with address + undefined behaviour sanitizers" OFF)
option(ZK_TSAN "Build with the thread sanitizer" OFF)

add_compile_options(-Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wno-sign-conversion)
if(ZK_SANITIZE)
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer)
  add_link_options(-fsanitize=address,undefined)
endif()
if(ZK_TSAN)
  add_compile_options(-fsanitize=thread)
  add_link_options(-fsanitize=thread)
endif()

find_package(Threads REQUIRED)

add_library(zerkit_core STATIC
  src/core.cpp
  src/capi.cpp
  src/synth.cpp
  src/fx.cpp
  src/capture.cpp
)
target_include_directories(zerkit_core PUBLIC include PRIVATE src)
target_link_libraries(zerkit_core PUBLIC Threads::Threads)

# Offline renderer: a script of timed commands in, a WAV out.
add_executable(zk-render tools/zk-render.cpp tools/wav.cpp)
target_include_directories(zk-render PRIVATE tools)
target_link_libraries(zk-render PRIVATE zerkit_core)

enable_testing()
add_executable(zk-tests tests/tests.cpp)
target_include_directories(zk-tests PRIVATE src)
target_link_libraries(zk-tests PRIVATE zerkit_core)
add_test(NAME core COMMAND zk-tests)
