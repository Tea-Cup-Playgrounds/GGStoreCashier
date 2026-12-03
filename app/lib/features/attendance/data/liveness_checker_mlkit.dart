import 'dart:io' show Platform;

import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'face_reading.dart';

bool get livenessSupported => Platform.isAndroid || Platform.isIOS;

FaceDetector? _detector;

Future<FaceReading?> readFace(String path) async {
  if (!livenessSupported) return null;
  _detector ??= FaceDetector(options: FaceDetectorOptions(enableClassification: true, performanceMode: FaceDetectorMode.accurate));
  final faces = await _detector!.processImage(InputImage.fromFilePath(path));
  if (faces.isEmpty) return const FaceReading(faces: 0);
  // The largest face is the person in front of the camera.
  final face = faces.reduce((a, b) => a.boundingBox.width * a.boundingBox.height >= b.boundingBox.width * b.boundingBox.height ? a : b);
  return FaceReading(faces: faces.length, yaw: face.headEulerAngleY, leftEye: face.leftEyeOpenProbability, rightEye: face.rightEyeOpenProbability);
}

Future<void> closeFaceDetector() async {
  await _detector?.close();
  _detector = null;
}
