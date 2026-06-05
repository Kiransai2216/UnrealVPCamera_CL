import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/unreal_remote_control_client.dart';
import '../services/freed_tracking_client.dart';
import '../services/webrtc_signaling_client.dart';

class MainView extends StatefulWidget {
  const MainView({super.key});

  @override
  State<MainView> createState() => _MainViewState();
}

class _MainViewState extends State<MainView> {
  // WebRTC Renderer
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  // Clients
  UnrealRemoteControlClient? _remoteControlClient;
  FreeDTrackingClient? _freedClient;
  WebRTCSignalingClient? _signalingClient;

  // Settings State (Defaults)
  String _ipAddress = '10.119.189.78';
  String _udpPort = '40000';
  String _httpPort = '30010';
  String _webrtcPort = '80';
  String _cameraPath = '/Game/Levels/NewMap.NewMap:PersistentLevel.CineCameraActor_1.CameraComponent';

  // Toggle & Status States
  bool _isStreaming = false;
  bool _isTracking = false;
  bool _isArMode = true; // Toggle between Tripod Mode (rotation) and AR Mode (6-DOF)
  String _statusMessage = 'Disconnected';
  String _errorMessage = '';
  bool _showSettings = true;
  bool _cameraPermissionGranted = false;

  // Camera settings values controlled by sliders
  double _focalLength = 35.0; // 18mm - 200mm
  double _aperture = 2.8;     // f/1.2 - f/22
  double _focusDistance = 3.0; // 0.1m - 50.0m

  // Sensors & Tracking State variables
  StreamSubscription? _accelerometerSub;
  StreamSubscription? _gyroscopeSub;
  StreamSubscription? _arPoseSub;
  Timer? _trackingTimer;

  // EventChannel for ARCore pose stream
  static const EventChannel _arPoseChannel = EventChannel('com.example.vcam_clone/ar_pose_stream');

  // Pose variables (Rotation in degrees, translations in meters)
  // Pose variables (Rotation in degrees, translations in meters)
  double _pitch = 0.0;
  double _roll = 0.0;
  double _yaw = 0.0;
  double _arX = 0.0;
  double _arY = 0.0;
  double _arZ = 0.0;

  // Virtual Gaming Controls State
  double _gameX = 0.0; // in mm
  double _gameY = 0.0; // in mm
  double _gameZ = 0.0; // in mm
  Offset _leftJoystickInput = Offset.zero;
  double _elevationInput = 0.0; // -1.0 (down), 0.0 (idle), 1.0 (up)

  // Touch Zone Details for Full Screen Gestures
  Offset? _leftTouchStart;
  Offset? _leftTouchCurrent;
  bool _isLeftDragging = false;
  bool _showControlDrawer = false;

  // Timing for gyroscope integration (Tripod Mode)
  DateTime? _lastGyroTime;

  @override
  void initState() {
    super.initState();
    _initRenderer();
    _requestPermissions();
  }

  Future<void> _initRenderer() async {
    await _remoteRenderer.initialize();
  }

  Future<void> _requestPermissions() async {
    final status = await Permission.camera.request();
    await Permission.microphone.request();
    if (status.isGranted) {
      setState(() {
        _cameraPermissionGranted = true;
      });
    }
  }

  @override
  void dispose() {
    _stopStreaming();
    _stopTracking();
    _remoteRenderer.dispose();
    super.dispose();
  }

  // --- connection & transmission handlers ---

  Future<void> _startStreaming() async {
    setState(() {
      _errorMessage = '';
      _statusMessage = 'Initializing WebRTC...';
    });

    _signalingClient = WebRTCSignalingClient(
      ipAddress: _ipAddress,
      port: _webrtcPort,
      onRemoteStream: (stream) {
        setState(() {
          _remoteRenderer.srcObject = stream;
        });
      },
      onStatusUpdate: (status) {
        setState(() {
          _statusMessage = status;
        });
      },
      onError: (err) {
        setState(() {
          _errorMessage = err;
          _isStreaming = false;
        });
      },
    );

    await _signalingClient!.connect();
    setState(() {
      _isStreaming = true;
    });
  }

