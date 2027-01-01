cmake_minimum_required(VERSION 3.16)
project(RewindVI LANGUAGES C CXX)

option(RWVI_UNIFIED_BUILD "Build unified RewindVI.asi merging src/bridge and src/rewind" ON)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

file(GLOB REWIND_SOURCES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/*.cpp"
)
# Exclude unit test drivers if placed alongside module sources.
list(FILTER REWIND_SOURCES EXCLUDE REGEX "_test\\.cpp$")

if(RWVI_UNIFIED_BUILD)
    set(BRIDGE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bridge")
    set(BRIDGE_SOURCES
        "${BRIDGE_DIR}/rewindvi_ini_bridge.c"
        "${BRIDGE_DIR}/rewindvi_splitclock.c"
        "${BRIDGE_DIR}/rewindvi_unified.cpp"
    )
    add_library(RewindVI SHARED ${BRIDGE_SOURCES} ${REWIND_SOURCES})
    set_target_properties(RewindVI PROPERTIES
        PREFIX ""
        SUFFIX ".asi"
        OUTPUT_NAME "RewindVI"
    )
    target_include_directories(RewindVI PRIVATE
        "${BRIDGE_DIR}"
        "${CMAKE_CURRENT_SOURCE_DIR}"
    )
    target_compile_definitions(RewindVI PRIVATE RWVI_UNIFIED_BUILD)
    target_compile_options(RewindVI PRIVATE -O2 -Wall -Wextra -Werror)
    target_link_options(RewindVI PRIVATE
        -static
        -static-libgcc
        -static-libstdc++
        -Wl,--subsystem,windows
    )
    target_link_libraries(RewindVI PRIVATE kernel32)
else()
    add_library(RewindVI_Rewind SHARED ${REWIND_SOURCES})
    set_target_properties(RewindVI_Rewind PROPERTIES
        PREFIX ""
        SUFFIX ".asi"
        OUTPUT_NAME "RewindVI_Rewind"
    )
    target_include_directories(RewindVI_Rewind PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    target_compile_options(RewindVI_Rewind PRIVATE -O2 -Wall -Wextra -Werror)
    target_link_options(RewindVI_Rewind PRIVATE
        -static
        -static-libgcc
        -static-libstdc++
        -Wl,--subsystem,windows
    )
    target_link_libraries(RewindVI_Rewind PRIVATE kernel32)
endif()
