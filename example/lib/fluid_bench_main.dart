// Benchmark for the fluid and outline engines. Run in profile mode:
// flutter run -d windows --profile -t lib/fluid_bench_main.dart
// Prints one `FLUID_BENCH_RESULT {json}` line and exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:morphnext/morphnext.dart';
// ignore: implementation_imports
import 'package:morphnext/src/fluid/fluid_field.dart';
// ignore: implementation_imports
import 'package:morphnext/src/font/font_selection.dart';
// ignore: implementation_imports
import 'package:morphnext/src/morph_repository.dart';

import 'icon_catalog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: _Bench(), debugShowCheckedModeBanner: false));
}

typedef _Pair = (IconData, IconData);

List<_Pair> _pairs(int count, int seed) {
  final random = math.Random(seed);
  final catalog = heroIconCatalog;
  return [
    for (var i = 0; i < count; i++)
      (
        catalog[random.nextInt(catalog.length)].icon,
        catalog[random.nextInt(catalog.length)].icon,
      ),
  ];
}

Map<String, double> _summary(List<double> values) {
  if (values.isEmpty) return const {};
  final sorted = [...values]..sort();
  return {
    'n': values.length.toDouble(),
    'avg': values.reduce((a, b) => a + b) / values.length,
    'p50': sorted[sorted.length ~/ 2],
    'p95': sorted[((sorted.length - 1) * 0.95).round()],
    'max': sorted.last,
  };
}

enum _Engine { none, fluid, outline }

class _Bench extends StatefulWidget {
  const _Bench();

  @override
  State<_Bench> createState() => _BenchState();
}

class _BenchState extends State<_Bench> {
  final _grid = _pairs(84, 11);
  var _engine = _Engine.none;
  var _showTo = false;
  var _sparse = false;
  var _window = 0;
  final Set<int> _flipped = {};
  var _status = 'starting';
  final List<FrameTiming> _timings = [];

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    unawaited(_run());
  }

  Future<void> _frames(Duration duration) async {
    final end = DateTime.now().add(duration);
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      setState(() {
        if (_sparse) {
          // Eight icons change at a time; the rest stay at rest.
          for (var i = 0; i < 8; i++) {
            final index = (_window * 8 + i) % _grid.length;
            if (!_flipped.remove(index)) _flipped.add(index);
          }
          _window++;
        } else {
          _showTo = !_showTo;
        }
      });
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }

  Map<String, Object> _frameSummary() {
    final build = [
      for (final t in _timings) t.buildDuration.inMicroseconds / 1000,
    ];
    final raster = [
      for (final t in _timings) t.rasterDuration.inMicroseconds / 1000,
    ];
    final total = [for (final t in _timings) t.totalSpan.inMicroseconds / 1000];
    return {
      'frames': _timings.length,
      'build_ms': _summary(build),
      'raster_ms': _summary(raster),
      'total_ms': _summary(total),
    };
  }

  Future<void> _run() async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;
    final bundle = DefaultAssetBundle.of(context);
    final direction = Directionality.of(context);
    final result = <String, Object>{
      'devicePixelRatio': MediaQuery.devicePixelRatioOf(context),
    };

    // 1. Per-glyph field cost, serial, at three resolutions.
    final icons = {
      for (final (a, b) in _pairs(60, 3)) ...[a, b],
    }.toList();
    final repository = MorphRepository.forBundle(bundle);
    for (final icon in icons) {
      await repository.shapeFor(icon, direction); // outline parsing excluded
    }
    for (final size in [128, 256, 512]) {
      setState(() => _status = 'fields $size');
      MorphCache.clear();
      FluidStats.reset();
      final watch = Stopwatch()..start();
      for (final icon in icons) {
        final handle = await FluidFieldStore.instance.acquire(
          bundle,
          icon,
          direction,
          defaultMorphFontSelection,
          size,
        );
        handle.release();
      }
      result['field_$size'] = {
        'glyphs': icons.length,
        'wall_ms_total': watch.elapsedMicroseconds / 1000,
        'raster_ms': _summary(FluidStats.rasterMs),
        'distance_ms': _summary(FluidStats.transformMs),
        'upload_ms': _summary(FluidStats.uploadMs),
      };
    }

    // 2. Existing contour engine: plan cost per pair for comparison.
    setState(() => _status = 'contour plans');
    final planMs = <double>[];
    for (final (a, b) in _pairs(60, 3)) {
      MorphCache.clear();
      final watch = Stopwatch()..start();
      await repository.planFor(a, b, direction);
      planMs.add(watch.elapsedMicroseconds / 1000);
    }
    result['contour_plan_ms'] = _summary(planMs);

    // 3. Frame cost with the whole grid animating (fields/plans warm).
    for (final sparse in [false, true]) {
      for (final engine in [_Engine.none, _Engine.fluid, _Engine.outline]) {
        setState(() {
          _engine = engine;
          _sparse = sparse;
          _status = 'frames ${engine.name}${sparse ? ' sparse' : ''}';
        });
        // Warm-up: let every tile prepare and settle once in both states.
        await _frames(const Duration(seconds: 3));
        _timings.clear();
        await _frames(const Duration(seconds: 8));
        result['frames_${engine.name}${sparse ? '_sparse' : ''}'] =
            _frameSummary();
      }
    }

    // ignore: avoid_print
    print('FLUID_BENCH_RESULT ${jsonEncode(result)}');
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xff101418),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Morph bench · $_status',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final (index, (a, b)) in _grid.indexed)
                  SizedBox.square(
                    dimension: 64,
                    child: switch (_engine) {
                      _Engine.none => Icon(
                        (_showTo != _flipped.contains(index)) ? b : a,
                        size: 64,
                        color: Colors.white,
                      ),
                      _Engine.fluid => AnimatedMorphIcon(
                        engine: FluidMorphEngine.soft,
                        icon: (_showTo != _flipped.contains(index)) ? b : a,
                        size: 64,
                        color: Colors.white,
                      ),
                      _Engine.outline => AnimatedMorphIcon(
                        icon: (_showTo != _flipped.contains(index)) ? b : a,
                        size: 64,
                        color: Colors.white,
                      ),
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
