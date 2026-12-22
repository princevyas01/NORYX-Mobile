import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/navigation/noryx_route_observer.dart';
import 'noryx_holo_controller.dart';
import 'noryx_holo_dataset.dart';

/// Pure GPU-accelerated Flutter port of NORYX j2.0's molten-gold 3D particle entity.
///
/// Key performance properties (replacing the old 384x384 CPU pixel buffer):
/// - Zero per-frame CPU rasterization, zero `decodeImageFromPixels`, zero GC churn.
/// - Native-DPI crisp additive (`BlendMode.plus`) `drawRawPoints` particles +
///   soft volumetric bloom layer + GPU `RadialGradient` obsidian eye aperture.
/// - Driven by a `ChangeNotifier` repaint handle inside `RepaintBoundary`
///   (zero `setState` widget rebuilds per frame).
/// - Automatically pauses its `Ticker` when inactive, covered by another route,
///   in a non-visible `IndexedStack` tab (`TickerMode`), or backgrounded.
class NoryxHoloEntity extends StatefulWidget {
  const NoryxHoloEntity({
    super.key,
    this.size = 240,
    this.state = AssistantHoloState.idle,
    this.subActivity = HoloSubActivity.none,
    this.audioEnergy = 0.0,
    this.ttsAmplitude = 0.0,
    this.stateListenable,
    this.energyListenable,
    this.active = true,
  });

  final double size;
  final AssistantHoloState state;
  final HoloSubActivity subActivity;
  final double audioEnergy;
  final double ttsAmplitude;
  final ValueListenable<AssistantHoloState>? stateListenable;
  final ValueListenable<double>? energyListenable;
  final bool active;

  @override
  State<NoryxHoloEntity> createState() => _NoryxHoloEntityState();
}

class _NoryxHoloEntityState extends State<NoryxHoloEntity>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  late final HologramDataset _ds = HologramDataset.shared;
  late final NoryxHoloController _controller = NoryxHoloController();
  late final Ticker _ticker;
  late final _HoloRepaintNotifier _repaint = _HoloRepaintNotifier();
  late final _HoloFrameState _frame;

  Route<dynamic>? _subscribedRoute;
  bool _routeCovered = false;
  bool _appResumed = true;
  bool _tickerModeEnabled = true;
  Duration _lastElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _frame = _HoloFrameState(_ds);
    _controller.setState(
      widget.stateListenable?.value ?? widget.state,
      widget.subActivity,
    );
    _controller.setAudioEnergy(widget.energyListenable?.value ?? widget.audioEnergy);
    _controller.setTtsAmplitude(widget.ttsAmplitude);
    _frame.params = _controller.snapshot();
    _ticker = createTicker(_onTick);
    widget.stateListenable?.addListener(_syncFromListenables);
    widget.energyListenable?.addListener(_syncFromListenables);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      if (_subscribedRoute != null) noryxRouteObserver.unsubscribe(this);
      _subscribedRoute = route;
      noryxRouteObserver.subscribe(this, route);
    }
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant NoryxHoloEntity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stateListenable != widget.stateListenable) {
      oldWidget.stateListenable?.removeListener(_syncFromListenables);
      widget.stateListenable?.addListener(_syncFromListenables);
    }
    if (oldWidget.energyListenable != widget.energyListenable) {
      oldWidget.energyListenable?.removeListener(_syncFromListenables);
      widget.energyListenable?.addListener(_syncFromListenables);
    }
    _controller.setState(
      widget.stateListenable?.value ?? widget.state,
      widget.subActivity,
    );
    _controller.setAudioEnergy(widget.energyListenable?.value ?? widget.audioEnergy);
    _controller.setTtsAmplitude(widget.ttsAmplitude);
    _syncTickerState();
  }

  void _syncFromListenables() {
    _controller.setState(
      widget.stateListenable?.value ?? widget.state,
      widget.subActivity,
    );
    _controller.setAudioEnergy(widget.energyListenable?.value ?? widget.audioEnergy);
  }

  @override
  void didPushNext() {
    _routeCovered = true;
    _syncTickerState();
  }

  @override
  void didPopNext() {
    _routeCovered = false;
    _syncTickerState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    _syncTickerState();
  }

  bool get _shouldAnimate =>
      mounted && widget.active && _tickerModeEnabled && !_routeCovered && _appResumed;

  void _syncTickerState() {
    if (_shouldAnimate) {
      if (!_ticker.isActive) {
        _lastElapsed = Duration.zero;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!_shouldAnimate) {
      _ticker.stop();
      return;
    }
    final dt = _lastElapsed == Duration.zero
        ? 1.0 / 60.0
        : ((elapsed - _lastElapsed).inMicroseconds / 1e6).clamp(0.001, 0.05);
    _lastElapsed = elapsed;

    final p = _controller.step(dt);
    _frame.params = p;
    _frame.baseAngle += p.rotationSpeed * dt;
    const speeds = [0.14, -0.11, 0.19, -0.24];
    for (var i = 0; i < 4; i++) {
      _frame.orbitAngles[i] += dt * p.orbitalSpeedMult * speeds[i];
    }
    _repaint.pulse();
  }

  @override
  void dispose() {
    widget.stateListenable?.removeListener(_syncFromListenables);
    widget.energyListenable?.removeListener(_syncFromListenables);
    noryxRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: CustomPaint(
          isComplex: true,
          willChange: true,
          painter: _HoloGpuPainter(
            dataset: _ds,
            frame: _frame,
            repaint: _repaint,
          ),
        ),
      ),
    );
  }
}

