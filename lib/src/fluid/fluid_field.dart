import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../font/font_selection.dart';
import '../geometry/shape.dart';
import '../cache/morph_cache.dart';
import '../cache/sized_lru_cache.dart';
import '../morph_repository.dart';
import 'fluid_motion.dart';

/// Padding around the em box covered by a field, in em. Lets inflated or
/// overflowing glyphs keep a correct distance outside the box.
const double fluidPadding = 0.125;

/// Signed distance range encoded in a field texture, in em (±).
const double fluidRange = 0.25;

/// Field resolution for an icon of [size] logical pixels at
/// [devicePixelRatio]. Because the 16-bit distance field stores exact
/// sub-texel distances near the outline, 256×256 stays crisp well past 384 px
/// while costing a quarter as much CPU, upload time, and VRAM as 512×512.
int fluidResolution(double size, double devicePixelRatio) {
  final needed = (1 + 2 * fluidPadding) * size * devicePixelRatio;
  if (needed <= 128) return 128;
  if (needed <= 480) return 256;
  return 512;
}

/// A signed distance field of one glyph over the padded em box.
///
/// Values are in em: negative inside the glyph, positive outside. The GPU
/// texture is reference counted: [retain] returns a handle, and the texture is
/// disposed as soon as the last handle is released.
final class FluidField {
  FluidField._(
    this.size,
    this.data,
    this._image,
    this.path, {
    this.pad = fluidPadding,
  }) : bounds = _inkBounds(data, size, pad);

  /// The glyph's vector outline in em-box coordinates, or null for a blend of
  /// several glyphs. Settled icons are drawn from it.
  final Path? path;

  /// Grid resolution (size × size).
  final int size;

  /// Padding around the em box covered by this field, in em.
  final double pad;

  /// Distances in em, row-major.
  final Float32List data;

  final ui.Image _image;

  /// Bounds of the glyph's ink in em-box coordinates (0..1 is the icon box).
  final Rect bounds;

  var _references = 0;
  var _disposed = false;

  /// Bytes held by this field: the RGBA texture plus the CPU copy.
  int get bytes => size * size * 8;

  /// Returns a new owner's handle. Release it when done.
  FluidFieldHandle retain() {
    assert(!_disposed, 'Cannot retain a released fluid field.');
    _references++;
    return FluidFieldHandle._(this);
  }

  void _release() {
    assert(_references > 0);
    if (--_references == 0) {
      _disposed = true;
      _image.dispose();
    }
  }
}

/// One owner's reference to a [FluidField]; [release] exactly once.
final class FluidFieldHandle {
  FluidFieldHandle._(this.field);

  /// The referenced field.
  final FluidField field;

  var _released = false;

  /// The field's texture, valid until this handle is released.
  ui.Image get image {
    assert(!_released, 'Fluid field handle used after release.');
    return field._image;
  }

  /// Gives up this reference. Further calls do nothing.
  void release() {
    if (_released) return;
    _released = true;
    field._release();
  }
}

