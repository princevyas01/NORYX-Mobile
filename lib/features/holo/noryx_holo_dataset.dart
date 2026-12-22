import 'dart:math' as math;
import 'dart:typed_data';

const int layerCore = 0;
const int layerOrbitEquator = 1;
const int layerOrbitMeridian = 2;
const int layerOrbitMid = 3;
const int layerOrbitInner = 4;
const int layerSpoke = 5;
const int layerFilament = 6;
const int layerShell = 7;

/// Deterministic 3D golden holographic sphere geometry ported verbatim from
/// `E:\j2.0\NORYX\app\ui\holo_entity.py` (seed 20261214).
class HologramDataset {
  HologramDataset({
    required this.pointCount,
    required this.positions,
    required this.layers,
    required this.baseAlpha,
    required this.heat,
    required this.phase,
    required this.radialDist,
    required this.lineCount,
    required this.lineStarts,
    required this.lineEnds,
    required this.lineLayers,
    required this.lineAlpha,
    required this.lineMidRadius,
  });

  final int pointCount;
  final Float32List positions; // pointCount * 3
  final Uint8List layers;
  final Float32List baseAlpha;
  final Float32List heat;
  final Float32List phase;
  final Float32List radialDist;

  final int lineCount;
  final Float32List lineStarts; // lineCount * 3
  final Float32List lineEnds; // lineCount * 3
  final Uint8List lineLayers;
  final Float32List lineAlpha;
  final Float32List lineMidRadius;

  static HologramDataset? _cached;
  static HologramDataset get shared => _cached ??= buildReferenceHologram();
}

/// Deterministic PRNG (Mulberry32) with Box-Muller Gaussian sampling so the
/// exact j2.0 entity geometry reproduces identically every launch.
class _SeededRng {
  _SeededRng(int seed) : _state = seed & 0xFFFFFFFF;
  int _state;

  double nextDouble() {
    _state = (_state + 0x6D2B79F5) & 0xFFFFFFFF;
    var t = _state;
    t = (((t ^ (t >> 15)) * (t | 1)) & 0xFFFFFFFF);
    t = (t ^ (t + ((((t ^ (t >> 7)) * (t | 61)) & 0xFFFFFFFF)))) & 0xFFFFFFFF;
    return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296.0;
  }

  double uniform(double a, double b) => a + (b - a) * nextDouble();

  int nextInt(int max) => (nextDouble() * max).floor().clamp(0, max - 1);

  double? _spare;
  double normal([double mean = 0.0, double std = 1.0]) {
    if (_spare != null) {
      final v = _spare!;
      _spare = null;
      return mean + std * v;
    }
    var u1 = nextDouble();
    if (u1 < 1e-12) u1 = 1e-12;
    final u2 = nextDouble();
    final mag = math.sqrt(-2.0 * math.log(u1));
    _spare = mag * math.sin(2.0 * math.pi * u2);
    return mean + std * mag * math.cos(2.0 * math.pi * u2);
  }
}

Float32List _rotMatrix(double rx, double ry, double rz) {
  final cx = math.cos(rx), sx = math.sin(rx);
  final cy = math.cos(ry), sy = math.sin(ry);
  final cz = math.cos(rz), sz = math.sin(rz);
  // mz @ my @ mx (row-major 3x3)
  return Float32List.fromList([
    cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx,
    sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx,
    -sy, cy * sx, cy * cx,
  ]);
}

(double, double, double) _mulVec(Float32List m, double x, double y, double z) => (
      m[0] * x + m[1] * y + m[2] * z,
      m[3] * x + m[4] * y + m[5] * z,
      m[6] * x + m[7] * y + m[8] * z,
    );

