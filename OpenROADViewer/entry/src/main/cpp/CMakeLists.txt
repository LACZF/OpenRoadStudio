cmake_minimum_required(VERSION 3.5.0)
project(orrender)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVERENDER_ROOT_PATH})
include_directories(${NATIVERENDER_ROOT_PATH}/include)

add_library(orrender SHARED orrender.cpp)
target_link_libraries(orrender PUBLIC libace_napi.z.so libnative_window.so libhilog_ndk.z.so)

add_library(orpty SHARED orpty.cpp)
target_link_libraries(orpty PUBLIC libace_napi.z.so libhilog_ndk.z.so)
