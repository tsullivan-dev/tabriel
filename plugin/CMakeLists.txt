cmake_minimum_required(VERSION 3.21)
project(switcherkeys LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 REQUIRED COMPONENTS Gui Qml)
qt_standard_project_setup(REQUIRES 6.5)

# Builds the QML module into ../qml/SwitcherKeys, which shell.qml puts on the
# import path.
qt_add_qml_module(switcherkeys
    URI SwitcherKeys
    VERSION 1.0
    PLUGIN_TARGET switcherkeys
    OUTPUT_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/../qml/SwitcherKeys
    SOURCES modifierstate.h
)
target_link_libraries(switcherkeys PRIVATE Qt6::Gui Qt6::Qml)
