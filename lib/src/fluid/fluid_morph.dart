import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../morph_engine.dart';
import '../morph_fallback_details.dart';
import '../rendering/morph_painter.dart';
import '../widgets/morph_diagnostics.dart';
import '../widgets/morph_icon_frame.dart';
import 'fluid_field.dart';
import 'fluid_motion.dart';

ui.FragmentProgram? _loadedProgram;
Object? _programError;
StackTrace? _programStack;

/// Loads the fluid shader once and caches the program (or the failure).
///
/// Apps see package assets under `packages/morphnext`; the package's own tests
/// run from the package root. The loaded program is cached instead of a
/// shared future, so every caller awaits a future of its own zone.
Future<ui.FragmentProgram> fluidProgram() async {
  final loaded = _loadedProgram;
  if (loaded != null) return loaded;
  final error = _programError;
  if (error != null) {
    return Future<ui.FragmentProgram>.error(error, _programStack);
  }
  try {
    try {
      return _loadedProgram = await ui.FragmentProgram.fromAsset(
        'packages/morphnext/shaders/fluid_morph.frag',
      );
    } on Object {
      return _loadedProgram = await ui.FragmentProgram.fromAsset(
        'shaders/fluid_morph.frag',
      );
    }
  } catch (error, stack) {
    _programError = error;
    _programStack = stack;
    rethrow;
  }
}

/// Makes the shader unavailable, as on a backend without fragment shaders.
@visibleForTesting
void debugFailFluidProgram(Object error) {
  _loadedProgram = null;
  _programError = error;
  _programStack = StackTrace.current;
}

/// Restores normal shader loading after [debugFailFluidProgram].
@visibleForTesting
void debugResetFluidProgram() {
  _programError = null;
  _programStack = null;
}

/// Keeps one shader instance per pass: the glyph, then each shadow.
List<ui.FragmentShader> _syncShaders(
  List<ui.FragmentShader> shaders,
  int passes,
) {
  final program = _loadedProgram;
  if (program == null) return shaders;
  while (shaders.length < passes) {
    shaders.add(program.fragmentShader());
  }
  return shaders;
}

/// Paints a weighted blend of up to three glyph fields, each in its own pose.
final class FluidPainter extends CustomPainter {
  FluidPainter({
    required this.shaders,
    required this.fields,
    required this.weights,
    required this.poses,
    required this.bell,
    required this.animation,
    required this.engine,
    required this.color,
    required this.shadows,
    required this.blendMode,
    required this.devicePixelRatio,
  }) : assert(fields.isNotEmpty && fields.length <= 3),
       assert(shaders.length > shadows.length),
       super(repaint: animation);

  /// Shader instances: the glyph first, then one per shadow.
  final List<ui.FragmentShader> shaders;
  final List<FluidFieldHandle> fields;
  final List<double> Function(double value) weights;

  /// Pose of each field at a progress value (see [FluidRigid]).
  final List<FluidRigid> Function(double value) poses;
  final double Function(double value) bell;
  final Animation<double> animation;
  final FluidMorphEngine engine;
  final Color color;
  final List<Shadow> shadows;
  final BlendMode? blendMode;
  final double devicePixelRatio;

