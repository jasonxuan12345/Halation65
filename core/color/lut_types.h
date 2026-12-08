#ifndef REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_
#define REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <string>
#include <vector>

namespace lut_engine::color {

/**
 * @brief 16字节对齐的3分量单精度浮点向量
 * 四分量同构算术设计，确保编译器直接生成单条 128-bit SIMD (NEON/SSE) 向量指令
 */
struct alignas(16) Vec3f {
    float r = 0.0f;
    float g = 0.0f;
    float b = 0.0f;
    float _pad = 0.0f;

    constexpr Vec3f() noexcept = default;
    constexpr Vec3f(float r_, float g_, float b_, float pad_ = 0.0f) noexcept
        : r(r_), g(g_), b(b_), _pad(pad_) {}

    constexpr Vec3f operator+(const Vec3f& o) const noexcept {
        return {r + o.r, g + o.g, b + o.b, _pad + o._pad};
    }

    constexpr Vec3f operator-(const Vec3f& o) const noexcept {
        return {r - o.r, g - o.g, b - o.b, _pad - o._pad};
    }

    constexpr Vec3f operator*(float s) const noexcept {
        return {r * s, g * s, b * s, _pad * s};
    }

    constexpr Vec3f operator*(const Vec3f& o) const noexcept {
        return {r * o.r, g * o.g, b * o.b, _pad * o._pad};
    }

    Vec3f& operator+=(const Vec3f& o) noexcept {
        r += o.r;
        g += o.g;
        b += o.b;
        _pad += o._pad;
        return *this;
    }
};

inline constexpr Vec3f operator*(float s, const Vec3f& v) noexcept {
    return v * s;
}

/**
 * @brief 行优先 3x3 单精度浮点矩阵基元
 * 供 Step 3 色域变换、Step 4 CAT16 白平衡、Step 5 外层矩阵预合并共用
 */
struct Mat3f {
    float m[9] = {
        1.0f, 0.0f, 0.0f,
        0.0f, 1.0f, 0.0f,
        0.0f, 0.0f, 1.0f
    };

    constexpr Vec3f Apply(const Vec3f& c) const noexcept {
        return Vec3f(
            m[0] * c.r + m[1] * c.g + m[2] * c.b,
            m[3] * c.r + m[4] * c.g + m[5] * c.b,
            m[6] * c.r + m[7] * c.g + m[8] * c.b);
    }
};

inline constexpr Mat3f MatMul3(const Mat3f& a, const Mat3f& b) noexcept {
    Mat3f out{};
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            out.m[r * 3 + c] = a.m[r * 3 + 0] * b.m[0 * 3 + c]
                             + a.m[r * 3 + 1] * b.m[1 * 3 + c]
                             + a.m[r * 3 + 2] * b.m[2 * 3 + c];
        }
    }
    return out;
}

/**
 * @brief 已知官方品牌 Log 曲线标识（用于官方白皮书精确数学曲线桥接）
 */
enum class KnownLogCurveId : uint8_t {
    kUnknownWild   = 0, ///< 未知野生 Log LUT -> 回退一维 Möbius 有理对齐
    kPanasonicVLog = 1,
    kSonySLog3     = 2,
    kSonySLog2     = 3,
    kFujiFLog2     = 4,
    kFujiFLog      = 5,
    kArriLogC4     = 6,
    kArriLogC3     = 7,
    kAppleLog      = 8,
    kDjiDLog       = 9,
    kNikonNLog     = 10,
};

/**
 * @brief 技术 Base LUT 期望的输入相机原色色域（D65）
 */
