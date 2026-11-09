/// Morphing animations for bundled Flutter icon fonts, and the glyph outline
/// engine behind them.
library;

export 'package:flutter/physics.dart' show SpringDescription;
export 'src/cache/morph_cache.dart' show MorphCache;
export 'src/morph_fallback_details.dart' show MorphFallbackDetails;
export 'src/morph_glyph.dart'
    show MorphFont, MorphGlyph, MorphOutline, MorphOutlinePlan;
export 'src/morph_spring.dart' show MorphSprings;
export 'src/precache_morph.dart' show precacheMorph;
export 'src/sdf/morph_style.dart' show MorphStyle;
export 'src/sdf/sdf_field.dart' show SdfFieldCache, SdfStats;
export 'src/sdf/sdf_morph_icon.dart' show SdfMorphIcon;
export 'src/widgets/animated_morph_icon.dart' show AnimatedMorphIcon;
export 'src/widgets/morph_icon.dart' show MorphIcon;
