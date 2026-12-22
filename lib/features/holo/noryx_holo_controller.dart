import 'dart:math' as math;

/// Exact FSM visual states ported from E:\j2.0\NORYX\app\ui\animation_controller.py.
enum AssistantHoloState {
  idle,
  listening,
  capturingCommand,
  wakeDetected,
  verifyingOwner,
  recognisingSpeech,
  interpretingCommand,
  waitingForConfirmation,
  executing,
  speaking,
  paused,
  microphoneOff,
  error,
}

/// Optional sub-activity modifiers matching desktop j2.0.
enum HoloSubActivity {
  none,
  fileSearch,
  localUpload,
  taskCompleted,
}

/// Interpolated visual parameters consumed each frame by [NoryxHoloEntity].
class HoloVisualParams {
  HoloVisualParams({
    this.coreGlow = 0.85,
    this.shellBrightness = 0.82,
    this.rotationSpeed = 0.09,
    this.orbitalSpeedMult = 1.0,
    this.filamentEnergy = 0.65,
    this.radialWave = 0.0,
    this.inwardFlow = 0.0,
    this.outwardPulse = 0.0,
    this.scanIntensity = 0.0,
    this.ringSequence = 0.0,
    this.transferStream = 0.0,
    this.warningMix = 0.0,
    this.mutedDim = 0.0,
    this.ringAlignment = 0.0,
    this.breathPhase = 0.0,
    this.scanPhase = 0.0,
    this.pulsePhase = 0.0,
    this.audioEnergy = 0.0,
    this.ttsAmplitude = 0.0,
  });

  double coreGlow;
  double shellBrightness;
  double rotationSpeed;
  double orbitalSpeedMult;
  double filamentEnergy;
  double radialWave;
  double inwardFlow;
  double outwardPulse;
  double scanIntensity;
  double ringSequence;
  double transferStream;
  double warningMix;
  double mutedDim;
  double ringAlignment;
  double breathPhase;
  double scanPhase;
  double pulsePhase;
  double audioEnergy;
  double ttsAmplitude;

  HoloVisualParams copy() => HoloVisualParams(
        coreGlow: coreGlow,
        shellBrightness: shellBrightness,
        rotationSpeed: rotationSpeed,
        orbitalSpeedMult: orbitalSpeedMult,
        filamentEnergy: filamentEnergy,
        radialWave: radialWave,
        inwardFlow: inwardFlow,
        outwardPulse: outwardPulse,
        scanIntensity: scanIntensity,
        ringSequence: ringSequence,
        transferStream: transferStream,
        warningMix: warningMix,
        mutedDim: mutedDim,
        ringAlignment: ringAlignment,
        breathPhase: breathPhase,
        scanPhase: scanPhase,
        pulsePhase: pulsePhase,
        audioEnergy: audioEnergy,
        ttsAmplitude: ttsAmplitude,
      );
}

/// Smoothly maps real assistant states and measured audio signals to [HoloVisualParams].
class NoryxHoloController {
  AssistantHoloState _state = AssistantHoloState.idle;
  HoloSubActivity _subActivity = HoloSubActivity.none;
  double _audioEnergy = 0.0;
  double _ttsAmplitude = 0.0;
  final HoloVisualParams _current = HoloVisualParams();
  double _time = 0.0;

  AssistantHoloState get state => _state;

  void setState(AssistantHoloState state, [HoloSubActivity subActivity = HoloSubActivity.none]) {
    _state = state;
    _subActivity = subActivity;
  }

  void setAudioEnergy(double level) {
    _audioEnergy = level.clamp(0.0, 1.0);
  }

  void setTtsAmplitude(double level) {
    _ttsAmplitude = level.clamp(0.0, 1.0);
  }

  HoloVisualParams snapshot() => _current.copy();

  HoloVisualParams step(double dtRaw) {
    final dt = dtRaw.clamp(0.001, 0.1);
    _time += dt;

    _current.audioEnergy += (_audioEnergy - _current.audioEnergy) * math.min(1.0, dt * 14.0);
    _current.ttsAmplitude += (_ttsAmplitude - _current.ttsAmplitude) * math.min(1.0, dt * 18.0);

    final target = _targetForState(_state, _subActivity, _current.audioEnergy, _current.ttsAmplitude);
    final blend = math.min(1.0, dt * 10.0);

    _current.coreGlow += (target.coreGlow - _current.coreGlow) * blend;
    _current.shellBrightness += (target.shellBrightness - _current.shellBrightness) * blend;
    _current.rotationSpeed += (target.rotationSpeed - _current.rotationSpeed) * blend;
    _current.orbitalSpeedMult += (target.orbitalSpeedMult - _current.orbitalSpeedMult) * blend;
    _current.filamentEnergy += (target.filamentEnergy - _current.filamentEnergy) * blend;
    _current.radialWave += (target.radialWave - _current.radialWave) * blend;
    _current.inwardFlow += (target.inwardFlow - _current.inwardFlow) * blend;
    _current.outwardPulse += (target.outwardPulse - _current.outwardPulse) * blend;
    _current.scanIntensity += (target.scanIntensity - _current.scanIntensity) * blend;
    _current.ringSequence += (target.ringSequence - _current.ringSequence) * blend;
    _current.transferStream += (target.transferStream - _current.transferStream) * blend;
    _current.warningMix += (target.warningMix - _current.warningMix) * blend;
    _current.mutedDim += (target.mutedDim - _current.mutedDim) * blend;
    _current.ringAlignment += (target.ringAlignment - _current.ringAlignment) * blend;

    _current.breathPhase = (_time * 1.45) % (2.0 * math.pi);
    _current.scanPhase = (_time * 1.95) % 2.0;
    _current.pulsePhase = (_time * 2.35) % 1.0;
    return _current.copy();
  }