enum class CameraGamutId : uint8_t {
    kAutoOrUnknown  = 0, ///< 未指定/未知 -> 按曲线默认或回退 V-Gamut
    kVGamut         = 1, ///< Panasonic V-Gamut (V-Log)
    kSGamut3Cine    = 2, ///< Sony S-Gamut3.Cine (Sony Technical Summary: G=(0.225, 0.800))
    kSGamut3        = 3, ///< Sony S-Gamut3 / S-Gamut (同原色)
    kBt2020         = 4, ///< ITU-R BT.2020 (Apple Log / Nikon N-Log / Fujifilm F-Gamut)
    kFGamutC        = 5, ///< Fujifilm F-Gamut C (F-Log2 C)
    kArriWideGamut3 = 6, ///< ARRI Wide Gamut 3 (LogC3)
    kArriWideGamut4 = 7, ///< ARRI Wide Gamut 4 (LogC4)
    kDGamut         = 8, ///< DJI D-Gamut (D-Log)
};

/**
 * @brief Base LUT 输入色域的判定来源与置信状态
 */
enum class GamutDetectSource : uint8_t {
    kUnknownFallback        = 0, ///< 未知野生 LUT，回退至 V-Gamut
    kExplicitKeyword        = 1, ///< 文件名/TITLE/注释显式命中相机色域词
    kCurveDefaultAssumption = 2, ///< 仅命中 Log 曲线词，按行业主流默认假设（非确定识别）
    kUserOverride           = 3, ///< 调用方通过配方参数显式覆写
};

/**
 * @brief IDT 输入底片模式
 */
enum class IdtBaseplateMode : uint8_t {
    kMaster10BitHlg = 0,   ///< 路径 A: 10-bit BT2020_HLG_LIMIT 归一化输入
    kArctic8Bit709  = 1,   ///< 路径 B: 8-bit BT709_LIMIT 降级/极寒模式归一化输入
    kMaster10BitAppleLog = 2 ///< 路径 S: 10-bit Apple Log / BT.2020
};

/**
 * @brief 可插拔 ODT 输出模式
 */
enum class OdtOutputMode : uint8_t {
    kSdrRec709Filmic = 0,  ///< V1.0 默认: BT.709 制作参考下的 BT.1886 SDR
    kHdrRec2020Hlg   = 1,  ///< V2.0 扩展: 10-bit BT.2020 HLG 直出
    kPureVLog10Bit   = 2,  ///< V2.0 扩展: 仅步骤 1~3 纯净 V-Log 灰片输出
    kSdrSrgbFilmic   = 3   ///< V1.0 兼容档: sRGB SDR
};

inline constexpr bool IsFilmicSdrOutput(OdtOutputMode mode) noexcept {
    return mode == OdtOutputMode::kSdrRec709Filmic || mode == OdtOutputMode::kSdrSrgbFilmic;
}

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
 * 在 M0 探针运行前使用 v5.1 / BT.2408 理论推导默认值
 */
struct ColorCalibrationConfig {
    float gamma_calib              = 1.0f;        ///< M0 待回填: 保中灰锚点幂微调指数 [0.95, 1.05]
    float hlg_diffuse_white_signal = 0.75f;       ///< BT.2408 漫反射白 HLG 信号电平 (0.75 -> kappa≈3.7741)
    float kappa_override           = 0.0f;        ///< >0 时覆写导出 kappa (如旧约定 2.16f)；<=0 时由漫反射白自动导出
    float inv_s_contrast           = 0.22f;       ///< 8-bit 反 S 曲线压平强度 [0, 0.4]
    float path_b_mid_grey_signal   = 0.40900773f; ///< 8-bit 18% 场景中灰对应信号电平 (默认 BT.709 OETF(0.18))
    float soft_knee_tk             = 0.78f;       ///< 8-bit 软膝相对起点 [0.5, 0.95]
    float soft_knee_max_lin        = 2.0f;        ///< 8-bit 虚拟线性高光上限 (默认 2.0f，可配 4.0f)
};

struct BakeLutSampling {
    Vec3f code_radius{};
    bool exact_coordinates = true;
    bool constant = false;
    bool valid = false;
};

/**
 * @brief 解析清洗后的 .cube LUT 数据模型
 */
