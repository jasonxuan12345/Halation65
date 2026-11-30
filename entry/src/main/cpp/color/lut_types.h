#ifndef REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_
#define REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace lut_engine::color {

/**
 * @brief 16字节对齐的3分量单精度浮点向量
 */
struct alignas(16) Vec3f {
    float r = 0.0f;
    float g = 0.0f;
    float b = 0.0f;
    float _pad = 0.0f;

    constexpr Vec3f() noexcept = default;
    constexpr Vec3f(float r_, float g_, float b_) noexcept : r(r_), g(g_), b(b_), _pad(0.0f) {}

    constexpr Vec3f operator+(const Vec3f& o) const noexcept {
        return {r + o.r, g + o.g, b + o.b};
    }

    constexpr Vec3f operator-(const Vec3f& o) const noexcept {
        return {r - o.r, g - o.g, b - o.b};
    }

    constexpr Vec3f operator*(float s) const noexcept {
        return {r * s, g * s, b * s};
    }

    constexpr Vec3f operator*(const Vec3f& o) const noexcept {
        return {r * o.r, g * o.g, b * o.b};
    }

    Vec3f& operator+=(const Vec3f& o) noexcept {
        r += o.r;
        g += o.g;
        b += o.b;
        return *this;
    }
};

inline constexpr Vec3f operator*(float s, const Vec3f& v) noexcept {
    return v * s;
}

/**
 * @brief IDT 输入底片模式
 */
enum class IdtBaseplateMode : uint8_t {
    kMaster10BitHlg = 0,   ///< 路径 A: 10-bit BT2020_HLG_LIMIT 归一化输入
    kArctic8Bit709  = 1    ///< 路径 B: 8-bit BT709_LIMIT 降级/极寒模式归一化输入
};

/**
 * @brief 可插拔 ODT 输出模式
 */
enum class OdtOutputMode : uint8_t {
    kSdrRec709Filmic = 0,  ///< V1.0 默认: 8-bit BT.709 胶片软肩脱色输出
    kHdrRec2020Hlg   = 1,  ///< V2.0 扩展: 10-bit BT.2020 HLG 直出
    kPureVLog10Bit   = 2   ///< V2.0 扩展: 仅步骤 1~3 纯净 V-Log 灰片输出
};

/**
 * @brief 双 LUT 角色类型
 */
enum class LutRoleType : uint8_t {
    kAutoDetect       = 0,
    kTechnicalBaseLog = 1, ///< [Base: Log] 还原型 LUT
    kCreativeLook709  = 2  ///< [Look: Rec.709] 创意风格型 LUT
};

/**
 * @brief M0 待回填标定参数预留结构体（M0 Backfill Contract）
 * 在 M0 探针运行前使用 v5.1 理论推导默认值
 */
struct ColorCalibrationConfig {
    float gamma_calib       = 1.0f;  ///< M0 待回填: 华为 ISP HLG 原厂微反差校正指数 [0.95, 1.05]
    float kappa_scale       = 2.16f; ///< M0 待回填: HLG 场景线性中灰对齐缩放 (E'=0.5 -> 0.18)
    float inv_s_contrast    = 0.22f; ///< M0/M2 待回填: 8-bit 反 S 曲线中间调压平强度
    float soft_knee_tk      = 0.78f; ///< 8-bit 软膝起点
    float soft_knee_max_lin = 4.0f;  ///< 8-bit 虚拟线性高光上限
};

/**
 * @brief 解析清洗后的 .cube LUT 数据模型
 */
struct ParsedCubeLut {
    uint32_t dimension = 0;                          ///< N (如 17, 33, 65)
    std::string header_and_name_lower;               ///< 全小写文件名 + TITLE + 注释
    LutRoleType detected_role = LutRoleType::kCreativeLook709;
    float detected_mid_grey_pivot = 0.421f;          ///< 两级探测得到的 x_pivot
    Vec3f domain_min{0.0f, 0.0f, 0.0f};
    Vec3f domain_max{1.0f, 1.0f, 1.0f};
    std::vector<Vec3f> grid;                         ///< 长度 N^3, Red 最快变化: idx = (ib * N + ig) * N + ir
};

/**
 * @brief 双 LUT 7 步静态折叠烘焙配方参数
 */
struct DualLutRecipeParams {
    IdtBaseplateMode idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    OdtOutputMode    odt_mode = OdtOutputMode::kSdrRec709Filmic;
    ColorCalibrationConfig calib{};
    const ParsedCubeLut* base_lut = nullptr;
    float base_opacity = 1.0f;                       ///< alpha_1 in [0, 1]
    const ParsedCubeLut* look_lut = nullptr;
    float look_opacity = 1.0f;                       ///< alpha_2 in [0, 1]
    float wb_ab_offset = 0.0f;                       ///< 琥珀-蓝偏移 [-1, 1]
    float wb_gm_offset = 0.0f;                       ///< 绿-品红偏移 [-1, 1]
    float ambient_cct_kelvin = 5500.0f;              ///< 红枫/AWB 环境色温 (开录锁死)
    float skin_protect_strength = 0.75f;             ///< beta_protect in [0, 1]
    float hk_density_strength   = 0.25f;             ///< k_density 减色密度强度
    float highlight_knee_t      = 0.82f;             ///< T_knee 软肩起点 (录中锁死)
    float highlight_desat_eta   = 0.65f;             ///< eta_desat 归白脱色强度
};