  void _configure(
    ui.FragmentShader shader,
    Size size,
    List<double> w,
    List<FluidRigid> poses,
    double b,
    Color color,
  ) {
    final a = color.a;
    var i = 0;
    shader
      ..setFloat(i++, size.width)
      ..setFloat(i++, size.height)
      ..setFloat(i++, w[0])
      ..setFloat(i++, w.length > 1 ? w[1] : 0)
      ..setFloat(i++, w.length > 2 ? w[2] : 0)
      ..setFloat(i++, b)
      ..setFloat(i++, engine.inflate)
      ..setFloat(i++, engine.softness)
      ..setFloat(i++, 1 - engine.shrink * b)
      ..setFloat(i++, fields[0].field.pad)
      ..setFloat(i++, fields[fields.length > 1 ? 1 : 0].field.pad)
      ..setFloat(
        i++,
        fields[fields.length > 2 ? 2 : fields.length - 1].field.pad,
      )
      ..setFloat(i++, fluidRange)
      ..setFloat(i++, devicePixelRatio)
      ..setFloat(i++, color.r * a)
      ..setFloat(i++, color.g * a)
      ..setFloat(i++, color.b * a)
      ..setFloat(i++, a);
    for (var f = 0; f < 3; f++) {
      final pose = poses[f < poses.length ? f : poses.length - 1];
      shader
        ..setFloat(i++, pose.cos)
        ..setFloat(i++, -pose.sin)
        ..setFloat(i++, pose.sin)
        ..setFloat(i++, pose.cos)
        ..setFloat(i++, pose.dx)
        ..setFloat(i++, pose.dy);
    }
    for (var f = 0; f < 3; f++) {
      shader.setImageSampler(
        f,
        fields[f < fields.length ? f : fields.length - 1].image,
        filterQuality: FilterQuality.low,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final value = animation.value;
    final w = weights(value);
    final p = poses(value);
    final b = bell(value);
    // Shade only where ink can appear: the union of the glyphs' bounds where
    // their poses put them, plus room for inflation, softness, overshoot and
    // anti-aliasing.
    var ink = Rect.zero;
    var maxPad = fluidPadding;
    for (var f = 0; f < fields.length; f++) {
      final field = fields[f].field;
      if (field.pad > maxPad) maxPad = field.pad;
      final bounds = p[f].inverse.transformBounds(field.bounds);
      ink = f == 0 ? bounds : ink.expandToInclude(bounds);
    }
    final glyphEm = ink
        .inflate(engine.inflate + engine.softness + 0.04)
        .intersect(Rect.fromLTRB(-maxPad, -maxPad, 1 + maxPad, 1 + maxPad));
    if (glyphEm.isEmpty) return;
    final scale = 1 - engine.shrink * b;
    final aa = size.width > 0 ? 2 / size.width : 0.0;
    final em = Rect.fromLTRB(
      0.5 + (glyphEm.left - 0.5) * scale - aa,
      0.5 + (glyphEm.top - 0.5) * scale - aa,
      0.5 + (glyphEm.right - 0.5) * scale + aa,
      0.5 + (glyphEm.bottom - 0.5) * scale + aa,
    );
    final rect = Rect.fromLTRB(
      em.left * size.width,
      em.top * size.height,
      em.right * size.width,
      em.bottom * size.height,
    );
    for (var s = 0; s < shadows.length; s++) {
      final shadow = shadows[s];
      final shader = shaders[s + 1];
      _configure(shader, size, w, p, b, shadow.color);
      canvas
        ..save()
        ..translate(shadow.offset.dx, shadow.offset.dy);
      final sigma = shadow.blurSigma;
      if (sigma > 0) {
        canvas.saveLayer(
          rect.inflate(3 * sigma),
          Paint()
            ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        );
        canvas
          ..drawRect(rect, Paint()..shader = shader)
          ..restore();
      } else {
        canvas.drawRect(rect, Paint()..shader = shader);
      }
      canvas.restore();
    }
    _configure(shaders.first, size, w, p, b, color);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = shaders.first
        ..blendMode = blendMode ?? BlendMode.srcOver,
    );
  }

  @override
  bool shouldRepaint(FluidPainter old) =>
      old.animation != animation ||
      !listEquals(old.fields, fields) ||
      old.engine != engine ||
      old.color != color ||
      !listEquals(old.shadows, shadows) ||
      old.blendMode != blendMode ||
      old.devicePixelRatio != devicePixelRatio;
}

/// Paints a settled glyph from its vector outline.
///
/// A transition ends on this frame rather than on the font's native glyph:
/// it matches the shader's final frame, while native text rendering differs
/// by a fraction of a pixel. The contour engine settles the same way.
final class FluidGlyphPainter extends CustomPainter {
  FluidGlyphPainter({
    required this.path,
    required this.color,
    required this.shadows,
    required this.blendMode,
  });

  /// The outline in em-box coordinates (0..1 is the icon box).
  final Path path;
  final Color color;
  final List<Shadow> shadows;
  final BlendMode? blendMode;

