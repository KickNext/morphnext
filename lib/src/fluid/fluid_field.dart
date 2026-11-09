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

/// Padding around the em box covered by a field, in em. Lets inflated or
/// overflowing glyphs keep a correct distance outside the box.
const double fluidPadding = 0.125;

/// Signed distance range encoded in a field texture, in em (±).
const double fluidRange = 0.25;

/// Field resolution for an icon of [size] logical pixels at
/// [devicePixelRatio]: at least one field texel per device pixel.
int fluidResolution(double size, double devicePixelRatio) {
  final needed = (1 + 2 * fluidPadding) * size * devicePixelRatio;
  if (needed <= 128) return 128;
  if (needed <= 256) return 256;
  return 512;
}

/// A signed distance field of one glyph over the padded em box.
///
/// Values are in em: negative inside the glyph, positive outside. The GPU
/// texture is reference counted: [retain] returns a handle, and the texture is
/// disposed as soon as the last handle is released.
final class FluidField {
  FluidField._(this.size, this.data, this._image, this.path)
    : bounds = _inkBounds(data, size);

  /// The glyph's vector outline in em-box coordinates, or null for a blend of
  /// several glyphs. Settled icons are drawn from it.
  final Path? path;

  /// Grid resolution (size × size).
  final int size;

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

Rect _inkBounds(Float32List data, int size) {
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
  final em = (1 + 2 * fluidPadding) / size;
  return Rect.fromLTRB(
    minX * em - fluidPadding,
    minY * em - fluidPadding,
    (maxX + 1) * em - fluidPadding,
    (maxY + 1) * em - fluidPadding,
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

  /// Snapshot fields created by interruptions.
  static int snapshots = 0;

  static void reset() {
    rasterMs.clear();
    transformMs.clear();
    uploadMs.clear();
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

/// Packs [data] (em) into an RGBA texture with 16-bit precision in R and G.
Future<ui.Image> encodeFluidImage(Float32List data, int size) {
  final pixels = Uint8List(size * size * 4);
  for (var i = 0; i < data.length; i++) {
    final v = (data[i] / fluidRange * 0.5 + 0.5).clamp(0.0, 1.0);
    final q = (v * 65535).round();
    pixels[i * 4] = q >> 8;
    pixels[i * 4 + 1] = q & 255;
    pixels[i * 4 + 3] = 255;
  }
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

/// Builds the signed distance field of [shape] at [size] × [size].
Future<FluidField> buildFluidField(MorphShape shape, int size) async {
  final watch = Stopwatch()..start();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final scale = size / (1 + 2 * fluidPadding);
  final path = fluidShapePath(shape);
  canvas
    ..scale(scale)
    ..translate(fluidPadding, fluidPadding)
    ..drawPath(path, Paint()..color = const Color(0xffffffff));
  final picture = recorder.endRecording();
  final mask = await picture.toImage(size, size);
  picture.dispose();
  final rgba = (await mask.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  mask.dispose();
  final coverage = Uint8List(size * size);
  for (var i = 0; i < coverage.length; i++) {
    coverage[i] = rgba.getUint8(i * 4 + 3);
  }
  FluidStats.rasterMs.add(watch.elapsedMicroseconds / 1000);

  watch
    ..reset()
    ..start();
  final data = await compute(_signedDistance, (coverage, size));
  FluidStats.transformMs.add(watch.elapsedMicroseconds / 1000);

  watch
    ..reset()
    ..start();
  final image = await encodeFluidImage(data, size);
  FluidStats.uploadMs.add(watch.elapsedMicroseconds / 1000);
  return FluidField._(size, data, image, path);
}

/// Bakes a weighted mix of fields of equal size into one: the visible shape
/// when a transition is interrupted again before it settles. The caller owns
/// the returned handle.
Future<FluidFieldHandle> blendFluidFields(
  List<FluidField> fields,
  List<double> weights,
) async {
  final size = fields.first.size;
  assert(fields.every((field) => field.size == size));
  final data = Float32List(size * size);
  for (var f = 0; f < fields.length; f++) {
    final source = fields[f].data;
    final w = weights[f];
    for (var i = 0; i < data.length; i++) {
      data[i] += source[i] * w;
    }
  }
  FluidStats.snapshots++;
  return FluidField._(
    size,
    data,
    await encodeFluidImage(data, size),
    null,
  ).retain();
}

Float32List _signedDistance((Uint8List, int) message) {
  final (coverage, n) = message;
  final inside = Uint8List(n * n), outside = Uint8List(n * n);
  for (var i = 0; i < n * n; i++) {
    final on = coverage[i] >= 128;
    inside[i] = on ? 1 : 0;
    outside[i] = on ? 0 : 1;
  }
  final toInside = _edt(inside, n), toOutside = _edt(outside, n);
  final emPerPixel = (1 + 2 * fluidPadding) / n;
  final out = Float32List(n * n);
  for (var i = 0; i < out.length; i++) {
    // Sub-pixel edge from anti-aliased coverage keeps outlines smooth.
    final edge = 0.5 - coverage[i] / 255;
    final px = inside[i] == 1
        ? -(math.sqrt(toOutside[i]) - 0.5)
        : math.sqrt(toInside[i]) - 0.5;
    final onEdge = coverage[i] > 0 && coverage[i] < 255;
    out[i] = (onEdge ? edge : px) * emPerPixel;
  }
  return out;
}

/// Felzenszwalb–Huttenlocher exact squared Euclidean distance transform.
Float64List _edt(Uint8List feature, int n) {
  const inf = 1e20;
  final grid = Float64List(n * n);
  for (var i = 0; i < n * n; i++) {
    grid[i] = feature[i] == 1 ? 0 : inf;
  }
  final f = Float64List(n), d = Float64List(n), z = Float64List(n + 1);
  final v = Int32List(n);
  void pass() {
    var k = 0;
    v[0] = 0;
    z[0] = -inf;
    z[1] = inf;
    for (var q = 1; q < n; q++) {
      var s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
      while (s <= z[k]) {
        k--;
        s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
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
      d[q] = (q - v[k]) * (q - v[k]) + f[v[k]];
    }
  }

  for (var x = 0; x < n; x++) {
    for (var y = 0; y < n; y++) {
      f[y] = grid[y * n + x];
    }
    pass();
    for (var y = 0; y < n; y++) {
      grid[y * n + x] = d[y];
    }
  }
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      f[x] = grid[y * n + x];
    }
    pass();
    for (var x = 0; x < n; x++) {
      grid[y * n + x] = d[x];
    }
  }
  return grid;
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
  final Queue<_Job> _urgent = Queue<_Job>();
  final Queue<_Job> _background = Queue<_Job>();
  var _scheduled = false;
  var _running = false;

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
  int get pending => _urgent.length + _background.length + (_running ? 1 : 0);

  @override
  void reset(int maxBytes) {
    _generation++;
    final previous = _cache;
    _cache = _newCache(maxBytes);
    previous.clear();
    // A build owned by a finished zone (a completed test) must not block the
    // queue forever.
    _running = false;
    _scheduled = false;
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
      waiting.add(completer);
      if (urgent) _promote(key);
      return completer.future;
    }
    _waiters[key] = <Completer<FluidFieldHandle>>[completer];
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

  /// Builds one field per frame after the frame is drawn, so warming many
  /// glyphs never blocks animation for long.
  void _schedule() {
    if (_scheduled || _running || (_urgent.isEmpty && _background.isEmpty)) {
      return;
    }
    _scheduled = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (_running) return;
      final queue = _urgent.isNotEmpty ? _urgent : _background;
      if (queue.isEmpty) return;
      final (key, build) = queue.removeFirst();
      final generation = _generation;
      _running = true;
      build()
          .then(
            (field) {
              final waiters = _waiters.remove(key) ?? const [];
              // Waiters take their references before the cache may decline
              // the field, so it is never disposed while still wanted.
              for (final waiter in waiters) {
                waiter.complete(field.retain());
              }
              final own = field.retain();
              if (generation != _generation ||
                  !_cache.putSized(key, own, field.bytes)) {
                own.release();
              }
            },
            onError: (Object error, StackTrace stack) {
              final waiters = _waiters.remove(key) ?? const [];
              for (final waiter in waiters) {
                waiter.completeError(error, stack);
              }
            },
          )
          .whenComplete(() {
            _running = false;
            _schedule();
          });
    }, debugLabel: 'morphnext.fluidField');
    binding.ensureVisualUpdate();
  }
}
