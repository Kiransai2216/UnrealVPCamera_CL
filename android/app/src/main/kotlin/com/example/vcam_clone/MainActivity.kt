package com.example.vcam_clone

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        
        // Register the global ARCore pose stream channel
        ArCoreTracker.register(flutterEngine.dartExecutor.binaryMessenger)
        
        // Register the native ARCore platform view factory
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "ar_core_tracker_view",
            ArCoreTrackerViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
    }
}
