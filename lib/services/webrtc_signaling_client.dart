import 'dart:convert';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class WebRTCSignalingClient {
  final String ipAddress;
  final String port; // e.g. '8888' or '80'
  WebSocketChannel? _channel;
  RTCPeerConnection? _peerConnection;
  bool _isConnected = false;

  // Callbacks for UI interaction
  final Function(MediaStream stream)? onRemoteStream;
  final Function(String status)? onStatusUpdate;
  final Function(String error)? onError;

  WebRTCSignalingClient({
    required this.ipAddress,
    this.port = '80', // Default Pixel Streaming port is 80 (or 8888)
    this.onRemoteStream,
    this.onStatusUpdate,
    this.onError,
  });

  bool get isConnected => _isConnected;

  /// Starts connection to the signaling server and starts WebRTC negotiation.
  Future<void> connect() async {
    final wsUrl = 'ws://$ipAddress:$port';
    print('[WebRTC Signaling] Connecting to signaling server at $wsUrl...');
    onStatusUpdate?.call('Connecting to signaling server at $wsUrl...');

    try {
      _channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      _isConnected = true;

      _channel!.stream.listen(
        (message) {
          print('[WebRTC Signaling] WebSocket message received: $message');
          _onMessageReceived(message);
        },
        onDone: () {
          print('[WebRTC Signaling] WebSocket connection closed.');
          _onConnectionClosed();
        },
        onError: (err) {
          print('[WebRTC Signaling] WebSocket error: $err');
          _onConnectionError(err.toString());
        },
      );

      // 1. Initial request to list connected streamers
      print('[WebRTC Signaling] Sending listStreamers request...');
      _sendJson({'type': 'listStreamers'});
      onStatusUpdate?.call('Connected. Requesting streamers...');
    } catch (e) {
      print('[WebRTC Signaling] Connection exception: $e');
      _onConnectionError(e.toString());
    }
  }

  void _sendJson(Map<String, dynamic> json) {
    if (_channel != null) {
      final data = jsonEncode(json);
      print('[WebRTC Signaling] Sending: $data');
      _channel!.sink.add(data);
    } else {
      print('[WebRTC Signaling] Cannot send (channel is null): $json');
    }
  }

  void _onMessageReceived(dynamic rawMessage) async {
    try {
      final String messageStr;
      if (rawMessage is String) {
        messageStr = rawMessage;
      } else if (rawMessage is List<int>) {
        messageStr = utf8.decode(rawMessage);
      } else {
        messageStr = rawMessage.toString();
      }
      
      final Map<String, dynamic> message = jsonDecode(messageStr);
      final String? type = message['type'];
      print('[WebRTC Signaling] Parsed message type: $type');

      switch (type) {
        case 'config':
          // Optional server config options
          print('[WebRTC Signaling] Config received: $message');
          onStatusUpdate?.call('Received configuration.');
          break;

        case 'streamerList':
          final List<dynamic> ids = message['ids'] ?? [];
          print('[WebRTC Signaling] Streamer list: $ids');
          if (ids.isNotEmpty) {
            final streamerId = ids.first;
            onStatusUpdate?.call('Subscribing to Streamer: $streamerId...');
            _sendJson({
              'type': 'subscribe',
              'streamerId': streamerId.toString(),
            });
          } else {
            onStatusUpdate?.call('No active streamers. Run Unreal Engine with Pixel Streaming enabled.');
          }
          break;

        case 'offer':
          print('[WebRTC Signaling] Offer received, setting up peer connection...');
          final String sdp = message['sdp'];
          await _setupPeerConnection(sdp);
          break;

        case 'iceCandidate':
          print('[WebRTC Signaling] ICE Candidate received...');
          final candidateData = message['candidate'];
          if (_peerConnection != null && candidateData != null) {
            final candidate = RTCIceCandidate(
              candidateData['candidate'],
              candidateData['sdpMid'],
              candidateData['sdpMLineIndex'],
            );
            await _peerConnection!.addCandidate(candidate);
          }
          break;

        case 'playerCount':
          print('[WebRTC Signaling] Player count message: $message');
          // Just diagnostic information
          break;

        default:
          print('[WebRTC Signaling] Unknown message type: $type');
          // Unknown message type
          break;
      }
    } catch (e) {
      print('[WebRTC Signaling] Error parsing message: $e');
      onError?.call('Error processing signaling message: $e');
    }
  }

  Future<void> _setupPeerConnection(String offerSdp) async {
    try {
      // Standard configuration for WebRTC
      final configuration = {
        'sdpSemantics': 'unified-plan',
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
        ],
      };

      // Create Peer Connection
      _peerConnection = await createPeerConnection(configuration, {});

      // Set up listeners
      _peerConnection!.onIceCandidate = (candidate) {
        _sendJson({
          'type': 'iceCandidate',
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          }
        });
      };

      _peerConnection!.onTrack = (event) {
        print('[WebRTC Signaling] onTrack: kind=${event.track.kind}, streams=${event.streams.length}');
        if (event.streams.isNotEmpty && event.track.kind == 'video') {
          onRemoteStream?.call(event.streams.first);
          onStatusUpdate?.call('Video stream connected!');
        }
      };

      _peerConnection!.onIceConnectionState = (state) {
        if (state == RTCIceConnectionState.RTCIceConnectionStateConnected) {
          onStatusUpdate?.call('P2P connection fully established.');
        } else if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
          onStatusUpdate?.call('P2P connection disconnected.');
        }
      };

      // Set Remote Description (the SDP offer from Unreal Engine)
      final description = RTCSessionDescription(offerSdp, 'offer');
      await _peerConnection!.setRemoteDescription(description);

      // Create SDP Answer
      onStatusUpdate?.call('Generating SDP Answer...');
      final answer = await _peerConnection!.createAnswer({});
      await _peerConnection!.setLocalDescription(answer);

      // Send Answer back
      _sendJson({
        'type': 'answer',
        'sdp': answer.sdp,
      });

      onStatusUpdate?.call('Answer sent. Establishing stream...');
    } catch (e) {
      onError?.call('Failed to setup WebRTC Peer Connection: $e');
    }
  }

  void _onConnectionClosed() {
    _isConnected = false;
    onStatusUpdate?.call('Connection to signaling server closed.');
    dispose();
  }

  void _onConnectionError(String error) {
    _isConnected = false;
    onError?.call('Signaling Server connection error: $error');
    dispose();
  }

  /// Disposes connections and stops the stream.
  void dispose() {
    _channel?.sink.close();
    _channel = null;
    _peerConnection?.close();
    _peerConnection = null;
    _isConnected = false;
  }
}
