#ifndef REALTIME_LUT_CAMERA_COLOR_COLOR_SCIENCE_H_
#define REALTIME_LUT_CAMERA_COLOR_COLOR_SCIENCE_H_

#include "cst_transform.h"
#include "lut_types.h"

namespace lut_engine::color {

// ===========================================================================
// Step 4: LMT 电影色彩科学四件套与可插拔 ODT 模块
// 纯 C++17 零平台依赖，供单元测试与 Step 5 LutBaker33 静态折叠器共用
// ===========================================================================

/**
 * @brief CIE CAT16 锥体空间 2D 白平衡矩阵预合成（在烘焙热循环外调用一次）
 *
 * 以 CIE 1976 (u', v') 均匀色品图上标准 D65 白点为中心，将松下式 2D 偏置
 * (wb_ab_offset, wb_gm_offset) ∈ [-1, 1]^2 映射至目标白点 XYZ (Y=1)，
 * 通过标准 M_CAT16 计算 Von Kries 锥体适应比例，并做亮度归一化保证
 * 中性白整体曝光零跳变。当偏移均为 0 时精确返回单位矩阵。
 *
 * @param wb_ab_offset  琥珀-蓝偏移 [-1, 1]（正值偏琥珀/暖，负值偏蓝/冷）
 * @param wb_gm_offset  绿-品红偏移 [-1, 1]（正值偏品红，负值偏绿）
 * @param working_space 当前线性工作色域（如 kLinearVGamut 或 kLinearRec709）
 * @return Mat3f 预合成的 3x3 线性白平衡矩阵 M_WB
 */
Mat3f PrecomputeCat16WbMatrix(
    float wb_ab_offset, float wb_gm_offset, ColorSpaceId working_space) noexcept;

/**
 * @brief OKLab 感知均匀空间线性混合
 * @param lab_a 基准色彩 (L, a, b)
 * @param lab_b 目标色彩 (L, a, b)
 * @param alpha 混合不透明度 [0, 1]（NaN 安全钳制）
 */
Vec3f BlendOklab(const Vec3f& lab_a, const Vec3f& lab_b, float alpha) noexcept;

/**
 * @brief Linear Rec.709 恒定色相色域边界压缩（防单通道硬削顶变色）
 * 对所有通道已位于 [0, 1] 内的色点零修改透传；对越界色点沿等亮度等色相方向
 * 向中性灰轴 (Y, Y, Y) 平滑拉回至 [0, 1]^3 合法色域内。
 */
Vec3f GamutCompressConstantHue709(const Vec3f& lin709) noexcept;

/**
 * @brief 无 Base LUT 时对高光场景线性光 (> 0.75) 施加的轻柔 C2 软肩映射
 * 保持 [0, 0.75] 暗部至肤色区间 1.0x 严格线性，将 [0.75, +inf) 平滑压缩至 [0.75, 1.0)，
 * 且保持中性灰 R=G=B 零偏色与色相恒定。
 */
Vec3f ApplyGentleHighlightShoulder709(const Vec3f& lin709) noexcept;

/**
 * @brief 红枫原色 CCT 双照度自适应暗部暖偏解耦
 *
 * 当环境色温 CCT < 4200 K 且 Look LUT 注入了正向暖色偏移 (Δa > 0 或 Δb > 0) 时，
 * 按 t_cct = smoothstep(4200, 2700, CCT) 与暗部权重 (1 - clamp(L_b, 0, 1))^2
 * 对正向暖偏移分量施加阻尼，消灭室内暖光下的"橘子红脸"，同时保持高光与冷调区不受干扰。
 */
Vec3f ApplyDualIlluminantWarmDamp(
    const Vec3f& lab_base, const Vec3f& lab_look, float ambient_cct_kelvin) noexcept;

/**
 * @brief 夹心式 (Sandwich) 马氏距离自然肤色保护
 *
 * 在 OKLCh 空间基于基准还原态 lab_base 计算与健康肤色锚点
 * (L=0.68, C=0.09, h=42 deg) 的归一化椭球马氏距离平方 d_skin^2：
 * - d_skin^2 < 1 时以平滑保护权重 w_skin = beta * (1 - d_skin^2)^2
 *   100% 保留创意明暗反差 (L_prot = L_look)，仅将色度 C 与色相 h 平滑回退至 lab_base；
 * - C_b 或 C_look < 1e-4 时切换直角坐标 (a, b) 混合以彻底消除极角奇点抖动。
 */
Vec3f ApplySandwichSkinProtection(
    const Vec3f& lab_base, const Vec3f& lab_look, float skin_protect_strength) noexcept;

/**
 * @brief Helmholtz-Kohlrausch 减色法胶片染料密度
 *
 * 模拟三层卤化银减色染料吸光特性：
 * L_dense = L_prot * exp(-k_density * C_prot^1.6 * w_hue(h_prot))
 * 赋予高饱和蓝天/深红/品红醇厚胶片沉稳感，同时在肤色角附近适度收敛以保通透度。
 */
Vec3f ApplyHkSubtractiveDensity(
    const Vec3f& lab_prot, float hk_density_strength) noexcept;

/**
 * @brief 模块化可插拔 ODT（输出设备变换）
 *
 * - kSdrRec709Filmic: 高光软肩区间 [T_knee, 1.0] 二次 smoothstep 归白脱色 ->
 *   OKLab->Linear709 -> 恒定色相色域压缩 -> BT.709 OETF 输出 [0, 1]^3
 * - kHdrRec2020Hlg: OKLab->Linear709 -> Rec709->BT2020 -> 除 kappa 归一化 -> 正向 HLG OETF
 * - kPureVLog10Bit: 在完整烘焙管线中短路 Steps 4~7；直接调用时按 [0,1] 709 OETF 透传兜底
 */
Vec3f ApplyPluggableOdt(
    const Vec3f& lab_dense, const DualLutRecipeParams& params) noexcept;

/**
 * @brief 判断给定配方在 IDT 阶段应输出的线性工作空间
 */
inline IdtTargetGamut ResolveRecipeIdtTargetGamut(const DualLutRecipeParams& params) noexcept {
    if (params.base_lut != nullptr &&
        params.base_lut->dimension >= 2u &&
        params.base_lut->detected_role == LutRoleType::kTechnicalBaseLog) {
        return IdtTargetGamut::kLinearVGamut;
    }
    return IdtTargetGamut::kLinearRec709;
}

/**
 * @brief 从已完成 IDT + CAT16 白平衡的场景线性光 c_wb 开始，执行 Steps 3 ~ 7 完整变换
 * 供 Step 4 全链路验证与后续 Step 5 参考比对调用
 */
Vec3f EvaluateLmtAndOdtFromSceneLinear(
    const Vec3f& c_wb, IdtTargetGamut working_gamut, const DualLutRecipeParams& params) noexcept;

/**
 * @brief 端到端执行 Steps 1 ~ 7 单点参考管线（IDT -> CAT16 WB -> LMT -> ODT）
 */
Vec3f EvaluateFullColorPipelinePoint(
    const Vec3f& normalized_input, const DualLutRecipeParams& params) noexcept;

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_COLOR_SCIENCE_H_
