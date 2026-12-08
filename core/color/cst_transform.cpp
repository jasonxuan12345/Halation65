#include "cst_transform.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#if defined(__AVX2__) && (defined(__FMA__) || defined(_MSC_VER))
#include <immintrin.h>
#elif defined(_M_X64) || defined(__SSE2__)
#include <emmintrin.h>
#endif

#include "mobius_align.h"

namespace lut_engine::color {

namespace {

inline constexpr Mat3f kMatIdentity{{
    1.0f, 0.0f, 0.0f,
    0.0f, 1.0f, 0.0f,
    0.0f, 0.0f, 1.0f,
}};

#if defined(_M_X64) || defined(__SSE2__)

#if defined(__AVX2__) && (defined(__FMA__) || defined(_MSC_VER))
inline __m128 RefineInverseCbrt(__m128 x, __m128 r) noexcept {
    const __m128 one = _mm_set1_ps(1.0f);
    const __m128 h = _mm_fnmadd_ps(x, _mm_mul_ps(_mm_mul_ps(r, r), r), one);
    const __m128 correction = _mm_fmadd_ps(h, _mm_set1_ps(2.0f / 9.0f), _mm_set1_ps(1.0f / 3.0f));
    return _mm_mul_ps(r, _mm_fmadd_ps(h, correction, one));
}

inline __m256d RefineInverseCbrt(__m256d x, __m256d r) noexcept {
    const __m256d one = _mm256_set1_pd(1.0);
    const __m256d h = _mm256_fnmadd_pd(x, _mm256_mul_pd(_mm256_mul_pd(r, r), r), one);
    const __m256d correction = _mm256_fmadd_pd(h, _mm256_set1_pd(2.0 / 9.0), _mm256_set1_pd(1.0 / 3.0));
    return _mm256_mul_pd(r, _mm256_fmadd_pd(h, correction, one));
}
#else
inline __m128 RefineInverseCbrt(__m128 x, __m128 r) noexcept {
    const __m128 one = _mm_set1_ps(1.0f);
    const __m128 h = _mm_sub_ps(one, _mm_mul_ps(x, _mm_mul_ps(_mm_mul_ps(r, r), r)));
    const __m128 correction = _mm_add_ps(_mm_set1_ps(1.0f / 3.0f), _mm_mul_ps(h, _mm_set1_ps(2.0f / 9.0f)));
    return _mm_mul_ps(r, _mm_add_ps(one, _mm_mul_ps(h, correction)));
}

inline __m128d RefineInverseCbrt(__m128d x, __m128d r) noexcept {
    const __m128d one = _mm_set1_pd(1.0);
    const __m128d h = _mm_sub_pd(one, _mm_mul_pd(x, _mm_mul_pd(_mm_mul_pd(r, r), r)));
    const __m128d correction = _mm_add_pd(_mm_set1_pd(1.0 / 3.0), _mm_mul_pd(h, _mm_set1_pd(2.0 / 9.0)));
    return _mm_mul_pd(r, _mm_add_pd(one, _mm_mul_pd(h, correction)));
}
#endif

inline __m128 InverseCbrtSeeds(__m128 x) noexcept {
    const __m128i bits = _mm_castps_si128(x);
    const __m128i multiplier = _mm_set1_epi32(-1431655765); // 0xAAAAAAAB
    // SSE2 的 32×32 位乘法只取偶数通道，再移位处理奇数通道。
    const __m128i even = _mm_srli_epi64(_mm_mul_epu32(bits, multiplier), 33);
    const __m128i odd = _mm_srli_epi64(_mm_mul_epu32(_mm_srli_epi64(bits, 32), multiplier), 33);
    const __m128i quotient = _mm_or_si128(even, _mm_slli_epi64(odd, 32));
    return _mm_castsi128_ps(_mm_sub_epi32(_mm_set1_epi32(0x54a1be00), quotient));
}
#else
inline float InverseCbrtSeed(float x) noexcept {
    uint32_t bits = 0u;
    std::memcpy(&bits, &x, sizeof(bits));
    // 用乘法和移位精确计算无符号整数除以 3。
    const uint32_t seed = 0x54a1be00u
        - static_cast<uint32_t>((static_cast<uint64_t>(bits) * 0xAAAAAAABull) >> 33u);
    float r = 0.0f;
    std::memcpy(&r, &seed, sizeof(r));
    return r;
}

template <typename T>
inline T RefineInverseCbrt(T x, T r) noexcept {
    constexpr T kOneThird = T(1) / T(3);
    constexpr T kTwoNinths = T(2) / T(9);
    const T h = T(1) - x * (r * r * r);
    return r * (T(1) + h * (kOneThird + h * kTwoNinths));
}
#endif

// BT.2020 -> Panasonic V-Gamut (D65)
inline constexpr Mat3f kMat2020ToVGamut{{
    0.9298549537f, 0.0123657553f, 0.0577792909f,
    0.0265632000f, 0.8721362441f, 0.1013005559f,
    0.0079599381f, 0.0292031662f, 0.9628368958f,
}};

// BT.2020 -> Rec.709 (D65)
// Each row sums to 1: M * (t,t,t) = (t,t,t). HLG/Apple Log IDTs
// decode each channel with the same scalar function before this matrix, so
// neutral input cannot acquire a green/cyan offset here. Correct hardware WB
// tint at capture; adding an empirical channel bias would break D65 neutrals.
inline constexpr Mat3f kMat2020To709{{
    1.6604910021f, -0.5876411388f, -0.0728498633f,
    -0.1245504745f, 1.1328998971f, -0.0083494226f,
    -0.0181507634f, -0.1005788980f, 1.1187296614f,
}};

// Rec.709 -> Panasonic V-Gamut (D65)
inline constexpr Mat3f kMat709ToVGamut{{
    0.5851961465f, 0.3226416225f, 0.0921622310f,
    0.0785885674f, 0.8196271147f, 0.1017843179f,
    0.0227942379f, 0.1142170237f, 0.8629887384f,
}};

// Panasonic V-Gamut -> Rec.709 (D65, 白皮书官方值)
inline constexpr Mat3f kMatVGamutTo709{{
    1.8065758837f, -0.6956972741f, -0.1108786096f,
    -0.1700903431f, 1.3059552161f, -0.1358648730f,
    -0.0252057840f, -0.1544683294f, 1.1796741134f,
}};

// Panasonic V-Gamut -> BT.2020 (D65)
// 与 kMat2020ToVGamut 严格双精度互逆（逆误差 < 5e-8，行和严格为 1.0f）:
inline constexpr Mat3f kMatVGamutTo2020{{
    1.0763531430f, -0.0131447755f, -0.0632083675f,
    -0.0318618408f,  1.1510526616f, -0.1191908208f,
    -0.0079320161f, -0.0348031434f,  1.0427351595f,
}};

// Rec.709 -> BT.2020 (D65)
inline constexpr Mat3f kMat709To2020{{
    0.6274038959f, 0.3292830384f, 0.0433130657f,
    0.0690972894f, 0.9195403951f, 0.0113623156f,
    0.0163914389f, 0.0880133079f, 0.8955952532f,
}};

// V-Gamut <-> CIE XYZ (D65)
inline constexpr Mat3f kMatVGamutToXyz{{
    0.6796444699f, 0.1522114124f, 0.1186000447f,
    0.2606855501f, 0.7748944633f, -0.0355800134f,
    -0.0093101982f, -0.0046124670f, 1.1029804160f,
}};
inline constexpr Mat3f kMatXyzToVGamut{{
    1.5890117739f, -0.3132044845f, -0.1809648515f,
    -0.5340529104f, 1.3960114334f, 0.1024576710f,
    0.0111794488f, 0.0031941282f, 0.9055353563f,
}};

// Rec.709 <-> CIE XYZ (D65)
inline constexpr Mat3f kMat709ToXyz{{
    0.4123907993f, 0.3575843394f, 0.1804807884f,
    0.2126390059f, 0.7151686788f, 0.0721923154f,
    0.0193308187f, 0.1191947798f, 0.9505321522f,
}};
inline constexpr Mat3f kMatXyzTo709{{
    3.2409699419f, -1.5373831776f, -0.4986107603f,
    -0.9692436363f, 1.8759675015f, 0.0415550574f,
    0.0556300797f, -0.2039769589f, 1.0569715142f,
}};

// BT.2020 <-> CIE XYZ (D65)
inline constexpr Mat3f kMat2020ToXyz{{
    0.6369580483f, 0.1446169036f, 0.1688809752f,
    0.2627002120f, 0.6779980715f, 0.0593017165f,
    0.0000000000f, 0.0280726930f, 1.0609850577f,
}};
inline constexpr Mat3f kMatXyzTo2020{{
    1.7166511880f, -0.3556707838f, -0.2533662814f,
    -0.6666843518f, 1.6164812366f, 0.0157685458f,
    0.0176398574f, -0.0427706133f, 0.9421031212f,
}};

// ---------------------------------------------------------------------------
// 跨品牌相机原色空间转换矩阵（D65 白点，CIE 1931 2° 厂商官方原色双精度推导）
// ---------------------------------------------------------------------------

// Sony S-Gamut3.Cine (Sony Technical Summary: R(0.766,0.275), G(0.225,0.800), B(0.089,-0.087))
inline constexpr Mat3f kMatVGamutToSGamut3Cine{{
    1.1199963494f, -0.1255117662f, 0.0055154168f,
    0.0250613137f,  0.9076410343f, 0.0672976520f,
    0.0237613333f,  0.0143341226f, 0.9619045441f,
}};
inline constexpr Mat3f kMat2020ToSGamut3Cine{{
    1.0381440619f, -0.0954526920f, 0.0573086301f,
    0.0479489221f,  0.7938618493f, 0.1581892286f,
    0.0301320543f,  0.0408857929f, 0.9289821528f,
}};
inline constexpr Mat3f kMat709ToSGamut3Cine{{
    0.6456794776f,  0.2591145470f, 0.0952059754f,
    0.0875299915f,  0.7596995626f, 0.1527704459f,
    0.0369574199f,  0.1292809048f, 0.8337616753f,
}};

// Sony S-Gamut3 / S-Gamut (R(0.730,0.280), G(0.140,0.855), B(0.100,-0.050))
inline constexpr Mat3f kMatVGamutToSGamut3{{
    0.9620114649f,  0.0397488077f, -0.0017602727f,
    0.0000000000f,  0.9708359508f,  0.0291640492f,
    0.0000000000f, -0.0079456937f,  1.0079456937f,
}};
inline constexpr Mat3f kMat2020ToSGamut3{{
    0.8955729701f,  0.0465109687f,  0.0579160611f,
    0.0260206535f,  0.8475529023f,  0.1264264441f,
    0.0078121223f,  0.0225054781f,  0.9696823996f,
}};
inline constexpr Mat3f kMat709ToSGamut3{{
    0.5660490800f,  0.3427630874f,  0.0911878326f,
    0.0769613789f,  0.7990545001f,  0.1239841211f,
    0.0223509133f,  0.1086120512f,  0.8690370356f,
}};

// Fujifilm F-Gamut C (R(0.7347,0.2653), G(0.0263,0.9737), B(0.1173,-0.0224))
inline constexpr Mat3f kMatVGamutToFGamutC{{
    0.8621239169f,  0.1687384714f, -0.0308623883f,
    0.0198717737f,  0.9794364560f,  0.0006917703f,
   -0.0085488563f, -0.0042352823f,  1.0127841386f,
}};
inline constexpr Mat3f kMat2020ToFGamutC{{
    0.8058867660f,  0.1569224706f,  0.0371907634f,
    0.0445003401f,  0.8544679635f,  0.1010316964f,
    0.0000000000f,  0.0257770472f,  0.9742229528f,
}};
inline constexpr Mat3f kMat709ToFGamutC{{
    0.5170690241f,  0.4129346756f,  0.0699963002f,
    0.0886171617f,  0.8092631497f,  0.1021196886f,
    0.0177500401f,  0.1094476209f,  0.8728023391f,
}};

// ARRI Wide Gamut 3 (R(0.6840,0.3130), G(0.2210,0.8480), B(0.0861,-0.1020))
inline constexpr Mat3f kMatVGamutToAwg3{{
    1.0920016475f, -0.1006737819f,  0.0086721344f,
   -0.0726585155f,  0.9837735144f,  0.0888850012f,
   -0.0149454831f,  0.0534258979f,  0.9615195851f,
}};
inline constexpr Mat3f kMat2020ToAwg3{{
    1.0127979533f, -0.0740445751f,  0.0612466218f,
   -0.0407221889f,  0.8596817839f,  0.1810404050f,
   -0.0048243323f,  0.0744892660f,  0.9303350663f,
}};
inline constexpr Mat3f kMat709ToAwg3{{
    0.6313210225f,  0.2708007273f,  0.0978782502f,
    0.0368199337f,  0.7930369660f,  0.1701431002f,
    0.0173697319f,  0.1487891849f,  0.8338410832f,
}};

// ARRI Wide Gamut 4 (R(0.7347,0.2653), G(0.1424,0.8576), B(0.0991,-0.0308))
inline constexpr Mat3f kMatVGamutToAwg4{{
    0.9619745111f,  0.0363119607f,  0.0017135282f,
    0.0198751726f,  0.9795540949f,  0.0005707325f,
   -0.0085488563f, -0.0042352823f,  1.0127841386f,
}};
inline constexpr Mat3f kMat2020ToAwg4{{
    0.8954749660f,  0.0436145589f,  0.0609104751f,
    0.0445056620f,  0.8545670680f,  0.1009272700f,
    0.0000000000f,  0.0257770472f,  0.9742229528f,
}};
inline constexpr Mat3f kMat709ToAwg4{{
    0.5658365405f,  0.3403309987f,  0.0938324608f,
    0.0886256369f,  0.8093468418f,  0.1020275213f,
    0.0177500401f,  0.1094476209f,  0.8728023391f,
}};

// DJI D-Gamut (R(0.7100,0.3100), G(0.2100,0.8800), B(0.0900,-0.0800))
inline constexpr Mat3f kMatVGamutToDGamut{{
    1.0622280939f, -0.0707563063f,  0.0085282125f,
   -0.0485012371f,  0.9850786278f,  0.0634226093f,
    0.0050824797f,  0.0638584360f,  0.9310590843f,
}};
inline constexpr Mat3f kMat2020ToDGamut{{
    0.9859064252f, -0.0483248357f,  0.0624184105f,
   -0.0184274350f,  0.8603751612f,  0.1580522738f,
    0.0138334260f,  0.0829459784f,  0.9032205956f,
}};
inline constexpr Mat3f kMat709ToDGamut{{
    0.6162455446f,  0.2856992755f,  0.0980551799f,
    0.0504788512f,  0.7989925773f,  0.1505285716f,
    0.0292155728f,  0.1603227226f,  0.8104617046f,
}};

inline float SanitizeParam(float val, float lo, float hi, float fallback) noexcept {
    if (!std::isfinite(val)) {
        return fallback;
    }
    if (val < lo) return lo;
    if (val > hi) return hi;
    return val;
}

} // namespace

const Mat3f& GetColorSpaceMatrix(ColorSpaceId from, ColorSpaceId to) noexcept {
    if (from == to) {
        return kMatIdentity;
    }
    switch (from) {
        case ColorSpaceId::kLinearBt2020:
            switch (to) {
                case ColorSpaceId::kLinearVGamut: return kMat2020ToVGamut;
                case ColorSpaceId::kLinearRec709: return kMat2020To709;
                case ColorSpaceId::kCieXyzD65:    return kMat2020ToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kLinearVGamut:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMatVGamutTo2020;
                case ColorSpaceId::kLinearRec709: return kMatVGamutTo709;
                case ColorSpaceId::kCieXyzD65:    return kMatVGamutToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kLinearRec709:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMat709To2020;
                case ColorSpaceId::kLinearVGamut: return kMat709ToVGamut;
                case ColorSpaceId::kCieXyzD65:    return kMat709ToXyz;
                default: break;
            }
            break;
        case ColorSpaceId::kCieXyzD65:
            switch (to) {
                case ColorSpaceId::kLinearBt2020: return kMatXyzTo2020;
                case ColorSpaceId::kLinearVGamut: return kMatXyzToVGamut;
                case ColorSpaceId::kLinearRec709: return kMatXyzTo709;
                default: break;
            }
            break;
    }
    return kMatIdentity;
}

const Mat3f& GetWorkingToCameraGamutMatrix(
    ColorSpaceId working_space, CameraGamutId target_gamut) noexcept {
    switch (target_gamut) {
        case CameraGamutId::kAutoOrUnknown:
        case CameraGamutId::kVGamut:
            return GetColorSpaceMatrix(working_space, ColorSpaceId::kLinearVGamut);
        case CameraGamutId::kBt2020:
            return GetColorSpaceMatrix(working_space, ColorSpaceId::kLinearBt2020);
        case CameraGamutId::kSGamut3Cine:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToSGamut3Cine;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToSGamut3Cine;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToSGamut3Cine;
            break;
        case CameraGamutId::kSGamut3:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToSGamut3;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToSGamut3;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToSGamut3;
            break;
        case CameraGamutId::kFGamutC:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToFGamutC;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToFGamutC;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToFGamutC;
            break;
        case CameraGamutId::kArriWideGamut3:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToAwg3;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToAwg3;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToAwg3;
            break;
        case CameraGamutId::kArriWideGamut4:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToAwg4;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToAwg4;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToAwg4;
            break;
        case CameraGamutId::kDGamut:
            if (working_space == ColorSpaceId::kLinearVGamut) return kMatVGamutToDGamut;
            if (working_space == ColorSpaceId::kLinearBt2020) return kMat2020ToDGamut;
            if (working_space == ColorSpaceId::kLinearRec709) return kMat709ToDGamut;
            break;
        default:
            break;
    }
    return kMatIdentity;
}

Vec3f TransformGamutBt2020ToVGamut(const Vec3f& c) noexcept {
    return kMat2020ToVGamut.Apply(c);
}

Vec3f TransformGamutBt2020ToRec709(const Vec3f& c) noexcept {
    return kMat2020To709.Apply(c);
}

Vec3f TransformGamutRec709ToVGamut(const Vec3f& c) noexcept {
    return kMat709ToVGamut.Apply(c);
}

Vec3f TransformGamutVGamutToRec709(const Vec3f& c) noexcept {
    return kMatVGamutTo709.Apply(c);
}

Vec3f TransformGamutRec709ToBt2020(const Vec3f& c) noexcept {
    return kMat709To2020.Apply(c);
}

float HlgInverseOetf(float e_prime) noexcept {
    if (!(e_prime > 0.0f)) {
        return 0.0f;
    }
    if (e_prime <= 0.5f) {
        return (e_prime * e_prime) / 3.0f;
    }
    const float e = (std::min)(e_prime, 1.0f);
    return (std::exp((e - kHlgC) / kHlgA) + kHlgB) / 12.0f;
}

float HlgOetf(float e_linear) noexcept {
    if (!(e_linear > 0.0f)) {
        return 0.0f;
    }
    const float e = (std::min)(e_linear, 1.0f);
    constexpr float kOneTwelfth = 1.0f / 12.0f;
    if (e <= kOneTwelfth) {
        return std::sqrt(3.0f * e);
    }
    const float inner = 12.0f * e - kHlgB;
    return (inner > 0.0f) ? (kHlgA * std::log(inner) + kHlgC) : 0.0f;
}

float AppleLogToLinear(float code) noexcept {
    constexpr double black = -0.05641088;
    constexpr double toe_scale = 47.28711236;
    constexpr double toe = toe_scale * (0.01 - black) * (0.01 - black);
    const double signal = code;
    if (signal <= 0.0) return static_cast<float>(black);
    if (signal < toe) return static_cast<float>(black + std::sqrt(signal / toe_scale));
    return static_cast<float>(std::exp2((signal - 0.69336945) / 0.08550479) - 0.00964052);
}

float Bt1886ToLinear(float code) noexcept {
    return code > 0.0f ? std::pow((std::min)(code, 1.0f), kDisplayGamma) : 0.0f;
}

float LinearToBt1886(float linear) noexcept {
    return linear > 0.0f ? std::pow((std::min)(linear, 1.0f), 1.0f / kDisplayGamma) : 0.0f;
}

float LinearToSrgb(float linear) noexcept {
    if (!(linear > 0.0f)) return 0.0f;
    if (linear <= kSrgbLinearCut) return 12.92f * linear;
    return 1.055f * LinearToBt1886(linear) - 0.055f;
}

float Rec709Oetf(float linear) noexcept {
    if (!(linear > 0.0f)) {
        return 0.0f;
    }
    if (linear < k709LinearCut) {
        return 4.5f * linear;
    }
    return k709Alpha * std::pow(linear, k709Gamma) - k709Beta;
}

float Rec709InverseOetf(float code) noexcept {
    if (!(code > 0.0f)) {
        return 0.0f;
    }
    constexpr float kLinearCodeCut = 4.5f * k709LinearCut; // 0.081
    if (code <= kLinearCodeCut) {
        return code / 4.5f;
    }
    const float base = (code + k709Beta) / k709Alpha;
    return std::pow(base, 1.0f / k709Gamma);
}

float LinearToVLog(float linear) noexcept {
    if (!(linear > kVlogXCut)) {
        return 5.6f * (linear > 0.0f ? linear : 0.0f) + 0.125f;
    }
    return kVlogD + kVlogC * std::log10(linear + kVlogB);
}

float VLogToLinear(float vlog) noexcept {
    if (vlog < kVlogYCut) {
        const float val = (vlog - 0.125f) / 5.6f;
        return val > 0.0f ? val : 0.0f;
    }
    const float exponent = (vlog - kVlogD) / kVlogC;
    const float lin = std::pow(10.0f, exponent) - kVlogB;
    return lin > 0.0f ? lin : 0.0f;
}

float ResolvePathAKappa(const ColorCalibrationConfig& calib) noexcept {
    if (std::isfinite(calib.kappa_override) && calib.kappa_override > 0.05f) {
        return calib.kappa_override < 20.0f ? calib.kappa_override : 20.0f;
    }
    const float w_sig = SanitizeParam(calib.hlg_diffuse_white_signal, 0.50f, 1.0f, 0.75f);
    const float e_white = HlgInverseOetf(w_sig);
    return (e_white > 1e-6f) ? (1.0f / e_white) : 3.7741181f;
}

float EvalIdtPathACurve1D(float e_prime, const ColorCalibrationConfig& calib) noexcept {
    const float e = HlgInverseOetf(e_prime);
    if (e <= 0.0f) {
        return 0.0f;
    }
    const float kappa = ResolvePathAKappa(calib);
    const float gamma = SanitizeParam(calib.gamma_calib, 0.80f, 1.25f, 1.0f);
    const float linear_scaled = kappa * e;
    if (gamma == 1.0f) {
        return linear_scaled;
    }
    return static_cast<float>(0.18 * std::pow(static_cast<double>(linear_scaled) / 0.18,
                                              static_cast<double>(gamma)));
}

Vec3f ApplyIdtPathA_10BitHlg(
    const Vec3f& e_prime, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    const Vec3f lin_bt2020(
        EvalIdtPathACurve1D(e_prime.r, calib),
        EvalIdtPathACurve1D(e_prime.g, calib),
        EvalIdtPathACurve1D(e_prime.b, calib));

    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutBt2020ToVGamut(lin_bt2020);
    }
    return TransformGamutBt2020ToRec709(lin_bt2020);
}

