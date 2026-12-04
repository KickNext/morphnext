import 'package:flutter/foundation.dart';

/// The algorithm that turns one icon into another.
///
/// Both engines handle every icon pair; they differ in character, and the
/// choice is always explicit. Engines are const values with value equality, so
/// they can be stored in constants and compared across rebuilds:
///
/// ```dart
/// AnimatedMorphIcon(icon: icon, engine: MorphEngine.contour);
/// AnimatedMorphIcon(icon: icon, engine: FluidMorphEngine.soft);
/// ```
///
/// Switches over engines cannot be exhaustive, so new engines can be added
/// without breaking existing code.
@immutable
abstract final class MorphEngine with Diagnosticable {
  const MorphEngine._();

  /// Moves contours: see [ContourMorphEngine]. The default engine.
  static const MorphEngine contour = ContourMorphEngine();

  /// Flows material with crisp edges: see [FluidMorphEngine]. Experimental.
  static const MorphEngine fluid = FluidMorphEngine.crisp;
}

/// Moves contours: each contour of the source travels, rotates and scales
/// into a contour of the target.
///
/// Best for related shapes, such as an arrow turning around, play ↔ pause or
/// check ↔ close. Frames are vector-exact at any size. Spring overshoot
/// carries the shape slightly past its target.
final class ContourMorphEngine extends MorphEngine {
  /// Creates the contour engine. Prefer [MorphEngine.contour].
  const ContourMorphEngine() : super._();

  @override
  bool operator ==(Object other) => other is ContourMorphEngine;

  @override
  int get hashCode => (ContourMorphEngine).hashCode;

  @override
  String toStringShort() => 'MorphEngine.contour';
}

/// Flows material: parts both icons share stay put, new parts grow from the
/// nearest existing ink, and removed parts recede into it.
///
/// Best for state variants (on ↔ off, outlined ↔ filled, unlocked ↔ locked)
/// and unrelated shapes. When one glyph is a turned or moved copy of the other
/// (such as add ↔ close, arrows, or chevrons), it turns or slides into place
/// instead.
///
/// Every effect peaks mid-transition and vanishes at both endpoints. Spring
/// overshoot carries the shape slightly past its target, as with
/// [ContourMorphEngine].
///
/// Each icon is prepared once (not once per pair) and frames are drawn with a
/// fragment shader. Like the contour engine, a finished transition settles on
/// the target's vector outline, which matches the last frame exactly; drawing
/// it needs no shader.
///
/// This engine is experimental: its options and rendering may change in a
/// minor release before 1.0.
final class FluidMorphEngine extends MorphEngine {
  /// Creates a fluid engine with custom effects.
  ///
  /// Each value is a fraction of the icon size: [inflate] in `0`–`0.05`,
  /// [softness] in `0`–`0.1`, and [shrink] in `0`–`0.3`.
  const FluidMorphEngine({this.inflate = 0, this.softness = 0, this.shrink = 0})
    : assert(inflate >= 0 && inflate <= maxInflate),
      assert(softness >= 0 && softness <= maxSoftness),
      assert(shrink >= 0 && shrink <= maxShrink),
      super._();

  /// Shapes flow with crisp edges and no extra effects.
  static const crisp = FluidMorphEngine();

  /// Material swells slightly mid-transition, so thin parts stay connected.
  static const liquid = FluidMorphEngine(inflate: 0.012);

  /// Edges soften and the glyph briefly shrinks, like a breath in.
  static const soft = FluidMorphEngine(
    inflate: 0.008,
    softness: 0.045,
    shrink: 0.05,
  );

  /// The largest supported [inflate].
  static const double maxInflate = 0.05;

  /// The largest supported [softness].
  static const double maxSoftness = 0.1;

  /// The largest supported [shrink].
  static const double maxShrink = 0.3;

  /// How far shapes swell outward mid-transition, as a fraction of the icon
  /// size.
  final double inflate;

  /// How soft edges become mid-transition, as a fraction of the icon size.
  final double softness;

  /// How much the whole glyph shrinks mid-transition, as a fraction of its
  /// size.
  final double shrink;

  /// Returns a copy with the given values replaced.
  FluidMorphEngine copyWith({
    double? inflate,
    double? softness,
    double? shrink,
  }) => FluidMorphEngine(
    inflate: inflate ?? this.inflate,
    softness: softness ?? this.softness,
    shrink: shrink ?? this.shrink,
  );

  @override
  bool operator ==(Object other) =>
      other is FluidMorphEngine &&
      other.inflate == inflate &&
      other.softness == softness &&
      other.shrink == shrink;

  @override
  int get hashCode => Object.hash(FluidMorphEngine, inflate, softness, shrink);

  @override
  String toStringShort() => 'FluidMorphEngine';

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<double>('inflate', inflate, defaultValue: 0.0))
      ..add(
        DiagnosticsProperty<double>('softness', softness, defaultValue: 0.0),
      )
      ..add(DiagnosticsProperty<double>('shrink', shrink, defaultValue: 0.0));
  }
}
