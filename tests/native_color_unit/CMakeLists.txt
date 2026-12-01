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

if(MSVC)
    # MSVC 默认 CMAKE_CXX_FLAGS 携带 /W3，此处直接替换为 /W4，避免 D9025 重叠告警
    string(REPLACE "/W3" "/W4" CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS}")
endif()

# 引入纯 C++17 色彩引擎静态库
set(COLOR_ENGINE_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../entry/src/main/cpp/color")
add_subdirectory("${COLOR_ENGINE_SOURCE_DIR}" color_engine_build)

include_directories(
    ${COLOR_ENGINE_SOURCE_DIR}
)

# =============================================================
# Step 1 验收压测 (ISSUE-M1-02): 恒等 33^3 LUT 插值误差与连续性
# =============================================================
add_executable(test_identity_lut_accuracy
    test_identity_lut_accuracy.cpp
)
target_link_libraries(test_identity_lut_accuracy PRIVATE lut_color_engine)

if(MSVC)
    target_compile_options(test_identity_lut_accuracy PRIVATE
        /W4
        /permissive-
        /EHsc
        /utf-8
        /wd4324
    )
else()
    target_compile_options(test_identity_lut_accuracy PRIVATE
        -Wall
        -Wextra
        -Wpedantic
        -Wconversion
        -Wsign-conversion
        -Wshadow
    )
endif()

# =============================================================
# Step 2 验收压测: .cube 解析 / 5 锚点嗅探 / 亚网格 Möbius 对齐
# =============================================================
add_executable(test_cube_5anchor_sniffer
    test_cube_5anchor_sniffer.cpp
)
target_link_libraries(test_cube_5anchor_sniffer PRIVATE lut_color_engine)
add_test(NAME cube_5anchor_sniffer COMMAND test_cube_5anchor_sniffer)

add_executable(test_mobius_subgrid_pinning
    test_mobius_subgrid_pinning.cpp
)
target_link_libraries(test_mobius_subgrid_pinning PRIVATE lut_color_engine)
add_test(NAME mobius_subgrid_pinning COMMAND test_mobius_subgrid_pinning)

# =============================================================
# Step 3 验收压测: IDT 双路径场景线性化 / V-Log 与 OKLab 桥接
# =============================================================
add_executable(test_idt_scene_linearization
    test_idt_scene_linearization.cpp
)
target_link_libraries(test_idt_scene_linearization PRIVATE lut_color_engine)
get_property(color_engine_lto TARGET lut_color_engine PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE)
if(color_engine_lto)
    set_property(TARGET test_idt_scene_linearization PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
endif()
add_test(NAME idt_scene_linearization COMMAND test_idt_scene_linearization)

add_executable(test_vlog_oklab_bridge
    test_vlog_oklab_bridge.cpp
)
target_link_libraries(test_vlog_oklab_bridge PRIVATE lut_color_engine)
add_test(NAME vlog_oklab_bridge COMMAND test_vlog_oklab_bridge)

# =============================================================
# Step 4 验收压测: LMT 电影色彩科学四件套与可插拔 ODT 模块
# =============================================================
add_executable(test_color_science_lmt_odt
    test_color_science_lmt_odt.cpp
)
target_link_libraries(test_color_science_lmt_odt PRIVATE lut_color_engine)
if(color_engine_lto)
    set_property(TARGET test_color_science_lmt_odt PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
endif()
add_test(NAME color_science_lmt_odt COMMAND test_color_science_lmt_odt)

if(MSVC)
    target_compile_options(test_cube_5anchor_sniffer PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_mobius_subgrid_pinning PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_idt_scene_linearization PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_vlog_oklab_bridge PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_color_science_lmt_odt PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
else()
    target_compile_options(test_cube_5anchor_sniffer PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_mobius_subgrid_pinning PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_idt_scene_linearization PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_vlog_oklab_bridge PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_color_science_lmt_odt PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
endif()

enable_testing()
add_test(NAME identity_lut_accuracy COMMAND test_identity_lut_accuracy)

# 后续 Step 2 ~ Step 5 将在此处添加测试可执行目标:
# - test_cube_5anchor_sniffer (Step 2)
# - test_mobius_subgrid_pinning (Step 2)
# - test_scene_referred_idt_folding (Step 5)
# - test_baker_perf (Step 5)