PathBKneeContext PreparePathBKneeContext(const ColorCalibrationConfig& calib) noexcept {
    PathBKneeContext ctx{};
    constexpr double kSceneMidGrey = 0.18;
    ctx.beta_s = SanitizeParam(calib.inv_s_contrast, 0.0f, 0.40f, 0.22f);
    ctx.flatten_exp = 1.0f - ctx.beta_s;

    const float mid_sig = SanitizeParam(calib.path_b_mid_grey_signal, 0.20f, 0.70f, 0.40900773f);
    const double m_disp = std::pow(static_cast<double>(mid_sig), 2.4);
    ctx.m_disp_inv = static_cast<float>(1.0 / m_disp);

    const double y_max = kSceneMidGrey * std::pow(1.0 / m_disp, static_cast<double>(ctx.flatten_exp));
    ctx.y_max_flat = static_cast<float>(y_max);

    const float tk = SanitizeParam(calib.soft_knee_tk, 0.40f, 0.96f, 0.78f);
    const double tk_ratio = (static_cast<double>(tk) - kSceneMidGrey) / (1.0 - kSceneMidGrey);
    const double tk_eff = kSceneMidGrey + (y_max - kSceneMidGrey) * tk_ratio;
    ctx.tk_eff = static_cast<float>(tk_eff);

    const float req_max = SanitizeParam(calib.soft_knee_max_lin, 1.0f, 8.0f, 2.0f);
    const double eff_max = static_cast<double>(req_max) > y_max ? static_cast<double>(req_max) : y_max;
    ctx.max_lin = static_cast<float>(eff_max);

    if (y_max > tk_eff + 1e-6 && eff_max > tk_eff + 1e-6) {
        ctx.inv_log_span = static_cast<float>(1.0 / std::log(y_max / tk_eff));
        ctx.log_ext_ratio = static_cast<float>(std::log(eff_max / tk_eff));
        ctx.inv_luma_span = static_cast<float>(1.0 / (y_max - tk_eff));
        ctx.knee_active = true;

        // 预计算 257 节点一维软膝查找表（常驻 L1 Cache）
        for (uint32_t i = 0u; i < PathBKneeContext::kKneeLutSize; ++i) {
            const double u = static_cast<double>(i) / static_cast<double>(PathBKneeContext::kKneeLutSize);
            const double luma_i = tk_eff + (y_max - tk_eff) * u;
            double v = std::log(luma_i / tk_eff) * static_cast<double>(ctx.inv_log_span);
            if (v > 1.0) v = 1.0;
            if (v < 0.0) v = 0.0;
            const double w_val = (v * v * v) * (10.0 - 15.0 * v + 6.0 * v * v);
            const double log_curve = tk_eff * std::exp(v * static_cast<double>(ctx.log_ext_ratio));
            const double scene_luma = (1.0 - w_val) * luma_i + w_val * log_curve;

            ctx.knee_scene_lut[i] = static_cast<float>(scene_luma);
            ctx.knee_w_lut[i] = static_cast<float>(w_val);
        }
        ctx.knee_scene_lut[PathBKneeContext::kKneeLutSize] = ctx.max_lin;
        ctx.knee_w_lut[PathBKneeContext::kKneeLutSize] = 1.0f;
    } else {
        ctx.knee_active = false;
        ctx.inv_luma_span = 0.0f;
    }
    return ctx;
}

