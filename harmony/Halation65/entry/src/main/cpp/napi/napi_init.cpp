#include "color_bake_napi.h"
#include "gradient/gradient_probe.h"

#include "s9_signal_align.h"

#include <hilog/log.h>
#include <napi/native_api.h>

#include <string>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD002D00
#define LOG_TAG "Halation65Native"

namespace {
napi_value MakeInt32(napi_env env, int32_t v) {
    napi_value out = nullptr;
    napi_create_int32(env, v, &out);
    return out;
}

napi_value MakeBool(napi_env env, bool v) {
    napi_value out = nullptr;
    napi_get_boolean(env, v, &out);
    return out;
}

napi_value MakeString(napi_env env, const char *text) {
    napi_value out = nullptr;
    napi_create_string_utf8(env, text, NAPI_AUTO_LENGTH, &out);
    return out;
}
}  // namespace

static napi_value ColorEnginePing(napi_env env, napi_callback_info info) {
    (void)info;
    const float sample = lut_engine::color::S9HlgInverseOetf1D(0.5f);
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "linked", MakeBool(env, true));
    napi_set_named_property(env, obj, "sampleHlg", MakeString(env, std::to_string(sample).c_str()));
    return obj;
}

static napi_value RunGradientReadback(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = { nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t width = 256;
    int32_t height = 256;
    if (argc >= 1) {
        napi_get_value_int32(env, args[0], &width);
    }
    if (argc >= 2) {
        napi_get_value_int32(env, args[1], &height);
    }
    GradientProbeFullResult suite = RunGradientProbeSuite(width, height);
    OH_LOG_INFO(LOG_APP, "gradient egl8 %{public}s p010 %{public}s", suite.egl8.detail.c_str(),
        suite.p010Pack1024.detail.c_str());
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "ok", MakeBool(env, suite.p010Pack1024.ok));
    napi_set_named_property(env, obj, "uniqueSteps", MakeInt32(env, suite.p010Pack1024.uniqueSteps));
    napi_set_named_property(env, obj, "minValue", MakeInt32(env, suite.p010Pack1024.minValue));
    napi_set_named_property(env, obj, "maxValue", MakeInt32(env, suite.p010Pack1024.maxValue));
    napi_set_named_property(env, obj, "detail", MakeString(env, suite.p010Pack1024.detail.c_str()));
    napi_set_named_property(env, obj, "egl8UniqueSteps", MakeInt32(env, suite.egl8.uniqueSteps));
    napi_set_named_property(env, obj, "egl8Detail", MakeString(env, suite.egl8.detail.c_str()));
    return obj;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "colorEnginePing", nullptr, ColorEnginePing, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "runGradientReadback", nullptr, RunGradientReadback, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    RegisterColorBakeExports(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module halation65Module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "halation65_native",
    .nm_priv = nullptr,
    .reserved = { 0 },
};

extern "C" __attribute__((constructor)) void RegisterHalation65Module(void) {
    napi_module_register(&halation65Module);
}