import 'dart:async';
import 'dart:math' as math;

// Use the SDK widgets so this example runs on Flutter 3.32.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:morphnext/morphnext.dart';
// Internal counters & precache helper shown only in the studio telemetry strip.
// ignore: implementation_imports
import 'package:morphnext/src/fluid/fluid_field.dart'
    show FluidFieldStore, FluidStats;

import 'icon_catalog.dart';
import 'site_chrome.dart';
import 'studio.dart';

typedef _WallPair = ({String label, String family, IconData from, IconData to});

typedef _SpotlightOption = ({String label, IconData from, IconData to});

typedef _SpotlightSpec = ({
  String caption,
  String note,
  Color Function() accent,
  List<_SpotlightOption> options,
});

enum _Cadence { wave, sync, manual }

enum _WallMode { curated, stress }

/// Curated 24 meaningful icon pairs spanning Material plus the bundled icon
/// families so every tile demonstrates a realistic UI state transition.
const List<_WallPair> _curatedMaterialPairs = <_WallPair>[
  (
    label: 'Lock',
    family: 'Material',
    from: Icons.lock_open_rounded,
    to: Icons.lock_rounded,
  ),
  (
    label: 'Visibility',
    family: 'Material',
    from: Icons.visibility_outlined,
    to: Icons.visibility_off_outlined,
  ),
  (
    label: 'Menu',
    family: 'Material',
    from: Icons.menu_rounded,
    to: Icons.close_rounded,
  ),
  (
    label: 'Playback',
    family: 'Material',
    from: Icons.play_arrow_rounded,
    to: Icons.pause_rounded,
  ),
  (
    label: 'Search',
    family: 'Material',
    from: Icons.search_rounded,
    to: Icons.close_rounded,
  ),
  (
    label: 'Wi-Fi',
    family: 'Material',
    from: Icons.wifi_rounded,
    to: Icons.wifi_off_rounded,
  ),
  (
    label: 'Alerts',
    family: 'Material',
    from: Icons.notifications_outlined,
    to: Icons.notifications_off_outlined,
  ),
  (
    label: 'Favorite',
    family: 'Material',
    from: Icons.favorite_border_rounded,
    to: Icons.favorite_rounded,
  ),
  (
    label: 'Star',
    family: 'Material',
    from: Icons.star_border_rounded,
    to: Icons.star_rounded,
  ),
  (
    label: 'Add / Close',
    family: 'Material',
    from: Icons.add_rounded,
    to: Icons.close_rounded,
  ),
  (
    label: 'Direction',
    family: 'Material',
    from: Icons.arrow_back_rounded,
    to: Icons.arrow_forward_rounded,
  ),
  (
    label: 'Expand',
    family: 'Material',
    from: Icons.expand_more_rounded,
    to: Icons.expand_less_rounded,
  ),
  (
    label: 'Mic',
    family: 'Material',
    from: Icons.mic_rounded,
    to: Icons.mic_off_rounded,
  ),
  (
    label: 'Sound',
    family: 'Material',
    from: Icons.volume_up_rounded,
    to: Icons.volume_off_rounded,
  ),
  (
    label: 'Theme',
    family: 'Material',
    from: Icons.light_mode_rounded,
    to: Icons.dark_mode_rounded,
  ),
  (
    label: 'Bookmark',
    family: 'Material',
    from: Icons.bookmark_border_rounded,
    to: Icons.bookmark_rounded,
  ),
  (
    label: 'Home',
    family: 'Material',
    from: Icons.home_outlined,
    to: Icons.home_rounded,
  ),
  (
    label: 'Cloud',
    family: 'Material',
    from: Icons.cloud_outlined,
    to: Icons.cloud_off_rounded,
  ),
  (
    label: 'Check',
    family: 'Material',
    from: Icons.check_box_outline_blank_rounded,
    to: Icons.check_box_rounded,
  ),
  (
    label: 'Settings',
    family: 'Material',
    from: Icons.settings_outlined,
    to: Icons.tune_rounded,
  ),
  (
    label: 'Person',
    family: 'Material',
    from: Icons.person_outline_rounded,
    to: Icons.person_rounded,
  ),
  (
    label: 'Edit',
    family: 'Material',
    from: Icons.edit_rounded,
    to: Icons.check_rounded,
  ),
  (
    label: 'Thumb',
    family: 'Material',
    from: Icons.thumb_up_outlined,
    to: Icons.thumb_up_rounded,
  ),
  (
    label: 'Cart',
    family: 'Material',
    from: Icons.shopping_cart_outlined,
    to: Icons.shopping_cart_rounded,
  ),
];