float EvalIdtPathBFlatten1D(float c_709_norm, const PathBKneeContext& ctx) noexcept {
    if (!(c_709_norm > 0.0f)) {
        return 0.0f;
    }
    const float c = c_709_norm < 1.0f ? c_709_norm : 1.0f;
    const double disp = std::pow(static_cast<double>(c), 2.4);
    return static_cast<float>(
        0.18 * std::pow(disp * static_cast<double>(ctx.m_disp_inv),
                        static_cast<double>(ctx.flatten_exp)));
}

Vec3f ApplyIdtPathBHighlightKnee(const Vec3f& flat, const PathBKneeContext& ctx) noexcept {
    const float r = (flat.r > 0.0f) ? flat.r : 0.0f;
    const float g = (flat.g > 0.0f) ? flat.g : 0.0f;
    const float b = (flat.b > 0.0f) ? flat.b : 0.0f;
    if (!ctx.knee_active) {
        return Vec3f(r, g, b);
    }
    const float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
    if (luma <= ctx.tk_eff) {
        return Vec3f(r, g, b);
    }

    constexpr uint32_t kLastKneeNode = PathBKneeContext::kKneeLutSize;
    const float u = (luma - ctx.tk_eff) * ctx.inv_luma_span;
    const float pos = (u < 1.0f ? u : 1.0f) * static_cast<float>(kLastKneeNode);
    const uint32_t node = static_cast<uint32_t>(pos);
    const uint32_t idx = node < kLastKneeNode ? node : kLastKneeNode - 1u;
    const float frac = pos - static_cast<float>(idx);
    const float scene_luma = ctx.knee_scene_lut[idx]
        + frac * (ctx.knee_scene_lut[idx + 1u] - ctx.knee_scene_lut[idx]);
    const float w = ctx.knee_w_lut[idx]
        + frac * (ctx.knee_w_lut[idx + 1u] - ctx.knee_w_lut[idx]);

    const float dr = r - luma;
    const float dg = g - luma;
    const float db = b - luma;
    const float chroma = std::sqrt(dr * dr + dg * dg + db * db);
    const float safe_luma = (luma > 1e-6f) ? luma : 1e-6f;
    const float target_neutral_w = safe_luma / (safe_luma + 2.0f * chroma);
    const float eff_neutral_w = 1.0f - w * (1.0f - target_neutral_w * (1.0f - 0.35f * w));

    const float scale = (scene_luma / safe_luma) * eff_neutral_w;
    return Vec3f(
        scene_luma + dr * scale,
        scene_luma + dg * scale,
        scene_luma + db * scale);
}

