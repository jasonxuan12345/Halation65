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

# 编译选项与严格告警配置
if(MSVC)
    target_compile_options(lut_color_engine PRIVATE
        /W4
        /permissive-
        /EHsc
    )
else()
    target_compile_options(lut_color_engine PRIVATE
        -Wall
        -Wextra
        -Wpedantic
        -Wconversion
        -Wsign-conversion
        -Wshadow
        -O3
    )
endif()
