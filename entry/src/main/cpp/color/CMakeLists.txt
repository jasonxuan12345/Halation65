cmake_minimum_required(VERSION 3.14)
project(lut_color_engine CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# 纯 C++17 确定性色彩科学引擎静态库
add_library(lut_color_engine STATIC
    tetrahedral_ref.cpp
)

target_include_directories(lut_color_engine PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}
)

# 编译选项与严格告警配置 (区分 Debug/ASan 与 Release 优化等级)
if(MSVC)
    target_compile_options(lut_color_engine PRIVATE
        /W4
        /permissive-
        /EHsc
        $<$<CONFIG:Release>:/O2>
    )
else()
    target_compile_options(lut_color_engine PRIVATE
        -Wall
        -Wextra
        -Wpedantic
        -Wconversion
        -Wsign-conversion
        -Wshadow
        $<$<CONFIG:Debug>:-O0 -g>
        $<$<CONFIG:Release>:-O3>
        $<$<CONFIG:RelWithDebInfo>:-O2 -g>
    )
endif()

# Release 模式下尝试启用 LTO (跨编译单元内联，加速 Step 5 烘焙热循环)
include(CheckIPOSupported)
check_ipo_supported(RESULT lto_supported OUTPUT lto_error)
if(lto_supported)
    set_property(TARGET lut_color_engine PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE TRUE)
endif()