/// Studio page comparing `MorphEngine.contour` and `FluidMorphEngine` side by
/// side, paired with an interactive icon wall and real `FrameTiming` telemetry.
class FluidLabPage extends StatefulWidget {
  const FluidLabPage({super.key});

  @override
  State<FluidLabPage> createState() => _FluidLabPageState();
}

class _FluidLabPageState extends State<FluidLabPage> {
  static const _looks = <String, FluidMorphEngine>{
    'crisp': FluidMorphEngine.crisp,
    'liquid': FluidMorphEngine.liquid,
    'soft': FluidMorphEngine.soft,
  };

  static const _springs = <String, SpringDescription>{
    'smooth': MorphSprings.smooth,
    'snappy': MorphSprings.snappy,
    'bouncy': MorphSprings.bouncy,
  };

  static final List<_SpotlightSpec> _spotlights = <_SpotlightSpec>[
    (
      caption: 'STATE VARIANTS',
      note: 'Shared parts stay anchored while new ink grows cleanly.',
      accent: () => Studio.primary,
      options: const <_SpotlightOption>[
        (label: 'Lock', from: Icons.lock_open_rounded, to: Icons.lock_rounded),
        (
          label: 'Vision',
          from: Icons.visibility_outlined,
          to: Icons.visibility_off_outlined,
        ),
        (
          label: 'Sound',
          from: Icons.volume_up_rounded,
          to: Icons.volume_off_rounded,
        ),
      ],
    ),
    (
      caption: 'SPLIT & FUSE',
      note:
          'Contour flies separate bars and dots across space; Fluid bridges '
          'and pinches them like liquid ink.',
      accent: () => Studio.success,
      options: const <_SpotlightOption>[
        (label: 'Menu', from: Icons.menu_rounded, to: Icons.close_rounded),
        (
          label: 'Play',
          from: Icons.play_arrow_rounded,
          to: Icons.pause_rounded,
        ),
        (
          label: 'Dots',
          from: Icons.more_horiz_rounded,
          to: Icons.grid_view_rounded,
        ),
      ],
    ),
    (
      caption: 'RAYS & HOLLOWS',
      note:
          'Contour flies detached rays and collapses rings; Fluid retracts '
          'rays radially and floods outlines inward.',
      accent: () => Studio.violet,
      options: const <_SpotlightOption>[
        (
          label: 'Sun',
          from: Icons.light_mode_rounded,
          to: Icons.dark_mode_rounded,
        ),
        (
          label: 'Heart',
          from: Icons.favorite_border_rounded,
          to: Icons.favorite_rounded,
        ),
        (
          label: 'Grid',
          from: Icons.apps_rounded,
          to: Icons.check_circle_rounded,
        ),
      ],
    ),
  ];

  var _fluid = true;
  var _lookName = 'liquid';
  var _springName = 'snappy';
  var _cadence = _Cadence.wave;
  var _wallMode = _WallMode.curated;
  var _iconSize = 48.0;
  var _seed = 7;
  var _generation = 0;
  var _tickersEnabled = true;
  var _warming = false;
  var _spotlightSlow = false;

  late List<_WallPair> _pairs = _buildPairs(_wallMode, _seed);
  late List<bool> _tileStates = List<bool>.filled(_pairs.length, false);
  final List<int> _spotlightIndices = <int>[0, 0, 0];
  final List<bool> _spotlightShowingTo = <bool>[false, false, false];

  Timer? _cadenceTimer;
  Timer? _warmPollTimer;
  final List<Timer> _waveTimers = <Timer>[];
  final GlobalKey<_FrameTelemetryBarState> _telemetryKey =
      GlobalKey<_FrameTelemetryBarState>();
  var _prewarmScheduled = false;

