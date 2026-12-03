/// What the face detector saw in one photo.
class FaceReading {
  final int faces;

  /// Head turn left/right in degrees (0 = looking straight at the camera).
  final double? yaw;
  final double? leftEye;
  final double? rightEye;

  const FaceReading({required this.faces, this.yaw, this.leftEye, this.rightEye});

  double? get eyesOpen => leftEye == null || rightEye == null ? null : (leftEye! + rightEye!) / 2;
}
