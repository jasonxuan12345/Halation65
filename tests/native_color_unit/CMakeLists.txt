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
set(COLOR_ENGINE_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../core/color")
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

add_executable(test_neutral_rec709 test_neutral_rec709.cpp)
target_link_libraries(test_neutral_rec709 PRIVATE lut_color_engine)
if(MSVC)
    target_compile_options(test_neutral_rec709 PRIVATE /W4 /permissive- /EHsc /utf-8 /wd4324)
else()
    target_compile_options(test_neutral_rec709 PRIVATE -Wall -Wextra -Wpedantic)
endif()
add_test(NAME neutral_rec709 COMMAND test_neutral_rec709)

add_executable(test_s9_signal_align test_s9_signal_align.cpp)
target_link_libraries(test_s9_signal_align PRIVATE lut_color_engine)
add_test(NAME s9_signal_align COMMAND test_s9_signal_align)

add_executable(test_s9_panasonic_backend test_s9_panasonic_backend.cpp)
target_link_libraries(test_s9_panasonic_backend PRIVATE lut_color_engine)
add_test(NAME s9_panasonic_backend COMMAND test_s9_panasonic_backend)

add_executable(test_lumix_standard_highlight_monotonicity
    test_lumix_standard_highlight_monotonicity.cpp)
target_link_libraries(test_lumix_standard_highlight_monotonicity PRIVATE lut_color_engine)
target_compile_definitions(test_lumix_standard_highlight_monotonicity PRIVATE
    LUMIX_STANDARD_CUBE_PATH="${CMAKE_CURRENT_SOURCE_DIR}/../../ios/UI/Resources/LUTs/lumix-standard.cube")
add_test(NAME lumix_standard_highlight_monotonicity COMMAND test_lumix_standard_highlight_monotonicity)

add_executable(test_s9_micro_contrast test_s9_micro_contrast.cpp)
target_link_libraries(test_s9_micro_contrast PRIVATE lut_color_engine)
add_test(NAME s9_micro_contrast COMMAND test_s9_micro_contrast)

add_executable(test_s9_merged_pass3_e2e test_s9_merged_pass3_e2e.cpp)
target_link_libraries(test_s9_merged_pass3_e2e PRIVATE lut_color_engine)
add_test(NAME s9_merged_pass3_e2e COMMAND test_s9_merged_pass3_e2e)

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
    target_compile_options(test_s9_signal_align PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_s9_panasonic_backend PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_lumix_standard_highlight_monotonicity PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_s9_micro_contrast PRIVATE
        /W4 /permissive- /EHsc /utf-8 /wd4324
    )
    target_compile_options(test_s9_merged_pass3_e2e PRIVATE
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
    target_compile_options(test_s9_signal_align PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_s9_panasonic_backend PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_lumix_standard_highlight_monotonicity PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_s9_micro_contrast PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
    target_compile_options(test_s9_merged_pass3_e2e PRIVATE
        -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow
    )
endif()

enable_testing()
add_test(NAME identity_lut_accuracy COMMAND test_identity_lut_accuracy)

# Step 5 验收测试
add_executable(test_scene_referred_idt_folding test_scene_referred_idt_folding.cpp)
target_link_libraries(test_scene_referred_idt_folding PRIVATE lut_color_engine)
target_compile_definitions(test_scene_referred_idt_folding PRIVATE
    SHARMA_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/golden_assets/ciede2000testdata.txt")
add_test(NAME scene_referred_idt_folding COMMAND test_scene_referred_idt_folding)
add_test(NAME baker_seams COMMAND test_scene_referred_idt_folding --seams)

add_executable(test_baker_perf test_baker_perf.cpp)

# Explicit user waiver for GitHub's virtualized M1 (2026-12-03). Default stays strict.
# Only wall-clock throughput is waived; Bake status and allocation checks still fail.
option(M0_WAIVE_VIRTUALIZED_BAKER_TIMING "Record throughput without gating on a shared virtualized CI CPU" OFF)
if(M0_WAIVE_VIRTUALIZED_BAKER_TIMING)
    target_compile_definitions(test_baker_perf PRIVATE M0_VIRTUALIZED_TIMING_WAIVER)
    target_compile_definitions(test_idt_scene_linearization PRIVATE M0_VIRTUALIZED_TIMING_WAIVER)
endif()
target_link_libraries(test_baker_perf PRIVATE lut_color_engine)
target_compile_definitions(test_baker_perf PRIVATE $<$<CONFIG:Release>:CHECK_BAKE_THROUGHPUT>)
if(color_engine_lto)
    set_property(TARGET test_scene_referred_idt_folding PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
    set_property(TARGET test_baker_perf PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
endif()
add_test(NAME baker_perf COMMAND test_baker_perf)

if(MSVC)
    foreach(baker_test test_scene_referred_idt_folding test_baker_perf)
        target_compile_options(${baker_test} PRIVATE /W4 /permissive- /EHsc /utf-8 /wd4324)
    endforeach()
    add_library(baker_allocation_audit OBJECT
        ${COLOR_ENGINE_SOURCE_DIR}/lut_baker.cpp
        ${COLOR_ENGINE_SOURCE_DIR}/color_science.cpp
        ${COLOR_ENGINE_SOURCE_DIR}/cst_transform.cpp
        ${COLOR_ENGINE_SOURCE_DIR}/tetrahedral_ref.cpp
        ${COLOR_ENGINE_SOURCE_DIR}/mobius_align.cpp)
    target_compile_options(baker_allocation_audit PRIVATE /GL- /utf-8 /EHsc /wd4324)
    add_dependencies(test_baker_perf baker_allocation_audit)
    add_test(NAME baker_allocation_audit COMMAND ${CMAKE_COMMAND}
        "-DDUMPBIN=${CMAKE_LINKER}" "-DOBJECTS=$<TARGET_OBJECTS:baker_allocation_audit>"
        -P ${CMAKE_CURRENT_SOURCE_DIR}/check_baker_allocations.cmake)
endif()
