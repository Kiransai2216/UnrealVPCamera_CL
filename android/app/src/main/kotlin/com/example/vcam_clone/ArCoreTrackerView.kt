package com.example.vcam_clone

import android.content.Context
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import android.view.View
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.platform.PlatformView
import com.google.ar.core.Session
import com.google.ar.core.TrackingState
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

class ArCoreTrackerView(
    context: Context,
    messenger: BinaryMessenger
) : PlatformView, GLSurfaceView.Renderer {

    private val glSurfaceView: GLSurfaceView = GLSurfaceView(context)
    private var session: Session? = null
    private var lastLogTime: Long = 0

    init {
        // Configure OpenGL ES 2.0 context and set up transparency
        glSurfaceView.setEGLContextClientVersion(2)
        glSurfaceView.setEGLConfigChooser(8, 8, 8, 8, 16, 0)
        glSurfaceView.holder.setFormat(android.graphics.PixelFormat.TRANSLUCENT)
        glSurfaceView.setZOrderOnTop(true)

        glSurfaceView.setRenderer(this)
        glSurfaceView.renderMode = GLSurfaceView.RENDERMODE_CONTINUOUSLY

        // Initialize the ARCore Session
        try {
            session = Session(context)
            android.util.Log.d("ArCoreTrackerView", "ARCore Session created successfully.")
        } catch (e: Exception) {
            android.util.Log.e("ArCoreTrackerView", "Failed to create ARCore Session", e)
        }
    }

    override fun getView(): View {
        return glSurfaceView
    }

    override fun dispose() {
        try {
            session?.pause()
        } catch (e: Exception) {}
        session?.close()
        session = null
    }

    // --- GLSurfaceView.Renderer Callbacks ---

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        GLES20.glClearColor(0.0f, 0.0f, 0.0f, 0.0f)
        session?.let {
            // ARCore requires a textures ID bound to render camera preview
            val textures = IntArray(1)
            GLES20.glGenTextures(1, textures, 0)
            it.setCameraTextureName(textures[0])
            try {
                it.resume()
            } catch (e: Exception) {
                // Handle session resume exceptions
            }
        }
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        GLES20.glViewport(0, 0, width, height)
        session?.setDisplayGeometry(0, width, height)
    }

    override fun onDrawFrame(gl: GL10?) {
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)

        val activeSession = session ?: return

        try {
            // Update the session to retrieve the latest AR camera frame
            val frame = activeSession.update()
            val camera = frame.camera

            val now = System.currentTimeMillis()
            val shouldLog = now - lastLogTime > 1000
            if (shouldLog) {
                lastLogTime = now
                android.util.Log.d("ArCoreTrackerView", "ARCore onDrawFrame: state=${camera.trackingState}")
            }

            if (camera.trackingState == TrackingState.TRACKING) {
                val pose = camera.pose

                // Extract translations (X, Y, Z) in meters
                val translation = pose.translation
                if (shouldLog) {
                    android.util.Log.d("ArCoreTrackerView", "Pose: tx=${translation[0]}, ty=${translation[1]}, tz=${translation[2]}")
                }

                // Extract orientation quaternions (qx, qy, qz, qw)
                val qx = pose.qx()
                val qy = pose.qy()
                val qz = pose.qz()
                val qw = pose.qw()

                // Convert Quaternion to Euler angles (degrees) for Pan, Tilt, Roll
                // Roll (rotation around Z axis)
                val sinrCosp = 2 * (qw * qx + qy * qz)
                val cosrCosp = 1 - 2 * (qx * qx + qy * qy)
                val roll = Math.atan2(sinrCosp.toDouble(), cosrCosp.toDouble()) * 180 / Math.PI

                // Pitch (rotation around X axis)
                val sinp = 2 * (qw * qy - qz * qx)
                val pitch = if (Math.abs(sinp) >= 1) {
                    Math.copySign(Math.PI / 2, sinp.toDouble()) * 180 / Math.PI
                } else {
                    Math.asin(sinp.toDouble()) * 180 / Math.PI
                }

                // Yaw (rotation around Y axis)
                val sinyCosp = 2 * (qw * qz + qx * qy)
                val cosyCosp = 1 - 2 * (qy * qy + qz * qz)
                val yaw = Math.atan2(sinyCosp.toDouble(), cosyCosp.toDouble()) * 180 / Math.PI

                // Post the pose updates back to the Flutter UI thread via main looper Handler
                Handler(Looper.getMainLooper()).post {
                    val poseData = mapOf(
                        "x" to translation[0].toDouble(),
                        "y" to translation[1].toDouble(),
                        "z" to translation[2].toDouble(),
                        "yaw" to yaw,
                        "pitch" to pitch,
                        "roll" to roll
                    )
                    ArCoreTracker.sendPose(poseData)
                }
            }
        } catch (e: Exception) {
            val now = System.currentTimeMillis()
            if (now - lastLogTime > 2000) {
                lastLogTime = now
                android.util.Log.e("ArCoreTrackerView", "Exception in onDrawFrame: ${e.message}", e)
            }
            // Auto-resume if the session gets paused or encounters frame exceptions
            try {
                activeSession.resume()
            } catch (ex: Exception) {
                // Ignore temporary failures
            }
        }
    }
}