  void _stopStreaming() {
    _signalingClient?.dispose();
    _signalingClient = null;
    setState(() {
      _remoteRenderer.srcObject = null;
      _isStreaming = false;
      _statusMessage = 'Disconnected';
    });
  }

  Future<void> _startTracking() async {
    try {
      setState(() {
        _errorMessage = '';
      });

      print('[MainView _startTracking] Starting tracking sequence...');

      // Initialize UDP Client
      _freedClient = FreeDTrackingClient(
        ipAddress: _ipAddress,
        port: int.tryParse(_udpPort) ?? 40000,
      );
      await _freedClient!.connect();

      // Initialize HTTP Client for controls
      _remoteControlClient = UnrealRemoteControlClient(
        ipAddress: _ipAddress,
        port: _httpPort,
        cameraComponentPath: _cameraPath,
      );

      // Reset sensor states
      _pitch = 0.0;
      _roll = 0.0;
      _yaw = 0.0;
      _arX = 0.0;
      _arY = 0.0;
      _arZ = 0.0;
      _gameX = 0.0;
      _gameY = 0.0;
      _gameZ = 0.0;
      _leftJoystickInput = Offset.zero;
      _elevationInput = 0.0;
      _lastGyroTime = DateTime.now();

      if (_isArMode) {
        // 1. ARCore 6-DOF Tracking Mode
        if (!_cameraPermissionGranted) {
          setState(() {
            _errorMessage = 'Camera permission required for ARCore tracking!';
          });
          _freedClient?.close();
          return;
        }

        print('[MainView _startTracking] Subscribing to ARCore EventChannel...');
        _arPoseSub = _arPoseChannel.receiveBroadcastStream().listen((dynamic data) {
          if (data is Map) {
            final tx = (data['x'] as num).toDouble();
            final ty = (data['y'] as num).toDouble();
            final tz = (data['z'] as num).toDouble();
            final yawVal = (data['yaw'] as num).toDouble();
            final pitchVal = (data['pitch'] as num).toDouble();
            final rollVal = (data['roll'] as num).toDouble();
            
            print('[ARCore EventChannel] Received pose: tx=$tx, ty=$ty, tz=$tz, yaw=$yawVal, pitch=$pitchVal, roll=$rollVal');
            
            setState(() {
              _arX = tx;
              _arY = ty;
              _arZ = tz;
              _yaw = yawVal;
              _pitch = pitchVal;
              _roll = rollVal;
            });
          }
        }, onError: (err) {
          print('[ARCore EventChannel] Stream error: $err');
          setState(() {
            _errorMessage = 'ARCore Stream error: $err';
          });
        });

      } else {
        // 2. Fallback Tripod Rotation Mode
        _accelerometerSub = accelerometerEventStream().listen((event) {
          double ax = event.x;
          double ay = event.y;
          double az = event.z;
          setState(() {
            _roll = math.atan2(ay, az) * 180 / math.pi;
            _pitch = math.atan2(-ax, math.sqrt(ay * ay + az * az)) * 180 / math.pi;
          });
        });

        _gyroscopeSub = gyroscopeEventStream().listen((event) {
          final now = DateTime.now();
          if (_lastGyroTime == null) {
            _lastGyroTime = now;
            return;
          }
          final dt = now.difference(_lastGyroTime!).inMicroseconds / 1000000.0;
          _lastGyroTime = now;
          double gz = event.z;
          setState(() {
            _yaw += gz * dt * (180 / math.pi);
          });
        });
      }

      // 60FPS Broadcaster loop
      _trackingTimer = Timer.periodic(const Duration(milliseconds: 16), (timer) {
        if (!_isArMode) {
          // 3D Flight movement math for Gaming Controls Mode
          const dt = 0.016; // 16ms tick
          
          // Translate based on Left Joystick (camera space movement)
          final yawRad = _yaw * math.pi / 180.0;
          final pitchRad = _pitch * math.pi / 180.0;
          
          final cosY = math.cos(yawRad);
          final sinY = math.sin(yawRad);
          final cosP = math.cos(pitchRad);
          final sinP = math.sin(pitchRad);

          // Forward vector in 3D
          final fx = cosY * cosP;
          final fy = sinY * cosP;
          final fz = sinP;

          // Right vector
          final rx = -sinY;
          final ry = cosY;
          final rz = 0.0;

          // Base movement speed (1.5 meters per second = 1500 mm/s)
          const speed = 1500.0; 
          
          final moveForwardBack = -_leftJoystickInput.dy; // Pushing stick up moves forward
          final moveLeftRight = _leftJoystickInput.dx;

          _gameX += (fx * moveForwardBack + rx * moveLeftRight) * speed * dt;
          _gameY += (fy * moveForwardBack + ry * moveLeftRight) * speed * dt;
          _gameZ += (fz * moveForwardBack + rz * moveLeftRight) * speed * dt;

          // 3. Vertical elevation boom
          const elevationSpeed = 1000.0; // 1.0 meter/sec
          _gameZ += _elevationInput * elevationSpeed * dt;
        }

        _freedClient?.sendTracking(
          pan: _yaw,
          tilt: _pitch,
          roll: _roll,
          // FreeD expects millimeters, ARCore outputs in meters
          x: _isArMode ? (_arX * 1000.0) : _gameX,
          y: _isArMode ? (_arY * 1000.0) : _gameY,
          z: _isArMode ? (_arZ * 1000.0) : _gameZ,
        );
      });

      setState(() {
        _isTracking = true;
        if (!_isArMode) {
          _showSettings = false; // Auto hide settings when starting tracking in Game mode
        }
      });
      print('[MainView _startTracking] Tracking sequence started successfully. _isTracking = true');
    } catch (e, stackTrace) {
      print('[MainView _startTracking] Exception caught during tracking startup: $e');
      print(stackTrace);
      setState(() {
        _errorMessage = 'Tracking startup error: $e';
        _isTracking = false;
      });
      _freedClient?.close();
      _freedClient = null;
      _remoteControlClient = null;
    }
  }