  FluidMorphEngine get _fluidEngine => _looks[_lookName]!;
  MorphEngine get _activeEngine => _fluid ? _fluidEngine : MorphEngine.contour;
  SpringDescription get _activeSpring => _springs[_springName]!;
  SpringDescription get _spotlightSpring {
    final base = _activeSpring;
    final speed = _spotlightSlow ? 0.25 : 0.6;
    return SpringDescription(
      mass: base.mass,
      stiffness: base.stiffness * speed * speed,
      damping: base.damping * speed,
    );
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    final changed = enabled != _tickersEnabled;
    _tickersEnabled = enabled;
    if (!_prewarmScheduled && enabled) {
      _prewarmScheduled = true;
      _beginPrewarmAndSchedule();
    } else if (changed) {
      if (!enabled) {
        _stopTimers();
      } else {
        _scheduleCadence();
      }
    }
  }

  @override
  void dispose() {
    _stopTimers();
    super.dispose();
  }

  void _stopTimers() {
    _cadenceTimer?.cancel();
    _cadenceTimer = null;
    _warmPollTimer?.cancel();
    _warmPollTimer = null;
    for (final timer in _waveTimers) {
      timer.cancel();
    }
    _waveTimers.clear();
  }

  void _beginPrewarmAndSchedule() {
    _stopTimers();
    if (!_tickersEnabled || !mounted) return;
    if (!_fluid) {
      _warming = false;
      _scheduleCadence();
      return;
    }
    // Pre-warm the active wall and spotlight pairs in idle scheduler slots
    // before launching automatic cadence flips, so warm pacing stays clean.
    final icons = <IconData>{
      for (final spec in _spotlights)
        for (final option in spec.options) ...<IconData>[
          option.from,
          option.to,
        ],
    };
    final wallPairs = _pairs;
    for (final pair in wallPairs) {
      unawaited(
        precacheMorph(
          context,
          from: pair.from,
          to: pair.to,
          engine: _fluidEngine,
          size: _iconSize,
        ).catchError((Object _) {}),
      );
    }
    for (final spec in _spotlights) {
      for (final option in spec.options) {
        unawaited(
          precacheMorph(
            context,
            from: option.from,
            to: option.to,
            engine: _fluidEngine,
            size: 56,
          ).catchError((Object _) {}),
        );
      }
    }
    if (icons.isEmpty) {
      _scheduleCadence();
      return;
    }
    if (FluidFieldStore.instance.pending == 0) {
      _warming = false;
      _scheduleCadence();
      return;
    }
    setState(() => _warming = true);
    _warmPollTimer = Timer.periodic(const Duration(milliseconds: 120), (timer) {
      if (!mounted || !_tickersEnabled) {
        timer.cancel();
        return;
      }
      if (FluidFieldStore.instance.pending == 0) {
        timer.cancel();
        _warmPollTimer = null;
        if (mounted) {
          setState(() => _warming = false);
          _scheduleCadence();
        }
      }
    });
  }

  void _scheduleCadence() {
    _cadenceTimer?.cancel();
    _cadenceTimer = null;
    for (final timer in _waveTimers) {
      timer.cancel();
    }
    _waveTimers.clear();
    if (!_tickersEnabled || _cadence == _Cadence.manual || _warming) return;

    final interval = _cadence == _Cadence.wave
        ? const Duration(milliseconds: 2200)
        : const Duration(milliseconds: 1800);
    _cadenceTimer = Timer.periodic(interval, (_) {
      if (!mounted || !_tickersEnabled) return;
      _triggerFlipCycle();
    });
  }

  void _triggerFlipCycle() {
    for (final timer in _waveTimers) {
      timer.cancel();
    }
    _waveTimers.clear();

    // Flip the 3 archetype spotlight cards cleanly alongside the wall.
    setState(() {
      for (var i = 0; i < _spotlightShowingTo.length; i++) {
        _spotlightShowingTo[i] = !_spotlightShowingTo[i];
      }
      if (_cadence == _Cadence.sync) {
        for (var i = 0; i < _tileStates.length; i++) {
          _tileStates[i] = !_tileStates[i];
        }
      }
    });

    if (_cadence != _Cadence.wave) return;

    // Stagger wave flips across small rows so the wall ripples smoothly and
    // distributes transition starts across frames.
    final count = _tileStates.length;
    final batchSize = count > 32 ? 8 : 4;
    final stepMs = count > 32 ? 45 : 65;
    for (var start = 0; start < count; start += batchSize) {
      final batchStart = start;
      final batchEnd = math.min(count, start + batchSize);
      final delay = Duration(milliseconds: (start ~/ batchSize) * stepMs);
      if (delay == Duration.zero) {
        setState(() {
          for (var i = batchStart; i < batchEnd; i++) {
            _tileStates[i] = !_tileStates[i];
          }
        });
      } else {
        _waveTimers.add(
          Timer(delay, () {
            if (!mounted || !_tickersEnabled) return;
            setState(() {
              for (var i = batchStart; i < batchEnd; i++) {
                if (i < _tileStates.length) {
                  _tileStates[i] = !_tileStates[i];
                }
              }
            });
          }),
        );
      }
    }
  }

