#include "color_bake_napi.h"
#include "color_h1_regression.h"
#include "h1_builtin_reference.h"

#include "cube_parser.h"
#include "lut_baker.h"
#include "tetrahedral_ref.h"

#include <chrono>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

namespace {
using namespace lut_engine::color;

constexpr size_t kBakedBytes = sizeof(BakedLut33::rgba16f);

napi_value MakeInt32(napi_env env, int32_t v) {
    napi_value out = nullptr;
    napi_create_int32(env, v, &out);
    return out;
}

napi_value MakeDouble(napi_env env, double v) {
    napi_value out = nullptr;
    napi_create_double(env, v, &out);
    return out;
}

napi_value MakeBool(napi_env env, bool v) {
    napi_value out = nullptr;
    napi_get_boolean(env, v, &out);
    return out;
}

napi_value MakeString(napi_env env, const std::string& text) {
    napi_value out = nullptr;
    napi_create_string_utf8(env, text.c_str(), text.size(), &out);
    return out;
}

bool GetDoubleProp(napi_env env, napi_value obj, const char* key, double& out) {
    napi_value v = nullptr;
    if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
        return false;
    }
    return napi_get_value_double(env, v, &out) == napi_ok;
}

bool GetIntProp(napi_env env, napi_value obj, const char* key, int32_t& out) {
    napi_value v = nullptr;
    if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
        return false;
    }
    return napi_get_value_int32(env, v, &out) == napi_ok;
}

bool GetStringProp(napi_env env, napi_value obj, const char* key, std::string& out) {
    napi_value v = nullptr;
    if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
        return false;
    }
    napi_valuetype ty = napi_undefined;
    napi_typeof(env, v, &ty);
    if (ty != napi_string) {
        return false;
    }
    size_t len = 0;
    napi_get_value_string_utf8(env, v, nullptr, 0, &len);
    out.resize(len);
    size_t wrote = 0;
    napi_get_value_string_utf8(env, v, out.data(), len + 1, &wrote);
    out.resize(wrote);
    return true;
}

bool GetBoolProp(napi_env env, napi_value obj, const char* key, bool& out) {
    napi_value v = nullptr;
    if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
        return false;
    }
    return napi_get_value_bool(env, v, &out) == napi_ok;
}

DualLutRecipeParams RecipeFromNapi(napi_env env, napi_value opts) {
    DualLutRecipeParams recipe = H1NeutralHlgRecipe();
    int32_t iv = 0;
    if (GetIntProp(env, opts, "idtMode", iv)) {
        recipe.idt_mode = static_cast<IdtBaseplateMode>(iv);
    }
    if (GetIntProp(env, opts, "odtMode", iv)) {
        recipe.odt_mode = static_cast<OdtOutputMode>(iv);
    }
    double dv = 0.0;
    if (GetDoubleProp(env, opts, "baseOpacity", dv)) {
        recipe.base_opacity = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "lookOpacity", dv)) {
        recipe.look_opacity = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "wbAb", dv)) {
        recipe.wb_ab_offset = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "wbGm", dv)) {
        recipe.wb_gm_offset = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "ambientCctKelvin", dv)) {
        recipe.ambient_cct_kelvin = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "skinProtect", dv)) {
        recipe.skin_protect_strength = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "density", dv)) {
        recipe.hk_density_strength = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "highlightKnee", dv)) {
        recipe.highlight_knee_t = static_cast<float>(dv);
    }
    if (GetDoubleProp(env, opts, "highlightDesat", dv)) {
        recipe.highlight_desat_eta = static_cast<float>(dv);
    }
    return recipe;
}

struct BakeWork {
    napi_env env = nullptr;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    DualLutRecipeParams recipe{};
    bool useBuiltinReference = false;
    std::string baseCube;
    std::string lookCube;
    std::string baseNameHint;
    std::string lookNameHint;
    ParsedCubeLut baseLut{};
    ParsedCubeLut lookLut{};
    CubeParseStatus baseParse = CubeParseStatus::kOk;
    CubeParseStatus lookParse = CubeParseStatus::kOk;
    BakeStatus bakeStatus = BakeStatus::kErrInvalidLut;
    BakedLut33 baked{};
    double bakeMs = 0.0;
    Vec3f midSample{};
};

napi_value RegressionToObject(napi_env env, const H1RegressionResult& r) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "ok", MakeBool(env, r.ok));
    napi_set_named_property(env, obj, "bakeMs", MakeDouble(env, r.bakeMs));
    napi_set_named_property(env, obj, "xorMix64", MakeInt32(env, static_cast<int32_t>(r.xorMix64)));
    napi_value arr = nullptr;
    napi_create_array_with_length(env, r.failures.size(), &arr);
    for (size_t i = 0; i < r.failures.size(); ++i) {
        napi_set_element(env, arr, i, MakeString(env, r.failures[i]));
    }
    napi_set_named_property(env, obj, "failures", arr);
    return obj;
}

