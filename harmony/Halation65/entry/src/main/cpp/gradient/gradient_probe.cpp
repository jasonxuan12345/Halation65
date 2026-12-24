#include "gradient_probe.h"

#include <EGL/egl.h>
#include <GLES3/gl3.h>

#include <set>
#include <sstream>
#include <vector>

namespace {
GLuint CompileShader(GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    return shader;
}

GLuint LinkProgram(GLuint vs, GLuint fs) {
    GLuint program = glCreateProgram();
    glAttachShader(program, vs);
    glAttachShader(program, fs);
    glLinkProgram(program);
    return program;
}

std::string GetShaderInfoLog(GLuint shader) {
    GLint logLen = 0;
    glGetShaderiv(shader, GL_INFO_LOG_LENGTH, &logLen);
    if (logLen <= 1) {
        return "";
    }
    std::vector<char> log(static_cast<size_t>(logLen));
    glGetShaderInfoLog(shader, logLen, nullptr, log.data());
    return std::string(log.data());
}

std::string GetProgramInfoLog(GLuint program) {
    GLint logLen = 0;
    glGetProgramiv(program, GL_INFO_LOG_LENGTH, &logLen);
    if (logLen <= 1) {
        return "";
    }
    std::vector<char> log(static_cast<size_t>(logLen));
    glGetProgramInfoLog(program, logLen, nullptr, log.data());
    return std::string(log.data());
}

bool ShaderCompiledOk(GLuint shader) {
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    return ok == GL_TRUE;
}

bool ProgramLinkedOk(GLuint program) {
    GLint ok = GL_FALSE;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    return ok == GL_TRUE;
}

constexpr int kP010CodeCount = 1024;

GradientProbeNativeResult RenderGradientRamp8(EGLDisplay display, EGLConfig config, int width, int height) {
    GradientProbeNativeResult result;
    const EGLint pbufferAttrs[] = { EGL_WIDTH, width, EGL_HEIGHT, height, EGL_NONE };
    EGLSurface surface = eglCreatePbufferSurface(display, config, pbufferAttrs);
    const EGLint contextAttrs[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, contextAttrs);
    eglMakeCurrent(display, surface, surface, context);

    const char *vsSrc = R"(#version 300 es
layout(location = 0) in vec2 aPos;
void main() {
  gl_Position = vec4(aPos, 0.0, 1.0);
}
)";
    const char *fsSrc = R"(#version 300 es
precision highp float;
uniform float uWidth;
out vec4 fragColor;
void main() {
  float u = gl_FragCoord.x / uWidth;
  float v = floor(u * 1023.0) / 1023.0;
  fragColor = vec4(v, v, v, 1.0);
}
)";

    GLuint vs = CompileShader(GL_VERTEX_SHADER, vsSrc);
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, fsSrc);
    GLuint program = LinkProgram(vs, fs);
    glUseProgram(program);
    const GLint widthLoc = glGetUniformLocation(program, "uWidth");
    glUniform1f(widthLoc, static_cast<GLfloat>(width));

    GLuint vao = 0;
    GLuint vbo = 0;
    const GLfloat quad[] = {
        -1.0f, -1.0f,
         1.0f, -1.0f,
        -1.0f,  1.0f,
         1.0f,  1.0f,
    };
    glGenVertexArrays(1, &vao);
    glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);

    GLuint fbo = 0;
    GLuint tex = 0;
    glGenFramebuffers(1, &fbo);
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    glViewport(0, 0, width, height);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    const size_t pixelCount = static_cast<size_t>(width) * static_cast<size_t>(height);
    std::set<int> unique;
    int minV = 255;
    int maxV = 0;
    std::vector<uint8_t> pixels(pixelCount * 4);
    glReadPixels(0, 0, width, height, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    for (size_t i = 0; i < pixels.size(); i += 4) {
        const int v = static_cast<int>(pixels[i]);
        unique.insert(v);
        minV = std::min(minV, v);
        maxV = std::max(maxV, v);
    }

    result.uniqueSteps = static_cast<int>(unique.size());
    result.minValue = minV;
    result.maxValue = maxV;
    result.ok = result.uniqueSteps >= 32;
    std::ostringstream oss;
    oss << "unique=" << result.uniqueSteps << " range=" << minV << "-" << maxV;
    result.detail = "EGL8位离屏FBO " + oss.str();

    glDeleteVertexArrays(1, &vao);
    glDeleteBuffers(1, &vbo);
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &tex);
    glDeleteProgram(program);
    glDeleteShader(vs);
    glDeleteShader(fs);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroySurface(display, surface);
    eglDestroyContext(display, context);
    return result;
}

