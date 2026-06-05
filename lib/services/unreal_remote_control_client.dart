import 'package:dio/dio.dart';

class UnrealRemoteControlClient {
  String ipAddress;
  String port;
  String cameraComponentPath;
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 3),
    receiveTimeout: const Duration(seconds: 3),
  ));

  UnrealRemoteControlClient({
    required this.ipAddress,
    this.port = '30010',
    required this.cameraComponentPath,
  });

  String get baseUrl => 'http://$ipAddress:$port';

  /// Check if the Web Remote Control API is reachable.
  Future<bool> checkConnection() async {
    try {
      final response = await _dio.get('$baseUrl/remote/info');
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  /// Sets a property on the CineCameraComponent.
  ///
  /// Examples of [propertyName]:
  /// - 'CurrentFocalLength' (double)
  /// - 'CurrentAperture' (double)
  /// - 'FocusSettings' (Map or nested structure)
  Future<bool> setProperty(String propertyName, dynamic value) async {
    try {
      final response = await _dio.put(
        '$baseUrl/remote/object/property',
        data: {
          'objectPath': cameraComponentPath,
          'propertyName': propertyName,
          'propertyValue': value,
        },
      );
      print('[Remote Control] Set $propertyName to $value. Status: ${response.statusCode}, Response: ${response.data}');
      return response.statusCode == 200;
    } catch (e) {
      print('[Remote Control] Failed to set $propertyName to $value: $e');
      return false;
    }
  }

  /// Helper to set focal length (Zoom)
  Future<bool> setFocalLength(double focalLength) async {
    return setProperty('CurrentFocalLength', focalLength);
  }

  /// Helper to set aperture (Depth of Field)
  Future<bool> setAperture(double aperture) async {
    return setProperty('CurrentAperture', aperture);
  }

  /// Helper to set manual focus distance.
  ///
  /// Note: Unreal's CineCameraComponent stores focus distance inside the
  /// 'FocusSettings' struct. We can set the FocusSettings manual focus distance by
  /// setting the property 'FocusSettings' with the subfield, or setting the nested path.
  Future<bool> setFocusDistance(double distance) async {
    // In Unreal Engine, FocusSettings has a property 'ManualFocusDistance'
    // To set a struct member, we can pass a map that matches the struct properties,
    // or try setting 'FocusSettings.ManualFocusDistance' if nested access is supported.
    // The safest way is to update FocusSettings with the ManualFocusDistance key.
    return setProperty('FocusSettings', {
      'ManualFocusDistance': distance,
    });
  }
}