Vec3f ApplyIdtPathB_8BitFallback(
    const Vec3f& c_709_norm, const ColorCalibrationConfig& calib, IdtTargetGamut target) noexcept {
    const PathBKneeContext ctx = PreparePathBKneeContext(calib);
    const Vec3f flat_rgb(
        EvalIdtPathBFlatten1D(c_709_norm.r, ctx),
        EvalIdtPathBFlatten1D(c_709_norm.g, ctx),
        EvalIdtPathBFlatten1D(c_709_norm.b, ctx));

    const Vec3f lin_709 = ApplyIdtPathBHighlightKnee(flat_rgb, ctx);
    if (target == IdtTargetGamut::kLinearVGamut) {
        return TransformGamutRec709ToVGamut(lin_709);
    }
    return lin_709;
}

// Every logarithm argument in the camera curve's log segment is finite and positive.
// The mantissa is reduced to [sqrt(0.5), sqrt(2)] before the odd polynomial.
static float FastBakeLog2(float value) noexcept {
    uint32_t bits;
    std::memcpy(&bits, &value, sizeof(bits));
    const uint32_t mantissa_bits = bits & 0x007fffffu;
    const bool upper = mantissa_bits >= 0x003504f3u;
    const int exponent = static_cast<int>(bits >> 23) - 127 + static_cast<int>(upper);
    bits = mantissa_bits | (upper ? 0x3f000000u : 0x3f800000u);
    float mantissa;
    std::memcpy(&mantissa, &bits, sizeof(mantissa));
    const float z = (mantissa - 1.0f) / (mantissa + 1.0f);
    const float z2 = z * z;
    const float series = z * (1.0f + z2 * (1.0f / 3.0f + z2 * (1.0f / 5.0f + z2 / 7.0f)));
    return static_cast<float>(exponent) + 2.8853900818f * series;
}

