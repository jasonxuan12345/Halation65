cmake_minimum_required(VERSION 3.14)
project(native_color_unit_tests CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# 内存消毒与安全检查开关 (仅用于 PC 端 Clang/GCC 本地测试)
option(ENABLE_ASAN_UBSAN "Enable Address and Undefined Behavior Sanitizers" OFF)

if(ENABLE_ASAN_UBSAN AND NOT MSVC)
    message(STATUS "[ColorUnitTests] Enabling Address and Undefined Sanitizers (-fsanitize=address,undefined)")
    add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer -fno-optimize-sibling-calls -O1 -g)
    add_link_options(-fsanitize=address,undefined)
endif()

# 引入纯 C++17 色彩引擎静态库
set(COLOR_ENGINE_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../entry/src/main/cpp/color")
add_subdirectory("${COLOR_ENGINE_SOURCE_DIR}" color_engine_build)

include_directories(
    ${COLOR_ENGINE_SOURCE_DIR}
)

# 后续 Step 2 ~ Step 5 将在此处添加测试可执行目标:
# - test_cube_5anchor_sniffer (Step 2)
# - test_mobius_subgrid_pinning (Step 2)
# - test_scene_referred_idt_folding (Step 5)
# - test_baker_perf (Step 5)