napi_value BakeResultToObject(napi_env env, BakeWork& ctx) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "status", MakeInt32(env, static_cast<int32_t>(ctx.bakeStatus)));
    napi_set_named_property(env, obj, "bakeMs", MakeDouble(env, ctx.bakeMs));
    napi_set_named_property(env, obj, "baseParseStatus", MakeInt32(env, static_cast<int32_t>(ctx.baseParse)));
    napi_set_named_property(env, obj, "lookParseStatus", MakeInt32(env, static_cast<int32_t>(ctx.lookParse)));
    if (ctx.baseParse != CubeParseStatus::kOk) {
        napi_set_named_property(env, obj, "baseParseDetail",
            MakeString(env, CubeParseStatusToString(ctx.baseParse)));
    }
    if (ctx.lookParse != CubeParseStatus::kOk) {
        napi_set_named_property(env, obj, "lookParseDetail",
            MakeString(env, CubeParseStatusToString(ctx.lookParse)));
    }

    void* arrayData = nullptr;
    napi_value buffer = nullptr;
    napi_create_arraybuffer(env, kBakedBytes, &arrayData, &buffer);
    std::memcpy(arrayData, ctx.baked.rgba16f, kBakedBytes);
    napi_set_named_property(env, obj, "rgba16f", buffer);
    napi_set_named_property(env, obj, "byteLength", MakeInt32(env, static_cast<int32_t>(kBakedBytes)));

    napi_value mid = nullptr;
    napi_create_object(env, &mid);
    napi_set_named_property(env, mid, "r", MakeDouble(env, ctx.midSample.r));
    napi_set_named_property(env, mid, "g", MakeDouble(env, ctx.midSample.g));
    napi_set_named_property(env, mid, "b", MakeDouble(env, ctx.midSample.b));
    napi_set_named_property(env, obj, "midSample", mid);
    return obj;
}

static napi_value RunColorRegression(napi_env env, napi_callback_info info) {
    (void)info;
  const H1RegressionResult r = RunH1NeutralHlgRegression();
    return RegressionToObject(env, r);
}

void BakeExecute(napi_env env, void* data) {
    (void)env;
    auto* ctx = static_cast<BakeWork*>(data);
    if (ctx->useBuiltinReference) {
        h1_builtin::FillReferenceBase(ctx->baseLut);
        h1_builtin::FillReferenceLook(ctx->lookLut);
        ctx->baseParse = CubeParseStatus::kOk;
        ctx->lookParse = CubeParseStatus::kOk;
        ctx->recipe.base_lut = &ctx->baseLut;
        ctx->recipe.look_lut = &ctx->lookLut;
    } else {
        if (!ctx->baseCube.empty()) {
            ctx->baseParse = ParseCubeFromBuffer(ctx->baseCube, ctx->baseNameHint, ctx->baseLut);
            if (ctx->baseParse == CubeParseStatus::kOk) {
                ctx->recipe.base_lut = &ctx->baseLut;
            }
        }
        if (!ctx->lookCube.empty()) {
            ctx->lookParse = ParseCubeFromBuffer(ctx->lookCube, ctx->lookNameHint, ctx->lookLut);
            if (ctx->lookParse == CubeParseStatus::kOk) {
                ctx->recipe.look_lut = &ctx->lookLut;
            }
        }
        if (ctx->baseParse != CubeParseStatus::kOk || ctx->lookParse != CubeParseStatus::kOk) {
            ctx->bakeStatus = BakeStatus::kErrInvalidLut;
            return;
        }
    }
    const auto t0 = std::chrono::steady_clock::now();
    ctx->bakeStatus = LutBaker33::Bake(ctx->recipe, ctx->baked);
    const auto t1 = std::chrono::steady_clock::now();
    ctx->bakeMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
    if (ctx->bakeStatus == BakeStatus::kOk) {
        ctx->midSample = SampleBakedLut33Tetrahedral(ctx->baked, {0.5f, 0.5f, 0.5f});
    }
}

void BakeComplete(napi_env env, napi_status status, void* data) {
    auto* ctx = static_cast<BakeWork*>(data);
    napi_value result = nullptr;
    if (status != napi_ok) {
        napi_value msg = MakeString(env, "bakeDualLutAsync worker failed");
        napi_reject_deferred(env, ctx->deferred, msg);
    } else {
        result = BakeResultToObject(env, *ctx);
        napi_resolve_deferred(env, ctx->deferred, result);
    }
    napi_delete_async_work(env, ctx->work);
    delete ctx;
}

static napi_value BakeDualLutAsync(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) {
        napi_throw_type_error(env, nullptr, "bakeDualLutAsync 需要 options 对象");
        return nullptr;
    }

    auto* ctx = new BakeWork();
    ctx->env = env;
    ctx->recipe = RecipeFromNapi(env, args[0]);
    GetStringProp(env, args[0], "baseCubeText", ctx->baseCube);
    GetStringProp(env, args[0], "lookCubeText", ctx->lookCube);
    GetStringProp(env, args[0], "baseFileName", ctx->baseNameHint);
    GetStringProp(env, args[0], "lookFileName", ctx->lookNameHint);
    GetBoolProp(env, args[0], "useBuiltinReference", ctx->useBuiltinReference);

    napi_value promise = nullptr;
    napi_create_promise(env, &ctx->deferred, &promise);

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "BakeDualLut", NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(env, nullptr, resourceName, BakeExecute, BakeComplete, ctx, &ctx->work);
    napi_queue_async_work(env, ctx->work);
    return promise;
}
}  // namespace

void RegisterColorBakeExports(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"runColorRegression", nullptr, RunColorRegression, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"bakeDualLutAsync", nullptr, BakeDualLutAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}