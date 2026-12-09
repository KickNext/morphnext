# morphnext

[![CI](https://github.com/KickNext/morphnext/actions/workflows/ci.yml/badge.svg)](https://github.com/KickNext/morphnext/actions/workflows/ci.yml)
[![Web demo](https://github.com/KickNext/morphnext/actions/workflows/pages.yml/badge.svg)](https://kicknext.github.io/morphnext/)
[![pub.dev](https://img.shields.io/pub/v/morphnext.svg)](https://pub.dev/packages/morphnext)
[![MIT license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Morph into what’s next.**

morphnext turns bundled Flutter `IconData` glyphs into interruptible,
spring-driven vector morphs without requiring per-pair animation assets.
Its [outline engine](#glyph-outlines) is public, so text and other font glyphs
can morph too.

![morphnext showcase](https://raw.githubusercontent.com/KickNext/morphnext/main/assets/morphnext_hero_720p_60fps_full_cycle.webp)

## Install

```console
flutter pub add morphnext
```

Requires Dart `>=3.9.0` and Flutter `>=3.32.0`.

## Implicit morph

Change `icon`; `AnimatedMorphIcon` starts from the shape currently on screen,
even when a new target interrupts an active transition.

```dart
import 'package:flutter/material.dart';
import 'package:morphnext/morphnext.dart';

IconButton(
  onPressed: () => setState(() => open = !open),
  icon: AnimatedMorphIcon(
    icon: open ? Icons.close : Icons.menu,
    semanticLabel: open ? 'Close menu' : 'Open menu',
  ),
)
```

Use `onEnd` when the next action must wait for the spring to finish and the
target to settle on its final vector frame.

`AnimatedMorphIcon` uses `MorphSprings.snappy` by default. Select
`MorphSprings.smooth` for a critically damped transition, or pass Flutter's
`SpringDescription` directly for custom physics.

The widgets accept the same visual font controls as Flutter's `Icon`:
`fill`, `weight`, `grade`, `opticalSize`, `shadows`, `blendMode`, and
`fontWeight`. Values not supplied directly are inherited from `IconTheme`.

## Engines

Two engines turn one icon into another. Both handle every pair; they differ in
character, and you always choose one explicitly with `engine`.

| Engine | How shapes change | Best for |
| --- | --- | --- |
| `MorphEngine.contour` (default) | Contours travel, rotate and scale into the target's contours. Vector-exact at any size. | Related shapes: an arrow turning around, play ↔ pause, check ↔ close. |
| `MorphEngine.fluid` | Material flows: shared parts stay put, new parts grow from the nearest ink, removed parts recede into it. A glyph that is a turned or moved copy of the target (add ↔ close, arrows, chevrons) turns or slides into place instead. | State variants (on ↔ off, outlined ↔ filled, unlocked ↔ locked) and unrelated shapes. |

```dart
AnimatedMorphIcon(
  icon: muted ? Icons.volume_off : Icons.volume_up,
  engine: FluidMorphEngine.soft,
)
```

The fluid engine's look is part of the engine value: `FluidMorphEngine.crisp`
(the same as `MorphEngine.fluid`), `liquid` (parts swell slightly so they stay
connected) or `soft` (edges soften and the glyph briefly shrinks). Build your
own with `FluidMorphEngine(inflate:, softness:, shrink:)` or `copyWith`. Every
effect peaks mid-transition and vanishes at the endpoints. Overshoot comes from
`spring` in both engines; try
`MorphSprings.bouncy`.

The engine in effect when `icon` changes runs that transition, so you can pick
one per pair:

```dart
AnimatedMorphIcon(
  icon: icon,
  engine: isStateVariant ? FluidMorphEngine.soft : MorphEngine.contour,
)
```

Changing only the kind of engine settles on the current icon; changing the
options of a fluid engine applies to the running transition.

The fluid engine prepares each icon once (not each pair), within the
[cache](#performance-and-caching) limits, and draws frames with a fragment
shader that ships with the package. Like the contour engine, a finished
transition settles on the target's vector outline, so the last frame and the
icon at rest match exactly; drawing it at rest needs no shader.
It is experimental: its options and rendering may change in a minor release
before 1.0.

## Controlled morph

Use any `Animation<double>` for gestures, scrolling, or a timeline. Progress is
clamped to `0`–`1`. `MorphIcon` accepts the same `engine`.

```dart
MorphIcon(
  from: Icons.favorite_border,
  to: Icons.favorite,
  progress: controller,
  size: 32,
  color: Colors.red,
  semanticLabel: 'Favorite',
)
```

## Glyph outlines

The outline engine is public, so you can morph more than icons. Read any glyph
from font bytes by code point and plan a morph between two glyphs:

```dart
final font = MorphFont.parse(bytes); // TrueType or CFF
final a = font.glyph(0x61)!; // 'a', in ems about its pen position and baseline
final g = font.glyph(0x67)!; // 'g'
final plan = MorphOutlinePlan(a, g);
final contours = plan.allocateOutput();
plan.interpolate(0.5, contours); // closed polygons, interleaved x and y
```

Fill the result with the non-zero rule. The baseline is at y = 0, so glyphs
from different fonts, weights, and variable-font instances share one frame.
`font.axes` lists a variable font's axes, and `glyph` takes `weight`, `fill`,
`grade`, and `opticalSize`.
To morph a whole word as one outline, place each glyph at its pen position and
size, then combine them:

```dart
final hi = MorphOutline.combine([
  h.placed(Offset.zero, scale: 32),
  i.placed(Offset(h.advance * 32, 0), scale: 32),
])!;
```

To trace an outline without building a morph plan, use `outline.toPath()`.
It returns a fresh Flutter `Path` with closed contours and non-zero fill;
`computeMetrics()` and `extractPath()` let you reveal each contour along its
length. For the geometry itself, `outline.contours` exposes immutable start
points and ordered cubic Bézier segments. These are the exact curves, not
sampled morph polygons. A glyph uses ems, x right and y down from the pen
position on the baseline; placed and combined outlines retain their own
coordinates. The last segment of each contour ends at its start.


Keep the fonts, glyphs, and plans you reuse rather than rebuilding them. This API is
experimental and may change in a minor release before 1.0.
[morphtext](https://pub.dev/packages/morphtext) builds text morphing on it.

## Font compatibility

There is no `fontAsset` argument. `IconData` identifies a code point, font
family, package, and fallback families—not an asset path. morphnext uses those
fields and Flutter's font manifest to resolve fonts bundled through
`pubspec.yaml`.

If a font is loaded only at runtime, missing, malformed, or unsupported,
morphnext preserves the widget layout and displays regular Flutter icons
instead. The UI remains usable, but that transition is not a continuous vector
morph.

## Flutter conventions

`size`, `color`, opacity, variable axes, shadows, optional text scaling, and
directionality follow `IconTheme`, `MediaQuery`, and `Directionality` like
Flutter's `Icon`.
`matchTextDirection` is honored in RTL layouts. Set `semanticLabel` for one
semantic image node; leave it null for a decorative icon. When
`MediaQuery.disableAnimations` is true, `AnimatedMorphIcon` settles immediately.

## Performance and caching

Fonts and morph plans are loaded lazily and cached with bounded memory use.
Animation repaints directly without rebuilding the widget on every frame.

The application-wide morph cache has limits similar to Flutter's image cache.
It is shared by morphnext widgets in the current Dart isolate. The defaults
work without configuration. Applications that need explicit limits can set
both before `runApp`:

```dart
MorphCache.configure(
  maxMorphs: 100,
  maxBytes: 16 * 1024 * 1024,
);
```

`maxMorphs` counts completed morphs retained for reuse. `A → B` and `B →
A`, LTR and RTL, and different font parameters are separate morphs. One-off
morphs from an interrupted intermediate shape are not retained. A morph larger
than `maxBytes` is still built and used by the current animation, but it is not
cached and does not evict existing entries.

`currentMorphs` and `currentBytes` expose the current cache statistics. Pending
morphs are not counted. `currentBytes` is the size of vector buffers owned by
retained morphs; it excludes decoded fonts, sampled source shapes, Dart object
overhead, and memory owned by Flutter. Use `MorphCache.clear()` to empty the
cache, `MorphCache.disable()` to empty and disable it, and `MorphCache.reset()`
to restore the defaults. `configure` throws `ArgumentError` unless every
limit is positive.

The fluid engine's prepared icons share the same cache under a separate byte
budget, `maxFieldBytes` (32 MiB by default; pass it to `configure`).
`currentFields` and `currentFieldBytes` report them, and `clear`, `disable`
and `reset` apply to them too. A prepared icon costs about 128 KiB up to
roughly 34 logical pixels at 3× density, 512 KiB up to about 68, and 2 MiB
above that. Icons used by a running transition stay alive until it settles.

Prepare a known pair before the first interaction, for example from
`didChangeDependencies` or an event handler, with the same `engine` as the
widget:

```dart
await precacheMorph(
  context,
  from: Icons.menu,
  to: Icons.close,
  bidirectional: true,
);
```

The helper shares the widgets' bounded caches and inherits the asset bundle,
direction, and font axes from the context. Pass the same `textDirection`,
`fill`, `weight`, `grade`, `opticalSize`, and `fontWeight` overrides as the
widget when applicable. Reverse plans are separate; `bidirectional` prepares
both. It respects `MorphCache` limits, clearing and disabling; with caching
disabled no completed plan is retained. Eviction can make later preparation
necessary again. The returned future completes with an error if preparation
fails; catch it if unavailable
fonts are expected. Equal icons require no loading.

With a fluid engine each icon is prepared once for every pair it joins, along
with the shader, so `bidirectional` has no effect. Detail depends on the
displayed size, so also pass the widget's `size` and `applyTextScaling` when
they differ from the ambient `IconTheme`; any size of the same detail tier
hits the cache.

Both widgets accept `onFallback` for diagnostics in debug and release:

```dart
AnimatedMorphIcon(
  icon: currentIcon,
  onFallback: (details) {
    debugPrint('Morph to ${details.to} unavailable: ${details.error}');
  },
)
```

The callback receives `MorphFallbackDetails` with the source, target, original
error, and stack trace. It runs once per failed current preparation request,
replaces default debug error reporting, and ignores superseded requests or
completion after disposal. Native-icon fallback still works and an implicit
transition still calls `onEnd` when it settles. No callback means the existing
fallback behavior is unchanged.

See [the performance guide](https://github.com/KickNext/morphnext/blob/main/tool/PERFORMANCE.md) for geometry benchmarks and
a standalone Flutter frame-timing harness.

## Limitations

morphnext preserves filled contour topology and keeps holes open, but arbitrary
icon pairs can still produce an artistically surprising intermediate shape.
Neither engine knows what an icon means: `contour` may twist unrelated
contours, and `fluid` cannot rotate parts (an arrow changes its head rather
than turning around).
The renderer is monochrome and accepts bundled font-backed `IconData`; it does
not morph arbitrary Flutter `Path` objects or SVG artwork.

## Examples

`example/example.dart` is the compact pub.dev example. The app in
`example/lib/main.dart` powers the GitHub Pages showcase and interactive
playground.

## Built with morphnext

- [morphtext](https://pub.dev/packages/morphtext) morphs text letter by
  letter, outline into outline. A light word turns bold, a serif word turns
  sans, and one word becomes another or flows into an icon, using the
  [glyph outline API](#glyph-outlines).
  [Try it in the browser](https://morphtext.drei.gg).

Built something with morphnext? Open a pull request to add it here.

## License and attribution

morphnext is MIT licensed. Parts of its geometry behavior are adapted from
MIT-licensed Morphicons, and its font reader is derived from the MIT-licensed
`icon_font_generator`; exact revisions and notices are in
`THIRD_PARTY_NOTICES.md`.

This is an independent project. It is not affiliated with or endorsed by the
Flutter project or the Morphicons project.