template<bool Baked>
static float EncodeCameraLog(float scene_linear, KnownLogCurveId curve_id) noexcept {
    if (!std::isfinite(scene_linear)) {
        return 0.0f;
    }
    const double x = static_cast<double>(scene_linear);
    auto clamp01 = [](double v) noexcept -> float {
        if (!(v > 0.0)) return 0.0f;
        return (v < 1.0) ? static_cast<float>(v) : 1.0f;
    };
    const auto log2 = [](double v) noexcept -> double {
        if constexpr (Baked) {
            return FastBakeLog2(static_cast<float>(v));
        } else {
            return std::log2(v);
        }
    };
    const auto log10 = [&](double v) noexcept -> double {
        if constexpr (Baked) {
            return log2(v) * 0.3010299956639812;
        } else {
            return std::log10(v);
        }
    };

    switch (curve_id) {
        case KnownLogCurveId::kPanasonicVLog:
            if (x < static_cast<double>(kVlogXCut)) {
                return clamp01(5.6 * x + 0.125);
            }
            return clamp01(static_cast<double>(kVlogD)
                + static_cast<double>(kVlogC) * log10(x + static_cast<double>(kVlogB)));
        case KnownLogCurveId::kSonySLog3:
            if (x >= 0.01125) {
                return clamp01((420.0 + log10((x + 0.01) / 0.19) * 261.5) / 1023.0);
            }
            return clamp01((x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0);
        case KnownLogCurveId::kSonySLog2: {
            // Sony's S-Log2 uses scene-linear IRE (reflection / 0.9) on both sides of black.
            const double ire = x <= 0.0
                ? 3.53881278538813 * (x / 0.9) + 0.030001222851889303
                : 0.432699 * log10(x * 155.0 / (0.9 * 219.0) + 0.037584) + 0.646596;
            return clamp01((64.0 + 876.0 * ire) / 1023.0);
        }
        case KnownLogCurveId::kFujiFLog2:
            if (x >= 0.000889) {
                return clamp01(0.245281 * log10(5.555556 * x + 0.064829) + 0.384316);
            }
            return clamp01(8.799461 * x + 0.092864);
        case KnownLogCurveId::kFujiFLog:
            if (x >= 0.00089) {
                return clamp01(0.344676 * log10(0.555556 * x + 0.009468) + 0.790453);
            }
            return clamp01(8.735631 * x + 0.092864);
        case KnownLogCurveId::kArriLogC4: {
            constexpr double kA = (262144.0 - 16.0) / 117.45; // 2231.8263090677
            constexpr double kB = (1023.0 - 95.0) / 1023.0;
            constexpr double kC = 95.0 / 1023.0;
            // 官方定义在 x < t (~-0.018057) 时转为负斜率线性段；[0, 1] 规范化输出钳制为 0.0f
            constexpr double kT = -0.01805699611991131;
            if (x < kT) {
                return 0.0f;
            }
            return clamp01(((log2(kA * x + 64.0) - 6.0) / 14.0) * kB + kC);
        }
        case KnownLogCurveId::kArriLogC3:
            if (x > 0.010591) {
                return clamp01(0.247190 * log10(5.555556 * x + 0.052272) + 0.385537);
            }
            return clamp01(5.367655 * x + 0.092809);
        case KnownLogCurveId::kAppleLog:
            if (x >= 0.01) {
                return clamp01(0.08550479 * log2(x + 0.00964052) + 0.69336945);
            }
            if (x >= -0.05641088) {
                const double t = x + 0.05641088;
                return clamp01(47.28711236 * t * t);
            }
            return 0.0f;
        case KnownLogCurveId::kDjiDLog:
            if (x > 0.0078) {
                return clamp01(0.256663 * log10(0.9892 * x + 0.0108) + 0.584555);
            }
            return clamp01(6.025 * x + 0.0929);
        case KnownLogCurveId::kNikonNLog:
            if (x < -0.0075) {
                return 0.0f;
            }
            if (x < 0.328) {
                return clamp01((650.0 * std::cbrt(x + 0.0075)) / 1023.0);
            }
            if constexpr (Baked) {
                return clamp01((150.0 * 0.6931471805599453 * log2(x) + 619.0) / 1023.0);
            } else {
                return clamp01((150.0 * std::log(x) + 619.0) / 1023.0);
            }
        case KnownLogCurveId::kUnknownWild:
        default:
            return LinearToVLog(x > 0.0 ? scene_linear : 0.0f);
    }
}

float EncodeKnownLogCurve(float scene_linear, KnownLogCurveId curve_id) noexcept {
    return EncodeCameraLog<false>(scene_linear, curve_id);
}

float EncodeKnownLogCurveForBake(float scene_linear, KnownLogCurveId curve_id) noexcept {
    return EncodeCameraLog<true>(scene_linear, curve_id);
}

float BridgeVLogToTargetLog(
    float x_vlog, KnownLogCurveId curve_id, float fallback_pivot) noexcept {
    if (curve_id != KnownLogCurveId::kUnknownWild) {
        if (curve_id == KnownLogCurveId::kPanasonicVLog) {
            return (std::isfinite(x_vlog) && x_vlog > 0.0f) ? (x_vlog < 1.0f ? x_vlog : 1.0f) : 0.0f;
        }
        const float lin = VLogToLinear(x_vlog);
        const float out = EncodeKnownLogCurve(lin, curve_id);
        return out < 0.0f ? 0.0f : (out > 1.0f ? 1.0f : out);
    }
    return MapVLogToTargetLogPivot(x_vlog, fallback_pivot);
}

Vec3f Linear709ToOklab(const Vec3f& lin709) noexcept {
    double r = static_cast<double>(lin709.r);
    double g = static_cast<double>(lin709.g);
    double b = static_cast<double>(lin709.b);
    if (!std::isfinite(lin709.r + lin709.g + lin709.b)) {
        r = std::isfinite(lin709.r) ? r : 0.0;
        g = std::isfinite(lin709.g) ? g : 0.0;
        b = std::isfinite(lin709.b) ? b : 0.0;
    }

#if defined(__AVX2__) && (defined(__FMA__) || defined(_MSC_VER))
    // AVX2 构建将三路双精度计算装入一个向量。
    const __m256d lms = _mm256_fmadd_pd(
        _mm256_set1_pd(b), _mm256_set_pd(0.0, 0.6299787005, 0.1073969566, 0.0514459929),
        _mm256_fmadd_pd(
            _mm256_set1_pd(g), _mm256_set_pd(0.0, 0.2817188376, 0.6806995451, 0.5363325363),
            _mm256_mul_pd(_mm256_set1_pd(r), _mm256_set_pd(0.0, 0.0883024619, 0.2119034982, 0.4122214708))));
    const __m256d abs_lms = _mm256_andnot_pd(_mm256_set1_pd(-0.0), lms);
    const __m128 seed_input = _mm_max_ps(_mm256_cvtpd_ps(abs_lms), _mm_set1_ps(1e-36f));
    const __m128 first = RefineInverseCbrt(seed_input, InverseCbrtSeeds(seed_input));
    const __m256d inverse = RefineInverseCbrt(abs_lms, _mm256_cvtps_pd(first));
    const __m256d roots = _mm256_mul_pd(_mm256_mul_pd(lms, inverse), inverse);
    const __m256d lp = _mm256_permute4x64_pd(roots, _MM_SHUFFLE(0, 0, 0, 0));
    const __m256d mp = _mm256_permute4x64_pd(roots, _MM_SHUFFLE(1, 1, 1, 1));
    const __m256d sp = _mm256_permute4x64_pd(roots, _MM_SHUFFLE(2, 2, 2, 2));
    const __m128 lab = _mm256_cvtpd_ps(_mm256_fmadd_pd(
        sp, _mm256_set_pd(0.0, -0.8086757660, 0.4505937099, -0.0040720468),
        _mm256_fmadd_pd(mp, _mm256_set_pd(0.0, 0.7827717662, -2.4285922050, 0.7936177850),
                      _mm256_mul_pd(lp, _mm256_set_pd(0.0, 0.0259040371, 1.9779984951, 0.2104542553)))));
    return Vec3f(_mm_cvtss_f32(lab), _mm_cvtss_f32(_mm_shuffle_ps(lab, lab, 1)),
                 _mm_cvtss_f32(_mm_shuffle_ps(lab, lab, 2)));
#elif defined(_M_X64) || defined(__SSE2__)
    const __m128d vr = _mm_set1_pd(r);
    const __m128d vg = _mm_set1_pd(g);
    const __m128d vb = _mm_set1_pd(b);
    const __m128d lm = _mm_add_pd(
        _mm_add_pd(_mm_mul_pd(vr, _mm_set_pd(0.2119034982, 0.4122214708)),
                   _mm_mul_pd(vg, _mm_set_pd(0.6806995451, 0.5363325363))),
        _mm_mul_pd(vb, _mm_set_pd(0.1073969566, 0.0514459929)));
    const __m128d s = _mm_set_sd(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);

    const __m128d abs_mask = _mm_castsi128_pd(_mm_set_epi32(0x7fffffff, -1, 0x7fffffff, -1));
    const __m128d abs_lm = _mm_and_pd(lm, abs_mask);
    const __m128d abs_s = _mm_and_pd(s, abs_mask);
    const __m128 magnitudes = _mm_movelh_ps(_mm_cvtpd_ps(abs_lm), _mm_cvtpd_ps(abs_s));
    const __m128 seed_input = _mm_max_ps(magnitudes, _mm_set1_ps(1e-36f));
    const __m128 first = RefineInverseCbrt(seed_input, InverseCbrtSeeds(seed_input));
    const __m128d root_lm = RefineInverseCbrt(abs_lm, _mm_cvtps_pd(first));
    const __m128d root_s = RefineInverseCbrt(abs_s, _mm_cvtps_pd(_mm_movehl_ps(first, first)));
    const __m128d lp_mp = _mm_mul_pd(_mm_mul_pd(lm, root_lm), root_lm);
    const double sp = _mm_cvtsd_f64(_mm_mul_sd(_mm_mul_sd(s, root_s), root_s));
    const __m128d lp = _mm_unpacklo_pd(lp_mp, lp_mp);
    const __m128d mp = _mm_unpackhi_pd(lp_mp, lp_mp);
    const __m128 la = _mm_cvtpd_ps(_mm_add_pd(
        _mm_add_pd(_mm_mul_pd(lp, _mm_set_pd(1.9779984951, 0.2104542553)),
                   _mm_mul_pd(mp, _mm_set_pd(-2.4285922050, 0.7936177850))),
        _mm_mul_pd(_mm_set1_pd(sp), _mm_set_pd(0.4505937099, -0.0040720468))));
    const double out_b = 0.0259040371 * _mm_cvtsd_f64(lp) + 0.7827717662 * _mm_cvtsd_f64(mp) - 0.8086757660 * sp;
    return Vec3f(_mm_cvtss_f32(la), _mm_cvtss_f32(_mm_shuffle_ps(la, la, 1)), static_cast<float>(out_b));
#else
    const double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

    const double al = std::fabs(l);
    const double am = std::fabs(m);
    const double as = std::fabs(s);
    const float al_f = al > 1e-36 ? static_cast<float>(al) : 1e-36f;
    const float am_f = am > 1e-36 ? static_cast<float>(am) : 1e-36f;
    const float as_f = as > 1e-36 ? static_cast<float>(as) : 1e-36f;

    // 三通道交错执行两轮三阶 Householder 迭代，先 float 再 double。
    const float rl_seed = InverseCbrtSeed(al_f);
    const float rm_seed = InverseCbrtSeed(am_f);
    const float rs_seed = InverseCbrtSeed(as_f);
    const float rl_f = RefineInverseCbrt(al_f, rl_seed);
    const float rm_f = RefineInverseCbrt(am_f, rm_seed);
    const float rs_f = RefineInverseCbrt(as_f, rs_seed);
    const double rl = RefineInverseCbrt(al, static_cast<double>(rl_f));
    const double rm = RefineInverseCbrt(am, static_cast<double>(rm_f));
    const double rs = RefineInverseCbrt(as, static_cast<double>(rs_f));

    // x * |x|^(-2/3) 保留符号，零输入自然返回零。
    const double lp = l * rl * rl;
    const double mp = m * rm * rm;
    const double sp = s * rs * rs;
    return Vec3f(
        static_cast<float>(0.2104542553 * lp + 0.7936177850 * mp - 0.0040720468 * sp),
        static_cast<float>(1.9779984951 * lp - 2.4285922050 * mp + 0.4505937099 * sp),
        static_cast<float>(0.0259040371 * lp + 0.7827717662 * mp - 0.8086757660 * sp));
#endif
}

Vec3f OklabToLinear709(const Vec3f& lab) noexcept {
    double l_val = static_cast<double>(lab.r);
    double a_val = static_cast<double>(lab.g);
    double b_val = static_cast<double>(lab.b);
    if (!std::isfinite(lab.r + lab.g + lab.b)) {
        l_val = std::isfinite(lab.r) ? l_val : 0.0;
        a_val = std::isfinite(lab.g) ? a_val : 0.0;
        b_val = std::isfinite(lab.b) ? b_val : 0.0;
    }

    const double lp = l_val + 0.39633779217376786 * a_val + 0.21580375806075880 * b_val;
    const double mp = l_val - 0.10556134232365635 * a_val - 0.06385417477170591 * b_val;
    const double sp = l_val - 0.08948418209496575 * a_val - 1.29148553786409170 * b_val;

    const double l = lp * lp * lp;
    const double m = mp * mp * mp;
    const double s = sp * sp * sp;

    return Vec3f(
        static_cast<float>( 4.0767416613479940 * l - 3.3077115904081930 * m + 0.2309699287294280 * s),
        static_cast<float>(-1.2684380040921763 * l + 2.6097574006633715 * m - 0.3413193963102197 * s),
        static_cast<float>(-0.0041960865418372 * l - 0.7034186144594493 * m + 1.7076147009309444 * s));
}

} // namespace lut_engine::color
