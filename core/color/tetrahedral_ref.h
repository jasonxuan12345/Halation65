#ifndef REALTIME_LUT_CAMERA_COLOR_TETRAHEDRAL_REF_H_
#define REALTIME_LUT_CAMERA_COLOR_TETRAHEDRAL_REF_H_

#include "lut_types.h"

namespace lut_engine::color {

/**
 * @brief CPU 标准高精度四面体插值器（针对任意维度的 ParsedCubeLut）
 *
 * @param lut 解析后的 3D LUT 对象（Red 最快变化，线性规约）
 * @param rgb 归一化输入色彩向量 [0.0, 1.0]^3
 * @return Vec3f 四面体插值后的色彩结果
 */
Vec3f SampleLutTetrahedral(const ParsedCubeLut& lut, Vec3f rgb) noexcept;

/**
 * @brief CPU 标准高精度四面体插值器（针对 33x33x33 RGBA16F BakedLut33）
 * 专为 PC 端算法校验与 GPU 渲染精度比对打造，零堆内存分配。
 *
 * @param baked 烘焙完成的 33^3 RGBA16F 紧凑 LUT
 * @param rgb 归一化输入色彩向量 [0.0, 1.0]^3
 * @return Vec3f 四面体插值后的色彩结果
 */
Vec3f SampleBakedLut33Tetrahedral(const BakedLut33& baked, Vec3f rgb) noexcept;

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_TETRAHEDRAL_REF_H_
