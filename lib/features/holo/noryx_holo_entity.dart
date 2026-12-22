import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'noryx_holo_controller.dart';
import 'noryx_holo_dataset.dart';

/// Exact Flutter port of NORYX j2.0's molten-gold 3D holographic particle entity.
///
/// Renders:
/// 1. 5-tap Gaussian HDR-style particle splat into an RGBA8888 buffer using
///    the exact filmic molten-gold tone map and obsidian pupil eye aperture.
/// 2. GPU-accelerated additive (`BlendMode.plus`) orbital rims, curved radial
///    light shafts, organic internal Bézier filaments, and 3D latitude scan ring.
class NoryxHoloEntity extends StatefulWidget {
  const NoryxHoloEntity({
    super.key,
    this.size = 240,
    this.state = AssistantHoloState.idle,
    this.subActivity = HoloSubActivity.none,
    this.audioEnergy = 0.0,
    this.ttsAmplitude = 0.0,
    this.active = true,
  });

  final double size;
  final AssistantHoloState state;
  final HoloSubActivity subActivity;
  final double audioEnergy;
  final double ttsAmplitude;
  final bool active;

  @override
  State<NoryxHoloEntity> createState() => _NoryxHoloEntityState();
}

class _NoryxHoloEntityState extends State<NoryxHoloEntity>
    with SingleTickerProviderStateMixin {
  static const int _res = 384;
  static const int _nPix = _res * _res;
  static const double _camDist = 3.1;

  late final HologramDataset _ds = HologramDataset.shared;
  late final NoryxHoloController _controller = NoryxHoloController();
  late final Ticker _ticker;

  late final Float32List _coronaMap = Float32List(_nPix);
  late final Float32List _coronaHeatMap = Float32List(_nPix);
  late final Float32List _darkOccBase = Float32List(_nPix);
  late final Float32List _hdrBuf = Float32List(_nPix);
  late final Float32List _heatBuf = Float32List(_nPix);
  late final Uint8List _rgba = Uint8List(_nPix * 4);

  late final Float32List _orbitAngles = Float32List(4);
  double _baseAngle = 0.0;
  Duration _lastElapsed = Duration.zero;
  Duration _lastRender = Duration.zero;
  bool _decoding = false;
  ui.Image? _frameImage;
  HoloVisualParams _lastParams = HoloVisualParams();

  @override
  void initState() {
    super.initState();
    _precomputeCoronaMaps();
    _controller.setState(widget.state, widget.subActivity);
    _controller.setAudioEnergy(widget.audioEnergy);
    _controller.setTtsAmplitude(widget.ttsAmplitude);
    _ticker = createTicker(_onTick);
    if (widget.active) {
      _ticker.start();
    }
    unawaited(_renderFrame(_controller.snapshot()));
  }

  @override
  void didUpdateWidget(covariant NoryxHoloEntity oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.setState(widget.state, widget.subActivity);
    _controller.setAudioEnergy(widget.audioEnergy);
    _controller.setTtsAmplitude(widget.ttsAmplitude);
    if (widget.active && !_ticker.isActive) {
      _lastElapsed = Duration.zero;
      _ticker.start();
    } else if (!widget.active && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frameImage?.dispose();
    _frameImage = null;
    super.dispose();
  }

  void _precomputeCoronaMaps() {
    const half = _res * 0.5;
    const radius = _res * 0.43;
    for (var y = 0; y < _res; y++) {
      final dy = y - half;
      for (var x = 0; x < _res; x++) {
        final dx = x - half;
        final rr = math.sqrt(dx * dx + dy * dy) / radius;
        final idx = y * _res + x;
        final pupilMask = ((rr - 0.042) / 0.040).clamp(0.08, 1.0);
        final torusRing = math.exp(-((rr - 0.086) * (rr - 0.086)) / 0.00072) * 1.05;
        final innerHalo = math.exp(-rr / 0.19) * 0.44 * pupilMask;
        final outerRim = math.exp(-((rr - 0.94) * (rr - 0.94)) / 0.0040) * 0.025;
        final edgeFade = ((1.03 - rr) / 0.12).clamp(0.0, 1.0);
        _coronaMap[idx] = torusRing + innerHalo + outerRim;
        _coronaHeatMap[idx] = (torusRing * 0.92 + innerHalo * 0.68).clamp(0.0, 1.25);
        final pupilShadow =
            math.exp(-(rr * rr) / 0.0048) * 0.85 * ((0.10 - rr) / 0.035).clamp(0.0, 1.0);
        final coreDepthTint = math.exp(-(rr * rr) / 0.055) * 0.16 * edgeFade;
        _darkOccBase[idx] = pupilShadow + coreDepthTint * 0.45;
      }
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || !widget.active) return;
    final dt = _lastElapsed == Duration.zero
        ? 0.033
        : (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;

    final p = _controller.step(dt);
    _baseAngle += p.rotationSpeed * dt;
    const speeds = [0.14, -0.11, 0.19, -0.24];
    for (var i = 0; i < 4; i++) {
      _orbitAngles[i] += dt * p.orbitalSpeedMult * speeds[i];
    }

    // Target ~28 FPS matching desktop j2.0 (26ms-35ms), avoiding dropped frames.
    if (!_decoding && (elapsed - _lastRender).inMilliseconds >= 34) {
      _lastRender = elapsed;
      unawaited(_renderFrame(p));
    }
  }

  Future<void> _renderFrame(HoloVisualParams p) async {
    _decoding = true;
    try {
      const cx = _res * 0.5;
      const cy = _res * 0.5;
      const radius = _res * 0.43;

      final breath = 1.0 + 0.065 * math.sin(p.breathPhase);
      final glow = p.coreGlow * breath * (1.0 - 0.58 * p.mutedDim);
      final glowBase = glow * 0.82;

      for (var i = 0; i < _nPix; i++) {
        _hdrBuf[i] = _coronaMap[i] * glowBase;
        _heatBuf[i] = _coronaHeatMap[i] * glowBase;
      }

      // Precompute orbit + global rotation matrices
      final tiltX = 0.24 + 0.08 * math.sin(_baseAngle * 0.65);
      final tiltY = _baseAngle;
      final tiltZ = -0.10 + 0.06 * math.cos(_baseAngle * 0.45);
      final g = _rotMat(tiltX, tiltY, tiltZ);

      final orbCa = Float32List(4);
      final orbSa = Float32List(4);
      final orbCw = Float32List(4);
      final orbSw = Float32List(4);
      for (var i = 0; i < 4; i++) {
        final ang = _orbitAngles[i] * (1.0 - 0.55 * p.ringAlignment);
        final wob = 0.09 * math.sin(ang * 1.25 + i * 1.4) * (1.0 - 0.7 * p.ringAlignment);
        orbCa[i] = math.cos(ang);
        orbSa[i] = math.sin(ang);
        orbCw[i] = math.cos(wob);
        orbSw[i] = math.sin(wob);
      }

      final activeOrbit = ((p.pulsePhase * 4.0).floor() % 4) + layerOrbitEquator;
      final scanY = (p.scanPhase - 1.0) * 1.05;
      final pos = _ds.positions;
      final layers = _ds.layers;
      final baseAlpha = _ds.baseAlpha;
      final heat = _ds.heat;
      final phase = _ds.phase;
      final rDist = _ds.radialDist;

      final doWave = p.radialWave > 0.01;
      final doInward = p.inwardFlow > 0.01;
      final doOutward = p.outwardPulse > 0.01;
      final doScan = p.scanIntensity > 0.01;
      final doRingSeq = p.ringSequence > 0.01;
      final doTransfer = p.transferStream > 0.01;
      final mutedScale = 1.0 - 0.54 * p.mutedDim;
      final coreScale = 0.72 + 0.42 * p.coreGlow;
      final twoPi = 2.0 * math.pi;

      for (var i = 0; i < _ds.pointCount; i++) {
        final lid = layers[i];
        var x = pos[i * 3];
        var y = pos[i * 3 + 1];
        var z = pos[i * 3 + 2];

        if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
          final oi = lid - layerOrbitEquator;
          final rx = x * orbCa[oi] - y * orbSa[oi];
          final ry = x * orbSa[oi] + y * orbCa[oi];
          final ry2 = ry * orbCw[oi] - z * orbSw[oi];
          final rz2 = ry * orbSw[oi] + z * orbCw[oi];
          x = rx;
          y = ry2;
          z = rz2;
        }

        var rpx = g[0] * x + g[1] * y + g[2] * z;
        var rpy = g[3] * x + g[4] * y + g[5] * z;
        var rpz = g[6] * x + g[7] * y + g[8] * z;

        final ph = phase[i];
        final rd = rDist[i];
        var radMod = 1.0;
        if (doWave) {
          radMod += 0.055 * p.radialWave * math.sin(rd * 10.0 - p.pulsePhase * twoPi + ph);
        }
        if (doInward && lid == layerFilament) {
          final flowOff = (ph / twoPi + p.pulsePhase) % 1.0;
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

        final persp = _camDist / (_camDist - rpz * 0.72);
        final px = (cx + rpx * radius * persp).round();
        final py = (cy - rpy * radius * persp).round();
        if (px < 1 || px >= _res - 1 || py < 1 || py >= _res - 1) continue;

        final depthCue = ((rpz + 1.08) / 2.05).clamp(0.24, 1.05);
        final shimmer = 0.90 + 0.14 * math.sin(ph * 2.0 + p.breathPhase * 2.1);
        var inten = baseAlpha[i] * shimmer * depthCue * p.shellBrightness * mutedScale;
        if (lid == layerCore) inten *= coreScale;
        if (doScan) {
          final dy = rpy - scanY;
          inten += 0.95 * p.scanIntensity * math.exp(-(dy * dy) / 0.016);
        }
        if (doRingSeq && lid == activeOrbit) {
          inten += 0.65 * p.ringSequence;
        }
        if (doOutward) {
          final dr = rd - p.pulsePhase * 1.05;
          inten += 0.68 * p.outwardPulse * math.exp(-(dr * dr) / 0.022);
        }
        if (doTransfer) {
          final dr = rd - (1.0 - p.pulsePhase);
          inten += 0.72 * p.transferStream * math.exp(-(dr * dr) / 0.025);
        }

        final vi = inten * 0.88;
        final vh = vi * heat[i];
        final cIdx = py * _res + px;
        // Tight crisp HDR splat tuned for 384x384 high-DPI sharpness
        _hdrBuf[cIdx] += vi * 0.80;
        _heatBuf[cIdx] += vh * 0.80;
        _hdrBuf[cIdx - 1] += vi * 0.05;
        _heatBuf[cIdx - 1] += vh * 0.05;
        _hdrBuf[cIdx + 1] += vi * 0.05;
        _heatBuf[cIdx + 1] += vh * 0.05;
        _hdrBuf[cIdx - _res] += vi * 0.05;
        _heatBuf[cIdx - _res] += vh * 0.05;
        _hdrBuf[cIdx + _res] += vi * 0.05;
        _heatBuf[cIdx + _res] += vh * 0.05;
      }

      // Exact filmic molten-gold tone map with obsidian pupil aperture
      final warn = p.warningMix;
      final gWarn = 1.0 - 0.36 * warn;
      final bWarn = 1.0 - 0.55 * warn;
      final occDim = 1.0 - 0.35 * p.mutedDim;
      for (var i = 0; i < _nPix; i++) {
        final hdrClean = _hdrBuf[i] > 0.015 ? _hdrBuf[i] - 0.015 : 0.0;
        final lum = 1.0 - math.exp(-hdrClean * 1.68);
        final excess = hdrClean > 0.85 ? (hdrClean - 0.85) * 0.55 : 0.0;
        final hot = (_heatBuf[i] * 1.15 + excess).clamp(0.0, 1.0);
        final partAlpha = 1.0 - math.exp(-hdrClean * 2.55);
        final darkOcc = (_darkOccBase[i] * occDim).clamp(0.0, 0.86);
        final finalAlpha = math.max(partAlpha, darkOcc * 0.92).clamp(0.0, 1.0);
        final glowShare = finalAlpha > 1e-4 ? (lum / finalAlpha).clamp(0.0, 1.0) : 0.0;

        final sr = 214.0 + 41.0 * hot;
        final sg = (122.0 + 114.0 * hot) * gWarn;
        final sb = (12.0 + 150.0 * math.pow(hot, 1.65)) * bWarn;

        final mr = sr * glowShare + 18.0 * (1.0 - glowShare);
        final mg = sg * glowShare + 10.0 * (1.0 - glowShare);
        final mb = sb * glowShare + 2.0 * (1.0 - glowShare);

        final aCol = (finalAlpha * 255.0).clamp(0.0, 255.0);
        final off = i * 4;
        _rgba[off] = (mr * finalAlpha).clamp(0.0, aCol).toInt();
        _rgba[off + 1] = (mg * finalAlpha).clamp(0.0, aCol).toInt();
        _rgba[off + 2] = (mb * finalAlpha).clamp(0.0, aCol).toInt();
        _rgba[off + 3] = aCol.toInt();
      }

      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        _rgba,
        _res,
        _res,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final img = await completer.future;
      if (!mounted) {
        img.dispose();
        return;
      }
      final prev = _frameImage;
      setState(() {
        _frameImage = img;
        _lastParams = p;
      });
      prev?.dispose();
    } finally {
      _decoding = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: CustomPaint(
        painter: _HoloLineOverlayPainter(
          image: _frameImage,
          dataset: _ds,
          params: _lastParams,
          baseAngle: _baseAngle,
          orbitAngles: _orbitAngles,
        ),
      ),
    );
  }
}

Float32List _rotMat(double rx, double ry, double rz) {
  final cx = math.cos(rx), sx = math.sin(rx);
  final cy = math.cos(ry), sy = math.sin(ry);
  final cz = math.cos(rz), sz = math.sin(rz);
  return Float32List.fromList([
    cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx,
    sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx,
    -sy, cy * sx, cy * cx,
  ]);
}

class _HoloLineOverlayPainter extends CustomPainter {
  _HoloLineOverlayPainter({
    required this.image,
    required this.dataset,
    required this.params,
    required this.baseAngle,
    required this.orbitAngles,
  });

  final ui.Image? image;
  final HologramDataset dataset;
  final HoloVisualParams params;
  final double baseAngle;
  final Float32List orbitAngles;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 4.0) return;
    final left = (size.width - side) * 0.5;
    final top = (size.height - side) * 0.5;
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final radius = side * 0.43;

    // 1. Draw premultiplied molten-gold HDR particle buffer
    final img = image;
    if (img != null) {
      final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
      final dst = Rect.fromLTWH(left, top, side, side);
      canvas.drawImageRect(
        img,
        src,
        dst,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }

    // 1b. Native-resolution crisp vector starlight dust pass (prevents any DPR blur)
    final tiltX0 = 0.24 + 0.08 * math.sin(baseAngle * 0.65);
    final tiltY0 = baseAngle;
    final tiltZ0 = -0.10 + 0.06 * math.cos(baseAngle * 0.45);
    final gVec = _rotMat(tiltX0, tiltY0, tiltZ0);
    final pos = dataset.positions;
    final layers = dataset.layers;
    final sparkPtsHot = <Offset>[];
    final sparkPtsGold = <Offset>[];
    const sparkCam = 3.1;
    final orbCa0 = Float32List(4);
    final orbSa0 = Float32List(4);
    final orbCw0 = Float32List(4);
    final orbSw0 = Float32List(4);
    for (var i = 0; i < 4; i++) {
      final ang = orbitAngles[i] * (1.0 - 0.55 * params.ringAlignment);
      final wob = 0.09 * math.sin(ang * 1.25 + i * 1.4) * (1.0 - 0.7 * params.ringAlignment);
      orbCa0[i] = math.cos(ang);
      orbSa0[i] = math.sin(ang);
      orbCw0[i] = math.cos(wob);
      orbSw0[i] = math.sin(wob);
    }
    for (var i = 0; i < dataset.pointCount; i += 3) {
      final lid = layers[i];
      var x = pos[i * 3], y = pos[i * 3 + 1], z = pos[i * 3 + 2];
      if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
        final oi = lid - layerOrbitEquator;
        final rx = x * orbCa0[oi] - y * orbSa0[oi];
        final ry = x * orbSa0[oi] + y * orbCa0[oi];
        x = rx;
        y = ry * orbCw0[oi] - z * orbSw0[oi];
        z = ry * orbSw0[oi] + z * orbCw0[oi];
      }
      final gx = gVec[0] * x + gVec[1] * y + gVec[2] * z;
      final gy = gVec[3] * x + gVec[4] * y + gVec[5] * z;
      final gz = gVec[6] * x + gVec[7] * y + gVec[8] * z;
      if (gz < -0.55) continue;
      final ps = sparkCam / (sparkCam - gz * 0.72);
      final pt = Offset(cx + gx * radius * ps, cy - gy * radius * ps);
      if (lid == layerCore || (lid >= layerOrbitEquator && lid <= layerOrbitInner && i % 6 == 0)) {
        sparkPtsHot.add(pt);
      } else {
        sparkPtsGold.add(pt);
      }
    }
    final sparkScale = side / 260.0;
    if (sparkPtsGold.isNotEmpty) {
      canvas.drawPoints(
        ui.PointMode.points,
        sparkPtsGold,
        Paint()
          ..color = const Color.fromARGB(185, 255, 198, 72)
          ..strokeWidth = 1.15 * sparkScale
          ..strokeCap = StrokeCap.round
          ..blendMode = BlendMode.plus,
      );
    }
    if (sparkPtsHot.isNotEmpty) {
      canvas.drawPoints(
        ui.PointMode.points,
        sparkPtsHot,
        Paint()
          ..color = const Color.fromARGB(220, 255, 240, 178)
          ..strokeWidth = 1.35 * sparkScale
          ..strokeCap = StrokeCap.round
          ..blendMode = BlendMode.plus,
      );
    }

    // 2. Additive orbital rims, radial shafts & curved internal filaments
    final tiltX = 0.24 + 0.08 * math.sin(baseAngle * 0.65);
    final tiltY = baseAngle;
    final tiltZ = -0.10 + 0.06 * math.cos(baseAngle * 0.45);
    final g = _rotMat(tiltX, tiltY, tiltZ);
    final warn = params.warningMix;
    final scale = side / 260.0;

    Color tint(int r, int gr, int b, int a) => warn > 0.05
        ? Color.fromARGB(
            a,
            r,
            (gr * (1.0 - 0.35 * warn)).toInt().clamp(0, 255),
            (b * (1.0 - 0.50 * warn)).toInt().clamp(0, 255),
          )
        : Color.fromARGB(a, r, gr, b);

    final paints = <Paint>[
      Paint()..color = tint(255, 214, 96, 138)..strokeWidth = 0.95 * scale..blendMode = BlendMode.plus,
      Paint()..color = tint(218, 138, 28, 78)..strokeWidth = 0.65 * scale..blendMode = BlendMode.plus,
      Paint()..color = tint(255, 224, 126, 130)..strokeWidth = 0.90 * scale..blendMode = BlendMode.plus,
      Paint()..color = tint(225, 152, 36, 74)..strokeWidth = 0.60 * scale..blendMode = BlendMode.plus,
      Paint()..color = tint(246, 182, 58, 102)..strokeWidth = 0.62 * scale..blendMode = BlendMode.plus,
      Paint()..color = tint(188, 106, 18, 56)..strokeWidth = 0.48 * scale..blendMode = BlendMode.plus,
    ];
    final buckets = List.generate(6, (_) => <Offset>[]);

    final orbCa = Float32List(4);
    final orbSa = Float32List(4);
    final orbCw = Float32List(4);
    final orbSw = Float32List(4);
    for (var i = 0; i < 4; i++) {
      final ang = orbitAngles[i] * (1.0 - 0.55 * params.ringAlignment);
      final wob = 0.09 * math.sin(ang * 1.25 + i * 1.4) * (1.0 - 0.7 * params.ringAlignment);
      orbCa[i] = math.cos(ang);
      orbSa[i] = math.sin(ang);
      orbCw[i] = math.cos(wob);
      orbSw[i] = math.sin(wob);
    }

    final ls = dataset.lineStarts;
    final le = dataset.lineEnds;
    final ll = dataset.lineLayers;
    final la = dataset.lineAlpha;
    final lr = dataset.lineMidRadius;
    final baseMult = params.filamentEnergy * (1.0 - 0.54 * params.mutedDim);
    const camDist = 3.1;

    for (var i = 0; i < dataset.lineCount; i++) {
      final lid = ll[i];
      var x0 = ls[i * 3], y0 = ls[i * 3 + 1], z0 = ls[i * 3 + 2];
      var x1 = le[i * 3], y1 = le[i * 3 + 1], z1 = le[i * 3 + 2];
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
      if (params.outwardPulse > 0.01) {
        final dr = lr[i] - params.pulsePhase;
        lint += 0.45 * params.outwardPulse * math.exp(-(dr * dr) / 0.03);
      }
      final int bIdx;
      if (lid >= layerOrbitEquator && lid <= layerOrbitInner) {
        bIdx = lint >= 0.30 ? 0 : 1;
      } else if (lid == layerSpoke) {
        bIdx = lint >= 0.40 ? 2 : 3;
      } else {
        bIdx = lint >= 0.32 ? 4 : 5;
      }

      final ps = camDist / (camDist - gz0 * 0.72);
      final pe = camDist / (camDist - gz1 * 0.72);
      buckets[bIdx]
        ..add(Offset(cx + gx0 * radius * ps, cy - gy0 * radius * ps))
        ..add(Offset(cx + gx1 * radius * pe, cy - gy1 * radius * pe));
    }

    for (var b = 0; b < 6; b++) {
      if (buckets[b].isNotEmpty) {
        canvas.drawPoints(ui.PointMode.lines, buckets[b], paints[b]);
      }
    }

    // 3. Curved 3D elliptical latitude verification scan ring
    if (params.scanIntensity > 0.05) {
      final yLat = (params.scanPhase - 1.0) * 0.95;
      final rSq = 1.0 - yLat * yLat;
      if (rSq > 0.0064) {
        final rLat = math.sqrt(rSq);
        final scanPaint = Paint()
          ..color = Color.fromARGB((155 * params.scanIntensity).toInt().clamp(0, 255), 255, 236, 158)
          ..strokeWidth = 1.7 * scale
          ..blendMode = BlendMode.plus;
        final pts = <Offset>[];
        for (var s = 0; s < 64; s++) {
          final a0 = (2.0 * math.pi * s) / 64.0;
          final a1 = (2.0 * math.pi * (s + 1)) / 64.0;
          final z0 = rLat * math.sin(a0);
          final z1 = rLat * math.sin(a1);
          if (z0 < -0.15 && z1 < -0.15) continue;
          final p0 = camDist / (camDist - z0 * 0.72);
          final p1 = camDist / (camDist - z1 * 0.72);
          pts
            ..add(Offset(cx + rLat * math.cos(a0) * radius * p0, cy - yLat * radius * p0))
            ..add(Offset(cx + rLat * math.cos(a1) * radius * p1, cy - yLat * radius * p1));
        }
        if (pts.isNotEmpty) {
          canvas.drawPoints(ui.PointMode.lines, pts, scanPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HoloLineOverlayPainter oldDelegate) => true;
}
