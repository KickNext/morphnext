import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:morphnext/morphnext.dart';

import 'icon_catalog.dart';
import 'studio.dart';

/// Experimental lab: the universal distance-field morph on many icon pairs,
/// with style presets and live performance counters.
class SdfLabPage extends StatefulWidget {
  const SdfLabPage({super.key});

  @override
  State<SdfLabPage> createState() => _SdfLabPageState();
}

typedef _Pair = (String family, IconData from, IconData to);

const _curated = <_Pair>[
  ('Material', Icons.lock_open, Icons.lock),
  ('Material', Icons.visibility, Icons.visibility_off),
  ('Material', Icons.menu, Icons.close),
  ('Material', Icons.play_arrow, Icons.pause),
  ('Material', Icons.search, Icons.close),
  ('Material', Icons.settings, Icons.tune),
  ('Material', Icons.wifi, Icons.wifi_off),
  ('Material', Icons.notifications, Icons.notifications_off),
  ('Material', Icons.info_outline, Icons.help_outline),
  ('Material', Icons.radio_button_unchecked, Icons.circle),
  ('Material', Icons.favorite_border, Icons.favorite),
  ('Material', Icons.star_border, Icons.star),
  ('Material', Icons.check, Icons.close),
  ('Material', Icons.add, Icons.remove),
  ('Material', Icons.arrow_back, Icons.arrow_forward),
  ('Material', Icons.mic, Icons.mic_off),
  ('Material', Icons.volume_up, Icons.volume_off),
  ('Material', Icons.light_mode, Icons.dark_mode),
  ('Material', Icons.bookmark_border, Icons.bookmark),
  ('Material', Icons.thumb_up_outlined, Icons.thumb_up),
  ('Material', Icons.home_outlined, Icons.home),
  ('Material', Icons.cloud, Icons.cloud_off),
  ('Material', Icons.check_box_outline_blank, Icons.check_box),
  ('Material', Icons.expand_more, Icons.expand_less),
  ('Material', Icons.person_outline, Icons.person),
  ('Material', Icons.delete_outline, Icons.delete),
  ('Material', Icons.shopping_cart_outlined, Icons.shopping_cart),
  ('Material', Icons.edit, Icons.check),
];

enum _Engine { sdf, contour }