  @override
  void paint(Canvas canvas, Size size) {
    final matrix = Float64List(16)
      ..[0] = size.width
      ..[5] = size.height
      ..[10] = 1
      ..[15] = 1;
    final scaled = path.transform(matrix);
    for (final shadow in shadows) {
      canvas
        ..save()
        ..translate(shadow.offset.dx, shadow.offset.dy)
        ..drawPath(scaled, shadow.toPaint())
        ..restore();
    }
    canvas.drawPath(
      scaled,
      Paint()
        ..color = color
        ..blendMode = blendMode ?? BlendMode.srcOver,
    );
  }

  @override
  bool shouldRepaint(FluidGlyphPainter old) =>
      !identical(old.path, path) ||
      old.color != color ||
      !listEquals(old.shadows, shadows) ||
      old.blendMode != blendMode;
}

typedef _Geometry = (TextDirection, Object, int);

/// The fluid engine behind `AnimatedMorphIcon`.
final class FluidAnimatedIcon extends StatefulWidget {
  const FluidAnimatedIcon({
    required this.icon,
    required this.engine,
    required this.iconStyle,
    required this.spring,
    required this.onEnd,
    required this.onFallback,
    required this.semanticLabel,
    this.initialIcon,
    super.key,
  });

  /// The icon to show and morph toward.
  final IconData icon;

  /// When different from [icon] on mount, the first transition starts here:
  /// used when a widget switches to this engine together with a new icon.
  final IconData? initialIcon;
  final FluidMorphEngine engine;
  final MorphIconStyle iconStyle;
  final SpringDescription spring;
  final VoidCallback? onEnd;
  final ValueChanged<MorphFallbackDetails>? onFallback;
  final String? semanticLabel;

