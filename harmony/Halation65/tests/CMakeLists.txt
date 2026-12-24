cmake_minimum_required(VERSION 3.14)
project(halation65_h1_host_tests CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

get_filename_component(HALATION65_REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
file(TO_CMAKE_PATH "${HALATION65_REPO_ROOT}" HALATION65_REPO_ROOT)

set(COLOR_ENGINE_SOURCE_DIR "${HALATION65_REPO_ROOT}/core/color")
add_subdirectory("${COLOR_ENGINE_SOURCE_DIR}" color_engine_build EXCLUDE_FROM_ALL)

add_executable(test_h1_host
    test_h1_host.cpp
    ../entry/src/main/cpp/napi/color_h1_regression.cpp
    ../entry/src/main/cpp/napi/h1_builtin_reference.cpp
)
target_include_directories(test_h1_host PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/../entry/src/main/cpp/napi"
    ${COLOR_ENGINE_SOURCE_DIR}
)
target_link_libraries(test_h1_host PRIVATE lut_color_engine)
target_compile_definitions(test_h1_host PRIVATE
    "HALATION65_REPO_ROOT=\"${HALATION65_REPO_ROOT}\""
)
if(MSVC)
    target_compile_options(test_h1_host PRIVATE /W4 /permissive- /EHsc /utf-8 /wd4324)
else()
    target_compile_options(test_h1_host PRIVATE -Wall -Wextra -Wpedantic)
endif()

enable_testing()
add_test(NAME h1_host COMMAND test_h1_host)