GradientProbeNativeResult RunP010Pack1024GpuProbe(EGLDisplay display, EGLConfig config) {
    GradientProbeNativeResult result;
    constexpr int width = kP010CodeCount;
    constexpr int height = 1;

    const EGLint pbufferAttrs[] = { EGL_WIDTH, width, EGL_HEIGHT, height, EGL_NONE };
    EGLSurface surface = eglCreatePbufferSurface(display, config, pbufferAttrs);
    const EGLint contextAttrs[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, contextAttrs);
    eglMakeCurrent(display, surface, surface, context);

    std::vector<uint16_t> packedCodes(static_cast<size_t>(width));
    for (int i = 0; i < width; ++i) {
        packedCodes[static_cast<size_t>(i)] = static_cast<uint16_t>(static_cast<uint16_t>(i) << 6);
    }

    GLuint packedTex = 0;
    glGenTextures(1, &packedTex);
    glBindTexture(GL_TEXTURE_2D, packedTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_R16UI, width, height, 0, GL_RED_INTEGER, GL_UNSIGNED_SHORT,
        packedCodes.data());

    const char *vsSrc = R"(#version 300 es
layout(location = 0) in vec2 aPos;
void main() {
  gl_Position = vec4(aPos, 0.0, 1.0);
}
)";
    const char *fsSrc = R"(#version 300 es
