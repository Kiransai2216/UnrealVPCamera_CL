package com.example.vcam_clone

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

object ArCoreTracker {
    private var eventSink: EventChannel.EventSink? = null

    fun register(messenger: BinaryMessenger) {
        EventChannel(messenger, "com.example.vcam_clone/ar_pose_stream").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    android.util.Log.d("ArCoreTracker", "Flutter started listening to AR pose stream.")
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    android.util.Log.d("ArCoreTracker", "Flutter cancelled AR pose stream.")
                }
            }
        )
    }

    fun sendPose(poseData: Map<String, Any>) {
        eventSink?.success(poseData)
    }
}