class _HoloRepaintNotifier extends ChangeNotifier {
  void pulse() => notifyListeners();
}

/// Reusable preallocated geometry scratch buffers — zero allocations per frame.
class _HoloFrameState {
  _HoloFrameState(HologramDataset ds)
      : glowPts = Float32List(ds.pointCount * 2),
        midPts = Float32List(ds.pointCount * 2),
        hotPts = Float32List(ds.pointCount * 2),
        dimPts = Float32List(ds.pointCount * 2),
        scanPts = Float32List(64 * 4),
        lineBuckets = List<Float32List>.generate(6, (_) => Float32List(ds.lineCount * 4));

  HoloVisualParams params = HoloVisualParams();
  double baseAngle = 0.0;
  final Float32List orbitAngles = Float32List(4);

  final Float32List rotMat = Float32List(9);
  final Float32List orbCa = Float32List(4);
  final Float32List orbSa = Float32List(4);
  final Float32List orbCw = Float32List(4);
  final Float32List orbSw = Float32List(4);

  final Float32List glowPts;
  final Float32List midPts;
  final Float32List hotPts;
  final Float32List dimPts;
  final Float32List scanPts;
  final List<Float32List> lineBuckets;
  final List<int> lineLens = List<int>.filled(6, 0);
}

class _HoloGpuPainter extends CustomPainter {
  _HoloGpuPainter({
    required this.dataset,
    required this.frame,
    required Listenable repaint,
  }) : super(repaint: repaint);

  static const double _camDist = 3.1;
  static const double _twoPi = 2.0 * math.pi;

  final HologramDataset dataset;
  final _HoloFrameState frame;

  // Reusable Paint instances (zero per-frame Paint allocations).
  final Paint _coronaPaint = Paint()..blendMode = BlendMode.plus;
  final Paint _pupilPaint = Paint();
  final Paint _glowPtPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..blendMode = BlendMode.plus;
  final Paint _dimPtPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..blendMode = BlendMode.plus;
  final Paint _midPtPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..blendMode = BlendMode.plus;
  final Paint _hotPtPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..blendMode = BlendMode.plus;
  final Paint _scanPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..blendMode = BlendMode.plus;
  final List<Paint> _linePaints = List<Paint>.generate(
    6,
    (_) => Paint()
      ..strokeCap = StrokeCap.round
      ..blendMode = BlendMode.plus,
  );

