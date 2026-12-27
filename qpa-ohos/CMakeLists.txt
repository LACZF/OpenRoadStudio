cmake_minimum_required(VERSION 3.16)
project(qohos LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

find_package(Qt5 REQUIRED COMPONENTS Core Gui Network)
find_package(Qt5FontDatabaseSupport REQUIRED)

add_library(qohos MODULE
    ohosintegration.cpp
    ohosintegration.h
    ohosplatformintegrationplugin.cpp
    ohosplatformintegrationplugin.h
    ohos.json
)

target_compile_definitions(qohos PRIVATE QT_FONTDATABASE_SUPPORT_LIB)

target_include_directories(qohos PRIVATE
    "${Qt5_DIR}/../../../include/QtFontDatabaseSupport/5.15.19/QtFontDatabaseSupport"
)

target_link_libraries(qohos PRIVATE
    Qt5::Core
    Qt5::Gui
    Qt5::GuiPrivate
    Qt5::Network
    Qt5::FontDatabaseSupport
)

set_target_properties(qohos PROPERTIES
    OUTPUT_NAME qohos
    PREFIX "lib"
    LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/platforms"
)