  void _stopTracking() {
    _accelerometerSub?.cancel();
    _gyroscopeSub?.cancel();
    _arPoseSub?.cancel();
    _trackingTimer?.cancel();
    _freedClient?.close();
    _freedClient = null;
    _remoteControlClient = null;
    setState(() {
      _isTracking = false;
    });
  }

  void _toggleTrackingMode() {
    if (!_isTracking) {
      setState(() {
        _isArMode = !_isArMode;
        if (!_isArMode) {
          _showSettings = false; // Hide settings automatically when selecting Game mode
        } else {
          _showSettings = true; // Auto show settings when exiting Game mode
        }
      });
      if (!_isArMode) {
        _startTracking(); // Auto-start tracking when entering Game mode
      }
      return;
    }

    // Toggle on the fly
    if (_isArMode) {
      // Switch from ARCore to Game Controls
      _arPoseSub?.cancel();
      _arPoseSub = null;
      setState(() {
        _isArMode = false;
        _showSettings = false; // Auto hide settings panel for full-screen Game Mode!
        // Seed game controls coordinates with current ARCore coordinates to prevent snap
        _gameX = _arX * 1000.0;
        _gameY = _arY * 1000.0;
        _gameZ = _arZ * 1000.0;
        _leftJoystickInput = Offset.zero;
        _elevationInput = 0.0;
        _leftTouchStart = null;
        _leftTouchCurrent = null;
        _isLeftDragging = false;
        _showControlDrawer = false;
      });
      print('[MainView] Switched from ARCore to Game Controls on the fly.');
    } else {
      // Switch from Game Controls to ARCore
      if (!_cameraPermissionGranted) {
        setState(() {
          _errorMessage = 'Camera permission required for ARCore tracking!';
        });
        return;
      }
      
      setState(() {
        _isArMode = true;
        _showSettings = true; // Auto show settings when exiting Game mode
        _leftTouchStart = null;
        _leftTouchCurrent = null;
        _isLeftDragging = false;
        _showControlDrawer = false;
      });

      print('[MainView] Subscribing to ARCore EventChannel for on-the-fly mode switch...');
      _arPoseSub = _arPoseChannel.receiveBroadcastStream().listen((dynamic data) {
        if (data is Map) {
          final tx = (data['x'] as num).toDouble();
          final ty = (data['y'] as num).toDouble();
          final tz = (data['z'] as num).toDouble();
          final yawVal = (data['yaw'] as num).toDouble();
          final pitchVal = (data['pitch'] as num).toDouble();
          final rollVal = (data['roll'] as num).toDouble();
          
          setState(() {
            _arX = tx;
            _arY = ty;
            _arZ = tz;
            _yaw = yawVal;
            _pitch = pitchVal;
            _roll = rollVal;
          });
        }
      }, onError: (err) {
        print('[ARCore EventChannel] Stream error: $err');
        setState(() {
          _errorMessage = 'ARCore Stream error: $err';
        });
      });
      print('[MainView] Switched from Game Controls to ARCore on the fly.');
    }
  }

