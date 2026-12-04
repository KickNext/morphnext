import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:morphnext/morphnext.dart';
import 'package:morphnext/src/fluid/fluid_field.dart';
import 'package:morphnext/src/fluid/fluid_morph.dart';
import 'package:morphnext/src/fluid/fluid_motion.dart';
import 'package:morphnext/src/font/font_selection.dart';
import 'package:morphnext/src/geometry/shape.dart';
import 'package:morphnext/src/morph_repository.dart';
import 'package:morphnext/src/rendering/morph_painter.dart';

import 'support/test_icons.dart';

void main() {
  setUp(() {
    MorphCache.reset();
    debugResetFluidProgram();
  });

  group('FluidMorphEngine', () {
    test('has value equality, presets and copyWith', () {
      expect(MorphEngine.fluid, FluidMorphEngine.crisp);
      expect(
        const FluidMorphEngine(inflate: 0.008, softness: 0.045, shrink: 0.05),
        FluidMorphEngine.soft,
      );
      expect(
        FluidMorphEngine.soft.copyWith(shrink: 0),
        const FluidMorphEngine(inflate: 0.008, softness: 0.045),
      );
      expect(MorphEngine.contour, const ContourMorphEngine());
      expect(MorphEngine.contour, isNot(MorphEngine.fluid));
      expect(FluidMorphEngine.liquid.toString(), contains('inflate: 0.012'));
    });
  });

  testWidgets('a field is negative in ink and matches the glyph bounds', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    FluidFieldHandle? handle;
    final future = FluidFieldStore.instance
        .acquire(
          bundle,
          testSquareWithHoleIcon,
          TextDirection.ltr,
          defaultMorphFontSelection,
          128,
        )
        .then((value) => handle = value);
    await _pumpUntil(tester, () => handle != null);
    await future;
    final field = handle!.field;

    final shape = (await tester.runAsync(
      () => MorphRepository.forBundle(
        bundle,
      ).shapeFor(testSquareWithHoleIcon, TextDirection.ltr),
    ))!;
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final contour in shape.contours) {
      for (var i = 0; i < contour.points.length; i += 2) {
        final x = contour.points[i], y = contour.points[i + 1];
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
    final texel = (1 + 2 * fluidPadding) / field.size;
    expect(field.bounds.left, closeTo(minX, 2 * texel));
    expect(field.bounds.top, closeTo(minY, 2 * texel));
    expect(field.bounds.right, closeTo(maxX, 2 * texel));
    expect(field.bounds.bottom, closeTo(maxY, 2 * texel));

    double at(double x, double y) {
      final gx = ((x + fluidPadding) / texel).floor();
      final gy = ((y + fluidPadding) / texel).floor();
      return field.data[gy * field.size + gx];
    }

    expect(at(-0.1, -0.1), greaterThan(0));
    expect(field.data.reduce((a, b) => a < b ? a : b), lessThan(0));
    // The square's hole is outside the ink, inside its bounds.
    final b = field.bounds;
    var hole = 0;
    for (var y = b.top + texel; y < b.bottom - texel; y += texel) {
      for (var x = b.left + texel; x < b.right - texel; x += texel) {
        if (at(x, y) > 0) hole++;
      }
    }
    expect(hole, greaterThan(0));
    handle!.release();
  });

  group('fluidMotion', () {
    Future<FluidField> field(WidgetTester tester, IconData icon) async {
      FluidFieldHandle? handle;
      final future = FluidFieldStore.instance
          .acquire(
            fixtureBundle(),
            icon,
            TextDirection.ltr,
            defaultMorphFontSelection,
            128,
          )
          .then((value) => handle = value);
      await _pumpUntil(tester, () => handle != null);
      await future;
      addTearDown(handle!.release);
      return handle!.field;
    }

    double degrees(FluidMotion motion) => motion.angle * 180 / math.pi;

    testWidgets('turns glyphs that are rotations of each other', (
      tester,
    ) async {
      final square = await field(tester, testSquareWithHoleIcon);
      final diamond = await field(tester, testDiamondWithHoleIcon);
      final chevron = await field(tester, testChevronIcon);
      final turned = await field(tester, testRotatedChevronIcon);

      final quarter = fluidMotion(chevron, FluidRigid.identity, turned);
      expect(quarter, isNotNull);
      expect(degrees(quarter!).abs(), closeTo(90, 1));
      // Turning back is the same quarter turn the other way.
      final back = fluidMotion(turned, FluidRigid.identity, chevron);
      expect(degrees(back!), closeTo(-degrees(quarter), 1));
      // The fixture diamond is a smaller turned square: turning alone does
      // not explain it, so it flows. So do unrelated glyphs.
      expect(fluidMotion(square, FluidRigid.identity, diamond), isNull);
      expect(fluidMotion(chevron, FluidRigid.identity, square), isNull);
    });

    testWidgets('a glyph already turned into place does not move again', (
      tester,
    ) async {
      final chevron = await field(tester, testChevronIcon);
      final turned = await field(tester, testRotatedChevronIcon);
      final quarter = fluidMotion(chevron, FluidRigid.identity, turned)!;
      // Drawn through the whole motion, the chevron already is the target.
      expect(fluidMotion(chevron, quarter.at(1).inverse, turned), isNull);
      // A third of the way, it finishes the remaining turn.
      final rest = fluidMotion(chevron, quarter.at(1 / 3).inverse, turned);
      expect(rest, isNotNull);
      expect(degrees(rest!), closeTo(degrees(quarter) * 2 / 3, 1));
    });
  });

  testWidgets('an interrupted turn continues from the pose on screen', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    await tester.pumpWidget(
      _host(
        bundle,
        const AnimatedMorphIcon(
          icon: testChevronIcon,
          engine: MorphEngine.fluid,
          size: 48,
        ),
      ),
    );
    await tester.pumpWidget(
      _host(
        bundle,
        const AnimatedMorphIcon(
          icon: testRotatedChevronIcon,
          engine: MorphEngine.fluid,
          size: 48,
        ),
      ),
    );
    await _pumpUntil(tester, () => _fluidPainter(tester) != null);
    await tester.pump(const Duration(milliseconds: 40));
    final turning = _fluidPainter(tester)!;
    final before = turning.poses(turning.animation.value);
    // The chevron is visibly part way through its quarter turn.
    expect(before.first.angle.abs(), greaterThan(0.05));
    expect(before.first.angle.abs(), lessThan(math.pi / 2 - 0.05));

    await tester.pumpWidget(
      _host(
        bundle,
        const AnimatedMorphIcon(
          icon: testChevronIcon,
          engine: MorphEngine.fluid,
          size: 48,
        ),
      ),
    );
    await _pumpUntil(tester, () {
      final painter = _fluidPainter(tester);
      return painter != null && painter.fields.length == 3;
    });
    final back = _fluidPainter(tester)!;
    final start = back.poses(0);
    // The new transition starts exactly where the old one was.
    for (var f = 0; f < 2; f++) {
      expect(start[f].angle, closeTo(before[f].angle, 1e-9));
      expect(start[f].dx, closeTo(before[f].dx, 1e-9));
      expect(start[f].dy, closeTo(before[f].dy, 1e-9));
    }
    // ...and turns the chevron back to rest.
    final rest = back.poses(1).last;
    expect(rest.angle, closeTo(0, 1e-9));
    expect(rest.dx, closeTo(0, 1e-9));
    expect(rest.dy, closeTo(0, 1e-9));
    expect(
      back.poses(0.5).first.angle,
      isNot(closeTo(start.first.angle, 1e-3)),
    );

    await tester.pumpAndSettle();
    expect(_fluidPainter(tester), isNull);
  });

  testWidgets('fluid transition starts native and settles on its outline', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    var ends = 0;
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(
        icon: icon,
        size: 48,
        engine: FluidMorphEngine.soft,
        onEnd: () => ends++,
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    expect(find.byIcon(testQuadraticIcon), findsOneWidget);
    expect(_fluidPaint, findsNothing);
    expect(bundle.loadCount('FontManifest.json'), 0);

    await tester.pumpWidget(host(testCompositeIcon));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    expect(find.byType(Icon), findsNothing);

    await tester.pumpAndSettle();
    expect(_fluidPaint, findsNothing);
    expect(_settledOutline, findsOneWidget);
    expect(find.byType(Icon), findsNothing);
    expect(ends, 1);
  });

  testWidgets('repeated interruptions continue and settle on the last icon', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    var ends = 0;
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(
        icon: icon,
        engine: MorphEngine.fluid,
        onEnd: () => ends++,
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(host(testSquareWithHoleIcon));
    await _pumpUntil(tester, () => _painter(tester).fields.length == 3);
    // A further target before the previous one settles bakes the visible mix
    // instead of jumping back to an endpoint.
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pumpWidget(host(testDiamondWithHoleIcon));
    await _pumpUntil(
      tester,
      () =>
          _fluidPaint.evaluate().isNotEmpty &&
          _painter(tester).fields.length == 2 &&
          _painter(tester).animation.value < 0.5,
    );
    await tester.pumpAndSettle();

    expect(_settledOutline, findsOneWidget);
    expect(ends, 1);
  });

  testWidgets('changing engine and icon together animates with the new one', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    var ends = 0;
    Widget host(IconData icon, MorphEngine engine) => _host(
      bundle,
      AnimatedMorphIcon(icon: icon, engine: engine, onEnd: () => ends++),
    );

    await tester.pumpWidget(host(testQuadraticIcon, MorphEngine.contour));
    await tester.pumpWidget(host(testCompositeIcon, MorphEngine.fluid));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(_settledOutline, findsOneWidget);
    expect(ends, 1);

    await tester.pumpWidget(host(testQuadraticIcon, MorphEngine.contour));
    await _pumpUntil(
      tester,
      () => find
          .byWidgetPredicate(
            (widget) => widget is CustomPaint && widget.painter is MorphPainter,
          )
          .evaluate()
          .isNotEmpty,
    );
    await tester.pumpAndSettle();
    // The contour engine settles on its final vector frame.
    expect(_fluidPaint, findsNothing);
    expect(ends, 2);
  });

  testWidgets('changing only the engine kind settles on the icon', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    Widget host(MorphEngine? engine) => _host(
      bundle,
      AnimatedMorphIcon(icon: testQuadraticIcon, engine: engine),
    );

    await tester.pumpWidget(host(null));
    await tester.pumpWidget(host(FluidMorphEngine.liquid));
    await tester.pump();

    expect(find.byIcon(testQuadraticIcon), findsOneWidget);
    expect(find.byType(CustomPaint), findsNothing);
  });

  testWidgets('new fluid options apply to a running transition', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    var ends = 0;
    Widget host(IconData icon, FluidMorphEngine engine) => _host(
      bundle,
      AnimatedMorphIcon(icon: icon, engine: engine, onEnd: () => ends++),
    );

    await tester.pumpWidget(host(testQuadraticIcon, FluidMorphEngine.crisp));
    await tester.pumpWidget(host(testCompositeIcon, FluidMorphEngine.crisp));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pumpWidget(host(testCompositeIcon, FluidMorphEngine.soft));

    expect(_painter(tester).engine, FluidMorphEngine.soft);
    await tester.pumpAndSettle();
    expect(ends, 1);
  });

  testWidgets('a size change mid-transition restarts and still ends', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    var ends = 0;
    Widget host(IconData icon, double size) => _host(
      bundle,
      AnimatedMorphIcon(
        icon: icon,
        size: size,
        engine: MorphEngine.fluid,
        onEnd: () => ends++,
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon, 24));
    await tester.pumpWidget(host(testCompositeIcon, 24));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 40));
    // 24 → 160 crosses a field resolution tier.
    await tester.pumpWidget(host(testCompositeIcon, 160));
    await _pumpUntil(
      tester,
      () =>
          _fluidPaint.evaluate().isNotEmpty &&
          _painter(tester).fields.first.field.size > 128,
    );
    await tester.pumpAndSettle();

    expect(_settledOutline, findsOneWidget);
    expect(ends, 1);
  });

  testWidgets('reduced motion swaps fluid icons without frames between', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    Widget host(IconData icon) => MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: _host(
        bundle,
        AnimatedMorphIcon(icon: icon, engine: MorphEngine.fluid),
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    await tester.pump();

    expect(_fluidPaint, findsNothing);
    expect(find.byIcon(testCompositeIcon), findsOneWidget);
  });

  testWidgets('an unavailable shader reports a fallback and swaps midway', (
    tester,
  ) async {
    debugFailFluidProgram(UnsupportedError('no fragment shaders'));
    addTearDown(debugResetFluidProgram);
    final bundle = fixtureBundle();
    final fallbacks = <MorphFallbackDetails>[];
    var ends = 0;
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(
        icon: icon,
        engine: MorphEngine.fluid,
        onFallback: fallbacks.add,
        onEnd: () => ends++,
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    await _pumpUntil(tester, () => fallbacks.isNotEmpty);
    expect(fallbacks.single.error, isA<UnsupportedError>());

    await tester.pumpAndSettle();
    expect(_fluidPaint, findsNothing);
    expect(find.byIcon(testCompositeIcon), findsOneWidget);
    expect(ends, 1);
  });

  testWidgets('shadows are drawn in the transition too', (tester) async {
    final bundle = fixtureBundle();
    const shadows = <Shadow>[
      Shadow(color: Color(0x80000000), offset: Offset(1, 2), blurRadius: 3),
    ];
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(
        icon: icon,
        engine: MorphEngine.fluid,
        shadows: shadows,
        blendMode: BlendMode.multiply,
      ),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 40));

    final painter = _painter(tester);
    expect(painter.shadows, shadows);
    expect(painter.shaders, hasLength(2));
    expect(painter.blendMode, BlendMode.multiply);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
  });

  testWidgets('controlled fluid morph draws outlines at its endpoints', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    final progress = ValueNotifier<double>(0.5);
    await tester.pumpWidget(
      _host(
        bundle,
        MorphIcon(
          from: testQuadraticIcon,
          to: testCompositeIcon,
          progress: _ValueAnimation(progress),
          engine: FluidMorphEngine.soft,
        ),
      ),
    );
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);

    progress.value = 1;
    await tester.pump();
    expect(_fluidPaint, findsNothing);
    expect(_settledOutline, findsOneWidget);
    final end = tester.widget<CustomPaint>(_settledOutline).painter!;

    progress.value = 0;
    await tester.pump();
    expect(_settledOutline, findsOneWidget);
    expect(
      tester.widget<CustomPaint>(_settledOutline).painter,
      isNot(same(end)),
    );
  });

  testWidgets('the settled outline continues the last shaded frame', (
    tester,
  ) async {
    await loadTestIconFonts();
    final bundle = fixtureBundle();
    const key = ValueKey<String>('handoff');
    final progress = ValueNotifier<double>(0.9999);
    await tester.pumpWidget(
      _host(
        bundle,
        RepaintBoundary(
          key: key,
          child: SizedBox.square(
            dimension: 64,
            child: MorphIcon(
              from: testQuadraticIcon,
              to: testSquareWithHoleIcon,
              progress: _ValueAnimation(progress),
              size: 64,
              engine: MorphEngine.fluid,
            ),
          ),
        ),
      ),
    );
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    final shaded = await _alpha(tester, key);
    progress.value = 1;
    await tester.pump();
    expect(_settledOutline, findsOneWidget);
    final settled = await _alpha(tester, key);

    var inkShaded = 0.0, inkSettled = 0.0, difference = 0.0;
    for (var i = 0; i < shaded.length; i++) {
      inkShaded += shaded[i];
      inkSettled += settled[i];
      difference += (shaded[i] - settled[i]).abs();
    }
    expect(inkSettled / inkShaded, closeTo(1, 0.02));
    expect(difference / inkShaded, lessThan(0.06));
  });

  testWidgets('fluid fields follow MorphCache limits', (tester) async {
    final bundle = fixtureBundle();
    late BuildContext context;
    await tester.pumpWidget(
      _host(
        bundle,
        Builder(
          builder: (inner) {
            context = inner;
            return const SizedBox();
          },
        ),
      ),
    );

    Future<void> precache() async {
      var done = false;
      final future = precacheMorph(
        context,
        from: testQuadraticIcon,
        to: testCompositeIcon,
        engine: MorphEngine.fluid,
        size: 48,
      ).then((_) => done = true);
      await _pumpUntil(tester, () => done);
      await future;
    }

    await precache();
    expect(MorphCache.currentFields, 2);
    expect(MorphCache.currentFieldBytes, greaterThan(0));
    expect(
      MorphCache.currentFieldBytes,
      lessThanOrEqualTo(MorphCache.maxFieldBytes),
    );

    MorphCache.clear();
    expect(MorphCache.currentFields, 0);

    MorphCache.disable();
    await precache();
    expect(MorphCache.currentFields, 0);
    expect(MorphCache.maxFieldBytes, 0);
  });

  testWidgets('buildFluidField preserves holes under evenOdd fill rule', (
    tester,
  ) async {
    // Outer and inner squares wind in the same direction; only even-odd keeps
    // the centre hollow.
    Float64List square(double a, double b) =>
        Float64List.fromList(<double>[a, a, b, a, b, b, a, b]);
    final shape = MorphShape(<SampledContour>[
      SampledContour(
        square(0.1, 0.9),
        signedArea: 0.64,
        depth: 0,
        parent: null,
        isHole: false,
      ),
      SampledContour(
        square(0.35, 0.65),
        signedArea: 0.09,
        depth: 1,
        parent: 0,
        isHole: true,
      ),
    ], fillRule: MorphFillRule.evenOdd);
    final field = (await tester.runAsync(() => buildFluidField(shape, 128)))!;
    final handle = field.retain();
    addTearDown(handle.release);
    // Centre (0.5, 0.5) must be outside ink (> 0), while ring (0.2, 0.5) is ink (< 0).
    expect(sampleFluid(field.data, field.size, 0.5, 0.5), greaterThan(0));
    expect(sampleFluid(field.data, field.size, 0.2, 0.5), lessThan(0));
  });

  testWidgets('rapid back-and-forth two-icon toggle creates zero snapshots', (
    tester,
  ) async {
    FluidStats.reset();
    final bundle = fixtureBundle();
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(icon: icon, engine: MorphEngine.fluid, size: 48),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      await tester.pumpWidget(
        host(i.isEven ? testQuadraticIcon : testCompositeIcon),
      );
      await tester.pump(const Duration(milliseconds: 5));
    }
    await tester.pumpAndSettle();

    expect(FluidStats.snapshots, 0);
    expect(_settledOutline, findsOneWidget);
  });

  testWidgets('fluidMotion caches identity-pose lookups for the same fields', (
    tester,
  ) async {
    Future<FluidField> loadField(IconData icon) async {
      FluidFieldHandle? handle;
      final future = FluidFieldStore.instance
          .acquire(
            fixtureBundle(),
            icon,
            TextDirection.ltr,
            defaultMorphFontSelection,
            128,
          )
          .then((value) => handle = value);
      await _pumpUntil(tester, () => handle != null);
      await future;
      addTearDown(handle!.release);
      return handle!.field;
    }

    final chevron = await loadField(testChevronIcon);
    final turned = await loadField(testRotatedChevronIcon);
    final first = fluidMotion(chevron, FluidRigid.identity, turned);
    final second = fluidMotion(chevron, FluidRigid.identity, turned);
    expect(first, isNotNull);
    expect(identical(first, second), isTrue);
  });

  testWidgets('cold fluid transition starts both endpoint builds immediately', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    Widget host(IconData icon) => _host(
      bundle,
      AnimatedMorphIcon(icon: icon, engine: MorphEngine.fluid, size: 48),
    );

    await tester.pumpWidget(host(testQuadraticIcon));
    await tester.pumpWidget(host(testCompositeIcon));
    // Both endpoints are queued/running concurrently on frame 0 without
    // waiting for sequential post-frame rounds.
    expect(FluidFieldStore.instance.pending, greaterThanOrEqualTo(2));
    await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(_settledOutline, findsOneWidget);
  });

  testWidgets(
    'controlled fluid morph repaints when animation instance is replaced',
    (tester) async {
      final bundle = fixtureBundle();
      const key = ValueKey<String>('replaced-animation');
      Widget buildAt(double t) => _host(
        bundle,
        RepaintBoundary(
          key: key,
          child: SizedBox.square(
            dimension: 64,
            child: MorphIcon(
              from: testQuadraticIcon,
              to: testSquareWithHoleIcon,
              progress: AlwaysStoppedAnimation<double>(t),
              size: 64,
              engine: MorphEngine.fluid,
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildAt(0.2));
      await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
      final early = await _alpha(tester, key);

      await tester.pumpWidget(buildAt(0.8));
      await tester.pump();
      final late = await _alpha(tester, key);

      var diff = 0;
      for (var i = 0; i < early.length; i++) {
        diff += (early[i] - late[i]).abs();
      }
      expect(diff, greaterThan(0));
    },
  );

  testWidgets('precacheMorph releases succeeded fluid fields when one fails', (
    tester,
  ) async {
    final bundle = fixtureBundle();
    late BuildContext context;
    await tester.pumpWidget(
      _host(
        bundle,
        Builder(
          builder: (inner) {
            context = inner;
            return const SizedBox();
          },
        ),
      ),
    );

    const missingIcon = IconData(0xe000, fontFamily: 'MissingFont');
    final resolution = fluidResolution(
      48,
      MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
    );
    FluidFieldHandle? probe;
    final acquireFuture = FluidFieldStore.instance
        .acquire(
          bundle,
          testQuadraticIcon,
          TextDirection.ltr,
          defaultMorphFontSelection,
          resolution,
        )
        .then((handle) => probe = handle);
    await _pumpUntil(tester, () => probe != null);
    await acquireFuture;
    final image = probe!.image;

    Object? caught;
    var done = false;
    final future =
        precacheMorph(
          context,
          from: testQuadraticIcon,
          to: missingIcon,
          engine: MorphEngine.fluid,
          size: 48,
        ).then<void>(
          (_) {
            done = true;
          },
          onError: (Object error) {
            caught = error;
            done = true;
          },
        );
    await _pumpUntil(tester, () => done);
    await future;
    expect(caught, isNotNull);

    MorphCache.clear();
    probe!.release();
    expect(MorphCache.currentFields, 0);
    expect(image.debugDisposed, isTrue);
  });

  testWidgets(
    'buildFluidField expands pad for overflowing glyphs without clipping',
    (tester) async {
      Float64List rect(double l, double t, double r, double b) =>
          Float64List.fromList(<double>[l, t, r, t, r, b, l, b]);
      final wide = MorphShape(<SampledContour>[
        SampledContour(
          rect(0.0, 0.25, 1.45, 0.75),
          signedArea: 0.725,
          depth: 0,
          parent: null,
          isHole: false,
        ),
      ]);
      final field = (await tester.runAsync(() => buildFluidField(wide, 128)))!;
      final handle = field.retain();
      addTearDown(handle.release);

      expect(field.pad, greaterThan(fluidPadding));
      expect(field.pad, closeTo(fluidPadding + 0.45, 1e-9));
      expect(
        sampleFluid(field.data, field.size, 1.35, 0.5, pad: field.pad),
        lessThan(0),
      );
      final texel = (1 + 2 * field.pad) / field.size;
      expect(field.bounds.right, closeTo(1.45, 2 * texel));

      final unit = MorphShape(<SampledContour>[
        SampledContour(
          rect(0.2, 0.2, 0.8, 0.8),
          signedArea: 0.36,
          depth: 0,
          parent: null,
          isHole: false,
        ),
      ]);
      final unitField = (await tester.runAsync(
        () => buildFluidField(unit, 128),
      ))!;
      final unitHandle = unitField.retain();
      addTearDown(unitHandle.release);

      final blended = (await tester.runAsync(
        () => blendFluidFields(
          <FluidField>[field, unitField],
          <double>[0.9, 0.1],
        ),
      ))!;
      addTearDown(blended.release);
      expect(blended.field.pad, field.pad);
      expect(
        sampleFluid(
          blended.field.data,
          blended.field.size,
          1.35,
          0.5,
          pad: blended.field.pad,
        ),
        lessThan(0),
      );

      final extreme = MorphShape(<SampledContour>[
        SampledContour(
          rect(0.0, 0.0, 3.5, 1.0),
          signedArea: 3.5,
          depth: 0,
          parent: null,
          isHole: false,
        ),
      ]);
      await expectLater(
        buildFluidField(extreme, 64),
        throwsA(isA<FormatException>()),
      );
    },
  );

  testWidgets(
    'interrupting before halfway releases temporary visible-field handle',
    (tester) async {
      final bundle = fixtureBundle();
      final resolution = fluidResolution(48, 1);
      FluidFieldHandle? probe;
      final acquireFuture = FluidFieldStore.instance
          .acquire(
            bundle,
            testQuadraticIcon,
            TextDirection.ltr,
            defaultMorphFontSelection,
            resolution,
          )
          .then((handle) => probe = handle);
      await _pumpUntil(tester, () => probe != null);
      await acquireFuture;
      final image = probe!.image;

      Widget host(IconData icon) => _host(
        bundle,
        AnimatedMorphIcon(icon: icon, engine: MorphEngine.fluid, size: 48),
      );

      await tester.pumpWidget(host(testQuadraticIcon));
      await tester.pumpWidget(host(testCompositeIcon));
      await _pumpUntil(tester, () => _fluidPaint.evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpWidget(host(testSquareWithHoleIcon));
      await _pumpUntil(tester, () => _painter(tester).fields.length == 3);
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
      MorphCache.clear();
      probe!.release();
      expect(MorphCache.currentFields, 0);
      expect(image.debugDisposed, isTrue);
    },
  );

  testWidgets(
    'blendFluidFields clamps source distances to fluidRange like the shader',
    (tester) async {
      Float64List rect(double l, double t, double r, double b) =>
          Float64List.fromList(<double>[l, t, r, t, r, b, l, b]);
      MorphShape box(double l, double t, double r, double b) =>
          MorphShape(<SampledContour>[
            SampledContour(
              rect(l, t, r, b),
              signedArea: (r - l) * (b - t),
              depth: 0,
              parent: null,
              isHole: false,
            ),
          ]);

      final centerField = (await tester.runAsync(
        () => buildFluidField(box(0.4, 0.4, 0.6, 0.6), 128),
      ))!;
      final farField = (await tester.runAsync(
        () => buildFluidField(box(0.85, 0.85, 0.95, 0.95), 128),
      ))!;
      final centerHandle = centerField.retain();
      final farHandle = farField.retain();
      addTearDown(centerHandle.release);
      addTearDown(farHandle.release);

      // Raw distance of farField at (0.5, 0.5) is ~0.49 (> fluidRange = 0.25).
      expect(sampleFluid(centerField.data, 128, 0.5, 0.5), closeTo(-0.1, 0.02));
      expect(sampleFluid(farField.data, 128, 0.5, 0.5), greaterThan(0.4));

      final unposed = (await tester.runAsync(
        () => blendFluidFields(
          <FluidField>[centerField, farField, farField],
          <double>[0.8, 0.1, 0.1],
        ),
      ))!;
      addTearDown(unposed.release);
      expect(sampleFluid(unposed.field.data, 128, 0.5, 0.5), lessThan(0));
      expect(
        sampleFluid(unposed.field.data, 128, 0.5, 0.5),
        closeTo(-0.03, 0.02),
      );

      final posed = (await tester.runAsync(
        () => blendFluidFields(
          <FluidField>[centerField, farField, farField],
          <double>[0.8, 0.1, 0.1],
          <FluidRigid>[
            FluidRigid(0, 1e-6, 0),
            FluidRigid.identity,
            FluidRigid.identity,
          ],
        ),
      ))!;
      addTearDown(posed.release);
      expect(sampleFluid(posed.field.data, 128, 0.5, 0.5), lessThan(0));
      expect(
        sampleFluid(posed.field.data, 128, 0.5, 0.5),
        closeTo(-0.03, 0.02),
      );
    },
  );

  testWidgets(
    'FluidPainter shrink scales off-center ink bounds without clipping',
    (tester) async {
      Float64List rect(double l, double t, double r, double b) =>
          Float64List.fromList(<double>[l, t, r, t, r, b, l, b]);
      final bar = MorphShape(<SampledContour>[
        SampledContour(
          rect(0.2, 0.8, 0.8, 0.9),
          signedArea: 0.06,
          depth: 0,
          parent: null,
          isHole: false,
        ),
      ]);
      final field = (await tester.runAsync(() => buildFluidField(bar, 128)))!;
      final handle = field.retain();
      addTearDown(handle.release);
      final program = (await tester.runAsync(fluidProgram))!;
      final shader = program.fragmentShader();
      addTearDown(shader.dispose);

      const key = ValueKey<String>('shrink-bounds');
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox.square(
              dimension: 128,
              child: CustomPaint(
                painter: FluidPainter(
                  shaders: <ui.FragmentShader>[shader],
                  fields: <FluidFieldHandle>[handle],
                  weights: (_) => const <double>[1],
                  poses: (_) => <FluidRigid>[FluidRigid.identity],
                  bell: (_) => 1,
                  animation: const AlwaysStoppedAnimation<double>(0.5),
                  engine: const FluidMorphEngine(shrink: 0.3),
                  color: const Color(0xff000000),
                  shadows: const <Shadow>[],
                  blendMode: null,
                  devicePixelRatio: 1,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final alpha = await _alpha(tester, key);
      // With shrink=0.3 at bell=1 (scale=0.7), y=0.80..0.90 maps to
      // y=0.71..0.78, so row y=(0.72*128)=92 at x=64 must have ink.
      final y = (0.72 * 128).round();
      expect(alpha[y * 128 + 64], greaterThan(0));
    },
  );

  testWidgets(
    'MorphCache.clear prevents already-queued precache work from repopulating cache',
    (tester) async {
      final bundle = fixtureBundle();
      FluidFieldHandle? handle;
      final future = FluidFieldStore.instance
          .acquire(
            bundle,
            testQuadraticIcon,
            TextDirection.ltr,
            defaultMorphFontSelection,
            128,
            urgent: false,
          )
          .then((value) => handle = value);
      // Clear before the queued background build starts on the post-frame turn.
      MorphCache.clear();
      await _pumpUntil(tester, () => handle != null);
      await future;
      handle!.release();

      expect(MorphCache.currentFields, 0);
      expect(MorphCache.currentFieldBytes, 0);
    },
  );
}

final Finder _fluidPaint = find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is FluidPainter,
);

/// A settled fluid icon: drawn from the target's vector outline.
final Finder _settledOutline = find.byWidgetPredicate(
  (widget) => widget is CustomPaint && widget.painter is FluidGlyphPainter,
);

FluidPainter _painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(_fluidPaint).painter! as FluidPainter;

Future<Uint8List> _alpha(WidgetTester tester, Key key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    final rgba = data!.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return Uint8List.fromList(<int>[
      for (var i = 3; i < rgba.length; i += 4) rgba[i],
    ]);
  }))!;
}

FluidPainter? _fluidPainter(WidgetTester tester) {
  for (final paint in tester.widgetList<CustomPaint>(
    find.byType(CustomPaint),
  )) {
    final painter = paint.painter;
    if (painter is FluidPainter) return painter;
  }
  return null;
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 400; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.pump();
  }
  fail('Condition was not met');
}

Widget _host(AssetBundle bundle, Widget child) => DefaultAssetBundle(
  bundle: bundle,
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: IconTheme(
      data: const IconThemeData(size: 24, color: Color(0xff123456)),
      child: Center(child: child),
    ),
  ),
);

final class _ValueAnimation extends Animation<double>
    with AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  _ValueAnimation(this._value) {
    _value.addListener(notifyListeners);
  }

  final ValueNotifier<double> _value;

  @override
  double get value => _value.value;

  @override
  AnimationStatus get status => AnimationStatus.forward;

  @override
  void didRegisterListener() {}

  @override
  void didUnregisterListener() {}
}
