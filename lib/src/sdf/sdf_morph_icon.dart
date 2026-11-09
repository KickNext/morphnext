import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import 'morph_style.dart';
import 'sdf_field.dart';

/// Experimental: morphs between icons by blending signed distance fields.
///
/// One algorithm for every pair: no contour matching and no special cases.
/// [style] tunes how the transition looks. Fields are built once per glyph and
/// cached; each frame is a single fragment-shader pass.
final class SdfMorphIcon extends StatefulWidget {
  const SdfMorphIcon({
    required this.icon,
    this.size,
    this.color,
    this.style = MorphStyle.soft,
    this.resolution = 256,
    this.textDirection,
    super.key,
  });

  final IconData icon;
  final double? size;
  final Color? color;
  final MorphStyle style;

  /// Field grid size; higher is sharper for large icons and slower to build.
  final int resolution;
  final TextDirection? textDirection;

  @override
  State<SdfMorphIcon> createState() => _SdfMorphIconState();
}

final class _SdfMorphIconState extends State<SdfMorphIcon>
    with SingleTickerProviderStateMixin {
  static Future<ui.FragmentProgram>? _program;

  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );
  ui.FragmentShader? _shader;

  // Visible shape = (1 - s) * Σ prefixWeights[i] * prefix[i] + s * target,
  // where s is the spring progress toward [_target].
  List<SdfField> _prefix = const <SdfField>[];
  List<double> _prefixWeights = const <double>[];
  SdfField? _target;
  IconData? _targetIcon;
  var _bellCarry = 0.0;
  var _request = 0;
  AssetBundle? _bundle;
  TextDirection? _direction;

  @override
  void initState() {
    super.initState();
    _program ??= ui.FragmentProgram.fromAsset(
      'packages/morphnext/shaders/sdf_morph.frag',
    );
    _program!.then((program) {
      if (!mounted) return;
      setState(() => _shader = program.fragmentShader());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    final direction = widget.textDirection ?? Directionality.of(context);
    if (!identical(bundle, _bundle) || direction != _direction) {
      _bundle = bundle;
      _direction = direction;
      _settle(widget.icon);
    }
  }

  @override
  void didUpdateWidget(SdfMorphIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resolution != widget.resolution) {
      _settle(widget.icon);
    } else if (oldWidget.icon != widget.icon) {
      _retarget(widget.icon);
    }
  }

  @override
  void dispose() {
    _request++;
    _controller.dispose();
    _shader?.dispose();
    super.dispose();
  }

  Future<SdfField> _field(IconData icon) =>
      SdfFieldCache.fieldFor(_bundle!, icon, _direction!, widget.resolution);

  void _settle(IconData icon) {
    final request = ++_request;
    _controller
      ..stop()
      ..value = 1;
    _field(icon).then((field) {
      if (!mounted || request != _request) return;
      setState(() {
        _prefix = const <SdfField>[];
        _prefixWeights = const <double>[];
        _target = field;
        _targetIcon = icon;
        _bellCarry = 0;
      });
    });
  }

  double _progress(double s) =>
      widget.style.overshoot ? s.clamp(-0.25, 1.25) : s.clamp(0.0, 1.0);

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

  Future<void> _retarget(IconData icon) async {
    final request = ++_request;
    final target = _target;
    if (target == null) {
      _settle(icon);
      return;
    }
    final s = _controller.value;
    final moving = _prefix.isNotEmpty && _controller.isAnimating;
    final velocity = moving ? _controller.velocity : 0.0;
    final bell = moving ? _bell(s) : 0.0;
    _controller.stop();

    late List<SdfField> prefix;
    late List<double> weights;
    if (!moving) {
      // Settled: start from the target that is on screen.
      prefix = <SdfField>[target];
      weights = const <double>[1];
    } else if (_prefix.length == 1) {
      // First interruption: keep both fields; the shader mixes three.
      final p = _progress(s);
      prefix = <SdfField>[_prefix.first, target];
      weights = <double>[1 - p, p];
    } else {
      // Interrupted again before settling: bake the visible mix once.
      prefix = <SdfField>[
        await blendSdfFields(<SdfField>[..._prefix, target], _weights(s)),
      ];
      weights = const <double>[1];
    }
    final next = await _field(icon);
    if (!mounted || request != _request) return;
    setState(() {
      _prefix = prefix;
      _prefixWeights = weights;
      _target = next;
      _targetIcon = icon;
      _bellCarry = bell;
    });
    _controller.value = 0;
    _controller
        .animateWith(SpringSimulation(widget.style.spring, 0, 1, velocity))
        .whenCompleteOrCancel(() {
          // Settled: drop the fields and draw the plain glyph until the next
          // transition, so icons at rest cost nothing on the GPU.
          if (!mounted || request != _request || _controller.isAnimating) {
            return;
          }
          setState(() {
            _prefix = const <SdfField>[];
            _prefixWeights = const <double>[];
            _bellCarry = 0;
          });
        });
  }

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final size = widget.size ?? iconTheme.size ?? 24;
    final color = widget.color ?? iconTheme.color ?? const Color(0xff000000);
    final shader = _shader;
    final target = _target;
    if (shader == null || target == null || _prefix.isEmpty) {
      // At rest the glyph itself is the exact endpoint of the field blend.
      return SizedBox.square(
        dimension: size,
        child: Icon(
          _targetIcon ?? widget.icon,
          size: size,
          color: color,
          textDirection: _direction,
        ),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(size),
          painter: _SdfPainter(
            shader: shader,
            fields: <SdfField>[..._prefix, target],
            weights: _weights,
            bell: _bell,
            animation: _controller,
            style: widget.style,
            color: color,
            devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
          ),
        ),
      ),
    );
  }
}

