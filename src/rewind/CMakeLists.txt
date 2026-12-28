cmake_minimum_required(VERSION 3.16)
project(RewindVI_Rewind LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

file(GLOB REWIND_SOURCES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/*.cpp"
)
# Exclude unit test drivers if placed alongside module sources.
list(FILTER REWIND_SOURCES EXCLUDE REGEX "_test\\.cpp$")

add_library(RewindVI_Rewind SHARED ${REWIND_SOURCES})

set_target_properties(RewindVI_Rewind PROPERTIES
    PREFIX ""
    SUFFIX ".asi"
    OUTPUT_NAME "RewindVI_Rewind"
)

target_include_directories(RewindVI_Rewind PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")

target_compile_options(RewindVI_Rewind PRIVATE
    -O2
    -Wall
    -Wextra
    -Werror
)

target_link_options(RewindVI_Rewind PRIVATE
    -static
    -static-libgcc
    -static-libstdc++
    -Wl,--subsystem,windows
)

target_link_libraries(RewindVI_Rewind PRIVATE
    kernel32
    user32
)