class _SdfLabPageState extends State<SdfLabPage>
    with SingleTickerProviderStateMixin {
  static const _styles = <String, MorphStyle>{
    'base': MorphStyle.base,
    'liquid': MorphStyle.liquid,
    'soft': MorphStyle.soft,
    'bouncy': MorphStyle.bouncy,
  };

  var _styleName = 'soft';
  var _resolution = 256;
  var _engine = _Engine.sdf;
  var _auto = true;
  var _showTo = false;
  var _seed = 7;
  var _iconSize = 64.0;
  late List<_Pair> _pairs = _buildPairs(_seed);
  final Set<int> _flipped = <int>{};
  Timer? _autoTimer;
  Timer? _statsTimer;
  var _generation = 0;
  Stopwatch? _warm;
  double? _warmMs;

  // Frame pacing measured on the UI thread.
  late final Ticker _ticker = createTicker(_onTick);
  Duration? _lastTick;
  final List<double> _intervals = <double>[];
  final List<FrameTiming> _timings = <FrameTiming>[];

  @override
  void initState() {
    super.initState();
    _startAuto();
    _warm = Stopwatch()..start();
    _statsTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final warm = _warm;
      if (warm != null &&
          SdfFieldCache.pending == 0 &&
          warm.elapsedMilliseconds > 300) {
        _warmMs = warm.elapsedMicroseconds / 1000;
        _warm = null;
      }
      setState(() {});
    });
    _ticker.start();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _statsTimer?.cancel();
    _ticker.dispose();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final last = _lastTick;
    _lastTick = elapsed;
    if (last == null) return;
    _intervals.add((elapsed - last).inMicroseconds / 1000);
    if (_intervals.length > 240) _intervals.removeAt(0);
  }

  void _onTimings(List<FrameTiming> timings) {
    _timings.addAll(timings);
    if (_timings.length > 240) {
      _timings.removeRange(0, _timings.length - 240);
    }
  }

  void _startAuto() {
    _autoTimer?.cancel();
    if (!_auto) return;
    _autoTimer = Timer.periodic(const Duration(milliseconds: 1400), (_) {
      if (!mounted) return;
      setState(() {
        _showTo = !_showTo;
        _flipped.clear();
      });
    });
  }

  static List<_Pair> _buildPairs(int seed) {
    final random = math.Random(seed);
    final pairs = <_Pair>[..._curated];
    for (final family in <IconCatalogFamily>[
      IconCatalogFamily.lucide,
      IconCatalogFamily.fontAwesome,
      IconCatalogFamily.tabler,
      IconCatalogFamily.remix,
      IconCatalogFamily.cupertino,
      IconCatalogFamily.material,
    ]) {
      final entries = heroIconCatalog
          .where((entry) => entry.family == family)
          .toList(growable: false);
      for (var i = 0; i < 8; i++) {
        final a = entries[random.nextInt(entries.length)];
        final b = entries[random.nextInt(entries.length)];
        pairs.add((family.label, a.icon, b.icon));
      }
    }
    for (var i = 0; i < 6; i++) {
      final a = heroIconCatalog[random.nextInt(heroIconCatalog.length)];
      final b = heroIconCatalog[random.nextInt(heroIconCatalog.length)];
      pairs.add(('${a.family.label} → ${b.family.label}', a.icon, b.icon));
    }
    return pairs;
  }

  String _stat(List<double> values) {
    if (values.isEmpty) return '—';
    final sorted = [...values]..sort();
    final avg = values.reduce((a, b) => a + b) / values.length;
    final p95 = sorted[((sorted.length - 1) * 0.95).round()];
    return 'avg ${avg.toStringAsFixed(1)} · p95 ${p95.toStringAsFixed(1)} · '
        'max ${sorted.last.toStringAsFixed(1)} ms';
  }

  String _pacing() {
    if (_intervals.isEmpty) return '—';
    final recent = _intervals.length > 120
        ? _intervals.sublist(_intervals.length - 120)
        : _intervals;
    final avg = recent.reduce((a, b) => a + b) / recent.length;
    final worst = recent.reduce(math.max);
    final janky = recent.where((v) => v > 1000 / 60 * 1.5).length;
    return '${(1000 / avg).toStringAsFixed(0)} fps · worst '
        '${worst.toStringAsFixed(1)} ms · janky $janky/${recent.length}';
  }

  String _frameCosts() {
    if (_timings.isEmpty) return 'no engine timings reported';
    final build = [
      for (final t in _timings) t.buildDuration.inMicroseconds / 1000,
    ];
    final raster = [
      for (final t in _timings) t.rasterDuration.inMicroseconds / 1000,
    ];
    double avg(List<double> v) => v.reduce((a, b) => a + b) / v.length;
    return 'build ${avg(build).toStringAsFixed(2)} ms · raster '
        '${avg(raster).toStringAsFixed(2)} ms (avg of ${_timings.length})';
  }

  Widget _chips<T>(
    String label,
    Map<String, T> options,
    T selected,
    ValueChanged<T> onSelected,
  ) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: <Widget>[
      SizedBox(
        width: 96,
        child: Text(
          label,
          style: TextStyle(color: Studio.muted, fontSize: 12, letterSpacing: 1),
        ),
      ),
      for (final entry in options.entries)
        ChoiceChip(
          key: ValueKey<String>('lab-$label-${entry.key}'),
          label: Text(entry.key),
          selected: entry.value == selected,
          showCheckmark: false,
          onSelected: (_) => onSelected(entry.value),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final style = _styles[_styleName]!;
    final stats = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12,
      color: Studio.text,
      height: 1.5,
    );
    return ColoredBox(
      color: Studio.background,
      child: CustomScrollView(
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'SDF LAB',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'One distance-field algorithm for every pair. Tap a tile '
                    'to toggle it, or let auto play flip everything at once.',
                    style: TextStyle(color: Studio.muted),
                  ),
                  const SizedBox(height: 16),
                  _chips<_Engine>(
                    'ENGINE',
                    {'sdf': _Engine.sdf, 'contour (now)': _Engine.contour},
                    _engine,
                    (v) => setState(() => _engine = v),
                  ),
                  const SizedBox(height: 8),
                  _chips<String>(
                    'STYLE',
                    {for (final name in _styles.keys) name: name},
                    _styleName,
                    (v) => setState(() => _styleName = v),
                  ),
                  const SizedBox(height: 8),
                  _chips<int>(
                    'FIELD',
                    {'128': 128, '256': 256, '512': 512},
                    _resolution,
                    (v) => setState(() {
                      _resolution = v;
                      SdfStats.reset();
                    }),
                  ),
                  const SizedBox(height: 8),
                  _chips<double>(
                    'SIZE',
                    {'32': 32.0, '64': 64.0, '128': 128.0},
                    _iconSize,
                    (v) => setState(() => _iconSize = v),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: <Widget>[
                      FilterChip(
                        key: const ValueKey('lab-auto'),
                        label: const Text('auto play'),
                        selected: _auto,
                        onSelected: (v) {
                          setState(() => _auto = v);
                          _startAuto();
                        },
                      ),
                      ActionChip(
                        key: const ValueKey('lab-shuffle'),
                        label: const Text('new random pairs'),
                        onPressed: () => setState(() {
                          _seed++;
                          _pairs = _buildPairs(_seed);
                        }),
                      ),
                      ActionChip(
                        key: const ValueKey('lab-rebuild'),
                        label: const Text('rebuild all fields'),
                        onPressed: () => setState(() {
                          SdfFieldCache.clear();
                          SdfStats.reset();
                          _generation++;
                          _warmMs = null;
                          _warm = Stopwatch()..start();
                        }),
                      ),
                      ActionChip(
                        key: const ValueKey('lab-reset'),
                        label: const Text('reset stats'),
                        onPressed: () => setState(() {
                          SdfStats.reset();
                          _intervals.clear();
                          _timings.clear();
                        }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    key: const ValueKey('lab-stats'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Studio.surface,
                      border: Border.all(color: Studio.border),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      'tiles ${_pairs.length} · cached fields '
                      '${SdfFieldCache.length} · building '
                      '${SdfFieldCache.pending} · warm-up '
                      '${_warmMs == null ? '…' : '${(_warmMs! / 1000).toStringAsFixed(2)} s'}'
                      ' · snapshots ${SdfStats.snapshots}\n'
                      'rasterise  ${_stat(SdfStats.rasterMs)}\n'
                      'distance   ${_stat(SdfStats.transformMs)}\n'
                      'upload     ${_stat(SdfStats.uploadMs)}\n'
                      'pacing     ${_pacing()}\n'
                      'frame      ${_frameCosts()}',
                      style: stats,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 48),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: _iconSize + 56,
                mainAxisExtent: _iconSize + 44,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: _pairs.length,
              itemBuilder: (context, index) {
                final (family, from, to) = _pairs[index];
                final showTo = _showTo != _flipped.contains(index);
                final icon = showTo ? to : from;
                return InkWell(
                  key: ValueKey<String>('lab-tile-$index'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() {
                    if (!_flipped.remove(index)) _flipped.add(index);
                  }),
                  child: Ink(
                    decoration: BoxDecoration(
                      color: Studio.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Studio.border),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        SizedBox.square(
                          dimension: _iconSize,
                          child: _engine == _Engine.sdf
                              ? SdfMorphIcon(
                                  key: ValueKey<int>(_generation),
                                  icon: icon,
                                  size: _iconSize,
                                  color: Studio.text,
                                  style: style,
                                  resolution: _resolution,
                                )
                              : AnimatedMorphIcon(
                                  icon: icon,
                                  size: _iconSize,
                                  color: Studio.text,
                                ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          family,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Studio.faint, fontSize: 10),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
