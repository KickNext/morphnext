import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';

import '../morph_spring.dart';

/// Visual style of an experimental [SdfMorphIcon] transition.
///
/// Every value applies identically to every icon pair: a style changes how
/// the transition looks, never which algorithm runs.
@immutable
final class MorphStyle {
  const MorphStyle({
    this.inflate = 0,
    this.softness = 0,
    this.scaleDip = 0,
    this.overshoot = false,
    this.spring = MorphSprings.snappy,
  }) : assert(inflate >= 0),
       assert(softness >= 0),
       assert(scaleDip >= 0 && scaleDip < 0.5);

  /// Plain distance-field blend with crisp edges.
  static const base = MorphStyle();

  /// Material swells slightly mid-transition, so parts stay connected.
  static const liquid = MorphStyle(inflate: 0.012);

  /// Edges soften and the glyph breathes in mid-transition.
  static const soft = MorphStyle(
    inflate: 0.008,
    softness: 0.045,
    scaleDip: 0.05,
  );

  /// Liquid with a springier curve whose overshoot reaches the shape.
  static const bouncy = MorphStyle(
    inflate: 0.012,
    scaleDip: 0.07,
    overshoot: true,
    spring: SpringDescription(mass: 1, stiffness: 420, damping: 18),
  );

  /// Peak outward offset of the shape mid-transition, in em.
  final double inflate;

  /// Peak extra edge softness mid-transition, in em.
  final double softness;

  /// Peak relative shrink of the whole glyph mid-transition.
  final double scaleDip;

  /// Whether spring overshoot extrapolates the shape past its endpoints.
  final bool overshoot;

  /// Physics driving progress over time.
  final SpringDescription spring;

  @override
  bool operator ==(Object other) =>
      other is MorphStyle &&
      other.inflate == inflate &&
      other.softness == softness &&
      other.scaleDip == scaleDip &&
      other.overshoot == overshoot &&
      other.spring.mass == spring.mass &&
      other.spring.stiffness == spring.stiffness &&
      other.spring.damping == spring.damping;

  @override
  int get hashCode => Object.hash(
    inflate,
    softness,
    scaleDip,
    overshoot,
    spring.mass,
    spring.stiffness,
    spring.damping,
  );
}
