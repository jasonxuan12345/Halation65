#ifndef REALTIME_LUT_CAMERA_COLOR_CUBE_PARSER_H_
#define REALTIME_LUT_CAMERA_COLOR_CUBE_PARSER_H_

#include <string>

#include "lut_types.h"
#include "mobius_align.h"

namespace lut_engine::color {

/**
 * @brief .cube 解析错误码（全程零异常抛出，残损文件零崩溃防御）
 */
enum class CubeParseStatus : int32_t {
    kOk = 0,
    kErrEmptyInput = 1,        ///< 空缓冲 / 空白文件
    kErrFileIo = 2,            ///< 文件打开或读取失败
    kErrTooLarge = 3,          ///< 文件超出安全读取上限 (256 MB)
    kErrMissingSize = 4,       ///< 缺失 LUT_3D_SIZE / LUT_1D_SIZE 或数据先于尺寸声明
    kErrSizeOutOfRange = 5,    ///< 3D 尺寸越界 (合法 [2, 129]) 或 1D 尺寸越界 (合法 [2, 65536])
    kErrBadToken = 6,          ///< 数据行存在无法解析的乱码 / 非法 token
    kErrNotFinite = 7,         ///< 数据行包含 NaN / Inf
    kErrTruncated = 8,         ///< 数据行数不足 N^3 / 3M
    kErrUnsupportedShaper = 9, ///< 检测到 LUT_1D_INPUT_SIZE shaper 段（暂不支持）
};

/// 错误码 -> 可读字符串（日志/测试输出用）
const char* CubeParseStatusToString(CubeParseStatus status) noexcept;

/**
 * @brief 5 锚点色彩特征量（亮度统一按 Rec.709 系数 Y = 0.2126R + 0.7152G + 0.0722B）
 */
struct LutAnchorFeatures {
    float y_black_origin = 0.0f;   ///< 锚 1: Y0 = Y(LUT(0,0,0)) 黑位原点亮度
    float y_vlog_pivot = 0.0f;     ///< 锚 2a: Y(LUT(0.4233)) V-Log 中灰输出
    float y_709_pivot = 0.0f;      ///< 锚 2b: Y(LUT(0.409)) Rec.709 中灰输出
    float gain_mid = 0.0f;         ///< 锚 3: 中间调对比度增益斜率 G_mid
    float gain_highlight = 0.0f;   ///< 锚 4: 高光肩部滚降压缩比 G_hi
    float chroma_expansion = 0.0f; ///< 锚 5: 50% 饱和度色度扩张率 R_chroma (R/G/B 方向均值)
};

/**
 * @brief 经四面体插值采样 5 组色彩特征锚点
 */
LutAnchorFeatures MeasureLutAnchors(const ParsedCubeLut& lut) noexcept;

/**
 * @brief 5 锚点联合判决
 *
 * Technical(Base Log)：官方关键词命中且不含 "709 to " 逆向标识，
 *   或同时满足 G_mid > 1.45、G_hi < 0.65 且 R_chroma > 1.25；
 * 其余（含 Y0 > 0.03 但 G_mid ≈ 1、R_chroma ≈ 1 的胶片抬黑褪色 LUT）
 * 一律判定 Creative(Look 709)。
 */
LutRoleType ClassifyLutRole5Anchor(
    const LutAnchorFeatures& features, const std::string& header_and_name_lower) noexcept;

/**
 * @brief 从内存缓冲解析 .cube 并完成特征化（分类 + 中灰拐点回填）
 *
 * 兼容 Windows \r\n、头部乱序关键字、1D/3D 标识、非标准 DOMAIN_MIN/MAX
 * （支持单值与三值两种写法）；入口执行通用编码归一化（UTF-8 BOM / UTF-16
 * 双端 BOM 与无 BOM 启发式 / 前导控制噪声剥离）；1D LUT 按 Adobe 官方布局
 * 解析（M 行，每行 = 三曲线第 i 采样点的 RGB 输出）并自动升维 33^3。
 * 成功路径保证调用 out_lut.UpdateDomainInvSpan()（ISSUE-M1-05 契约）并回填
 * detected_role / detected_mid_grey_pivot。
 *
 * @param buffer           .cube 文本全量内容（容忍 BOM / \r\n）
 * @param file_name_hint   文件名（仅取字符做小写拼接头指纹，可空）
 * @param out_lut          输出对象；失败时被置为无效态 (dimension = 0)
 * @return kOk 或对应错误码；失败时 out_lut 不可使用
 */
CubeParseStatus ParseCubeFromBuffer(
    const std::string& buffer, const std::string& file_name_hint, ParsedCubeLut& out_lut) noexcept;

/**
 * @brief 从磁盘解析 .cube（以二进制全量读入后委托 ParseCubeFromBuffer）
 * @param path    文件路径
 * @param out_lut 同上
 */
CubeParseStatus ParseCubeFromFile(const std::string& path, ParsedCubeLut& out_lut) noexcept;

} // namespace lut_engine::color

#endif // REALTIME_LUT_CAMERA_COLOR_CUBE_PARSER_H_
