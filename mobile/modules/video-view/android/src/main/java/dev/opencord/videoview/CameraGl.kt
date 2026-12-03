package dev.opencord.videoview

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * The camera's one output, a SurfaceTexture, drawn on the GPU into every
 * surface that wants the picture: each layer's encoder and the preview
 * (phone P7, Task 9: the GL fan-out). The picture stays on the GPU; each
 * draw turns, crops and mirrors it through its texture matrix only.
 *
 * Every method runs on the sender's thread, which owns the EGL context.
 */
internal class CameraGl(handler: Handler, onFrame: () -> Unit) {
  private val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
  private val config: EGLConfig
  private val context: EGLContext
  private val idle: EGLSurface
  private val texture: Int
  private val program: Int
  private val positionAt: Int
  private val coordinateAt: Int
  private val matrixAt: Int
  private val surfaceMatrix = FloatArray(16)
  private val combined = FloatArray(16)
  private var released = false

  /** Where the camera draws: set its default buffer size to the capture size. */
  val surfaceTexture: SurfaceTexture

  /** One surface the picture is drawn into. */
  inner class Target internal constructor(val surface: Surface) {
    internal val egl: EGLSurface =
      EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        ?.takeIf { it != EGL14.EGL_NO_SURFACE }
        ?: throw IllegalStateException("no window surface: ${EGL14.eglGetError()}")

    /** The texture matrix ([Orientation.textureTransform]) this target draws with. */
    var transform: FloatArray = Mat4.identity().values

    fun release() {
      makeIdle()
      EGL14.eglDestroySurface(display, egl)
    }
  }

  init {
    val version = IntArray(2)
    check(EGL14.eglInitialize(display, version, 0, version, 1)) { "no EGL" }
    val attributes =
      intArrayOf(
        EGL14.EGL_RED_SIZE, 8,
        EGL14.EGL_GREEN_SIZE, 8,
        EGL14.EGL_BLUE_SIZE, 8,
        EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
        EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
        // The encoders' input surfaces take only recordable configs.
        EGL_RECORDABLE_ANDROID, 1,
        EGL14.EGL_NONE,
      )
    val configs = arrayOfNulls<EGLConfig>(1)
    val count = IntArray(1)
    check(EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0) && count[0] > 0) { "no recordable EGL config" }
    config = configs[0]!!
    context =
      EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
    check(context != EGL14.EGL_NO_CONTEXT) { "no EGL context" }
    idle = EGL14.eglCreatePbufferSurface(display, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
    makeIdle()

    val textures = IntArray(1)
    GLES20.glGenTextures(1, textures, 0)
    texture = textures[0]
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
    GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)

    program = link(VERTEX, FRAGMENT)
    positionAt = GLES20.glGetAttribLocation(program, "aPosition")
    coordinateAt = GLES20.glGetAttribLocation(program, "aCoordinate")
    matrixAt = GLES20.glGetUniformLocation(program, "uMatrix")

    surfaceTexture = SurfaceTexture(texture)
    surfaceTexture.setOnFrameAvailableListener({ onFrame() }, handler)
  }

  fun target(surface: Surface): Target = Target(surface)

  /** Takes the camera's newest picture; its timestamp (ns), or -1 when released. */
  fun latch(): Long {
    if (released) return -1
    makeIdle()
    surfaceTexture.updateTexImage()
    surfaceTexture.getTransformMatrix(surfaceMatrix)
    return surfaceTexture.timestamp
  }

  /**
   * Draws the latched picture into [target], [width]×[height]; an encoder's
   * picture gets [presentationNs] as its time (the camera's, so every layer
   * of one picture has the same).
   */
  fun draw(target: Target, width: Int, height: Int, presentationNs: Long?) {
    if (!EGL14.eglMakeCurrent(display, target.egl, target.egl, context)) return
    GLES20.glViewport(0, 0, width, height)
    GLES20.glUseProgram(program)
    android.opengl.Matrix.multiplyMM(combined, 0, surfaceMatrix, 0, target.transform, 0)
    GLES20.glUniformMatrix4fv(matrixAt, 1, false, combined, 0)
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
    GLES20.glEnableVertexAttribArray(positionAt)
    GLES20.glVertexAttribPointer(positionAt, 2, GLES20.GL_FLOAT, false, 0, POSITIONS)
    GLES20.glEnableVertexAttribArray(coordinateAt)
    GLES20.glVertexAttribPointer(coordinateAt, 2, GLES20.GL_FLOAT, false, 0, COORDINATES)
    GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    if (presentationNs != null) EGLExt.eglPresentationTimeANDROID(display, target.egl, presentationNs)
    EGL14.eglSwapBuffers(display, target.egl)
  }

  private fun makeIdle() {
    EGL14.eglMakeCurrent(display, idle, idle, context)
  }

  /** Releases the texture and the context; targets must be released first. */
  fun release() {
    if (released) return
    released = true
    surfaceTexture.setOnFrameAvailableListener(null)
    surfaceTexture.release()
    makeIdle()
    GLES20.glDeleteTextures(1, intArrayOf(texture), 0)
    GLES20.glDeleteProgram(program)
    EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
    EGL14.eglDestroySurface(display, idle)
    EGL14.eglDestroyContext(display, context)
    EGL14.eglReleaseThread()
  }

  private companion object {
    const val EGL_RECORDABLE_ANDROID = 0x3142

    const val VERTEX =
      """
      uniform mat4 uMatrix;
      attribute vec4 aPosition;
      attribute vec4 aCoordinate;
      varying vec2 vCoordinate;
      void main() {
        gl_Position = aPosition;
        vCoordinate = (uMatrix * aCoordinate).xy;
      }
      """

    const val FRAGMENT =
      """
      #extension GL_OES_EGL_image_external : require
      precision mediump float;
      varying vec2 vCoordinate;
      uniform samplerExternalOES sTexture;
      void main() {
        gl_FragColor = texture2D(sTexture, vCoordinate);
      }
      """

    val POSITIONS: FloatBuffer = floats(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)
    val COORDINATES: FloatBuffer = floats(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f)

    fun floats(vararg values: Float): FloatBuffer =
      ByteBuffer.allocateDirect(values.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
        put(values)
        position(0)
      }

    fun compile(type: Int, source: String): Int {
      val shader = GLES20.glCreateShader(type)
      GLES20.glShaderSource(shader, source)
      GLES20.glCompileShader(shader)
      val ok = IntArray(1)
      GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, ok, 0)
      check(ok[0] != 0) { "a shader did not compile: ${GLES20.glGetShaderInfoLog(shader)}" }
      return shader
    }

    fun link(vertex: String, fragment: String): Int {
      val program = GLES20.glCreateProgram()
      GLES20.glAttachShader(program, compile(GLES20.GL_VERTEX_SHADER, vertex))
      GLES20.glAttachShader(program, compile(GLES20.GL_FRAGMENT_SHADER, fragment))
      GLES20.glLinkProgram(program)
      val ok = IntArray(1)
      GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, ok, 0)
      check(ok[0] != 0) { "the program did not link: ${GLES20.glGetProgramInfoLog(program)}" }
      return program
    }
  }
}