  // Cache shaders for a given side/center so gradients aren't rebuilt each frame.
  double _cachedSide = -1.0;
  double _cachedCx = -1.0;
  double _cachedCy = -1.0;
  double _cachedWarn = -1.0;
  ui.Shader? _coronaShader;
  ui.Shader? _pupilShader;

  void _ensureShaders(double side, double cx, double cy, double radius, double warn) {
    if (side == _cachedSide && cx == _cachedCx && cy == _cachedCy && (warn - _cachedWarn).abs() < 0.02) {
      return;
    }
    _cachedSide = side;
    _cachedCx = cx;
    _cachedCy = cy;
    _cachedWarn = warn;

    final gScale = 1.0 - 0.34 * warn;
    final bScale = 1.0 - 0.52 * warn;
    Color gold(int r, int g, int b, int a) => Color.fromARGB(
          a,
          r,
          (g * gScale).toInt().clamp(0, 255),
          (b * bScale).toInt().clamp(0, 255),
        );

    final center = Offset(cx, cy);
    // Volumetric inner corona + bright molten-gold torus ring + subtle outer rim
    _coronaShader = ui.Gradient.radial(
      center,
      radius * 1.04,
      [
        gold(12, 6, 1, 0),
        gold(255, 226, 134, 210),
        gold(245, 168, 42, 132),
        gold(192, 102, 12, 54),
        gold(140, 68, 8, 12),
        gold(190, 122, 24, 20),
        gold(0, 0, 0, 0),
      ],
      const [0.0, 0.088, 0.16, 0.34, 0.72, 0.92, 1.0],
    );
    _pupilShader = ui.Gradient.radial(
      center,
      radius * 0.11,
      const [
        Color.fromARGB(248, 4, 3, 2),
        Color.fromARGB(232, 12, 7, 2),
        Color.fromARGB(0, 18, 10, 2),
      ],
      const [0.0, 0.52, 1.0],
    );
  }