struct ParsedCubeLut {
    uint32_t dimension = 0;                          ///< N (如 17, 33, 65)
    std::string header_and_name_lower;               ///< 全小写文件名 + TITLE + 注释
    LutRoleType detected_role = LutRoleType::kCreativeLook709;
    float detected_mid_grey_pivot = 0.4233f;         ///< 两级探测得到的 x_pivot (默认对齐 kVlogMidGreyStd)
    KnownLogCurveId detected_curve_id = KnownLogCurveId::kUnknownWild; ///< 识别出的官方 Log 曲线 ID
    CameraGamutId detected_input_gamut = CameraGamutId::kAutoOrUnknown; ///< 识别/推测的输入相机色域
    GamutDetectSource detected_gamut_source = GamutDetectSource::kUnknownFallback; ///< 色域判定来源与置信状态
    Vec3f domain_min{0.0f, 0.0f, 0.0f};
    Vec3f domain_max{1.0f, 1.0f, 1.0f};
    Vec3f domain_inv_span{1.0f, 1.0f, 1.0f};         ///< 预计算 1 / (domain_max - domain_min)，热循环零除法缓存
    bool has_custom_domain = false;                  ///< 标记是否由解析器显式更新过非默认 domain_inv_span
    BakeLutSampling bake_sampling{};                 ///< 缓存烘焙跨缝误差界，消除 Bake() 全表扫描
    std::vector<Vec3f> grid;                         ///< 长度 N^3, Red 最快变化: idx = (ib * N + ig) * N + ir

    /**
     * @brief 解析器在设置完 domain_min / domain_max 后调用，预计算倒数跨度以消灭查表热循环除法
     */
    constexpr void UpdateDomainInvSpan() noexcept {
        const float sr = domain_max.r - domain_min.r;
        const float sg = domain_max.g - domain_min.g;
        const float sb = domain_max.b - domain_min.b;
        domain_inv_span.r = (sr > 1e-6f) ? (1.0f / sr) : 0.0f;
        domain_inv_span.g = (sg > 1e-6f) ? (1.0f / sg) : 0.0f;
        domain_inv_span.b = (sb > 1e-6f) ? (1.0f / sb) : 0.0f;
        has_custom_domain = true;
        bake_sampling.valid = false;
    }

    /// 预计算并缓存 3D LUT 三轴最大边差误差界（供 LutBaker33 零扫描复用）
    inline void UpdateBakeSampling() noexcept;
};

/// 无堆分配独立计算 3D LUT 三轴最大边差误差界
inline BakeLutSampling ComputeBakeLutSampling(const ParsedCubeLut& lut) noexcept {
    constexpr uint32_t kBakeDim = 33u;
    const size_t n = lut.dimension;
    BakeLutSampling out{};
    if (n < 2u || n > kBakeDim || lut.grid.size() < n * n * n) {
        out.valid = true;
        return out;
    }
    const Vec3f first = lut.grid.front();
    const bool is_constant = std::all_of(lut.grid.begin(), lut.grid.end(), [first](const Vec3f& v) {
        return v.r == first.r && v.g == first.g && v.b == first.b;
    });
    if (is_constant) {
        out.exact_coordinates = false;
        out.constant = true;
        out.valid = true;
        return out;
    }

    const size_t stride[3] = {1u, n, n * n};
    float edge[3][3]{};
    float magnitude[3]{};
    for (size_t b = 0, i = 0; b < n; ++b) {
        for (size_t g = 0; g < n; ++g) {
            for (size_t r = 0; r < n; ++r, ++i) {
                const Vec3f& v = lut.grid[i];
                const float value[3] = {v.r, v.g, v.b};
                const size_t index[3] = {r, g, b};
                for (int c = 0; c < 3; ++c) {
                    const float av = std::fabs(value[c]);
                    if (av > magnitude[c]) magnitude[c] = av;
                }
                for (int a = 0; a < 3; ++a) {
                    if (index[a] == 0u) continue;
                    const Vec3f diff = v - lut.grid[i - stride[a]];
                    const float change[3] = {diff.r, diff.g, diff.b};
                    for (int c = 0; c < 3; ++c) {
                        const float ac = std::fabs(change[c]);
                        if (ac > edge[a][c]) edge[a][c] = ac;
                    }
                }
            }
        }
    }
    auto scale = [&lut](float lo, float hi, float inverse) noexcept -> float {
        if (lo == 0.0f && hi == 1.0f) return 1.0f;
        if (lut.has_custom_domain) return inverse > 0.0f ? inverse : 1.0f;
        return (hi - lo > 1e-6f) ? (1.0f / (hi - lo)) : 1.0f;
    };
    const float inv[3] = {
        scale(lut.domain_min.r, lut.domain_max.r, lut.domain_inv_span.r),
        scale(lut.domain_min.g, lut.domain_max.g, lut.domain_inv_span.g),
        scale(lut.domain_min.b, lut.domain_max.b, lut.domain_inv_span.b)};
    float radius[3]{};
    constexpr double eps = std::numeric_limits<float>::epsilon();
    for (int c = 0; c < 3; ++c) {
        double sum = 0.0;
        for (int a = 0; a < 3; ++a) {
            sum += static_cast<double>(edge[a][c]) * (3e-6 * static_cast<double>(inv[a]) + 8.0 * eps);
        }
        if (sum > 0.0) {
            radius[c] = static_cast<float>(
                static_cast<double>(n - 1u) * sum + 16.0 * eps * static_cast<double>(magnitude[c]));
        }
    }
    const float max_r = (std::max)(radius[0], (std::max)(radius[1], radius[2]));
    out.code_radius = Vec3f(radius[0], radius[1], radius[2]);
    out.exact_coordinates = (max_r > 1e-5f);
    out.constant = false;
    out.valid = true;
    return out;
}