HologramDataset buildReferenceHologram({int seed = 20261214}) {
  final rng = _SeededRng(seed);
  final pts = <double>[];
  final lyr = <int>[];
  final alp = <double>[];
  final ht = <double>[];

  final ls = <double>[];
  final le = <double>[];
  final ll = <int>[];
  final la = <double>[];

  void addPt(double x, double y, double z, int layerId, double a, double h) {
    pts.add(x);
    pts.add(y);
    pts.add(z);
    lyr.add(layerId);
    alp.add(a);
    ht.add(h);
  }

  void addLine(
    double x0,
    double y0,
    double z0,
    double x1,
    double y1,
    double z1,
    int layerId,
    double a,
  ) {
    ls.add(x0);
    ls.add(y0);
    ls.add(z0);
    le.add(x1);
    le.add(y1);
    le.add(z1);
    ll.add(layerId);
    la.add(a);
  }

  // 1. Central toroidal aperture ("eye") & concentric inner core rings
  const nTorus = 420;
  for (var i = 0; i < nTorus; i++) {
    final ang = rng.uniform(0, 2 * math.pi);
    final rTorus = 0.088 + rng.normal(0.0, 0.012);
    final zTorus = rng.normal(0.0, 0.018);
    addPt(
      rTorus * math.cos(ang),
      rTorus * math.sin(ang),
      zTorus,
      layerCore,
      rng.uniform(0.55, 0.95),
      rng.uniform(0.80, 1.0),
    );
  }

  const nInner = 640;
  for (var i = 0; i < nInner; i++) {
    final phi = rng.uniform(0, 2 * math.pi);
    final costh = rng.uniform(-1.0, 1.0);
    final sinth = math.sqrt(math.max(0.0, 1.0 - costh * costh));
    final rad = rng.uniform(0.11, 0.35);
    final tWarm = ((rad - 0.11) / 0.24).clamp(0.0, 1.0);
    addPt(
      rad * sinth * math.cos(phi),
      rad * sinth * math.sin(phi) * 0.90,
      rad * costh * 0.90,
      layerCore,
      rng.uniform(0.45, 0.95),
      0.92 - 0.45 * tWarm,
    );
  }

  // 2. Four tilted concentric orbital bands + multi-strand orbital rim arcs
  const orbitSpecs = [
    (layerOrbitEquator, 860, 0.94, 0.032, 1.24, -0.18, -0.26, 0.78, 1.32),
    (layerOrbitMeridian, 660, 0.91, 0.030, 0.30, 1.26, 0.22, 0.72, 1.18),
    (layerOrbitMid, 440, 0.62, 0.024, 0.74, 0.56, -0.45, 0.75, 1.05),
    (layerOrbitInner, 340, 0.37, 0.020, -0.58, 0.35, 0.62, 0.82, 1.02),
  ];
  for (final (lid, cnt, rad0, thick, rx, ry, rz, baseH, boost) in orbitSpecs) {
    final rot = _rotMatrix(rx, ry, rz);
    for (var i = 0; i < cnt; i++) {
      var theta = rng.uniform(0, 2 * math.pi);
      final clump = 0.26 * math.sin(3.0 * theta + lid) + 0.16 * math.cos(5.0 * theta - lid);
      theta = (theta + clump) % (2.0 * math.pi);
      final rr = rad0 + rng.normal(0.0, thick);
      final zz = rng.normal(0.0, thick * 0.70);
      final (px, py, pz) = _mulVec(rot, rr * math.cos(theta), rr * math.sin(theta), zz);
      addPt(
        px,
        py,
        pz,
        lid,
        rng.uniform(0.65, 1.35) * boost,
        rng.uniform(baseH - 0.22, math.min(1.0, baseH + 0.22)),
      );
    }

    for (final (rOff, aScale) in const [(0.0, 0.62), (0.022, 0.38), (-0.020, 0.34)]) {
      const nArc = 96;
      final r = rad0 + rOff;
      for (var i = 0; i < nArc; i++) {
        final a0 = (2.0 * math.pi * i) / nArc;
        final a1 = (2.0 * math.pi * (i + 1)) / nArc;
        if (math.sin(a0 * 3.0 + lid + rOff * 40.0) <= -0.45) continue;
        final (x0, y0, z0) = _mulVec(rot, r * math.cos(a0), r * math.sin(a0), 0.0);
        final (x1, y1, z1) = _mulVec(rot, r * math.cos(a1), r * math.sin(a1), 0.0);
        addLine(x0, y0, z0, x1, y1, z1, lid, rng.uniform(0.32, 0.72) * aScale);
      }
    }
  }

  // 3. Twelve organic curved radial light spokes / beams
  const beamAngles = [
    (1.88, 0.14, 1.0), (1.94, 0.08, 0.85), (2.02, 0.17, 0.70),
    (0.95, 0.12, 0.90), (1.03, -0.05, 0.72),
    (-1.44, 0.10, 0.92), (-1.51, -0.08, 0.80),
    (-2.22, -0.15, 0.82), (-2.30, 0.10, 0.68),
    (0.18, 0.25, 0.55), (2.78, -0.22, 0.58), (-0.52, 0.30, 0.52),
  ];
  for (final (az, el, bright) in beamAngles) {
    final dx = math.cos(el) * math.cos(az);
    final dy = math.cos(el) * math.sin(az);
    final dz = math.sin(el);
    final endLen = rng.uniform(0.82, 0.96);
    final p0x = dx * 0.09, p0y = dy * 0.09, p0z = dz * 0.09;
    final p1x = dx * endLen, p1y = dy * endLen, p1z = dz * endLen;

    const segs = 7;
    final sx = List<double>.filled(segs, 0);
    final sy = List<double>.filled(segs, 0);
    final sz = List<double>.filled(segs, 0);
    for (var s = 0; s < segs; s++) {
      final t = s / (segs - 1);
      final w = math.sin(t * math.pi);
      sx[s] = (1 - t) * p0x + t * p1x + (s == 0 ? 0.0 : rng.normal(0.0, 0.015) * w);
      sy[s] = (1 - t) * p0y + t * p1y + (s == 0 ? 0.0 : rng.normal(0.0, 0.015) * w);
      sz[s] = (1 - t) * p0z + t * p1z + (s == 0 ? 0.0 : rng.normal(0.0, 0.015) * w);
    }
    for (var s = 0; s < segs - 1; s++) {
      final linAlpha = (0.80 + (0.26 - 0.80) * (s / (segs - 2))) * bright;
      addLine(sx[s], sy[s], sz[s], sx[s + 1], sy[s + 1], sz[s + 1], layerSpoke, linAlpha);
    }

    for (var b = 0; b < 26; b++) {
      final bt = rng.uniform(0.10, 0.96);
      addPt(
        (1 - bt) * p0x + bt * p1x + rng.normal(0.0, 0.016),
        (1 - bt) * p0y + bt * p1y + rng.normal(0.0, 0.016),
        (1 - bt) * p0z + bt * p1z + rng.normal(0.0, 0.016),
        layerSpoke,
        rng.uniform(0.55, 1.10) * bright,
        (0.85 - 0.38 * bt).clamp(0.25, 1.0),
      );
    }
  }

  // 4. Curved internal holographic filaments (~80 organic tendrils)
  for (var f = 0; f < 80; f++) {
    var u0x = rng.normal(), u0y = rng.normal(), u0z = rng.normal();
    final n0 = math.sqrt(u0x * u0x + u0y * u0y + u0z * u0z) + 1e-6;
    u0x /= n0; u0y /= n0; u0z /= n0;
    final r0 = rng.uniform(0.12, 0.38);

    var u1x = u0x + rng.normal(0, 0.72);
    var u1y = u0y + rng.normal(0, 0.72);
    var u1z = u0z + rng.normal(0, 0.72);
    final n1 = math.sqrt(u1x * u1x + u1y * u1y + u1z * u1z) + 1e-6;
    u1x /= n1; u1y /= n1; u1z /= n1;
    final r1 = rng.uniform(0.68, 0.98);

    final a0x = u0x * r0, a0y = u0y * r0, a0z = u0z * r0;
    final a1x = u1x * r1, a1y = u1y * r1, a1z = u1z * r1;
    final cx = (a0x + a1x) * 0.56 + rng.normal(0, 0.18);
    final cy = (a0y + a1y) * 0.56 + rng.normal(0, 0.18);
    final cz = (a0z + a1z) * 0.56 + rng.normal(0, 0.18);

    const steps = 11;
    double pxPrev = a0x, pyPrev = a0y, pzPrev = a0z;
    for (var s = 1; s < steps; s++) {
      final t = s / (steps - 1);
      final om = 1 - t;
      final qx = om * om * a0x + 2 * om * t * cx + t * t * a1x;
      final qy = om * om * a0y + 2 * om * t * cy + t * t * a1y;
      final qz = om * om * a0z + 2 * om * t * cz + t * t * a1z;
      addLine(pxPrev, pyPrev, pzPrev, qx, qy, qz, layerFilament, rng.uniform(0.24, 0.58));
      pxPrev = qx; pyPrev = qy; pzPrev = qz;
    }

    for (var k = 0; k < 10; k++) {
      final t = rng.uniform(0.0, 1.0);
      final om = 1 - t;
      addPt(
        om * om * a0x + 2 * om * t * cx + t * t * a1x + rng.normal(0, 0.010),
        om * om * a0y + 2 * om * t * cy + t * t * a1y + rng.normal(0, 0.010),
        om * om * a0z + 2 * om * t * cz + t * t * a1z + rng.normal(0, 0.010),
        layerFilament,
        rng.uniform(0.50, 1.05),
        rng.uniform(0.40, 0.85),
      );
    }
  }

  // 5. Dense irregular outer spherical shell & molten-gold surface clusters
  const nAnchors = 52;
  final anc = Float32List(nAnchors * 3);
  for (var i = 0; i < nAnchors; i++) {
    final ax = rng.normal(), ay = rng.normal(), az = rng.normal();
    final an = math.sqrt(ax * ax + ay * ay + az * az) + 1e-6;
    anc[i * 3] = ax / an;
    anc[i * 3 + 1] = ay / an;
    anc[i * 3 + 2] = az / an;
  }
  const nShell = 1850;
  for (var i = 0; i < nShell; i++) {
    final aIdx = rng.nextInt(nAnchors) * 3;
    final dx = anc[aIdx] + rng.normal(0, 0.22);
    final dy = anc[aIdx + 1] + rng.normal(0, 0.22);
    final dz = anc[aIdx + 2] + rng.normal(0, 0.22);
    final dn = math.sqrt(dx * dx + dy * dy + dz * dz) + 1e-6;
    final r = rng.uniform(0.85, 1.01);
    addPt(
      (dx / dn) * r,
      (dy / dn) * r,
      (dz / dn) * r,
      layerShell,
      rng.uniform(0.58, 1.32),
      rng.uniform(0.28, 0.82),
    );
  }

  final pointCount = lyr.length;
  final radialDist = Float32List(pointCount);
  final phase = Float32List(pointCount);
  for (var i = 0; i < pointCount; i++) {
    final x = pts[i * 3], y = pts[i * 3 + 1], z = pts[i * 3 + 2];
    radialDist[i] = math.sqrt(x * x + y * y + z * z);
    phase[i] = rng.uniform(0.0, 2.0 * math.pi);
  }

  final lineCount = ll.length;
  final lineMidRadius = Float32List(lineCount);
  for (var i = 0; i < lineCount; i++) {
    final mx = 0.5 * (ls[i * 3] + le[i * 3]);
    final my = 0.5 * (ls[i * 3 + 1] + le[i * 3 + 1]);
    final mz = 0.5 * (ls[i * 3 + 2] + le[i * 3 + 2]);
    lineMidRadius[i] = math.sqrt(mx * mx + my * my + mz * mz);
  }

  return HologramDataset(
    pointCount: pointCount,
    positions: Float32List.fromList(pts),
    layers: Uint8List.fromList(lyr),
    baseAlpha: Float32List.fromList(alp),
    heat: Float32List.fromList(ht),
    phase: phase,
    radialDist: radialDist,
    lineCount: lineCount,
    lineStarts: Float32List.fromList(ls),
    lineEnds: Float32List.fromList(le),
    lineLayers: Uint8List.fromList(ll),
    lineAlpha: Float32List.fromList(la),
    lineMidRadius: lineMidRadius,
  );
}
