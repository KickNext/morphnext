/// Morphing animations for bundled Flutter icon fonts, and the glyph outline
/// engine behind them.
library;

export 'package:flutter/physics.dart' show SpringDescription;
export 'src/cache/morph_cache.dart' show MorphCache;
export 'src/morph_fallback_details.dart' show MorphFallbackDetails;
export 'src/morph_glyph.dart'
    show
        MorphFont,
        MorphGlyph,
        MorphOutline,
        MorphOutlinePlan,
        MorphContour,
        MorphCubicSegment;
export 'src/morph_spring.dart' show MorphSprings;
export 'src/precache_morph.dart' show precacheMorph;
export 'src/morph_engine.dart'
    show ContourMorphEngine, FluidMorphEngine, MorphEngine;
export 'src/widgets/animated_morph_icon.dart' show AnimatedMorphIcon;
export 'src/widgets/morph_icon.dart' show MorphIcon;