final class _SdfPainter extends CustomPainter {
  _SdfPainter({
    required this.shader,
    required this.fields,
    required this.weights,
    required this.bell,
    required this.animation,
    required this.style,
    required this.color,
    required this.devicePixelRatio,
  }) : super(repaint: animation);

  final ui.FragmentShader shader;
  final List<SdfField> fields;
  final List<double> Function(double) weights;
  final double Function(double) bell;
  final Animation<double> animation;
  final MorphStyle style;
  final Color color;
  final double devicePixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final s = animation.value;
    final w = weights(s);
    final b = bell(s);
    final a = color.a;
    var i = 0;
    shader
      ..setFloat(i++, size.width)
      ..setFloat(i++, size.height)
      ..setFloat(i++, w[0])
      ..setFloat(i++, w.length > 1 ? w[1] : 0)
      ..setFloat(i++, w.length > 2 ? w[2] : 0)
      ..setFloat(i++, b)
      ..setFloat(i++, style.inflate)
      ..setFloat(i++, style.softness)
      ..setFloat(i++, 1 - style.scaleDip * b)
      ..setFloat(i++, sdfPadding)
      ..setFloat(i++, sdfRange)
      ..setFloat(i++, devicePixelRatio)
      ..setFloat(i++, color.r * a)
      ..setFloat(i++, color.g * a)
      ..setFloat(i++, color.b * a)
      ..setFloat(i++, a);
    for (var f = 0; f < 3; f++) {
      shader.setImageSampler(
        f,
        fields[f < fields.length ? f : fields.length - 1].image,
        filterQuality: FilterQuality.low,
      );
    }
    // Shade only where ink can appear: the union of the glyphs' bounds plus
    // room for inflation, softness, overshoot and anti-aliasing.
    var ink = fields.first.bounds;
    for (final field in fields.skip(1)) {
      ink = ink.expandToInclude(field.bounds);
    }
    final margin =
        style.inflate +
        style.softness +
        (style.overshoot ? 0.04 : 0) +
        2 / size.width;
    final em = ink
        .inflate(margin)
        .intersect(
          const Rect.fromLTRB(
            -sdfPadding,
            -sdfPadding,
            1 + sdfPadding,
            1 + sdfPadding,
          ),
        );
    canvas.drawRect(
      Rect.fromLTRB(
        em.left * size.width,
        em.top * size.height,
        em.right * size.width,
        em.bottom * size.height,
      ),
      Paint()..shader = shader,
    );
  }

  @override
  bool shouldRepaint(_SdfPainter old) =>
      old.fields.length != fields.length ||
      [
        for (var i = 0; i < fields.length; i++)
          !identical(old.fields[i], fields[i]),
      ].any((changed) => changed) ||
      old.style != style ||
      old.color != color ||
      old.devicePixelRatio != devicePixelRatio;
}