inline void ParsedCubeLut::UpdateBakeSampling() noexcept {
    bake_sampling = ComputeBakeLutSampling(*this);
}

/**
 * @brief 双 LUT 7 步静态折叠烘焙配方参数
 */
struct DualLutRecipeParams {
    IdtBaseplateMode idt_mode = IdtBaseplateMode::kMaster10BitHlg;
    OdtOutputMode    odt_mode = OdtOutputMode::kSdrRec709Filmic;
    ColorCalibrationConfig calib{};
    const ParsedCubeLut* base_lut = nullptr;
    float base_opacity = 1.0f;                       ///< alpha_1 in [0, 1]
    CameraGamutId base_input_gamut_override = CameraGamutId::kAutoOrUnknown; ///< 非 kAutoOrUnknown 时强制覆写 Base LUT 输入色域
    const ParsedCubeLut* look_lut = nullptr;
    float look_opacity = 1.0f;                       ///< alpha_2 in [0, 1]
    float wb_ab_offset = 0.0f;                       ///< 琥珀-蓝偏移 [-1, 1]
    float wb_gm_offset = 0.0f;                       ///< 绿-品红偏移 [-1, 1]
    float ambient_cct_kelvin = 5500.0f;              ///< 红枫/AWB 环境色温 (开录锁死)
    float skin_protect_strength = 0.75f;             ///< beta_protect in [0, 1]
    float hk_density_strength   = 0.25f;             ///< k_density 减色密度强度
    float highlight_knee_t      = 0.82f;             ///< T_knee 软肩起点 (录中锁死)
    float highlight_desat_eta   = 0.65f;             ///< eta_desat 归白脱色强度
    // Non-identity SDR reference look only; 1 preserves all legacy/neutral math.
    // Applied in scene-linear Rec.709 before the existing C1 highlight shoulder.
    float sdr_reference_exposure_gain = 1.0f;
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
 * @brief IEEE 754 FP32 转 FP16（支持 ARM 硬件单指令快路径与纯位运算 Round-to-Nearest-Even 软路径）
 */
inline uint16_t Float32ToFloat16(float value) noexcept {
#if defined(__ARM_FP16_FORMAT_IEEE) && (defined(__aarch64__) || defined(__arm__))
    __fp16 h = static_cast<__fp16>(value);
    uint16_t bits = 0;
    std::memcpy(&bits, &h, sizeof(uint16_t));
    return bits;
#else
    uint32_t f32_bits = 0;
    std::memcpy(&f32_bits, &value, sizeof(float));

    const uint32_t sign = (f32_bits >> 16) & 0x8000u;
    const uint32_t exp32 = (f32_bits >> 23) & 0xFFu;
    const uint32_t mant32 = f32_bits & 0x7FFFFFu;

    // 1. 处理 NaN 或 Infinity
    if (exp32 == 255u) {
        if (mant32 != 0u) {
            uint16_t mant16 = static_cast<uint16_t>(mant32 >> 13);
            if (mant16 == 0u) mant16 = 1u;
            return static_cast<uint16_t>(sign | 0x7C00u | mant16);
        }
        return static_cast<uint16_t>(sign | 0x7C00u);
    }

    // 2. 指数过大 -> 溢出为 Infinity
    if (exp32 > 127u + 15u) {
        return static_cast<uint16_t>(sign | 0x7C00u);
    }

    // 3. 次正规数（Subnormal）或下溢归零
    // 注意：exp32 == 102 (127 - 25) 且 mant32 > 0 时大于 2^-25 中点，偶数舍入需进位至 0x0001
    if (exp32 < 127u - 14u) {
        if (exp32 < 127u - 25u) {
            return static_cast<uint16_t>(sign);
        }
        const uint32_t full_mant = mant32 | 0x800000u;
        const uint32_t shift = (127u - 14u) - exp32 + 13u; // 范围 [14, 24]

        uint32_t mant16 = full_mant >> shift;
        const uint32_t remainder = full_mant & ((1u << shift) - 1u);
        const uint32_t half_way = 1u << (shift - 1u);
        if (remainder > half_way || (remainder == half_way && (mant16 & 1u) != 0u)) {
            mant16++;
        }
        return static_cast<uint16_t>(sign | mant16);
    }

    // 4. 正常规格化半精度浮点 (Round-to-Nearest-Even)
    const uint32_t exp16 = exp32 - 127u + 15u;
    uint32_t mant16 = mant32 >> 13;
    const uint32_t remainder = mant32 & 0x1FFFu;
    if (remainder > 0x1000u || (remainder == 0x1000u && (mant16 & 1u) != 0u)) {
        mant16++;
        if (mant16 >= 0x400u) {
            return static_cast<uint16_t>(sign | ((exp16 + 1u) << 10));
        }
    }

    return static_cast<uint16_t>(sign | (exp16 << 10) | mant16);
#endif
}

/**
 * @brief IEEE 754 FP16 转 FP32（支持 ARM 硬件单指令快路径与零循环魔数归一化软路径）
 */
inline float Float16ToFloat32(uint16_t h) noexcept {
#if defined(__ARM_FP16_FORMAT_IEEE) && (defined(__aarch64__) || defined(__arm__))
    __fp16 fp16_val;
    std::memcpy(&fp16_val, &h, sizeof(uint16_t));
    return static_cast<float>(fp16_val);
#else
    constexpr uint32_t kShiftedExp = 0x7C00u << 13;
    uint32_t o = (static_cast<uint32_t>(h) & 0x7FFFu) << 13;
    const uint32_t exp = kShiftedExp & o;
    o += (127u - 15u) << 23;

    if (exp == kShiftedExp) {
        // Inf / NaN
        o += (128u - 16u) << 23;
        if ((o & 0x7FFFFFu) != 0u) {
            o |= 0x400000u; // 确保静默 NaN 载荷非零
        }
    } else if (exp == 0u) {
        // Zero / Subnormal: 利用硬件浮点减法消去 2^-14 魔数完成零循环前导零归一化
        o += 1u << 23;
        constexpr uint32_t kMagicBits = 113u << 23;
        float f_val = 0.0f;
        float f_magic = 0.0f;
        std::memcpy(&f_val, &o, sizeof(float));
        std::memcpy(&f_magic, &kMagicBits, sizeof(float));
        f_val -= f_magic;
        std::memcpy(&o, &f_val, sizeof(float));
    }

    o |= (static_cast<uint32_t>(h) & 0x8000u) << 16;
    float result = 0.0f;
    std::memcpy(&result, &o, sizeof(float));
    return result;
#endif
}

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_LUT_TYPES_H_