  void _computeTransforms(HoloVisualParams p) {
    final rx = 0.24 + 0.08 * math.sin(frame.baseAngle * 0.65);
    final ry = frame.baseAngle;
    final rz = -0.10 + 0.06 * math.cos(frame.baseAngle * 0.45);
    final cx = math.cos(rx), sx = math.sin(rx);
    final cy = math.cos(ry), sy = math.sin(ry);
    final cz = math.cos(rz), sz = math.sin(rz);
    final g = frame.rotMat;
    g[0] = cz * cy;
    g[1] = cz * sy * sx - sz * cx;
    g[2] = cz * sy * cx + sz * sx;
    g[3] = sz * cy;
    g[4] = sz * sy * sx + cz * cx;
    g[5] = sz * sy * cx - cz * sx;
    g[6] = -sy;
    g[7] = cy * sx;
    g[8] = cy * cx;

    for (var i = 0; i < 4; i++) {
      final ang = frame.orbitAngles[i] * (1.0 - 0.55 * p.ringAlignment);
      final wob = 0.09 * math.sin(ang * 1.25 + i * 1.4) * (1.0 - 0.7 * p.ringAlignment);
      frame.orbCa[i] = math.cos(ang);
      frame.orbSa[i] = math.sin(ang);
      frame.orbCw[i] = math.cos(wob);
      frame.orbSw[i] = math.sin(wob);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 4.0) return;

    final p = frame.params;
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final radius = side * 0.43;
    final scale = side / 260.0;
    final warn = p.warningMix;
    final gWarn = 1.0 - 0.36 * warn;
    final bWarn = 1.0 - 0.54 * warn;
    final mutedScale = (1.0 - 0.56 * p.mutedDim).clamp(0.15, 1.0);
    final breath = 1.0 + 0.065 * math.sin(p.breathPhase);

    Color tint(int r, int g, int b, double alpha) => Color.fromARGB(
          (alpha * 255.0).toInt().clamp(0, 255),
          r,
          (g * gWarn).toInt().clamp(0, 255),
          (b * bWarn).toInt().clamp(0, 255),
        );

    _ensureShaders(side, cx, cy, radius, warn);
    _computeTransforms(p);

    final g = frame.rotMat;
    final orbCa = frame.orbCa;
    final orbSa = frame.orbSa;
    final orbCw = frame.orbCw;
    final orbSw = frame.orbSw;

    // 1. Volumetric molten-gold corona glow + obsidian pupil eye aperture
    _coronaPaint
      ..shader = _coronaShader
      ..color = Color.fromARGB(
        ((0.72 * p.coreGlow * breath * mutedScale).clamp(0.15, 1.0) * 255.0).toInt(),
        255,
        255,
        255,
      );
    canvas.drawCircle(Offset(cx, cy), radius * 1.04, _coronaPaint);

    // 2. Single-pass 3D projection into depth/heat-bucketed Float32Lists
    final pos = dataset.positions;
    final layers = dataset.layers;
    final heat = dataset.heat;
    final phase = dataset.phase;
    final rDist = dataset.radialDist;

    final glowPts = frame.glowPts;
    final midPts = frame.midPts;
    final hotPts = frame.hotPts;
    final dimPts = frame.dimPts;
    var glowLen = 0;
    var midLen = 0;
    var hotLen = 0;
    var dimLen = 0;

    final doWave = p.radialWave > 0.01;
    final doInward = p.inwardFlow > 0.01;
    final doOutward = p.outwardPulse > 0.01;
    final doScan = p.scanIntensity > 0.01;
    final scanY = (p.scanPhase - 1.0) * 1.05;
    final activeOrbit = ((p.pulsePhase * 4.0).floor() % 4) + layerOrbitEquator;
    final doRingSeq = p.ringSequence > 0.01;
    final doTransfer = p.transferStream > 0.01;

    final nPts = dataset.pointCount;
    for (var i = 0; i < nPts; i++) {
      final lid = layers[i];
      final i3 = i * 3;
      var x = pos[i3];
      var y = pos[i3 + 1];
      var z = pos[i3 + 2];

      if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
        final oi = lid - layerOrbitEquator;
        final rx = x * orbCa[oi] - y * orbSa[oi];
        final ry = x * orbSa[oi] + y * orbCa[oi];
        x = rx;
        y = ry * orbCw[oi] - z * orbSw[oi];
        z = ry * orbSw[oi] + z * orbCw[oi];
      }

      var rpx = g[0] * x + g[1] * y + g[2] * z;
      var rpy = g[3] * x + g[4] * y + g[5] * z;
      var rpz = g[6] * x + g[7] * y + g[8] * z;

      if (doWave || doInward || doOutward) {
        final ph = phase[i];
        final rd = rDist[i];
        var radMod = 1.0;
        if (doWave) {
          radMod += 0.055 * p.radialWave * math.sin(rd * 10.0 - p.pulsePhase * _twoPi + ph);
        }
        if (doInward && lid == layerFilament) {
          final flowOff = (ph / _twoPi + p.pulsePhase) % 1.0;
          radMod -= 0.085 * p.inwardFlow * flowOff;
        }
        if (doOutward) {
          final dr = rd - p.pulsePhase;
          radMod += 0.055 * p.outwardPulse * math.exp(-(dr * dr) / 0.018);
        }
        if (radMod != 1.0) {
          rpx *= radMod;
          rpy *= radMod;
          rpz *= radMod;
        }
      }

      final persp = _camDist / (_camDist - rpz * 0.72);
      final sx = cx + rpx * radius * persp;
      final sy = cy - rpy * radius * persp;

      final h = heat[i];
      final boosted = (doScan && (rpy - scanY).abs() < 0.14) ||
          (doRingSeq && lid == activeOrbit) ||
          (doOutward && (rDist[i] - p.pulsePhase * 1.05).abs() < 0.16) ||
          (doTransfer && (rDist[i] - (1.0 - p.pulsePhase)).abs() < 0.16);

      if (rpz < -0.28 && !boosted) {
        dimPts[dimLen++] = sx;
        dimPts[dimLen++] = sy;
      } else if (lid == layerCore || h > 0.78 || boosted) {
        hotPts[hotLen++] = sx;
        hotPts[hotLen++] = sy;
        if ((i & 3) == 0) {
          glowPts[glowLen++] = sx;
          glowPts[glowLen++] = sy;
        }
      } else {
        midPts[midLen++] = sx;
        midPts[midLen++] = sy;
        if ((i & 7) == 0 && rpz > 0.12) {
          glowPts[glowLen++] = sx;
          glowPts[glowLen++] = sy;
        }
      }
    }