  @override
  State<FluidAnimatedIcon> createState() => _FluidAnimatedIconState();
}

final class _FluidAnimatedIconState extends State<FluidAnimatedIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );
  final List<ui.FragmentShader> _shaders = <ui.FragmentShader>[];

  // Visible shape = (1 - s) * Σ prefixWeights[i] * prefix[i] + s * target,
  // where s is the spring progress toward [_target]. Each field is drawn in a
  // pose: the prefix in [_prefixPoses], the target in the end of [_motion],
  // and all of them carried back along [_motion] by the remaining progress.
  List<FluidFieldHandle> _prefix = const <FluidFieldHandle>[];
  List<double> _prefixWeights = const <double>[];
  List<FluidRigid> _prefixPoses = const <FluidRigid>[];
  FluidFieldHandle? _target;

  /// The turn or slide of the running transition, if its glyphs have one.
  FluidMotion? _motion;

  /// Pose of [_fromIcon] when the running transition started.
  FluidRigid _fromPose = FluidRigid.identity;
  late IconData _settledIcon = widget.initialIcon ?? widget.icon;
  late IconData _fromIcon = _settledIcon;
  late IconData _targetIcon = _settledIcon;
  var _transitioning = false;
  var _failed = false;
  var _bellCarry = 0.0;
  var _pendingVelocity = 0.0;
  var _request = 0;
  AssetBundle? _bundle;
  var _devicePixelRatio = 1.0;
  var _disableAnimations = false;
  _Geometry? _geometry;

  /// The vector outline a finished transition settled on; null before the
  /// first transition and after settling without one (native icon then).
  Path? _settledPath;

  @override
  void initState() {
    super.initState();
    if (_loadedProgram == null && _programError == null) {
      fluidProgram().then((_) {
        if (mounted) setState(() {});
      }, onError: (Object _) {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final initialized = _bundle != null;
    final bundle = DefaultAssetBundle.of(context);
    final bundleChanged = !identical(bundle, _bundle);
    _bundle = bundle;
    _devicePixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    _disableAnimations = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final geometry = _currentGeometry();
    final geometryChanged = geometry != _geometry;
    _geometry = geometry;
    if (!initialized) {
      if (_settledIcon != widget.icon) unawaited(_retarget(widget.icon));
      return;
    }
    if (bundleChanged) _settledPath = null;
    if (_disableAnimations) {
      _settle(widget.icon);
    } else if (bundleChanged || geometryChanged) {
      _restartForGeometry();
    }
  }

  @override
  void didUpdateWidget(FluidAnimatedIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final geometry = _currentGeometry();
    final geometryChanged = geometry != _geometry;
    if (geometryChanged &&
        (geometry.$1 != _geometry?.$1 || geometry.$2 != _geometry?.$2)) {
      _settledPath = null;
    }
    _geometry = geometry;
    if (geometryChanged) {
      _restartForGeometry();
    } else if (oldWidget.icon != widget.icon) {
      unawaited(_retarget(widget.icon));
    }
  }

  @override
  void dispose() {
    _request++;
    _releaseFields();
    _controller.dispose();
    for (final shader in _shaders) {
      shader.dispose();
    }
    super.dispose();
  }

  int get _resolution =>
      fluidResolution(widget.iconStyle.size, _devicePixelRatio);

  _Geometry _currentGeometry() => (
    widget.iconStyle.textDirection,
    widget.iconStyle.fontSelection,
    _resolution,
  );

  Future<FluidFieldHandle> _acquire(IconData icon) =>
      FluidFieldStore.instance.acquire(
        _bundle!,
        icon,
        widget.iconStyle.textDirection,
        widget.iconStyle.fontSelection,
        _resolution,
      );

  void _releaseFields() {
    for (final handle in _prefix) {
      handle.release();
    }
    _target?.release();
    _prefix = const <FluidFieldHandle>[];
    _prefixWeights = const <double>[];
    _prefixPoses = const <FluidRigid>[];
    _target = null;
    _motion = null;
    _fromPose = FluidRigid.identity;
  }

  /// Fields built for another size, font or direction cannot blend with new
  /// ones: an active transition restarts from the glyph on screen.
  void _restartForGeometry() {
    if (_transitioning) {
      unawaited(_retarget(widget.icon, restart: true));
    } else if (widget.icon != _settledIcon) {
      _settle(widget.icon);
    }
  }

  void _settle(IconData icon) {
    _request++;
    _settledPath = null;
    _controller
      ..stop()
      ..value = 1;
    _releaseFields();
    _transitioning = false;
    _failed = false;
    _bellCarry = 0;
    _pendingVelocity = 0;
    _settledIcon = icon;
    _fromIcon = icon;
    _targetIcon = icon;
  }

  // Spring overshoot carries the shape past its endpoints, as in the contour
  // engine.
  double _progress(double s) => s.clamp(-0.25, 1.25).toDouble();

  double _bell(double s) {
    if (_prefix.isEmpty) return 0;
    final sc = s.clamp(0.0, 1.0);
    final bell = 4 * sc * (1 - sc);
    final carry = _bellCarry * (1 - sc);
    return bell > carry ? bell : carry;
  }

  List<double> _weights(double s) {
    final p = _progress(s);
    return <double>[for (final w in _prefixWeights) (1 - p) * w, p];
  }

  /// Undoes the part of [_motion] not yet travelled at progress [p].
  FluidRigid _remaining(double p) =>
      _motion?.at(p).inverse ?? FluidRigid.identity;

  List<FluidRigid> _poses(double s) {
    final remaining = _remaining(_progress(s));
    final end = _motion?.at(1) ?? FluidRigid.identity;
    return <FluidRigid>[
      for (final pose in _prefixPoses) pose.after(remaining),
      end.after(remaining),
    ];
  }

  Future<void> _retarget(IconData icon, {bool restart = false}) async {
    if (_bundle == null) return;
    if (_disableAnimations || !_validSpring(widget.spring)) {
      // Called from widget lifecycle methods; a build follows.
      _settle(icon);
      return;
    }
    final inTransition = _transitioning;
    if (!inTransition && icon == _settledIcon) return;

    final request = ++_request;
    final s = _controller.value;
    final velocity = inTransition
        ? (_controller.isAnimating ? _controller.velocity : _pendingVelocity)
        : 0.0;
    final bell = inTransition && !restart ? _bell(s) : 0.0;
    final visible = inTransition
        ? (_progress(s) < 0.5 ? _fromIcon : _targetIcon)
        : _settledIcon;
    final previousPrefix = _prefix;
    final previousWeights = _weights(s);
    final previousPoses = _poses(s);
    final previousTarget = _target;
    // Where the glyph on screen is turned or moved to right now.
    final visibleIsTarget = inTransition && _progress(s) >= 0.5;
    var visiblePose = FluidRigid.identity;
    if (inTransition && !_failed && previousTarget != null) {
      final start = visibleIsTarget
          ? _motion?.at(1) ?? FluidRigid.identity
          : _fromPose;
      visiblePose = start.after(_remaining(_progress(s)));
    }
    final continues =
        inTransition &&
        !restart &&
        !_failed &&
        previousTarget != null &&
        previousPrefix.isNotEmpty;
    _controller.stop();
    _transitioning = true;
    _pendingVelocity = velocity;

    final acquired = <FluidFieldHandle>[];
    final pendingHandles = <Future<FluidFieldHandle>>[];
    void releaseAcquired() {
      for (final handle in acquired) {
        handle.release();
      }
      acquired.clear();
      for (final future in pendingHandles) {
        future.then((handle) => handle.release(), onError: (Object _) {});
      }
      pendingHandles.clear();
    }

    try {
      if (_programError != null) {
        await fluidProgram();
      }
      final programFuture = fluidProgram();
      final nextFuture = _acquire(icon);
      pendingHandles.add(nextFuture);

      late List<FluidFieldHandle> prefix;
      late List<double> weights;
      late List<FluidRigid> poses;
      late FluidFieldHandle next;
      late FluidField source;
      FluidFieldHandle? visibleHandle;

      if (!continues) {
        // Start from the glyph on screen: load both endpoints and the shader
        // concurrently so a cold transition never pays two serial waits.
        final fromFuture = _acquire(visible);
        pendingHandles.add(fromFuture);
        final results = await Future.wait<Object>(<Future<Object>>[
          programFuture,
          fromFuture,
          nextFuture,
        ]);
        pendingHandles.clear();
        final fromHandle = results[1] as FluidFieldHandle;
        next = results[2] as FluidFieldHandle;
        prefix = <FluidFieldHandle>[fromHandle];
        acquired
          ..add(fromHandle)
          ..add(next);
        weights = const <double>[1];
        poses = <FluidRigid>[visiblePose];
        source = fromHandle.field;
      } else {
        Future<FluidFieldHandle>? bakedFuture;
        if (previousPrefix.length == 1) {
          // First interruption: keep both fields; the shader mixes three.
          final p = _progress(s);
          prefix = <FluidFieldHandle>[
            previousPrefix.first.field.retain(),
            previousTarget.field.retain(),
          ];
          acquired.addAll(prefix);
          weights = <double>[1 - p, p];
          poses = previousPoses;
        } else {
          // Interrupted again before settling: collapse identical (field, pose)
          // terms first (so rapid back-and-forth toggles between two icons
          // reuse their two fields without allocating a snapshot texture).
          final activeFields = <FluidField>[
            for (final handle in previousPrefix) handle.field,
            previousTarget.field,
          ];
          final mergedFields = <FluidField>[];
          final mergedWeights = <double>[];
          final mergedPoses = <FluidRigid>[];
          for (var i = 0; i < activeFields.length; i++) {
            final field = activeFields[i];
            final weight = previousWeights[i];
            final pose = previousPoses[i];
            var found = -1;
            for (var j = 0; j < mergedFields.length; j++) {
              if (identical(mergedFields[j], field) && mergedPoses[j] == pose) {
                found = j;
                break;
              }
            }
            if (found >= 0) {
              mergedWeights[found] += weight;
            } else {
              mergedFields.add(field);
              mergedWeights.add(weight);
              mergedPoses.add(pose);
            }
          }
          final compactFields = <FluidField>[];
          final compactWeights = <double>[];
          final compactPoses = <FluidRigid>[];
          for (var i = 0; i < mergedFields.length; i++) {
            if (mergedWeights[i].abs() < 1e-4) continue;
            compactFields.add(mergedFields[i]);
            compactWeights.add(mergedWeights[i]);
            compactPoses.add(mergedPoses[i]);
          }
          if (compactFields.isNotEmpty && compactFields.length <= 2) {
            prefix = <FluidFieldHandle>[
              for (final field in compactFields) field.retain(),
            ];
            acquired.addAll(prefix);
            weights = compactWeights;
            poses = compactPoses;
          } else {
            // Three distinct shapes/poses in flight at once: bake in parallel.
            bakedFuture = blendFluidFields(
              activeFields,
              previousWeights,
              previousPoses,
            );
            pendingHandles.add(bakedFuture);
            weights = const <double>[1];
            poses = <FluidRigid>[FluidRigid.identity];
          }
        }
        Future<FluidFieldHandle>? visibleFuture;
        if (!visibleIsTarget) {
          visibleFuture = _acquire(visible);
          pendingHandles.add(visibleFuture);
        }
        final waits = <Future<Object>>[
          programFuture,
          nextFuture,
          ?bakedFuture,
          ?visibleFuture,
        ];
        final results = await Future.wait<Object>(waits);
        pendingHandles.clear();
        var cursor = 1;
        next = results[cursor++] as FluidFieldHandle;
        acquired.add(next);
        if (bakedFuture != null) {
          final baked = results[cursor++] as FluidFieldHandle;
          prefix = <FluidFieldHandle>[baked];
          acquired.add(baked);
        }
        if (visibleFuture != null) {
          visibleHandle = results[cursor++] as FluidFieldHandle;
          acquired.add(visibleHandle);
          source = visibleHandle.field;
        } else {
          source = previousTarget.field;
        }
      }
      if (!mounted || request != _request) {
        releaseAcquired();
        return;
      }
      final motion = fluidMotion(source, visiblePose, next.field);
      visibleHandle?.release();
      setState(() {
        _releaseFields();
        _prefix = prefix;
        _prefixWeights = weights;
        _prefixPoses = poses;
        _motion = motion;
        _fromPose = visiblePose;
        _target = next;
        _bellCarry = bell;
        _failed = false;
        _fromIcon = visible;
        _targetIcon = icon;
      });
    } catch (error, stack) {
      releaseAcquired();
      // Unsupported fonts or shaders animate with ordinary Flutter icons.
      if (!mounted || request != _request) return;
      reportMorphFailureOnce(
        from: visible,
        to: icon,
        direction: widget.iconStyle.textDirection,
        error: error,
        stack: stack,
        onFallback: widget.onFallback,
      );
      setState(() {
        _releaseFields();
        _failed = true;
        _fromIcon = visible;
        _targetIcon = icon;
      });
    }

    _controller.value = 0;
    final simulation = SpringSimulation(
      widget.spring,
      0,
      1,
      velocity.clamp(-14.0, 14.0).toDouble(),
      snapToEnd: true,
      tolerance: Tolerance(
        distance: _endpointDistanceTolerance(
          widget.iconStyle.size,
          _devicePixelRatio,
        ),
      ),
    );
    try {
      await _controller.animateWith(simulation).orCancel;
    } on TickerCanceled {
      return; // A newer target or disposal owns the next frame.
    }
    if (!mounted || request != _request) return;
    // Settled: release the fields and keep the target's vector outline, the
    // exact last frame without the shader's cost at rest.
    final path = _target?.field.path;
    setState(() {
      _settle(icon);
      _settledPath = path;
    });
    widget.onEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.iconStyle;
    final shadows = style.shadows ?? const <Shadow>[];
    final shaders = _syncShaders(_shaders, 1 + shadows.length);
    final target = _target;
    final painter =
        _prefix.isNotEmpty && target != null && shaders.length > shadows.length
        ? FluidPainter(
            shaders: shaders,
            fields: <FluidFieldHandle>[..._prefix, target],
            weights: _weights,
            poses: _poses,
            bell: _bell,
            animation: _controller,
            engine: widget.engine,
            color: style.color,
            shadows: shadows,
            blendMode: style.blendMode,
            devicePixelRatio: _devicePixelRatio,
          )
        : null;
    final settledPath = _settledPath;
    final CustomPainter? resting =
        painter == null && !_failed && settledPath != null
        ? FluidGlyphPainter(
            path: settledPath,
            color: style.color,
            shadows: shadows,
            blendMode: style.blendMode,
          )
        : null;
    return MorphIconFrame(
      from: _fromIcon,
      to: _targetIcon,
      progress: _controller,
      style: style,
      semanticLabel: widget.semanticLabel,
      canonical: painter == null && resting == null && !_failed
          ? _fromIcon
          : null,
      painter: painter ?? resting,
    );
  }
}

enum _Phase { from, between, to }

/// The fluid engine behind `MorphIcon`.
final class FluidControlledIcon extends StatefulWidget {
  const FluidControlledIcon({
    required this.from,
    required this.to,
    required this.progress,
    required this.engine,
    required this.iconStyle,
    required this.onFallback,
    required this.semanticLabel,
    super.key,
  });

  final IconData from;
  final IconData to;
  final Animation<double> progress;
  final FluidMorphEngine engine;
  final MorphIconStyle iconStyle;
  final ValueChanged<MorphFallbackDetails>? onFallback;
  final String? semanticLabel;

  @override
  State<FluidControlledIcon> createState() => _FluidControlledIconState();
}

final class _FluidControlledIconState extends State<FluidControlledIcon> {
  final List<ui.FragmentShader> _shaders = <ui.FragmentShader>[];
  List<FluidFieldHandle>? _fields;
  FluidMotion? _motion;
  AssetBundle? _bundle;
  var _devicePixelRatio = 1.0;
  var _request = 0;
  late _Phase _phase = _phaseOf(widget.progress.value);

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_onProgress);
    if (_loadedProgram == null && _programError == null) {
      fluidProgram().then((_) {
        if (mounted) setState(() {});
      }, onError: (Object _) {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    if (!identical(bundle, _bundle) || ratio != _devicePixelRatio) {
      _bundle = bundle;
      _devicePixelRatio = ratio;
      _load();
    }
  }

  @override
  void didUpdateWidget(FluidControlledIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_onProgress);
      widget.progress.addListener(_onProgress);
      _phase = _phaseOf(widget.progress.value);
    }
    if (oldWidget.from != widget.from ||
        oldWidget.to != widget.to ||
        oldWidget.iconStyle.textDirection != widget.iconStyle.textDirection ||
        oldWidget.iconStyle.fontSelection != widget.iconStyle.fontSelection ||
        fluidResolution(oldWidget.iconStyle.size, _devicePixelRatio) !=
            fluidResolution(widget.iconStyle.size, _devicePixelRatio)) {
      _load();
    }
  }

  @override
  void dispose() {
    _request++;
    widget.progress.removeListener(_onProgress);
    _release();
    for (final shader in _shaders) {
      shader.dispose();
    }
    super.dispose();
  }

  static _Phase _phaseOf(double value) {
    final p = clampMorphProgress(value);
    if (p <= 0) return _Phase.from;
    if (p >= 1) return _Phase.to;
    return _Phase.between;
  }

  // Rebuild only when the endpoint state changes; frames in between repaint.
  void _onProgress() {
    final phase = _phaseOf(widget.progress.value);
    if (phase != _phase) setState(() => _phase = phase);
  }

  void _release() {
    for (final handle in _fields ?? const <FluidFieldHandle>[]) {
      handle.release();
    }
    _fields = null;
    _motion = null;
  }

  void _load() {
    final request = ++_request;
    _release();
    final bundle = _bundle;
    if (bundle == null || widget.from == widget.to) return;
    final style = widget.iconStyle;
    final resolution = fluidResolution(style.size, _devicePixelRatio);
    Future<FluidFieldHandle> field(IconData icon) =>
        FluidFieldStore.instance.acquire(
          bundle,
          icon,
          style.textDirection,
          style.fontSelection,
          resolution,
        );
    final from = field(widget.from);
    final to = field(widget.to);
    Future.wait<Object>(<Future<Object>>[from, to, fluidProgram()]).then(
      (results) {
        final fields = <FluidFieldHandle>[
          results[0] as FluidFieldHandle,
          results[1] as FluidFieldHandle,
        ];
        if (!mounted || request != _request) {
          for (final handle in fields) {
            handle.release();
          }
          return;
        }
        final motion = fluidMotion(
          fields[0].field,
          FluidRigid.identity,
          fields[1].field,
        );
        setState(() {
          _fields = fields;
          _motion = motion;
        });
      },
      onError: (Object error, StackTrace stack) {
        // Release whichever field did arrive.
        for (final future in <Future<FluidFieldHandle>>[from, to]) {
          future.then((handle) => handle.release(), onError: (Object _) {});
        }
        // Native icons remain visible when a font or shader is unavailable.
        if (!mounted || request != _request) return;
        reportMorphFailureOnce(
          from: widget.from,
          to: widget.to,
          direction: style.textDirection,
          error: error,
          stack: stack,
          onFallback: widget.onFallback,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.iconStyle;
    final shadows = style.shadows ?? const <Shadow>[];
    final shaders = _syncShaders(_shaders, 1 + shadows.length);
    final fields = _fields;
    IconData? canonical;
    CustomPainter? painter;
    CustomPainter outline(FluidFieldHandle handle) => FluidGlyphPainter(
      path: handle.field.path!,
      color: style.color,
      shadows: shadows,
      blendMode: style.blendMode,
    );
    if (widget.from == widget.to) {
      canonical = widget.from;
    } else if (fields != null && shaders.length > shadows.length) {
      // Endpoints use the vector outline, which matches the shader's frames.
      switch (_phase) {
        case _Phase.from:
          painter = outline(fields[0]);
        case _Phase.to:
          painter = outline(fields[1]);
        case _Phase.between:
          painter = FluidPainter(
            shaders: shaders,
            fields: fields,
            weights: (value) {
              final p = clampMorphProgress(value);
              return <double>[1 - p, p];
            },
            poses: (value) {
              final motion = _motion;
              if (motion == null) {
                return <FluidRigid>[FluidRigid.identity, FluidRigid.identity];
              }
              final p = clampMorphProgress(value);
              final remaining = motion.at(p).inverse;
              return <FluidRigid>[remaining, motion.at(1).after(remaining)];
            },
            bell: (value) {
              final p = clampMorphProgress(value);
              return 4 * p * (1 - p);
            },
            animation: widget.progress,
            engine: widget.engine,
            color: style.color,
            shadows: shadows,
            blendMode: style.blendMode,
            devicePixelRatio: _devicePixelRatio,
          );
      }
    }
    return MorphIconFrame(
      from: widget.from,
      to: widget.to,
      progress: widget.progress,
      style: style,
      semanticLabel: widget.semanticLabel,
      canonical: canonical,
      painter: painter,
    );
  }
}

/// Prepares the fields of [icons] for the fluid engine, and the shader.
Future<void> precacheFluidFields(
  AssetBundle bundle,
  Iterable<IconData> icons,
  MorphIconStyle style,
  double devicePixelRatio,
) async {
  final resolution = fluidResolution(style.size, devicePixelRatio);
  final handles =
      await Future.wait<FluidFieldHandle>(<Future<FluidFieldHandle>>[
        for (final icon in icons)
          FluidFieldStore.instance.acquire(
            bundle,
            icon,
            style.textDirection,
            style.fontSelection,
            resolution,
            urgent: false,
          ),
      ], cleanUp: (FluidFieldHandle handle) => handle.release());
  try {
    // Warm identity-pose rigid motion fitting for two-icon precache pairs so
    // the first transition starts without running the motion search on frame 1.
    if (handles.length == 2) {
      fluidMotion(handles[0].field, FluidRigid.identity, handles[1].field);
      fluidMotion(handles[1].field, FluidRigid.identity, handles[0].field);
    }
  } finally {
    // The cache keeps its own reference when the field budget allows.
    for (final handle in handles) {
      handle.release();
    }
  }
  await fluidProgram();
}

bool _validSpring(SpringDescription spring) =>
    spring.mass.isFinite &&
    spring.mass > 0 &&
    spring.stiffness.isFinite &&
    spring.stiffness > 0 &&
    spring.damping.isFinite &&
    spring.damping > 0;

double _endpointDistanceTolerance(double size, double devicePixelRatio) {
  final physicalExtent = size * devicePixelRatio;
  if (!physicalExtent.isFinite || physicalExtent <= 0) {
    return Tolerance.defaultTolerance.distance;
  }
  return (0.05 / physicalExtent).clamp(1e-6, 1e-3).toDouble();
}
