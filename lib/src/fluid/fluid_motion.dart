import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'fluid_field.dart';

/// A rotation plus translation in em: `q -> R(angle) q + (dx, dy)`.
///
/// Fields are drawn through these: a field's pose maps a point of the icon
/// box to the point of the glyph it shows there.
final class FluidRigid {
  FluidRigid(this.angle, this.dx, this.dy)
    : cos = math.cos(angle),
      sin = math.sin(angle);

  FluidRigid._identity() : angle = 0, dx = 0, dy = 0, cos = 1, sin = 0;

  static final FluidRigid identity = FluidRigid._identity();

  /// Rotation in radians, not wrapped: a turn of 3π/2 stays one.
  final double angle;
  final double dx;
  final double dy;
  final double cos;
  final double sin;

  bool get isIdentity => angle == 0 && dx == 0 && dy == 0;

  double applyX(double x, double y) => cos * x - sin * y + dx;
  double applyY(double x, double y) => sin * x + cos * y + dy;

  /// This transform after [first]: `q -> this(first(q))`.
  FluidRigid after(FluidRigid first) => FluidRigid(
    angle + first.angle,
    applyX(first.dx, first.dy),
    applyY(first.dx, first.dy),
  );

  FluidRigid get inverse {
    // R(-a)(q - d)
    return FluidRigid(-angle, -(cos * dx + sin * dy), sin * dx - cos * dy);
  }

  /// The axis-aligned bounds of [rect] after this transform.
  Rect transformBounds(Rect rect) {
    if (isIdentity || rect.isEmpty) return rect;
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final corner in <Offset>[
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
    ]) {
      final x = applyX(corner.dx, corner.dy);
      final y = applyY(corner.dx, corner.dy);
      left = math.min(left, x);
      top = math.min(top, y);
      right = math.max(right, x);
      bottom = math.max(bottom, y);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  @override
  bool operator ==(Object other) =>
      other is FluidRigid &&
      other.angle == angle &&
      other.dx == dx &&
      other.dy == dy;

  @override
  int get hashCode => Object.hash(angle, dx, dy);

  @override
  String toString() => 'FluidRigid($angle, $dx, $dy)';
}

/// The movement of one transition: a turn by [angle] about [center] and a
/// slide by [shift], all in em of the icon box.
@immutable
final class FluidMotion {
  const FluidMotion(this.angle, this.center, this.shift);

  final double angle;
  final Offset center;
  final Offset shift;

  /// The movement done at progress [t] (0 = none, 1 = all; may overshoot).
  FluidRigid at(double t) {
    final rotation = FluidRigid(angle * t, 0, 0);
    // R(a t)(q - c) + c + t * shift
    return FluidRigid(
      angle * t,
      center.dx - rotation.applyX(center.dx, center.dy) + shift.dx * t,
      center.dy - rotation.applyY(center.dx, center.dy) + shift.dy * t,
    );
  }