/**
 * @brief 33x33x33 RGBA16F 紧凑缓冲 (35937 * 4 * 2 = 287,496 Bytes ≈ 281 KB)
 * 内存对齐 64 字节，紧密对齐 OpenGL ES glTexSubImage3D 上传要求
 */
struct alignas(64) BakedLut33 {
    static constexpr uint32_t kDim = 33;
    static constexpr uint32_t kTotalNodes = kDim * kDim * kDim;
    uint16_t rgba16f[kTotalNodes * 4];
};

/**
 * @brief IEEE 754 FP32 转 FP16（纯位运算无依赖实现，偶数舍入 Round-to-Nearest-Even）
 */
inline uint16_t Float32ToFloat16(float value) noexcept {
    uint32_t f32_bits = 0;
    std::memcpy(&f32_bits, &value, sizeof(float));

    const uint32_t sign = (f32_bits >> 16) & 0x8000u;
    const uint32_t exp32 = (f32_bits >> 23) & 0xFFu;
    const uint32_t mant32 = f32_bits & 0x7FFFFFu;

    // 1. 处理 NaN 或 Infinity
    if (exp32 == 255u) {
        if (mant32 != 0u) {
            // NaN: 保留有效载荷且不为 0
            uint16_t mant16 = static_cast<uint16_t>(mant32 >> 13);
            if (mant16 == 0) mant16 = 1;
            return static_cast<uint16_t>(sign | 0x7C00u | mant16);
        }
        // Infinity
        return static_cast<uint16_t>(sign | 0x7C00u);
    }

    // 2. 指数过大 -> 溢出为 Infinity
    if (exp32 > 127u + 15u) {
        return static_cast<uint16_t>(sign | 0x7C00u);
    }

    // 3. 次正规数（Subnormal）或下溢归零
    if (exp32 < 127u - 14u) {
        if (exp32 < 127u - 24u) {
            // 完全下溢归零
            return static_cast<uint16_t>(sign);
        }
        // 规格化 32 位转次正规 16 位，隐式最高位补 1
        const uint32_t full_mant = mant32 | 0x800000u;
        const int32_t shift = static_cast<int32_t>((127u - 14u) - exp32 + 13u);

        uint32_t mant16 = full_mant >> shift;
        const uint32_t remainder = full_mant & ((1u << shift) - 1u);
        const uint32_t half_way = 1u << (shift - 1);
        if (remainder > half_way || (remainder == half_way && (mant16 & 1u))) {
            mant16++;
        }
        return static_cast<uint16_t>(sign | mant16);
    }

    // 4. 正常规格化半精度浮点
    const uint32_t exp16 = exp32 - 127u + 15u;
    uint32_t mant16 = mant32 >> 13;
    const uint32_t remainder = mant32 & 0x1FFFu;
    // 偶数舍入 (Round-to-Nearest-Even)
    if (remainder > 0x1000u || (remainder == 0x1000u && (mant16 & 1u))) {
        mant16++;
        if (mant16 >= 0x400u) { // 尾数溢出进位至指数
            return static_cast<uint16_t>(sign | ((exp16 + 1u) << 10));
        }
    }

    return static_cast<uint16_t>(sign | (exp16 << 10) | mant16);
}

/**
 * @brief IEEE 754 FP16 转 FP32（纯位运算无依赖实现）
 */
inline float Float16ToFloat32(uint16_t h) noexcept {
    const uint32_t sign = (static_cast<uint32_t>(h) & 0x8000u) << 16;
    const uint32_t exp16 = (h >> 10) & 0x1Fu;
    const uint32_t mant16 = h & 0x3FFu;

    uint32_t f32_bits = 0;

    if (exp16 == 0u) {
        if (mant16 == 0u) {
            f32_bits = sign;
        } else {
            // FP16 次正规数转 FP32 规格化数
            uint32_t m = mant16;
            int32_t e = -14;
            while ((m & 0x400u) == 0) {
                m <<= 1;
                e--;
            }
            m &= 0x3FFu; // 去除隐式 1
            const uint32_t exp32 = static_cast<uint32_t>(e + 127);
            const uint32_t mant32 = m << 13;
            f32_bits = sign | (exp32 << 23) | mant32;
        }
    } else if (exp16 == 31u) {
        // Inf / NaN
        const uint32_t exp32 = 0xFFu << 23;
        const uint32_t mant32 = (mant16 != 0u) ? (static_cast<uint32_t>(mant16) << 13 | 1u) : 0u;
        f32_bits = sign | exp32 | mant32;
    } else {
        // 规格化数
        const uint32_t exp32 = (exp16 - 15u + 127u) << 23;
        const uint32_t mant32 = static_cast<uint32_t>(mant16) << 13;
        f32_bits = sign | exp32 | mant32;
    }

    float result = 0.0f;
    std::memcpy(&result, &f32_bits, sizeof(float));
    return result;
}

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_