  static List<_WallPair> _buildPairs(_WallMode mode, int seed) {
    if (mode == _WallMode.curated) {
      return _curatedMaterialPairs;
    }
    final random = math.Random(seed);
    final pairs = <_WallPair>[..._curatedMaterialPairs];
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
        pairs.add((
          label: '${a.label} → ${b.label}',
          family: family.label,
          from: a.icon,
          to: b.icon,
        ));
      }
    }
    for (var i = 0; i < 8; i++) {
      final a = heroIconCatalog[random.nextInt(heroIconCatalog.length)];
      final b = heroIconCatalog[random.nextInt(heroIconCatalog.length)];
      pairs.add((
        label: '${a.label} → ${b.label}',
        family: '${a.family.label} → ${b.family.label}',
        from: a.icon,
        to: b.icon,
      ));
    }
    return pairs;
  }

  void _setWallMode(_WallMode mode) {
    if (_wallMode == mode) return;
    setState(() {
      _wallMode = mode;
      _iconSize = mode == _WallMode.stress ? 48.0 : 48.0;
      _pairs = _buildPairs(mode, _seed);
      _tileStates = List<bool>.filled(_pairs.length, false);
    });
    _beginPrewarmAndSchedule();
  }

  void _shuffleStressPairs() {
    setState(() {
      _seed++;
      _pairs = _buildPairs(_wallMode, _seed);
      _tileStates = List<bool>.filled(_pairs.length, false);
    });
    _beginPrewarmAndSchedule();
  }

  void _rebuildFields() {
    MorphCache.clear();
    FluidStats.reset();
    _telemetryKey.currentState?.reset();
    setState(() {
      _generation++;
    });
    _beginPrewarmAndSchedule();
  }

  Widget _controlRow<T>({
    required String label,
    required Map<String, T> options,
    required T selected,
    required ValueChanged<T> onSelected,
    String? keyPrefix,
  }) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: <Widget>[
      SizedBox(
        width: 84,
        child: Text(
          label,
          style: Studio.mono(
            size: 10,
            color: Studio.faint,
            weight: FontWeight.w700,
            letterSpacing: 1.3,
          ),
        ),
      ),
      for (final entry in options.entries)
        ChoiceChip(
          key: ValueKey<String>('${keyPrefix ?? 'lab-$label'}-${entry.key}'),
          label: Text(entry.key),
          selected: entry.value == selected,
          showCheckmark: false,
          onSelected: (_) => onSelected(entry.value),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    Theme.of(context).brightness;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 680;
        final horizontalPadding = compact ? 16.0 : 28.0;
        final contentWidth = math.max(
          0.0,
          math.min(1120.0, constraints.maxWidth - horizontalPadding * 2),
        );
        final gridColumns = _wallMode == _WallMode.stress
            ? math.max(2, (contentWidth / (_iconSize + 72)).floor())
            : (contentWidth >= 960
                  ? 6
                  : contentWidth >= 640
                  ? 4
                  : 2);
        final tileHeight = _wallMode == _WallMode.stress
            ? _iconSize + 52
            : _iconSize + 66;

        return ColoredBox(
          color: Studio.background,
          child: CustomScrollView(
            key: const ValueKey<String>('engines-page'),
            slivers: <Widget>[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  compact ? 28 : 44,
                  horizontalPadding,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: Center(
                    child: SizedBox(
                      width: contentWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              StudioCaption(
                                'TWO ENGINES · ONE WIDGET',
                                color: Studio.primary,
                              ),
                              StudioChip(
                                'FLUID · EXPERIMENTAL',
                                color: Studio.primary,
                              ),
                            ],
                          ),
                          SizedBox(height: compact ? 10 : 14),
                          Text(
                            'PARTS MOVE, OR INK FLOWS.',
                            style: Studio.display(
                              size: compact ? 34 : 48,
                              weight: FontWeight.w800,
                              height: 0.98,
                            ),
                          ),
                          const SizedBox(height: 12),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: Text(
                              'Contour interpolates vector curves cleanly '
                              'between related shapes. The experimental Fluid '
                              'engine blends signed distance fields in a '
                              'fragment shader — keeping shared ink anchored '
                              'while rotating congruent glyphs into place.',
                              style: Studio.body(size: compact ? 14 : 15.5),
                            ),
                          ),
                          SizedBox(height: compact ? 20 : 28),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: <Widget>[
                              const StudioCaption('SIDE BY SIDE · TAP TO FLIP'),
                              ChoiceChip(
                                key: const ValueKey<String>('spotlight-slow'),
                                label: const Text('Slow-mo 0.25×'),
                                selected: _spotlightSlow,
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _spotlightSlow = !_spotlightSlow,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _buildSpotlightRow(compact: compact),
                          SizedBox(height: compact ? 28 : 36),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: <Widget>[
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  StudioCaption(
                                    'LIVE WALL',
                                    color: Studio.primary,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'TAP ANY TILE TO INTERRUPT.',
                                    style: Studio.display(
                                      size: compact ? 22 : 28,
                                      weight: FontWeight.w800,
                                      height: 1.0,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          _buildControlDeck(compact: compact),
                          const SizedBox(height: 14),
                          _FrameTelemetryBar(
                            key: _telemetryKey,
                            tileCount: _pairs.length,
                            warming: _warming,
                            fluidActive: _fluid,
                            onRebuild: _rebuildFields,
                          ),
                          const SizedBox(height: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(
                  horizontal: math.max(
                    horizontalPadding,
                    (constraints.maxWidth - contentWidth) / 2,
                  ),
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: gridColumns,
                    mainAxisExtent: tileHeight,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: _pairs.length,
                  itemBuilder: (context, index) => _buildWallTile(index),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  compact ? 44 : 60,
                  horizontalPadding,
                  24,
                ),
                sliver: SliverToBoxAdapter(
                  child: Center(
                    child: SizedBox(
                      width: contentWidth,
                      child: const MorphnextFooter(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSpotlightRow({required bool compact}) {
    final cards = <Widget>[
      for (var i = 0; i < _spotlights.length; i++) _buildSpotlightCard(i),
    ];
    if (compact) {
      return Column(
        children: <Widget>[
          for (var i = 0; i < cards.length; i++) ...<Widget>[
            cards[i],
            if (i + 1 < cards.length) const SizedBox(height: 14),
          ],
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var i = 0; i < cards.length; i++) ...<Widget>[
          Expanded(child: cards[i]),
          if (i + 1 < cards.length) const SizedBox(width: 14),
        ],
      ],
    );
  }

  Widget _buildSpotlightCard(int index) {
    final spec = _spotlights[index];
    final accent = spec.accent();
    final optionIndex = _spotlightIndices[index];
    final option = spec.options[optionIndex];
    final icon = _spotlightShowingTo[index] ? option.to : option.from;

    return StudioPanel(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          StudioCaption(spec.caption, color: accent),
          const SizedBox(height: 8),
          Text(spec.note, style: Studio.body(size: 13, height: 1.45)),
          const SizedBox(height: 18),
          Material(
            color: Studio.inset,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              key: ValueKey<String>('spotlight-stage-$index'),
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() {
                _spotlightShowingTo[index] = !_spotlightShowingTo[index];
              }),
              child: Container(
                height: 122,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Studio.border),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          AnimatedMorphIcon(
                            key: ValueKey<String>(
                              'spotlight-contour-$index-$optionIndex',
                            ),
                            icon: icon,
                            size: 56,
                            color: Studio.text,
                            engine: MorphEngine.contour,
                            spring: _spotlightSpring,
                            applyTextScaling: false,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'CONTOUR',
                            style: Studio.mono(
                              size: 9.5,
                              color: Studio.faint,
                              weight: FontWeight.w700,
                              letterSpacing: 1.2,
                              height: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: Studio.border,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          AnimatedMorphIcon(
                            key: ValueKey<String>(
                              'spotlight-fluid-$index-$optionIndex-$_generation',
                            ),
                            icon: icon,
                            size: 56,
                            color: accent,
                            engine: _fluidEngine,
                            spring: _spotlightSpring,
                            applyTextScaling: false,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'FLUID · ${_lookName.toUpperCase()}',
                            style: Studio.mono(
                              size: 9.5,
                              color: accent,
                              weight: FontWeight.w700,
                              letterSpacing: 1.2,
                              height: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (var j = 0; j < spec.options.length; j++)
                ChoiceChip(
                  key: ValueKey<String>('spotlight-$index-opt-$j'),
                  label: Text(spec.options[j].label),
                  selected: optionIndex == j,
                  showCheckmark: false,
                  onSelected: (_) => setState(() {
                    _spotlightIndices[index] = j;
                    _spotlightShowingTo[index] = false;
                  }),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildControlDeck({required bool compact}) => SizedBox(
    width: double.infinity,
    child: StudioPanel(
      padding: EdgeInsets.all(compact ? 16 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _controlRow<bool>(
            label: 'ENGINE',
            options: const <String, bool>{'Fluid': true, 'Contour': false},
            selected: _fluid,
            onSelected: (value) {
              setState(() => _fluid = value);
              _beginPrewarmAndSchedule();
            },
          ),
          if (_fluid) ...<Widget>[
            const SizedBox(height: 10),
            _controlRow<String>(
              label: 'LOOK',
              options: const <String, String>{
                'Crisp': 'crisp',
                'Liquid': 'liquid',
                'Soft': 'soft',
              },
              selected: _lookName,
              keyPrefix: 'lab-FLUID LOOK',
              onSelected: (value) => setState(() => _lookName = value),
            ),
          ],
          const SizedBox(height: 10),
          _controlRow<String>(
            label: 'SPRING',
            options: const <String, String>{
              'Smooth': 'smooth',
              'Snappy': 'snappy',
              'Bouncy': 'bouncy',
            },
            selected: _springName,
            onSelected: (value) => setState(() => _springName = value),
          ),
          const SizedBox(height: 10),
          _controlRow<_Cadence>(
            label: 'CADENCE',
            options: const <String, _Cadence>{
              'Wave': _Cadence.wave,
              'Sync': _Cadence.sync,
              'Manual': _Cadence.manual,
            },
            selected: _cadence,
            onSelected: (value) {
              setState(() => _cadence = value);
              _scheduleCadence();
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SizedBox(
                width: 84,
                child: Text(
                  'WALL',
                  style: Studio.mono(
                    size: 10,
                    color: Studio.faint,
                    weight: FontWeight.w700,
                    letterSpacing: 1.3,
                  ),
                ),
              ),
              ChoiceChip(
                key: const ValueKey<String>('lab-wall-curated'),
                label: const Text('Curated 24'),
                selected: _wallMode == _WallMode.curated,
                showCheckmark: false,
                onSelected: (_) => _setWallMode(_WallMode.curated),
              ),
              ChoiceChip(
                key: const ValueKey<String>('lab-wall-stress'),
                label: const Text('Stress 80'),
                selected: _wallMode == _WallMode.stress,
                showCheckmark: false,
                onSelected: (_) => _setWallMode(_WallMode.stress),
              ),
              if (_wallMode == _WallMode.stress) ...<Widget>[
                for (final size in const <double>[32, 48, 64])
                  ChoiceChip(
                    key: ValueKey<String>('lab-SIZE-${size.round()}'),
                    label: Text('${size.round()} px'),
                    selected: _iconSize == size,
                    showCheckmark: false,
                    onSelected: (_) {
                      setState(() => _iconSize = size);
                      _beginPrewarmAndSchedule();
                    },
                  ),
                ActionChip(
                  key: const ValueKey<String>('lab-shuffle'),
                  label: const Text('Shuffle'),
                  onPressed: _shuffleStressPairs,
                ),
              ],
            ],
          ),
        ],
      ),
    ),
  );

  Widget _buildWallTile(int index) {
    final pair = _pairs[index];
    final icon = _tileStates[index] ? pair.to : pair.from;
    return Material(
      color: Studio.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: ValueKey<String>('lab-tile-$index'),
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() {
          _tileStates[index] = !_tileStates[index];
        }),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Studio.border),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              SizedBox.square(
                dimension: _iconSize,
                child: AnimatedMorphIcon(
                  key: ValueKey<int>(_generation),
                  icon: icon,
                  size: _iconSize,
                  color: Studio.text,
                  engine: _activeEngine,
                  spring: _activeSpring,
                  applyTextScaling: false,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                pair.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Studio.mono(
                  size: 10.5,
                  color: Studio.text,
                  weight: FontWeight.w700,
                  height: 1.1,
                ),
              ),
              if (_wallMode == _WallMode.curated) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  pair.family,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Studio.mono(size: 9, color: Studio.faint, height: 1.1),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Isolated telemetry strip that listens only to real [FrameTiming] callbacks
/// (no idle ticker spin) and updates itself without rebuilding the icon wall.
class _FrameTelemetryBar extends StatefulWidget {
  const _FrameTelemetryBar({
    super.key,
    required this.tileCount,
    required this.warming,
    required this.fluidActive,
    required this.onRebuild,
  });

  final int tileCount;
  final bool warming;
  final bool fluidActive;
  final VoidCallback onRebuild;

  @override
  State<_FrameTelemetryBar> createState() => _FrameTelemetryBarState();
}

class _FrameTelemetryBarState extends State<_FrameTelemetryBar> {
  final List<FrameTiming> _warmTimings = <FrameTiming>[];
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _refreshTimer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (mounted && TickerMode.valuesOf(context).enabled) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void reset() {
    FluidStats.reset();
    _warmTimings.clear();
    if (mounted) setState(() {});
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!mounted || !TickerMode.valuesOf(context).enabled) return;
    // Measure steady-state frame pacing once cold field compilation finishes.
    if (widget.fluidActive && FluidFieldStore.instance.pending > 0) return;
    _warmTimings.addAll(timings);
    if (_warmTimings.length > 180) {
      _warmTimings.removeRange(0, _warmTimings.length - 180);
    }
  }

  double _p95(List<double> values) {
    if (values.isEmpty) return 0;
    final sorted = <double>[...values]..sort();
    return sorted[((sorted.length - 1) * 0.95).round()];
  }

  @override
  Widget build(BuildContext context) {
    final builds = <double>[
      for (final t in _warmTimings) t.buildDuration.inMicroseconds / 1000,
    ];
    final rasters = <double>[
      for (final t in _warmTimings) t.rasterDuration.inMicroseconds / 1000,
    ];
    final janky = _warmTimings
        .where((t) => t.totalSpan.inMicroseconds > 18500)
        .length;
    final pending = FluidFieldStore.instance.pending;
    final cacheMb = MorphCache.currentFieldBytes / (1024 * 1024);

    final statusColor = pending > 0
        ? Studio.warning
        : janky == 0
        ? Studio.success
        : Studio.warning;

    Widget metric(String label, String value, {Color? accent}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          label,
          style: Studio.mono(
            size: 9.5,
            color: Studio.faint,
            weight: FontWeight.w700,
            letterSpacing: 1.0,
            height: 1.2,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          value,
          style: Studio.mono(
            size: 11,
            color: accent ?? Studio.text,
            weight: FontWeight.w700,
            height: 1.2,
          ),
        ),
      ],
    );

    return Container(
      key: const ValueKey<String>('lab-stats'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Studio.inset,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Studio.border),
      ),
      child: Wrap(
        spacing: 18,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: <Widget>[
          Wrap(
            spacing: 18,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              metric('TILES', '${widget.tileCount}'),
              metric(
                'UI P95',
                _warmTimings.isEmpty
                    ? '—'
                    : '${_p95(builds).toStringAsFixed(2)} ms',
              ),
              metric(
                'RASTER P95',
                _warmTimings.isEmpty
                    ? '—'
                    : '${_p95(rasters).toStringAsFixed(2)} ms',
              ),
              metric(
                'JANKY',
                _warmTimings.isEmpty ? '—' : '$janky / ${_warmTimings.length}',
                accent: _warmTimings.isEmpty ? Studio.muted : statusColor,
              ),
              metric(
                'CACHE',
                pending > 0
                    ? 'warming $pending…'
                    : '${MorphCache.currentFields} fields · '
                          '${cacheMb.toStringAsFixed(1)} MB',
                accent: pending > 0 ? Studio.warning : Studio.muted,
              ),
              metric('SNAPSHOTS', '${FluidStats.snapshots}'),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              ActionChip(
                key: const ValueKey<String>('lab-reset'),
                label: const Text('Reset stats'),
                onPressed: reset,
              ),
              ActionChip(
                key: const ValueKey<String>('lab-rebuild'),
                label: const Text('Rebuild cache'),
                onPressed: widget.onRebuild,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
