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
import '../morph_repository.dart';

/// Padding around the em box covered by a field, in em. Lets inflated or
/// overflowing glyphs keep a correct distance outside the box.
const double sdfPadding = 0.125;

/// Signed distance range encoded in a field texture, in em (±).
const double sdfRange = 0.25;

/// A signed distance field of one glyph over the padded em box.
///
/// Values are in em: negative inside the glyph, positive outside.
final class SdfField {
  SdfField(this.size, this.data, this.image) : bounds = _inkBounds(data, size);

  /// Grid resolution (size × size).
  final int size;

  /// Distances in em, row-major.
  final Float32List data;

  /// The same distances packed as 16-bit values in the R and G channels.
  final ui.Image image;

  /// Bounds of the glyph's ink in em-box coordinates (0..1 is the icon box).
  final Rect bounds;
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
  final em = (1 + 2 * sdfPadding) / size;
  return Rect.fromLTRB(
    minX * em - sdfPadding,
    minY * em - sdfPadding,
    (maxX + 1) * em - sdfPadding,
    (maxY + 1) * em - sdfPadding,
  );
}

/// Build-time statistics for the experimental SDF renderer.
abstract final class SdfStats {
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

Path sdfShapePath(MorphShape shape) {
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
Future<ui.Image> encodeSdfImage(Float32List data, int size) {
  final pixels = Uint8List(size * size * 4);
  for (var i = 0; i < data.length; i++) {
    final v = (data[i] / sdfRange * 0.5 + 0.5).clamp(0.0, 1.0);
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
Future<SdfField> buildSdfField(MorphShape shape, int size) async {
  final watch = Stopwatch()..start();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final scale = size / (1 + 2 * sdfPadding);
  canvas
    ..scale(scale)
    ..translate(sdfPadding, sdfPadding)
    ..drawPath(sdfShapePath(shape), Paint()..color = const Color(0xffffffff));
  final picture = recorder.endRecording();
  final mask = await picture.toImage(size, size);
  picture.dispose();
  final rgba = (await mask.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  mask.dispose();
  final coverage = Uint8List(size * size);
  for (var i = 0; i < coverage.length; i++) {
    coverage[i] = rgba.getUint8(i * 4 + 3);
  }
  SdfStats.rasterMs.add(watch.elapsedMicroseconds / 1000);

  watch
    ..reset()
    ..start();
  final data = await compute(_signedDistance, (coverage, size));
  SdfStats.transformMs.add(watch.elapsedMicroseconds / 1000);

  watch
    ..reset()
    ..start();
  final image = await encodeSdfImage(data, size);
  SdfStats.uploadMs.add(watch.elapsedMicroseconds / 1000);
  return SdfField(size, data, image);
}

/// Bakes a weighted mix of fields into one: the visible shape when a
/// transition is interrupted a second time before it settles.
Future<SdfField> blendSdfFields(
  List<SdfField> fields,
  List<double> weights,
) async {
  final size = fields.first.size;
  final data = Float32List(size * size);
  for (var f = 0; f < fields.length; f++) {
    final source = fields[f].data;
    final w = weights[f];
    for (var i = 0; i < data.length; i++) {
      data[i] += source[i] * w;
    }
  }
  SdfStats.snapshots++;
  return SdfField(size, data, await encodeSdfImage(data, size));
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
  final emPerPixel = (1 + 2 * sdfPadding) / n;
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

typedef _FieldKey = (AssetBundle, IconData, TextDirection, int);

/// Bounded cache of glyph fields shared by every [SdfField] consumer.
final class SdfFieldCache {
  SdfFieldCache._();

  static const _capacity = 192;
  static final LinkedHashMap<_FieldKey, Future<SdfField>> _entries =
      LinkedHashMap<_FieldKey, Future<SdfField>>();

  static int get length => _entries.length;

  /// Glyphs waiting to be built.
  static int get pending => _pending;

  static var _pending = 0;
  static Future<void> _tail = Future<void>.value();

  /// Builds one field at a time and lets a frame render between builds, so
  /// warming many glyphs never blocks animation for long.
  static Future<SdfField> _enqueue(Future<SdfField> Function() build) {
    _pending++;
    final result = _tail
        .then((_) => SchedulerBinding.instance.endOfFrame)
        .then((_) => build());
    _tail = result
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _pending--);
    return result;
  }

  static void clear() => _entries.clear();

  static Future<SdfField> fieldFor(
    AssetBundle bundle,
    IconData icon,
    TextDirection direction,
    int size, [
    MorphFontSelection fontSelection = defaultMorphFontSelection,
  ]) {
    final key = (bundle, icon, direction, size);
    final cached = _entries.remove(key);
    if (cached != null) {
      _entries[key] = cached;
      return cached;
    }
    final future = _enqueue(
      () => MorphRepository.forBundle(bundle)
          .shapeFor(icon, direction, fontSelection)
          .then((shape) => buildSdfField(shape, size)),
    );
    _entries[key] = future;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) => _entries.remove(key)),
    );
    while (_entries.length > _capacity) {
      _entries.remove(_entries.keys.first);
    }
    return future;
  }
}