  @override
  String toString() =>
      'FluidMotion(${(angle * 180 / math.pi).toStringAsFixed(1)}°, '
      'about $center, by $shift)';
}

/// Bilinear sample of a field grid of [size]² at em coordinates [x], [y];
/// beyond the grid the border value continues, as with a clamped texture.
double sampleFluid(
  Float32List data,
  int size,
  double x,
  double y, {
  double pad = fluidPadding,
}) {
  final span = 1 + 2 * pad;
  var tx = (x + pad) / span * size - 0.5;
  var ty = (y + pad) / span * size - 0.5;
  final last = size - 1.0;
  if (tx < 0) {
    tx = 0;
  } else if (tx > last) {
    tx = last;
  }
  if (ty < 0) {
    ty = 0;
  } else if (ty > last) {
    ty = last;
  }
  var x0 = tx.floor();
  var y0 = ty.floor();
  if (x0 > size - 2) x0 = size - 2;
  if (y0 > size - 2) y0 = size - 2;
  final fx = tx - x0;
  final fy = ty - y0;
  final i = y0 * size + x0;
  final top = data[i] + (data[i + 1] - data[i]) * fx;
  final bottom = data[i + size] + (data[i + size + 1] - data[i + size]) * fx;
  return top + (bottom - top) * fy;
}

const int _signatureSize = 48;
const int _coarseGrid = 16;
const int _grid = 40;
const int _maxCachedMotionsPerField = 32;

/// Small copies of glyph fields for matching shapes, made once per field.
final Expando<Float32List> _signatures = Expando<Float32List>('fluidSignature');

/// GC-safe cache of identity-pose motions per source field, so repeated
/// transitions between cached glyphs skip re-evaluating the 40×40 grid.
final Expando<List<(WeakReference<FluidField>, FluidMotion?)>>
_identityMotions = Expando<List<(WeakReference<FluidField>, FluidMotion?)>>(
  'fluidIdentityMotions',
);

Float32List _signatureOf(FluidField field) =>
    _signatures[field] ??= _downsample(field);

Float32List _downsample(FluidField field) {
  const n = _signatureSize;
  const span = 1 + 2 * fluidPadding;
  final out = Float32List(n * n);
  for (var y = 0; y < n; y++) {
    final ey = -fluidPadding + (y + 0.5) * span / n;
    for (var x = 0; x < n; x++) {
      final ex = -fluidPadding + (x + 0.5) * span / n;
      out[y * n + x] = sampleFluid(
        field.data,
        field.size,
        ex,
        ey,
        pad: field.pad,
      );
    }
  }
  return out;
}

double _sampleSig(Float32List data, double x, double y) {
  const n = _signatureSize;
  const scale = n / (1 + 2 * fluidPadding);
  const last = n - 1.0;
  var tx = (x + fluidPadding) * scale - 0.5;
  var ty = (y + fluidPadding) * scale - 0.5;
  if (tx < 0) {
    tx = 0;
  } else if (tx > last) {
    tx = last;
  }
  if (ty < 0) {
    ty = 0;
  } else if (ty > last) {
    ty = last;
  }
  var x0 = tx.floor();
  var y0 = ty.floor();
  if (x0 > n - 2) x0 = n - 2;
  if (y0 > n - 2) y0 = n - 2;
  final fx = tx - x0;
  final fy = ty - y0;
  final i = y0 * n + x0;
  final top = data[i] + (data[i + 1] - data[i]) * fx;
  final bottom = data[i + n] + (data[i + n + 1] - data[i + n]) * fx;
  return top + (bottom - top) * fy;
}

/// Finds a turn or slide that carries the glyph [from], drawn through
/// [fromPose], onto the glyph [to], or null when moving explains the change
/// no better than staying in place.
///
/// Candidates turn in steps of 15° (relative to the glyph, so a glyph that
/// is already half turned can finish its turn) and either stay centred or
/// slide onto the target's centre. The fit is the overlap of the moved ink
/// with the target ink (intersection over union). Among fits as good as the
/// best, the smallest movement wins; a half turn goes clockwise. A movement is
/// used only when the moved glyph covers most of the target and fits clearly
/// better than staying; a glyph that is already turned or moved (an
/// interrupted transition) may move on whenever that fits better, so it can
/// finish or undo its turn.
FluidMotion? fluidMotion(
  FluidField from,
  FluidRigid fromPose,
  FluidField to, {
  double minimumFit = 0.6,
  double minimumGain = 0.12,
}) {
  final cacheable =
      fromPose.isIdentity && minimumFit == 0.6 && minimumGain == 0.12;
  if (cacheable) {
    if (identical(from, to)) return null;
    final entries = _identityMotions[from];
    if (entries != null) {
      for (var i = entries.length - 1; i >= 0; i--) {
        final target = entries[i].$1.target;
        if (target == null) {
          entries.removeAt(i);
        } else if (identical(target, to)) {
          return entries[i].$2;
        }
      }
    }
  }

  final computed = _computeFluidMotion(
    from,
    fromPose,
    to,
    minimumFit: minimumFit,
    minimumGain: minimumGain,
  );
  if (cacheable) {
    final entries = _identityMotions[from] ??=
        <(WeakReference<FluidField>, FluidMotion?)>[];
    if (entries.length >= _maxCachedMotionsPerField) {
      entries.removeAt(0);
    }
    entries.add((WeakReference<FluidField>(to), computed));
  }
  return computed;
}

FluidMotion? _computeFluidMotion(
  FluidField from,
  FluidRigid fromPose,
  FluidField to, {
  required double minimumFit,
  required double minimumGain,
}) {
  final source = _signatureOf(from);
  final target = _signatureOf(to);
  const points = _grid * _grid;
  final xs = Float64List(points);
  final ys = Float64List(points);
  final inTarget = Uint8List(points);
  var targetCount = 0, tx = 0.0, ty = 0.0;
  var sourceCount = 0, sx = 0.0, sy = 0.0;
  for (var k = 0; k < points; k++) {
    final x = (k % _grid + 0.5) / _grid;
    final y = (k ~/ _grid + 0.5) / _grid;
    xs[k] = x;
    ys[k] = y;
    if (_sampleSig(target, x, y) < 0) {
      inTarget[k] = 1;
      targetCount++;
      tx += x;
      ty += y;
    }
    final gx = fromPose.applyX(x, y), gy = fromPose.applyY(x, y);
    if (_sampleSig(source, gx, gy) < 0) {
      sourceCount++;
      sx += x;
      sy += y;
    }
  }
  if (targetCount == 0 || sourceCount == 0) return null;
  final center = Offset(sx / sourceCount, sy / sourceCount);
  final toward = Offset(tx / targetCount, ty / targetCount) - center;

  const coarsePoints = _coarseGrid * _coarseGrid;
  final cxs = Float64List(coarsePoints);
  final cys = Float64List(coarsePoints);
  final cInTarget = Uint8List(coarsePoints);
  for (var k = 0; k < coarsePoints; k++) {
    final x = (k % _coarseGrid + 0.5) / _coarseGrid;
    final y = (k ~/ _coarseGrid + 0.5) / _coarseGrid;
    cxs[k] = x;
    cys[k] = y;
    if (_sampleSig(target, x, y) < 0) {
      cInTarget[k] = 1;
    }
  }

  double fitOn(
    FluidMotion motion,
    Float64List gridX,
    Float64List gridY,
    Uint8List wantedMask,
  ) {
    // A target point shows the source glyph at fromPose(motion⁻¹(q)).
    final back = fromPose.after(motion.at(1).inverse);
    final cos = back.cos, sin = back.sin, dx = back.dx, dy = back.dy;
    var both = 0, either = 0;
    for (var k = 0; k < wantedMask.length; k++) {
      final x = gridX[k], y = gridY[k];
      final inside =
          _sampleSig(source, cos * x - sin * y + dx, sin * x + cos * y + dy) <
          0;
      final wanted = wantedMask[k] == 1;
      if (inside && wanted) both++;
      if (inside || wanted) either++;
    }
    return either == 0 ? 0 : both / either;
  }

  final shifts = toward.dx * toward.dx + toward.dy * toward.dy < 2e-4
      ? const <Offset>[Offset.zero]
      : <Offset>[Offset.zero, toward];

  // Coarse 16×16 pass prunes clearly non-matching angles before the exact
  // 40×40 pass evaluates the surviving candidates.
  final coarse = <(double, FluidMotion)>[];
  var coarseTop = fitOn(
    FluidMotion(0, center, Offset.zero),
    cxs,
    cys,
    cInTarget,
  );
  for (var step = -12; step <= 12; step++) {
    final angle = step * math.pi / 12 + fromPose.angle;
    for (final shift in shifts) {
      final motion = FluidMotion(angle, center, shift);
      final score = fitOn(motion, cxs, cys, cInTarget);
      if (score > coarseTop) coarseTop = score;
      coarse.add((score, motion));
    }
  }

  final still = fitOn(FluidMotion(0, center, Offset.zero), xs, ys, inTarget);
  final coarseCutoff = coarseTop - 0.15;
  final candidates = <(double, FluidMotion)>[];
  var top = still;
  for (final (coarseScore, motion) in coarse) {
    if (coarseScore < coarseCutoff) continue;
    final score = fitOn(motion, xs, ys, inTarget);
    if (score > top) top = score;
    candidates.add((score, motion));
  }

  (double, FluidMotion)? best;
  for (final candidate in candidates) {
    if (candidate.$1 < top - 0.02) continue;
    if (best == null || _smaller(candidate.$2, best.$2)) best = candidate;
  }
  if (best == null) return null;
  final (score, motion) = best;
  final gain = fromPose.isIdentity ? minimumGain : 0.0;
  if (score < minimumFit || score - still <= gain) return null;
  if (motion.angle.abs() < 1e-6 && motion.shift.distance < 0.02) return null;
  return motion;
}

bool _smaller(FluidMotion a, FluidMotion b) {
  final da = a.angle.abs(), db = b.angle.abs();
  if ((da - db).abs() > 1e-9) return da < db;
  // A half turn either way: clockwise on screen (y points down).
  if ((a.angle - b.angle).abs() > 1e-9) return a.angle > b.angle;
  return a.shift.distance < b.shift.distance;
}
