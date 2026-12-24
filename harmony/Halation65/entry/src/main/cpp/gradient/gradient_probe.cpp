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
}  // namespace

GradientProbeNativeResult RunGradientProbe(int width, int height) {
    GradientProbeNativeResult result;
    if (width < 64 || height < 64) {
        result.detail = "尺寸过小";
        return result;
    }

    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    eglInitialize(display, nullptr, nullptr);
    const EGLint configAttrs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 16,
        EGL_GREEN_SIZE, 16,
        EGL_BLUE_SIZE, 16,
        EGL_ALPHA_SIZE, 16,
        EGL_NONE
    };
    EGLConfig config = nullptr;
    EGLint configCount = 0;
    eglChooseConfig(display, configAttrs, &config, 1, &configCount);
    if (configCount == 0) {
        result.detail = "eglChooseConfig 失败";
        eglTerminate(display);
        return result;
    }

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
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, width, height, 0, GL_RGBA, GL_HALF_FLOAT, nullptr);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    glViewport(0, 0, width, height);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    std::vector<uint16_t> pixels(static_cast<size_t>(width) * static_cast<size_t>(height) * 4);
    glReadPixels(0, 0, width, height, GL_RGBA, GL_HALF_FLOAT, pixels.data());

    std::set<int> unique;
    int minV = 65535;
    int maxV = 0;
    for (size_t i = 0; i < pixels.size(); i += 4) {
        const int v = static_cast<int>(pixels[i]);
        unique.insert(v);
        minV = std::min(minV, v);
        maxV = std::max(maxV, v);
    }

    result.uniqueSteps = static_cast<int>(unique.size());
    result.minValue = minV;
    result.maxValue = maxV;
    result.ok = result.uniqueSteps >= 200;
    std::ostringstream oss;
    oss << "unique=" << result.uniqueSteps << " range=" << minV << "-" << maxV;
    result.detail = oss.str();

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
    eglTerminate(display);
    return result;
}