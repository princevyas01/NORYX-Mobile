import '../models/noryx_state.dart';

class VoiceAuthService {
  /// Deliberately fail closed until a supported speaker embedding model,
  /// enrollment pipeline, encrypted profile format and calibrated threshold
  /// have been installed and verified on the target handset.
  Future<bool> get isOperational async => false;

  Future<bool> enrollFromGuidedSamples() async {
    throw StateError('Owner voice enrollment is unavailable: the speaker model and calibrated verification runtime are not installed.');
  }

  Future<bool> verifyUtterance(List<double> samples, {required ModelRole modelRole}) async {
    throw StateError('Owner voice verification is unavailable. Commands requiring authentication must be rejected.');
  }
}