Rect _inkBounds(Float32List data, int size, double pad) {
  var minX = size, minY = size, maxX = -1, maxY = -1;
  for (var y = 0; y < size; y++) {
    final row = y * size;
    for (var x = 0; x < size; x++) {
      if (data[row + x] <= 0) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < 0) return Rect.zero;
  final em = (1 + 2 * pad) / size;
  return Rect.fromLTRB(
    minX * em - pad,
    minY * em - pad,
    (maxX + 1) * em - pad,
    (maxY + 1) * em - pad,
  );
}

/// Build-time statistics for the fluid engine (diagnostics only).
abstract final class FluidStats {
  /// Milliseconds spent rasterising each glyph mask.
  static final List<double> rasterMs = <double>[];

  /// Milliseconds spent in the distance transform for each glyph.
  static final List<double> transformMs = <double>[];

  /// Milliseconds spent packing and uploading each field texture.
  static final List<double> uploadMs = <double>[];

  /// Wall-clock milliseconds from request to finished field, per glyph.
  static final List<double> totalMs = <double>[];

  /// Snapshot fields created by interruptions.
  static int snapshots = 0;

  static void reset() {
    rasterMs.clear();
    transformMs.clear();
    uploadMs.clear();
    totalMs.clear();
    snapshots = 0;
  }
}

Path fluidShapePath(MorphShape shape) {
  final path = Path()
    ..fillType = shape.fillRule == MorphFillRule.evenOdd
        ? PathFillType.evenOdd
        : PathFillType.nonZero;
  for (final contour in shape.contours) {
    final p = contour.points;
    path.moveTo(p[0], p[1]);
    for (var i = 2; i < p.length; i += 2) {
      path.lineTo(p[i], p[i + 1]);
    }
    path.close();
  }
  return path;
}

/// Packs distances (em) as 16-bit values in the R and G channels of an RGBA
/// buffer; alpha stays opaque so no premultiplication touches the data.
Uint8List _packPixels(Float32List data) {
  final pixels = Uint8List(data.length * 4);
  for (var i = 0, o = 0; i < data.length; i++, o += 4) {
    var v = data[i] / fluidRange * 0.5 + 0.5;
    if (v < 0) {
      v = 0;
    } else if (v > 1) {
      v = 1;
    }
    final q = (v * 65535 + 0.5).toInt();
    pixels[o] = q >> 8;
    pixels[o + 1] = q & 255;
    pixels[o + 3] = 255;
  }
  return pixels;
}

Future<ui.Image> _upload(Uint8List pixels, int size) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    size,
    size,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

/// Packs [data] (em) into an RGBA texture with 16-bit precision in R and G.
Future<ui.Image> encodeFluidImage(Float32List data, int size) =>
    _upload(_packPixels(data), size);

/// Builds the signed distance field of [shape] at [size] × [size].
///
/// Rasterising, the distance transform and packing run in one background
/// isolate where the platform has them; the UI thread only uploads the
/// finished texture.
Future<FluidField> buildFluidField(MorphShape shape, int size) async {
  final watch = Stopwatch()..start();
  var minX = 0.0, minY = 0.0, maxX = 1.0, maxY = 1.0;
  final contours = <Float64List>[
    for (final contour in shape.contours) contour.points,
  ];
  for (final points in contours) {
    for (var i = 0; i + 1 < points.length; i += 2) {
      final x = points[i];
      final y = points[i + 1];
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }
  final overflow = math.max(
    0.0,
    math.max(math.max(-minX, -minY), math.max(maxX - 1.0, maxY - 1.0)),
  );
  if (!overflow.isFinite || overflow > 2.0) {
    throw const FormatException('Glyph outline exceeds supported fluid bounds');
  }
  final pad = fluidPadding + overflow;
  final (data, pixels, rasterMs, distanceMs, packMs) = await compute(
    _buildField,
    (contours, size, shape.fillRule == MorphFillRule.evenOdd, pad),
  );
  final upload = Stopwatch()..start();
  final image = await _upload(pixels, size);
  FluidStats.rasterMs.add(rasterMs);
  FluidStats.transformMs.add(distanceMs);
  FluidStats.uploadMs.add(packMs + upload.elapsedMicroseconds / 1000);
  FluidStats.totalMs.add(watch.elapsedMicroseconds / 1000);
  return FluidField._(size, data, image, fluidShapePath(shape), pad: pad);
}

double _clampFluidRange(double d) {
  if (d < -fluidRange) return -fluidRange;
  if (d > fluidRange) return fluidRange;
  return d;
}

/// Bakes a weighted mix of fields of equal size into one: the visible shape
/// when a transition is interrupted again before it settles. [poses] are the
/// fields' current poses (see [FluidRigid]); the baked field is unposed. The
/// caller owns the returned handle.
Future<FluidFieldHandle> blendFluidFields(
  List<FluidField> fields,
  List<double> weights, [
  List<FluidRigid>? poses,
]) async {
  final size = fields.first.size;
  assert(fields.every((field) => field.size == size));
  var pad = fluidPadding;
  for (final field in fields) {
    if (field.pad > pad) pad = field.pad;
  }
  final samePad = fields.every((field) => field.pad == pad);
  final Float32List data;
  if (samePad && (poses == null || poses.every((pose) => pose.isIdentity))) {
    data = Float32List(size * size);
    for (var f = 0; f < fields.length; f++) {
      final source = fields[f].data;
      final w = weights[f];
      for (var i = 0; i < data.length; i++) {
        data[i] += _clampFluidRange(source[i]) * w;
      }
    }
  } else {
    final transforms = Float64List(fields.length * 4);
    final sourcePads = Float64List(fields.length);
    for (var f = 0; f < fields.length; f++) {
      final pose = poses == null ? FluidRigid.identity : poses[f];
      transforms
        ..[f * 4] = pose.angle
        ..[f * 4 + 1] = pose.dx
        ..[f * 4 + 2] = pose.dy
        ..[f * 4 + 3] = weights[f];
      sourcePads[f] = fields[f].pad;
    }
    data = await compute(_blendPosed, (
      <Float32List>[for (final field in fields) field.data],
      transforms,
      sourcePads,
      size,
      pad,
    ));
  }
  FluidStats.snapshots++;
  return FluidField._(
    size,
    data,
    await encodeFluidImage(data, size),
    null,
    pad: pad,
  ).retain();
}

Float32List _blendPosed(
  (List<Float32List>, Float64List, Float64List, int, double) input,
) {
  final (sources, transforms, sourcePads, size, targetPad) = input;
  final span = 1 + 2 * targetPad;
  final data = Float32List(size * size);
  for (var f = 0; f < sources.length; f++) {
    final pose = FluidRigid(
      transforms[f * 4],
      transforms[f * 4 + 1],
      transforms[f * 4 + 2],
    );
    final w = transforms[f * 4 + 3];
    final source = sources[f];
    final sourcePad = sourcePads[f];
    for (var y = 0; y < size; y++) {
      final ey = -targetPad + (y + 0.5) * span / size;
      for (var x = 0; x < size; x++) {
        final ex = -targetPad + (x + 0.5) * span / size;
        data[y * size + x] +=
            w *
            _clampFluidRange(
              sampleFluid(
                source,
                size,
                pose.applyX(ex, ey),
                pose.applyY(ex, ey),
                pad: sourcePad,
              ),
            );
      }
    }
  }
  return data;
}

(Float32List, Uint8List, double, double, double) _buildField(
  (List<Float64List>, int, bool, double) input,
) {
  final (contours, n, evenOdd, pad) = input;
  final watch = Stopwatch()..start();
  final inside = _insideAtCenters(contours, n, evenOdd: evenOdd, pad: pad);
  final rasterMs = watch.elapsedMicroseconds / 1000;
  watch
    ..reset()
    ..start();
  final data = _signedDistance(inside, n, pad: pad);
  _refineNearOutline(contours, inside, n, data, pad: pad);
  final distanceMs = watch.elapsedMicroseconds / 1000;
  watch
    ..reset()
    ..start();
  final pixels = _packPixels(data);
  return (data, pixels, rasterMs, distanceMs, watch.elapsedMicroseconds / 1000);
}

/// Whether each grid pixel's centre lies inside the glyph (honouring
/// [evenOdd] or non-zero winding), by scanline crossings at pixel-centre rows.
Uint8List _insideAtCenters(
  List<Float64List> contours,
  int n, {
  required bool evenOdd,
  required double pad,
}) {
  final scale = n / (1 + 2 * pad);
  final crossings = List<List<double>>.generate(n, (_) => <double>[]);
  for (final contour in contours) {
    final m = contour.length;
    for (var i = 0; i < m; i += 2) {
      final j = i + 2 < m ? i + 2 : 0;
      final ax = (contour[i] + pad) * scale;
      final ay = (contour[i + 1] + pad) * scale;
      final bx = (contour[j] + pad) * scale;
      final by = (contour[j + 1] + pad) * scale;
      if (ay == by) continue;
      final up = ay < by;
      final yMin = up ? ay : by, yMax = up ? by : ay;
      // Rows whose centre y + 0.5 lies in [yMin, yMax).
      final first = math.max(0, (yMin - 0.5).ceil());
      final last = math.min(n - 1, (yMax - 0.5).ceil() - 1);
      final slope = (bx - ax) / (by - ay);
      if (evenOdd) {
        for (var y = first; y <= last; y++) {
          crossings[y].add(ax + (y + 0.5 - ay) * slope);
        }
      } else {
        final dir = up ? 1.0 : -1.0;
        for (var y = first; y <= last; y++) {
          crossings[y]
            ..add(ax + (y + 0.5 - ay) * slope)
            ..add(dir);
        }
      }
    }
  }
  final inside = Uint8List(n * n);
  if (evenOdd) {
    for (var y = 0; y < n; y++) {
      final row = crossings[y];
      final count = row.length;
      if (count < 2) continue;
      // In-place insertion sort: scanlines usually have 2–8 crossings.
      for (var i = 1; i < count; i++) {
        final x = row[i];
        var j = i - 1;
        while (j >= 0 && row[j] > x) {
          row[j + 1] = row[j];
          j--;
        }
        row[j + 1] = x;
      }
      final base = y * n;
      for (var k = 0; k + 1 < count; k += 2) {
        final from = math.max(0, (row[k] - 0.5).ceil());
        final to = math.min(n, (row[k + 1] - 0.5).ceil());
        for (var x = from; x < to; x++) {
          inside[base + x] = 1;
        }
      }
    }
    return inside;
  }
  for (var y = 0; y < n; y++) {
    final row = crossings[y];
    final count = row.length ~/ 2;
    if (count == 0) continue;
    // In-place insertion sort of (x, dir) pairs without per-row allocations.
    for (var i = 1; i < count; i++) {
      final x = row[2 * i];
      final d = row[2 * i + 1];
      var j = i - 1;
      while (j >= 0 && row[2 * j] > x) {
        row[2 * (j + 1)] = row[2 * j];
        row[2 * (j + 1) + 1] = row[2 * j + 1];
        j--;
      }
      row[2 * (j + 1)] = x;
      row[2 * (j + 1) + 1] = d;
    }
    var winding = 0;
    final base = y * n;
    for (var k = 0; k < count; k++) {
      winding += row[2 * k + 1].toInt();
      if (winding == 0 || k + 1 == count) continue;
      final from = math.max(0, (row[2 * k] - 0.5).ceil());
      final to = math.min(n, (row[2 * (k + 1)] - 0.5).ceil());
      for (var x = from; x < to; x++) {
        inside[base + x] = 1;
      }
    }
  }
  return inside;
}

/// Signed distance in em (negative inside) from exact distance transforms of
/// the inside mask; [_refineNearOutline] then makes the band near the outline
/// exact.
Float32List _signedDistance(Uint8List inside, int n, {required double pad}) {
  const inf = 1e20;
  // toInside: squared distance to the nearest inside pixel (0 inside);
  // toOutside: squared distance to the nearest outside pixel (0 outside).
  final toInside = Float32List(n * n);
  final toOutside = Float32List(n * n);
  for (var i = 0; i < inside.length; i++) {
    final isInside = inside[i] == 1;
    toInside[i] = isInside ? 0 : inf;
    toOutside[i] = isInside ? inf : 0;
  }
  final f = Float32List(n);
  final d = Float32List(n);
  final z = Float32List(n + 1);
  final v = Int32List(n);
  _edt2d(toInside, n, f, d, z, v);
  _edt2d(toOutside, n, f, d, z, v);
  final emPerPixel = (1 + 2 * pad) / n;
  final out = Float32List(n * n);
  for (var i = 0; i < out.length; i++) {
    final pixels = inside[i] == 1
        ? 0.5 - math.sqrt(toOutside[i])
        : math.sqrt(toInside[i]) - 0.5;
    out[i] = pixels * emPerPixel;
  }
  return out;
}

/// Replaces distances within a few texels of the outline with exact
/// distances to the glyph's polygon edges, signed by the inside mask.
///
/// The distance transform measures between pixel centres and is off by up to
/// a texel near the outline; the endpoints of a transition, and their match
/// with the vector outline, depend only on this band.
void _refineNearOutline(
  List<Float64List> contours,
  Uint8List inside,
  int n,
  Float32List data, {
  required double pad,
}) {
  const band = 6.0;
  const bandSq = band * band;
  final scale = n / (1 + 2 * pad);
  final bestSq = Float32List(n * n)..fillRange(0, n * n, bandSq);
  for (final contour in contours) {
    final m = contour.length;
    for (var i = 0; i < m; i += 2) {
      final j = i + 2 < m ? i + 2 : 0;
      final ax = (contour[i] + pad) * scale;
      final ay = (contour[i + 1] + pad) * scale;
      final bx = (contour[j] + pad) * scale;
      final by = (contour[j + 1] + pad) * scale;
      final dx = bx - ax, dy = by - ay;
      final lengthSquared = dx * dx + dy * dy;
      final invLengthSquared = lengthSquared == 0 ? 0.0 : 1.0 / lengthSquared;
      final x0 = math.max(0, (math.min(ax, bx) - band - 0.5).floor());
      final x1 = math.min(n - 1, (math.max(ax, bx) + band - 0.5).ceil());
      final y0 = math.max(0, (math.min(ay, by) - band - 0.5).floor());
      final y1 = math.min(n - 1, (math.max(ay, by) + band - 0.5).ceil());
      for (var y = y0; y <= y1; y++) {
        final py = y + 0.5;
        final row = y * n;
        for (var x = x0; x <= x1; x++) {
          final px = x + 0.5;
          var t = ((px - ax) * dx + (py - ay) * dy) * invLengthSquared;
          if (t < 0) {
            t = 0;
          } else if (t > 1) {
            t = 1;
          }
          final ex = ax + dx * t - px, ey = ay + dy * t - py;
          final distanceSquared = ex * ex + ey * ey;
          final index = row + x;
          if (distanceSquared < bestSq[index]) {
            bestSq[index] = distanceSquared;
          }
        }
      }
    }
  }
  final emPerPixel = (1 + 2 * pad) / n;
  for (var i = 0; i < data.length; i++) {
    final dSq = bestSq[i];
    if (dSq < bandSq) {
      final distance = math.sqrt(dSq);
      data[i] = (inside[i] == 1 ? -distance : distance) * emPerPixel;
    }
  }
}

/// In-place exact squared Euclidean distance transform of [grid]
/// (Felzenszwalb–Huttenlocher), columns then rows.
void _edt2d(
  Float32List grid,
  int n,
  Float32List f,
  Float32List d,
  Float32List z,
  Int32List v,
) {
  for (var x = 0; x < n; x++) {
    for (var y = 0, i = x; y < n; y++, i += n) {
      f[y] = grid[i];
    }
    _edt1d(f, d, z, v, n);
    for (var y = 0, i = x; y < n; y++, i += n) {
      grid[i] = d[y];
    }
  }
  for (var y = 0; y < n; y++) {
    final row = y * n;
    for (var x = 0; x < n; x++) {
      f[x] = grid[row + x];
    }
    _edt1d(f, d, z, v, n);
    for (var x = 0; x < n; x++) {
      grid[row + x] = d[x];
    }
  }
}

void _edt1d(Float32List f, Float32List d, Float32List z, Int32List v, int n) {
  const inf = 1e20;
  var k = 0;
  v[0] = 0;
  z[0] = -inf;
  z[1] = inf;
  for (var q = 1; q < n; q++) {
    final fq = f[q] + q * q;
    var vk = v[k];
    var s = (fq - (f[vk] + vk * vk)) / (2 * (q - vk));
    while (s <= z[k]) {
      k--;
      vk = v[k];
      s = (fq - (f[vk] + vk * vk)) / (2 * (q - vk));
    }
    k++;
    v[k] = q;
    z[k] = s;
    z[k + 1] = inf;
  }
  k = 0;
  for (var q = 0; q < n; q++) {
    while (z[k + 1] < q) {
      k++;
    }
    final vk = v[k];
    d[q] = (q - vk) * (q - vk) + f[vk];
  }
}

typedef _FieldKey = (
  AssetBundle,
  IconData,
  TextDirection,
  MorphFontSelection,
  int,
);

typedef _Job = (_FieldKey, Future<FluidField> Function());

/// Builds and retains glyph fields within the [MorphCache] field budget.
///
/// Callers receive a [FluidFieldHandle] they must release. Retained fields
/// hold one handle of their own, released on eviction, so textures are freed
/// as soon as neither the cache nor a running transition uses them.
final class FluidFieldStore implements FieldCacheHooks {
  FluidFieldStore._() {
    _cache = _newCache(MorphCacheStore.instance.maxFieldBytes);
    MorphCacheStore.instance.fieldHooks = this;
  }

  static final FluidFieldStore instance = FluidFieldStore._();

  late SizedLruCache<_FieldKey, FluidFieldHandle> _cache;
  var _generation = 0;
  final Map<_FieldKey, List<Completer<FluidFieldHandle>>> _waiters =
      <_FieldKey, List<Completer<FluidFieldHandle>>>{};
  final Map<_FieldKey, int> _cacheGenerations = <_FieldKey, int>{};
  final Queue<_Job> _urgent = Queue<_Job>();
  final Queue<_Job> _background = Queue<_Job>();
  var _scheduled = false;
  var _running = 0;
  var _skipNextWebFrame = false;
  var _urgentStartedThisFrame = 0;
  var _urgentBudgetResetScheduled = false;

  /// Builds in flight at once. Native platforms build in background isolates,
  /// so a few can overlap; the web has no isolates and builds one at a time.
  static const int _maxRunning = kIsWeb ? 1 : 3;
  static const int _immediateUrgentBudget = kIsWeb ? 2 : _maxRunning;

  static SizedLruCache<_FieldKey, FluidFieldHandle> _newCache(int maxBytes) =>
      SizedLruCache<_FieldKey, FluidFieldHandle>(
        maximumSize: maxBytes == 0 ? 0 : 1 << 20,
        maximumSizeBytes: maxBytes,
        onEvict: (handle) => handle.release(),
      );

  @override
  int get length => _cache.length;

  @override
  int get bytes => _cache.currentSizeBytes;

  /// Glyphs waiting to be built or building now.
  int get pending => _urgent.length + _background.length + _running;

  @override
  void reset(int maxBytes) {
    _generation++;
    final previous = _cache;
    _cache = _newCache(maxBytes);
    previous.clear();
    // A build owned by a finished zone (a completed test) must not block the
    // queue forever.
    _running = 0;
    _scheduled = false;
    _skipNextWebFrame = false;
    _urgentStartedThisFrame = 0;
    _urgentBudgetResetScheduled = false;
    _schedule();
  }

  /// Returns a handle to the field of [icon]; the caller must release it.
  ///
  /// Widgets pass [urgent] so their glyphs build before precached ones.
  Future<FluidFieldHandle> acquire(
    AssetBundle bundle,
    IconData icon,
    TextDirection direction,
    MorphFontSelection fontSelection,
    int size, {
    bool urgent = true,
  }) {
    final key = (bundle, icon, direction, fontSelection, size);
    final cached = _cache.get(key);
    if (cached != null) {
      return Future<FluidFieldHandle>.value(cached.field.retain());
    }
    final completer = Completer<FluidFieldHandle>();
    final waiting = _waiters[key];
    if (waiting != null) {
      _cacheGenerations[key] = _generation;
      waiting.add(completer);
      if (urgent) {
        _promote(key);
        _schedule();
      }
      return completer.future;
    }
    _waiters[key] = <Completer<FluidFieldHandle>>[completer];
    _cacheGenerations[key] = _generation;
    final job = (
      key,
      () => MorphRepository.forBundle(bundle)
          .shapeFor(icon, direction, fontSelection)
          .then((shape) => buildFluidField(shape, size)),
    );
    (urgent ? _urgent : _background).add(job);
    _schedule();
    return completer.future;
  }

  void _promote(_FieldKey key) {
    for (final job in _background) {
      if (job.$1 == key) {
        _background.remove(job);
        _urgent.add(job);
        return;
      }
    }
  }

  void _scheduleUrgentBudgetReset() {
    if (_urgentBudgetResetScheduled) return;
    _urgentBudgetResetScheduled = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      _urgentBudgetResetScheduled = false;
      _urgentStartedThisFrame = 0;
      _schedule();
    }, debugLabel: 'morphnext.fluidUrgentBudget');
    binding.ensureVisualUpdate();
  }

  /// Starts urgent single-icon pairs immediately so a tap or comparison starts
  /// on frame 0 without waiting an extra vsync; larger bursts and background
  /// precaching yield across frames so animations stay smooth.
  void _schedule() {
    if (_running >= _maxRunning || (_urgent.isEmpty && _background.isEmpty)) {
      return;
    }
    if (_urgent.isNotEmpty &&
        _urgentStartedThisFrame < _immediateUrgentBudget) {
      while (_running < _maxRunning &&
          _urgent.isNotEmpty &&
          _urgentStartedThisFrame < _immediateUrgentBudget) {
        _urgentStartedThisFrame++;
        _scheduleUrgentBudgetReset();
        _start(_urgent.removeFirst());
      }
      if (_urgent.isEmpty && _background.isEmpty) return;
    }
    if (_scheduled || _running >= _maxRunning) {
      return;
    }
    _scheduled = true;
    final binding = SchedulerBinding.instance;
    if (kIsWeb && _urgent.isEmpty) {
      // Precaching on the web shares the UI thread: run in idle scheduler
      // slots so active animations keep their frame budget.
      unawaited(
        binding.scheduleTask<void>(
          () {
            _scheduled = false;
            if (_running >= _maxRunning) return;
            final queue = _urgent.isNotEmpty ? _urgent : _background;
            if (queue.isEmpty) return;
            _start(queue.removeFirst());
          },
          Priority.idle,
          debugLabel: 'morphnext.fluidPrecache',
        ),
      );
      return;
    }
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (kIsWeb && _skipNextWebFrame && _urgent.length > 1) {
        // Give active shader animations one clean vsync between consecutive
        // UI-thread builds when a burst of glyphs is warming on the web.
        _skipNextWebFrame = false;
        _schedule();
        return;
      }
      while (_running < _maxRunning) {
        final queue = _urgent.isNotEmpty ? _urgent : _background;
        if (queue.isEmpty) return;
        if (kIsWeb) _skipNextWebFrame = _urgent.isNotEmpty;
        _start(queue.removeFirst());
      }
    }, debugLabel: 'morphnext.fluidField');
    binding.ensureVisualUpdate();
  }

  void _start(_Job job) {
    final (key, build) = job;
    final runGeneration = _generation;
    _running++;
    build()
        .then(
          (field) {
            final waiters = _waiters.remove(key) ?? const [];
            final cacheGeneration = _cacheGenerations.remove(key);
            // Retain our own reference before notifying waiters so the field
            // cannot be disposed while we decide whether to cache it.
            final own = field.retain();
            for (final waiter in waiters) {
              waiter.complete(field.retain());
            }
            if (cacheGeneration != _generation ||
                !_cache.putSized(key, own, field.bytes)) {
              own.release();
            }
          },
          onError: (Object error, StackTrace stack) {
            _cacheGenerations.remove(key);
            final waiters = _waiters.remove(key) ?? const [];
            for (final waiter in waiters) {
              waiter.completeError(error, stack);
            }
          },
        )
        .whenComplete(() {
          // A reset already forgot builds of earlier generations.
          if (runGeneration == _generation) _running--;
          _schedule();
        });
  }
}
