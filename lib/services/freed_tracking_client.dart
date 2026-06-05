import 'dart:io';
import 'dart:typed_data';

class FreeDTrackingClient {
  String ipAddress;
  int port;
  RawDatagramSocket? _socket;

  FreeDTrackingClient({
    required this.ipAddress,
    this.port = 40000,
  });

  /// Binds the UDP socket to start transmitting data.
  Future<void> connect() async {
    _socket?.close();
    _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  }

  /// Sends a single FreeD D1 29-byte tracking packet containing position and orientation.
  /// 
  /// - [pan], [tilt], [roll]: Orientation values in degrees.
  /// - [x], [y], [z]: Spatial translation positions in millimeters.
  void sendTracking({
    required double pan,
    required double tilt,
    required double roll,
    required double x,
    required double y,
    required double z,
  }) {
    if (_socket == null) return;

    final packet = Uint8List(29);
    packet[0] = 0xD1; // Header
    packet[1] = 0x01; // Camera ID

    // Scale angles: angle_deg * 32768 * 64
    final pVal = (pan * 32768 * 64).round() & 0xFFFFFF;
    final tVal = (tilt * 32768 * 64).round() & 0xFFFFFF;
    final rVal = (roll * 32768 * 64).round() & 0xFFFFFF;

    // Scale positions: pos_mm * 64
    final xVal = (x * 64).round() & 0xFFFFFF;
    final yVal = (y * 64).round() & 0xFFFFFF;
    final zVal = (z * 64).round() & 0xFFFFFF;

    // Pack 24-bit values (Big Endian)
    // FreeD D1 layout: bytes 2-4 = Pitch (Tilt), bytes 5-7 = Yaw (Pan), bytes 8-10 = Roll,
    // bytes 11-13 = Z position, bytes 14-16 = Y position, bytes 17-19 = X position.
    _pack24(packet, 2, tVal); // Pitch (Tilt)
    _pack24(packet, 5, pVal); // Yaw (Pan)
    _pack24(packet, 8, rVal); // Roll
    _pack24(packet, 11, zVal); // Z Position
    _pack24(packet, 14, yVal); // Y Position
    _pack24(packet, 17, xVal); // X Position

    // Zoom and Focus (16-bit each, set to 0 as they're controlled via Web Remote Control)
    packet[20] = 0x00;
    packet[21] = 0x00;
    packet[22] = 0x00;
    packet[23] = 0x00;

    // Reserved / Spare Bytes
    packet[24] = 0x00;
    packet[25] = 0x00;
    packet[26] = 0x00;
    packet[27] = 0x00;

    // Checksum calculation: (256 - (sum of first 28 bytes % 256)) % 256
    int sum = 0;
    for (int i = 0; i < 28; i++) {
      sum += packet[i];
    }
    packet[28] = (256 - (sum % 256)) % 256;

    try {
      _socket!.send(packet, InternetAddress(ipAddress), port);
    } catch (e) {
      // Catch socket exceptions gracefully (e.g. if network interface goes down)
    }
  }

  void _pack24(Uint8List packet, int offset, int value) {
    packet[offset] = (value >> 16) & 0xFF;
    packet[offset + 1] = (value >> 8) & 0xFF;
    packet[offset + 2] = value & 0xFF;
  }

  /// Closes the socket connection.
  void close() {
    _socket?.close();
    _socket = null;
  }
}