    final brightness = (p.shellBrightness * mutedScale).clamp(0.2, 1.35);

    // Volumetric soft golden halo dots (GPU additive)
    if (glowLen > 0) {
      _glowPtPaint
        ..color = tint(232, 146, 22, 0.14 * brightness)
        ..strokeWidth = 4.6 * scale;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.sublistView(glowPts, 0, glowLen),
        _glowPtPaint,
      );
    }

    // Back-hemisphere ambient dust
    if (dimLen > 0) {
      _dimPtPaint
        ..color = tint(196, 118, 22, 0.24 * brightness)
        ..strokeWidth = 1.25 * scale;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.sublistView(dimPts, 0, dimLen),
        _dimPtPaint,
      );
    }

    // 3. Additive orbital rims, radial shafts & curved internal filaments
    final ls = dataset.lineStarts;
    final le = dataset.lineEnds;
    final ll = dataset.lineLayers;
    final la = dataset.lineAlpha;
    final lr = dataset.lineMidRadius;
    final baseMult = p.filamentEnergy * mutedScale;

    final buckets = frame.lineBuckets;
    final lens = frame.lineLens;
    for (var b = 0; b < 6; b++) {
      lens[b] = 0;
    }

    final nLines = dataset.lineCount;
    for (var i = 0; i < nLines; i++) {
      final lid = ll[i];
      final i3 = i * 3;
      var x0 = ls[i3], y0 = ls[i3 + 1], z0 = ls[i3 + 2];
      var x1 = le[i3], y1 = le[i3 + 1], z1 = le[i3 + 2];
      if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
        final oi = lid - layerOrbitEquator;
        final rx0 = x0 * orbCa[oi] - y0 * orbSa[oi];
        final ry0 = x0 * orbSa[oi] + y0 * orbCa[oi];
        x0 = rx0;
        y0 = ry0 * orbCw[oi] - z0 * orbSw[oi];
        z0 = ry0 * orbSw[oi] + z0 * orbCw[oi];

        final rx1 = x1 * orbCa[oi] - y1 * orbSa[oi];
        final ry1 = x1 * orbSa[oi] + y1 * orbCa[oi];
        x1 = rx1;
        y1 = ry1 * orbCw[oi] - z1 * orbSw[oi];
        z1 = ry1 * orbSw[oi] + z1 * orbCw[oi];
      }

      final gx0 = g[0] * x0 + g[1] * y0 + g[2] * z0;
      final gy0 = g[3] * x0 + g[4] * y0 + g[5] * z0;
      final gz0 = g[6] * x0 + g[7] * y0 + g[8] * z0;
      final gx1 = g[0] * x1 + g[1] * y1 + g[2] * z1;
      final gy1 = g[3] * x1 + g[4] * y1 + g[5] * z1;
      final gz1 = g[6] * x1 + g[7] * y1 + g[8] * z1;

      final depth = ((0.5 * (gz0 + gz1) + 1.05) / 2.05).clamp(0.20, 1.0);
      var lint = la[i] * depth * baseMult;
      if (doOutward) {
        final dr = lr[i] - p.pulsePhase;
        lint += 0.45 * p.outwardPulse * math.exp(-(dr * dr) / 0.03);
      }

      final int bIdx;
      if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
        bIdx = lint >= 0.30 ? 0 : 1;
      } else if (lid == layerSpoke) {
        bIdx = lint >= 0.40 ? 2 : 3;
      } else {
        bIdx = lint >= 0.32 ? 4 : 5;
      }

      final ps = _camDist / (_camDist - gz0 * 0.72);
      final pe = _camDist / (_camDist - gz1 * 0.72);
      final buf = buckets[bIdx];
      var off = lens[bIdx];
      buf[off++] = cx + gx0 * radius * ps;
      buf[off++] = cy - gy0 * radius * ps;
      buf[off++] = cx + gx1 * radius * pe;
      buf[off++] = cy - gy1 * radius * pe;
      lens[bIdx] = off;
    }

    _linePaints[0]
      ..color = tint(255, 214, 96, 0.56 * mutedScale)
      ..strokeWidth = 0.95 * scale;
    _linePaints[1]
      ..color = tint(218, 138, 28, 0.30 * mutedScale)
      ..strokeWidth = 0.65 * scale;
    _linePaints[2]
      ..color = tint(255, 224, 126, 0.52 * mutedScale)
      ..strokeWidth = 0.90 * scale;
    _linePaints[3]
      ..color = tint(225, 152, 36, 0.28 * mutedScale)
      ..strokeWidth = 0.60 * scale;
    _linePaints[4]
      ..color = tint(246, 182, 58, 0.40 * mutedScale)
      ..strokeWidth = 0.62 * scale;
    _linePaints[5]
      ..color = tint(188, 106, 18, 0.22 * mutedScale)
      ..strokeWidth = 0.48 * scale;

    for (var b = 0; b < 6; b++) {
      final len = lens[b];
      if (len > 0) {
        canvas.drawRawPoints(
          ui.PointMode.lines,
          Float32List.sublistView(buckets[b], 0, len),
          _linePaints[b],
        );
      }
    }

    // 4. Native-DPI razor-sharp gold & white-hot specular particles
    if (midLen > 0) {
      _midPtPaint
        ..color = tint(255, 188, 54, 0.68 * brightness)
        ..strokeWidth = 1.65 * scale;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.sublistView(midPts, 0, midLen),
        _midPtPaint,
      );
    }

    if (hotLen > 0) {
      _hotPtPaint
        ..color = tint(255, 240, 178, 0.88 * brightness)
        ..strokeWidth = 1.45 * scale;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.sublistView(hotPts, 0, hotLen),
        _hotPtPaint,
      );
    }

    // 5. Crisp obsidian pupil aperture in the exact center
    _pupilPaint.shader = _pupilShader;
    canvas.drawCircle(Offset(cx, cy), radius * 0.11, _pupilPaint);

    // 6. Curved 3D elliptical latitude verification scan ring
    if (p.scanIntensity > 0.05) {
      final yLat = (p.scanPhase - 1.0) * 0.95;
      final rSq = 1.0 - yLat * yLat;
      if (rSq > 0.0064) {
        final rLat = math.sqrt(rSq);
        final scanBuf = frame.scanPts;
        var sLen = 0;
        for (var s = 0; s < 64; s++) {
          final a0 = (_twoPi * s) / 64.0;
          final a1 = (_twoPi * (s + 1)) / 64.0;
          final z0 = rLat * math.sin(a0);
          final z1 = rLat * math.sin(a1);
          if (z0 < -0.15 && z1 < -0.15) continue;
          final p0 = _camDist / (_camDist - z0 * 0.72);
          final p1 = _camDist / (_camDist - z1 * 0.72);
          scanBuf[sLen++] = cx + rLat * math.cos(a0) * radius * p0;
          scanBuf[sLen++] = cy - yLat * radius * p0;
          scanBuf[sLen++] = cx + rLat * math.cos(a1) * radius * p1;
          scanBuf[sLen++] = cy - yLat * radius * p1;
        }
        if (sLen > 0) {
          _scanPaint
            ..color = tint(255, 236, 158, 0.62 * p.scanIntensity)
            ..strokeWidth = 1.7 * scale;
          canvas.drawRawPoints(
            ui.PointMode.lines,
            Float32List.sublistView(scanBuf, 0, sLen),
            _scanPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HoloGpuPainter oldDelegate) =>
      oldDelegate.dataset != dataset || oldDelegate.frame != frame;
}