  static HoloVisualParams _targetForState(
    AssistantHoloState state,
    HoloSubActivity sub,
    double audioEnergy,
    double ttsAmp,
  ) {
    switch (state) {
      case AssistantHoloState.idle:
        return HoloVisualParams(
          coreGlow: 0.88,
          shellBrightness: 0.86,
          rotationSpeed: 0.095,
          orbitalSpeedMult: 1.18,
          filamentEnergy: 0.68,
        );
      case AssistantHoloState.listening:
      case AssistantHoloState.capturingCommand:
        return HoloVisualParams(
          coreGlow: 0.98 + 0.48 * audioEnergy,
          shellBrightness: 0.92 + 0.22 * audioEnergy,
          rotationSpeed: 0.14 + 0.12 * audioEnergy,
          orbitalSpeedMult: 1.45 + 0.95 * audioEnergy,
          filamentEnergy: 0.84 + 0.44 * audioEnergy,
          radialWave: 0.28 + 0.85 * audioEnergy,
        );
      case AssistantHoloState.wakeDetected:
        return HoloVisualParams(
          coreGlow: 1.42,
          shellBrightness: 1.16,
          rotationSpeed: 0.24,
          orbitalSpeedMult: 2.55,
          filamentEnergy: 1.22,
          scanIntensity: 0.95,
          ringAlignment: 0.92,
        );
      case AssistantHoloState.verifyingOwner:
        return HoloVisualParams(
          coreGlow: 1.12,
          shellBrightness: 0.92,
          rotationSpeed: 0.12,
          orbitalSpeedMult: 1.40,
          filamentEnergy: 0.88,
          scanIntensity: 1.0,
          ringAlignment: 0.45,
        );
      case AssistantHoloState.recognisingSpeech:
        return HoloVisualParams(
          coreGlow: 1.18,
          shellBrightness: 0.88,
          rotationSpeed: 0.14,
          orbitalSpeedMult: 1.60,
          filamentEnergy: 1.02,
          inwardFlow: 1.0,
        );
      case AssistantHoloState.interpretingCommand:
        return HoloVisualParams(
          coreGlow: 1.22,
          shellBrightness: 0.94,
          rotationSpeed: 0.16,
          orbitalSpeedMult: 1.85,
          filamentEnergy: 1.12,
          inwardFlow: 0.45,
          ringSequence: 0.55,
        );
      case AssistantHoloState.waitingForConfirmation:
        return HoloVisualParams(
          coreGlow: 1.05,
          shellBrightness: 0.92,
          rotationSpeed: 0.09,
          orbitalSpeedMult: 1.15,
          filamentEnergy: 0.82,
          ringSequence: 0.35,
        );
      case AssistantHoloState.executing:
        if (sub == HoloSubActivity.fileSearch) {
          return HoloVisualParams(
            coreGlow: 1.15,
            shellBrightness: 0.96,
            rotationSpeed: 0.17,
            orbitalSpeedMult: 1.9,
            filamentEnergy: 1.0,
            ringSequence: 1.0,
          );
        }
        if (sub == HoloSubActivity.localUpload) {
          return HoloVisualParams(
            coreGlow: 1.20,
            shellBrightness: 0.95,
            rotationSpeed: 0.15,
            orbitalSpeedMult: 1.7,
            filamentEnergy: 1.05,
            transferStream: 1.0,
          );
        }
        if (sub == HoloSubActivity.taskCompleted) {
          return HoloVisualParams(
            coreGlow: 1.26,
            shellBrightness: 1.08,
            rotationSpeed: 0.10,
            orbitalSpeedMult: 1.15,
            filamentEnergy: 0.95,
            outwardPulse: 0.65,
          );
        }
        return HoloVisualParams(
          coreGlow: 1.25,
          shellBrightness: 1.02,
          rotationSpeed: 0.16,
          orbitalSpeedMult: 1.8,
          filamentEnergy: 1.08,
          outwardPulse: 1.0,
        );
      case AssistantHoloState.speaking:
        return HoloVisualParams(
          coreGlow: 0.96 + 0.62 * ttsAmp,
          shellBrightness: 0.90 + 0.30 * ttsAmp,
          rotationSpeed: 0.12 + 0.09 * ttsAmp,
          orbitalSpeedMult: 1.35 + 0.80 * ttsAmp,
          filamentEnergy: 0.76 + 0.62 * ttsAmp,
          outwardPulse: 0.25 + 0.78 * ttsAmp,
        );
      case AssistantHoloState.paused:
        return HoloVisualParams(
          coreGlow: 0.52,
          shellBrightness: 0.48,
          rotationSpeed: 0.03,
          orbitalSpeedMult: 0.38,
          filamentEnergy: 0.35,
          mutedDim: 0.45,
        );
      case AssistantHoloState.microphoneOff:
        return HoloVisualParams(
          coreGlow: 0.38,
          shellBrightness: 0.32,
          rotationSpeed: 0.018,
          orbitalSpeedMult: 0.20,
          filamentEnergy: 0.24,
          mutedDim: 0.85,
        );
      case AssistantHoloState.error:
        return HoloVisualParams(
          coreGlow: 0.58,
          shellBrightness: 0.55,
          rotationSpeed: 0.025,
          orbitalSpeedMult: 0.25,
          filamentEnergy: 0.42,
          warningMix: 0.85,
        );
    }
  }
}
