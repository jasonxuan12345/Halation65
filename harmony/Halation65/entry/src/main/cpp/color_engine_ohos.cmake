set(COLOR_ENGINE_DIR ${CMAKE_CURRENT_LIST_DIR}/../../../../../../core/color)

add_library(lut_color_engine STATIC
    ${COLOR_ENGINE_DIR}/tetrahedral_ref.cpp
    ${COLOR_ENGINE_DIR}/mobius_align.cpp
    ${COLOR_ENGINE_DIR}/cube_parser.cpp
    ${COLOR_ENGINE_DIR}/cst_transform.cpp
    ${COLOR_ENGINE_DIR}/s9_signal_align.cpp
    ${COLOR_ENGINE_DIR}/s9_panasonic_backend.cpp
    ${COLOR_ENGINE_DIR}/s9_micro_contrast.cpp
    ${COLOR_ENGINE_DIR}/color_science.cpp
    ${COLOR_ENGINE_DIR}/lut_baker.cpp
)

target_include_directories(lut_color_engine PUBLIC ${COLOR_ENGINE_DIR})
target_compile_features(lut_color_engine PUBLIC cxx_std_17)