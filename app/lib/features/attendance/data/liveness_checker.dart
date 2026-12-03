// On-device face check for attendance selfies. ML Kit runs on Android and iOS only; on the web
// and desktop it is skipped and the server marks the clock-in "liveness_unverified" for review.
import 'face_reading.dart';
import 'liveness_checker_stub.dart' if (dart.library.io) 'liveness_checker_mlkit.dart' as impl;

export 'face_reading.dart';

/// Whether the face check can run on this device.
bool get livenessSupported => impl.livenessSupported;

/// Faces, head turn and eyes in the photo at [path]; null when the check can't run here.
Future<FaceReading?> readFace(String path) => impl.readFace(path);

Future<void> closeFaceDetector() => impl.closeFaceDetector();