  void _resetOrientation() {
    setState(() {
      _yaw = 0.0;
      _arX = 0.0;
      _arY = 0.0;
      _arZ = 0.0;
    });
  }

  // --- API controllers ---

  void _updateFocalLength(double value) {
    setState(() {
      _focalLength = value;
    });
    _remoteControlClient?.setFocalLength(value);
  }

  void _updateAperture(double value) {
    setState(() {
      _aperture = value;
    });
    _remoteControlClient?.setAperture(value);
  }

  void _updateFocusDistance(double value) {
    setState(() {
      _focusDistance = value;
    });
    _remoteControlClient?.setFocusDistance(value);
  }

  // --- UI components ---

  @override
  Widget build(BuildContext context) {
    final bool isStreamActive = _remoteRenderer.srcObject != null;
    final bool shouldShowArCore = _isTracking && _isArMode && _cameraPermissionGranted;
    
    // Debug print layout state
    print('[MainView build] isStreaming: $_isStreaming, isTracking: $_isTracking, isArMode: $_isArMode, cameraPermissionGranted: $_cameraPermissionGranted, shouldShowArCore: $shouldShowArCore');

    return Scaffold(
      backgroundColor: const Color(0xFF0D0E12),
      body: Stack(
        children: [
          // 1. WebRTC Viewport Stream or Placeholder background (rendered at bottom)
          Positioned.fill(
            child: isStreamActive
                ? RTCVideoView(
                    _remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                : _buildPlaceholderBackground(),
          ),

          // 2. Native ARCore platform view tracker (rendered on top of WebRTC stream, but invisible and touch-transparent)
          if (shouldShowArCore)
            Positioned.fill(
              child: IgnorePointer(
                child: AndroidView(
                  viewType: 'ar_core_tracker_view',
                ),
              ),
            ),

          // 3. Full-Screen Split Touch Zones (only in Game Controls Mode for camera fly/swipe orientation)
          if (!_showSettings && !_isArMode)
            Positioned.fill(
              child: Row(
                children: [
                  // Left Half: Movement Touchpad (Joystick behavior)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onPanStart: (details) {
                        setState(() {
                          _leftTouchStart = details.localPosition;
                          _leftTouchCurrent = details.localPosition;
                          _isLeftDragging = true;
                        });
                      },
                      onPanUpdate: (details) {
                        setState(() {
                          _leftTouchCurrent = details.localPosition;
                        });
                        final offset = _leftTouchCurrent! - _leftTouchStart!;
                        final distance = offset.distance;
                        const maxDrag = 60.0;
                        Offset normalized = offset;
                        if (distance > maxDrag) {
                          normalized = offset / distance * maxDrag;
                        }
                        // Update movement input vector (-1.0 to 1.0)
                        _leftJoystickInput = normalized / maxDrag;
                      },
                      onPanEnd: (_) {
                        setState(() {
                          _leftTouchStart = null;
                          _leftTouchCurrent = null;
                          _isLeftDragging = false;
                          _leftJoystickInput = Offset.zero;
                        });
                      },
                      child: Container(
                        color: Colors.transparent,
                        child: Stack(
                          children: [
                            // Visual anchor feedback for touch input
                            if (_isLeftDragging && _leftTouchStart != null && _leftTouchCurrent != null)
                              Positioned(
                                left: _leftTouchStart!.dx - 40,
                                top: _leftTouchStart!.dy - 40,
                                child: Container(
                                  width: 80,
                                  height: 80,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.3), width: 1.5),
                                    color: Colors.white.withValues(alpha: 0.02),
                                  ),
                                  child: Center(
                                    child: Transform.translate(
                                      offset: _leftTouchCurrent! - _leftTouchStart!,
                                      child: Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Colors.cyanAccent.withValues(alpha: 0.7),
                                          boxShadow: [
                                            BoxShadow(
                                              color: Colors.cyanAccent.withValues(alpha: 0.5),
                                              blurRadius: 8,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Right Half: Orientation Touchpad (Swipe looking behavior)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onPanUpdate: (details) {
                        setState(() {
                          // Drag delta directly rotates camera orientation
                          const sensitivity = 0.15;
                          _yaw += details.delta.dx * sensitivity;
                          _pitch -= details.delta.dy * sensitivity;
                          _pitch = _pitch.clamp(-85.0, 85.0); // Clamped to avoid flips
                        });
                      },
                      child: Container(
                        color: Colors.transparent,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // 4. Main overlay interface
          SafeArea(
            child: Stack(
              children: [
                // Top Status Bar
                Positioned(
                  top: 10,
                  left: 16,
                  right: 16,
                  child: _buildTopStatusBar(),
                ),

                // Settings glassmorphic dialog panel
                if (_showSettings)
                  Center(
                    child: _buildSettingsPanel(),
                  ),

                // Quick actions (Left side) - ONLY shown in AR mode when active
                if (!_showSettings && _isArMode)
                  Positioned(
                    left: 16,
                    top: 100,
                    bottom: 100,
                    child: _buildLeftActionsBar(),
                  ),

                // Exit button to go back to main mode - top right, always visible in Game Mode
                if (!_showSettings && !_isArMode)
                  Positioned(
                    right: 16,
                    top: 80,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.redAccent.withValues(alpha: 0.85),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                            side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                          ),
                          onPressed: () {
                            _toggleTrackingMode(); // Auto toggles to ARCore and shows settings
                          },
                          icon: const Icon(Icons.exit_to_app_rounded, size: 16),
                          label: const Text(
                            'EXIT GAME',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 0.5),
                          ),
                        ),
                      ),
                    ),
                  ),

                // Elevation controls (Boom UP/DOWN pill) on the left edge - only in Game Mode
                if (!_showSettings && !_isArMode)
                  Positioned(
                    left: 16,
                    bottom: 120,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF161A22).withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GestureDetector(
                                onTapDown: (_) => setState(() => _elevationInput = 1.0),
                                onTapUp: (_) => setState(() => _elevationInput = 0.0),
                                onTapCancel: () => setState(() => _elevationInput = 0.0),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.05),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.arrow_upward_rounded, color: Colors.cyanAccent, size: 20),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'BOOM',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.5),
                                  fontSize: 8,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 12),
                              GestureDetector(
                                onTapDown: (_) => setState(() => _elevationInput = -1.0),
                                onTapUp: (_) => setState(() => _elevationInput = 0.0),
                                onTapCancel: () => setState(() => _elevationInput = 0.0),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.05),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.arrow_downward_rounded, color: Colors.cyanAccent, size: 20),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Sliders overlay (Right side) - ONLY shown in AR mode directly
                if (!_showSettings && _isTracking && _isArMode)
                  Positioned(
                    right: 16,
                    top: 80,
                    bottom: 100,
                    child: _buildRightSlidersBar(),
                  ),

                // Sliding Control Drawer (Hides/Reveals Zoom/Iris/Focus sliders) - only in Game Mode
                if (!_showSettings && !_isArMode)
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeInOut,
                    right: _showControlDrawer ? 16 : -80,
                    top: 140,
                    bottom: 100,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Chevron Handle to toggle drawer slide
                        GestureDetector(
                          onTap: () {
                            setState(() {
                              _showControlDrawer = !_showControlDrawer;
                            });
                          },
                          child: Container(
                            width: 32,
                            height: 60,
                            decoration: BoxDecoration(
                              color: const Color(0xFF161A22).withValues(alpha: 0.85),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(16),
                                bottomLeft: Radius.circular(16),
                              ),
                              border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
                            ),
                            child: Icon(
                              _showControlDrawer ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
                              color: Colors.cyanAccent,
                              size: 20,
                            ),
                          ),
                        ),
                        // The sliders bar container
                        SizedBox(
                          width: 80,
                          height: double.infinity,
                          child: _buildRightSlidersBar(),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaceholderBackground() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E1B4B)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.03),
                border: Border.all(color: Colors.cyan.withValues(alpha: 0.2), width: 1.5),
              ),
              child: const Icon(
                Icons.videocam_off_rounded,
                size: 64,
                color: Colors.cyanAccent,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'NO ACTIVE VIEWPORT FEED',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: 16,
                fontWeight: FontWeight.w800,
                letterSpacing: 2.0,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Enter details in settings and connect the WebRTC stream.',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopStatusBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF161A22).withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _isStreaming ? Colors.greenAccent : Colors.redAccent,
                      boxShadow: [
                        BoxShadow(
                          color: _isStreaming ? Colors.greenAccent : Colors.redAccent,
                          blurRadius: 6,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _isStreaming ? 'LIVE' : 'OFFLINE',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.0,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    height: 16,
                    width: 1,
                    color: Colors.white.withValues(alpha: 0.2),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    _statusMessage,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 11,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () {
                  setState(() {
                    _showSettings = !_showSettings;
                  });
                },
                icon: Icon(
                  _showSettings ? Icons.close_rounded : Icons.settings_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLeftActionsBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF161A22).withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLeftIconButton(
                icon: Icons.sync_rounded,
                label: 'RESET',
                onPressed: _resetOrientation,
              ),
              const SizedBox(height: 16),
              _buildLeftIconButton(
                icon: _isTracking ? Icons.explore_rounded : Icons.explore_off_rounded,
                label: 'TRACK',
                color: _isTracking ? Colors.cyanAccent : Colors.white,
                onPressed: () {
                  if (_isTracking) {
                    _stopTracking();
                  } else {
                    _startTracking();
                  }
                },
              ),
              const SizedBox(height: 16),
              _buildLeftIconButton(
                icon: _isArMode ? Icons.videogame_asset_rounded : Icons.explore_rounded,
                label: _isArMode ? 'GAME' : 'ARCORE',
                color: _isArMode ? Colors.orangeAccent : Colors.cyanAccent,
                onPressed: _toggleTrackingMode,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLeftIconButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    Color color = Colors.white,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: onPressed,
          icon: Icon(icon, color: color, size: 24),
          style: IconButton.styleFrom(
            backgroundColor: Colors.white.withValues(alpha: 0.05),
            padding: const EdgeInsets.all(12),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.6),
            fontSize: 9,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildRightSlidersBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          width: 80,
          padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF161A22).withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _buildSliderContainer(
                label: 'ZOOM',
                value: _focalLength,
                min: 18.0,
                max: 200.0,
                suffix: 'mm',
                onChanged: _updateFocalLength,
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12.0),
                child: Divider(color: Colors.white10),
              ),
              _buildSliderContainer(
                label: 'IRIS',
                value: _aperture,
                min: 1.2,
                max: 22.0,
                suffix: 'f',
                onChanged: _updateAperture,
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12.0),
                child: Divider(color: Colors.white10),
              ),
              _buildSliderContainer(
                label: 'FOCUS',
                value: _focusDistance,
                min: 0.5,
                max: 30.0,
                suffix: 'm',
                onChanged: _updateFocusDistance,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSliderContainer({
    required String label,
    required double value,
    required double min,
    required double max,
    required String suffix,
    required ValueChanged<double> onChanged,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 10, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            '${value.toStringAsFixed(1)}$suffix',
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: SliderTheme(
                data: SliderThemeData(
                  trackHeight: 2,
                  activeTrackColor: Colors.cyanAccent,
                  inactiveTrackColor: Colors.white12,
                  thumbColor: Colors.white,
                  overlayColor: Colors.cyanAccent.withValues(alpha: 0.12),
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                ),
                child: Slider(
                  value: value,
                  min: min,
                  max: max,
                  onChanged: onChanged,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsPanel() {
    return SingleChildScrollView(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            width: math.min(MediaQuery.of(context).size.width * 0.85, 450),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: const Color(0xFF161A22).withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(Icons.settings_input_hdmi_rounded, color: Colors.cyanAccent),
                    const SizedBox(width: 10),
                    const Text(
                      'UNREAL VCAM SETTINGS',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const Spacer(),
                    if (_isStreaming || _isTracking)
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _showSettings = false;
                          });
                        },
                        child: Text(
                          'HIDE',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.5),
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_errorMessage.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.redAccent.withValues(alpha: 0.3)),
                    ),
                    child: Text(
                      _errorMessage,
                      style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                    ),
                  ),
                _buildSettingsField(
                  label: 'Workstation IP Address',
                  initialValue: _ipAddress,
                  onChanged: (val) => _ipAddress = val,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _buildSettingsField(
                        label: 'UDP Port (FreeD)',
                        initialValue: _udpPort,
                        onChanged: (val) => _udpPort = val,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildSettingsField(
                        label: 'HTTP Port (API)',
                        initialValue: _httpPort,
                        onChanged: (val) => _httpPort = val,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildSettingsField(
                        label: 'WebRTC Port (Stream)',
                        initialValue: _webrtcPort,
                        onChanged: (val) => _webrtcPort = val,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildSettingsField(
                  label: 'CineCameraComponent Path',
                  initialValue: _cameraPath,
                  onChanged: (val) => _cameraPath = val,
                ),
                const SizedBox(height: 16),
                
                // Tracking Mode Switcher Row
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'TRACKING MODE',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Row(
                      children: [
                        Text(
                          _isArMode ? 'ARCORE (6-DOF)' : 'GAME CONTROLS (6-DOF)',
                          style: const TextStyle(color: Colors.cyanAccent, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(width: 8),
                        Switch(
                          value: _isArMode,
                          activeThumbColor: Colors.cyanAccent,
                          inactiveThumbColor: Colors.grey,
                          onChanged: (val) {
                            _toggleTrackingMode();
                          },
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _isStreaming ? Colors.redAccent : Colors.cyanAccent,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: () {
                          if (_isStreaming) {
                            _stopStreaming();
                          } else {
                            _startStreaming();
                          }
                        },
                        icon: Icon(_isStreaming ? Icons.portable_wifi_off_rounded : Icons.wifi_tethering_rounded),
                        label: Text(
                          _isStreaming ? 'STOP STREAM' : 'START STREAM',
                          style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _isTracking ? Colors.redAccent : Colors.purpleAccent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: () {
                          if (_isTracking) {
                            _stopTracking();
                          } else {
                            _startTracking();
                          }
                        },
                        icon: Icon(_isTracking ? Icons.explore_off_rounded : Icons.explore_rounded),
                        label: Text(
                          _isTracking ? 'STOP TRACK' : 'START TRACK',
                          style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_isTracking) ...[
                  const SizedBox(height: 20),
                  const Divider(color: Colors.white10),
                  const SizedBox(height: 10),
                  Text(
                    _isArMode ? 'LIVE 6-DOF AR DIAGNOSTICS' : 'LIVE GAME DIAGNOSTICS',
                    style: const TextStyle(color: Colors.cyanAccent, fontSize: 10, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildDiagIndicator('PAN (YAW)', '${_yaw.toStringAsFixed(1)}°'),
                      _buildDiagIndicator('TILT (PITCH)', '${_pitch.toStringAsFixed(1)}°'),
                      _buildDiagIndicator('ROLL', '${_roll.toStringAsFixed(1)}°'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildDiagIndicator('POS X', '${(_isArMode ? _arX * 1000.0 : _gameX).toStringAsFixed(0)}mm'),
                      _buildDiagIndicator('POS Y', '${(_isArMode ? _arY * 1000.0 : _gameY).toStringAsFixed(0)}mm'),
                      _buildDiagIndicator('POS Z', '${(_isArMode ? _arZ * 1000.0 : _gameZ).toStringAsFixed(0)}mm'),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsField({
    required String label,
    required String initialValue,
    required ValueChanged<String> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.5),
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        TextFormField(
          initialValue: initialValue,
          onChanged: onChanged,
          style: const TextStyle(color: Colors.white, fontSize: 14),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            filled: true,
            fillColor: Colors.black.withValues(alpha: 0.3),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Colors.cyanAccent),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDiagIndicator(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 9),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}

// --- Custom Virtual Joystick Widget ---
class VirtualJoystick extends StatefulWidget {
  final ValueChanged<Offset> onJoystickChanged;
  final VoidCallback onJoystickStopped;
  final double radius;

  const VirtualJoystick({
    super.key,
    required this.onJoystickChanged,
    required this.onJoystickStopped,
    this.radius = 60.0,
  });

  @override
  State<VirtualJoystick> createState() => _VirtualJoystickState();
}

class _VirtualJoystickState extends State<VirtualJoystick> {
  Offset _dragPosition = Offset.zero;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanUpdate: (details) {
        final localPos = details.localPosition - Offset(widget.radius, widget.radius);
        final distance = localPos.distance;
        final maxDrag = widget.radius - 15.0;

        Offset normalizedPos = localPos;
        if (distance > maxDrag) {
          normalizedPos = localPos / distance * maxDrag;
        }

        setState(() {
          _dragPosition = normalizedPos;
        });

        // Emit normalized values (-1.0 to 1.0)
        widget.onJoystickChanged(normalizedPos / maxDrag);
      },
      onPanEnd: (details) {
        setState(() {
          _dragPosition = Offset.zero;
        });
        widget.onJoystickStopped();
      },
      child: Container(
        width: widget.radius * 2,
        height: widget.radius * 2,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.15), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.2),
              blurRadius: 10,
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned(
              left: widget.radius - 20.0 + _dragPosition.dx,
              top: widget.radius - 20.0 + _dragPosition.dy,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Colors.cyanAccent, Colors.blueAccent],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.cyanAccent.withValues(alpha: 0.3),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.4),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