precision highp float;
precision highp int;
uniform highp usampler2D uPacked;
out uvec4 fragColor;
void main() {
  int x = int(gl_FragCoord.x);
  x = clamp(x, 0, 1023);
  uint packedY = texelFetch(uPacked, ivec2(x, 0), 0).r;
  uint code = (packedY >> 6u) & 0x3FFu;
  fragColor = uvec4(code & 0xFFu, (code >> 8u) & 0xFFu, packedY & 0xFFu, (packedY >> 8u) & 0xFFu);
}
)";

    GLuint vs = CompileShader(GL_VERTEX_SHADER, vsSrc);
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, fsSrc);
    if (!ShaderCompiledOk(vs)) {
        result.detail = "P010 VS 编译失败: " + GetShaderInfoLog(vs);
        glDeleteShader(vs);
        glDeleteShader(fs);
        glDeleteTextures(1, &packedTex);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(display, surface);
        eglDestroyContext(display, context);
        return result;
    }
    if (!ShaderCompiledOk(fs)) {
        result.detail = "P010 FS 编译失败: " + GetShaderInfoLog(fs);
        glDeleteShader(vs);
        glDeleteShader(fs);
        glDeleteTextures(1, &packedTex);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(display, surface);
        eglDestroyContext(display, context);
        return result;
    }
    GLuint program = LinkProgram(vs, fs);
    if (!ProgramLinkedOk(program)) {
        result.detail = "P010 程序链接失败: " + GetProgramInfoLog(program);
        glDeleteShader(vs);
        glDeleteShader(fs);
        glDeleteProgram(program);
        glDeleteTextures(1, &packedTex);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(display, surface);
        eglDestroyContext(display, context);
        return result;
    }
    glUseProgram(program);
    glUniform1i(glGetUniformLocation(program, "uPacked"), 0);

    GLuint vao = 0;
    GLuint vbo = 0;
    const GLfloat quad[] = {
        -1.0f, -1.0f,
         1.0f, -1.0f,
        -1.0f,  1.0f,
         1.0f,  1.0f,
    };
    glGenVertexArrays(1, &vao);
    glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);

    GLuint fbo = 0;
    GLuint outTex = 0;
    glGenFramebuffers(1, &fbo);
    glGenTextures(1, &outTex);
    glBindTexture(GL_TEXTURE_2D, outTex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8UI, width, height, 0, GL_RGBA_INTEGER, GL_UNSIGNED_BYTE, nullptr);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, outTex, 0);

    const GLenum fboStatus = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (fboStatus != GL_FRAMEBUFFER_COMPLETE) {
        result.detail = "P010 FBO 不完整 status=" + std::to_string(fboStatus);
        glDeleteVertexArrays(1, &vao);
        glDeleteBuffers(1, &vbo);
        glDeleteFramebuffers(1, &fbo);
        glDeleteTextures(1, &outTex);
        glDeleteTextures(1, &packedTex);
        glDeleteProgram(program);
        glDeleteShader(vs);
        glDeleteShader(fs);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(display, surface);
        eglDestroyContext(display, context);
        return result;
    }

    glViewport(0, 0, width, height);
    const GLuint clearUi[] = { 0u, 0u, 0u, 0u };
    glClearBufferuiv(GL_COLOR, 0, clearUi);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, packedTex);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    std::vector<uint8_t> readback(static_cast<size_t>(width) * 4);
    glReadPixels(0, 0, width, height, GL_RGBA_INTEGER, GL_UNSIGNED_BYTE, readback.data());

    int matchCount = 0;
    int firstMismatch = -1;
    int minCode = 1023;
    int maxCode = 0;
    for (int x = 0; x < width; ++x) {
        const size_t base = static_cast<size_t>(x) * 4;
        const int decodedCode = static_cast<int>(readback[base] | (readback[base + 1] << 8)) & 0x3FF;
        const int readPacked =
            static_cast<int>(readback[base + 2] | (readback[base + 3] << 8)) & 0xFFFF;
        const int expectedPacked = x << 6;
        if (decodedCode == x && readPacked == expectedPacked) {
            matchCount++;
        } else if (firstMismatch < 0) {
            firstMismatch = x;
        }
        minCode = std::min(minCode, decodedCode);
        maxCode = std::max(maxCode, decodedCode);
    }

    result.uniqueSteps = matchCount;
    result.minValue = minCode;
    result.maxValue = maxCode;
    result.ok = matchCount == kP010CodeCount;
    std::ostringstream oss;
    oss << "matched=" << matchCount << "/1024";
    if (firstMismatch >= 0 && !result.ok) {
        oss << " firstBad=" << firstMismatch;
    }
    oss << " codeRange=" << minCode << "-" << maxCode;
    result.detail = "P010 GL_R16UI→texelFetch→RGBA8UI CPU逐码比对 " + oss.str();

    glDeleteVertexArrays(1, &vao);
    glDeleteBuffers(1, &vbo);
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &outTex);
    glDeleteTextures(1, &packedTex);
    glDeleteProgram(program);
    glDeleteShader(vs);
    glDeleteShader(fs);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroySurface(display, surface);
    eglDestroyContext(display, context);
    return result;
}
}  // namespace

GradientProbeNativeResult RunGradientProbe(int width, int height) {
    return RunGradientProbeSuite(width, height).p010Pack1024;
}

GradientProbeFullResult RunGradientProbeSuite(int width, int height) {
    GradientProbeFullResult suite;
    if (width < kP010CodeCount || height < 1) {
        suite.egl8.detail = "尺寸过小（G1c 需宽≥1024）";
        suite.p010Pack1024.detail = suite.egl8.detail;
        return suite;
    }

    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    eglInitialize(display, nullptr, nullptr);

    const EGLint config8[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig config8bit = nullptr;
    EGLint configCount = 0;
    eglChooseConfig(display, config8, &config8bit, 1, &configCount);
    if (configCount == 0) {
        suite.egl8.detail = "eglChooseConfig(8位) 失败";
        suite.p010Pack1024.detail = suite.egl8.detail;
    } else {
        suite.egl8 = RenderGradientRamp8(display, config8bit, width, height);
        suite.p010Pack1024 = RunP010Pack1024GpuProbe(display, config8bit);
    }

    eglTerminate(display);
    return suite;
}