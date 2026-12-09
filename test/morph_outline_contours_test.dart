import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:morphnext/morphnext.dart';
import 'support/test_font_builder.dart';

void main() {
  final font = MorphFont.parse(TestFontBuilder.trueType());
  test('exact outline can be traced without a morph plan', () {
    final glyph = font.glyph(TestFontBuilder.squareWithHoleCodePoint)!;
    final path = glyph.toPath();
    final metrics = path.computeMetrics().toList();
    expect(metrics, hasLength(2));
    expect(metrics.every((m) => m.isClosed && m.length > 0), isTrue);
    expect(path.fillType, PathFillType.nonZero);
    final bounds = path.getBounds();
    expect(path.contains(bounds.center), isFalse);
    expect(
      path.contains(Offset(bounds.left + bounds.width * .1, bounds.center.dy)),
      isTrue,
    );
    expect(
      metrics.first
          .extractPath(0, metrics.first.length / 2)
          .computeMetrics()
          .first
          .length,
      closeTo(metrics.first.length / 2, .01),
    );
    path.reset();
    expect(glyph.toPath().computeMetrics(), hasLength(2));
  });

  test('typed contour snapshots cannot be mutated and follow placement', () {
    final glyph = font.glyph(TestFontBuilder.quadraticCodePoint)!;
    final contour = glyph.contours.first;
    expect(glyph.contours.clear, throwsUnsupportedError);
    expect(contour.segments.clear, throwsUnsupportedError);
    const offset = Offset(10, 20);
    final moved = glyph.placed(offset, scale: 3).contours.first;
    expect(moved.start, contour.start * 3 + offset);
    expect(
      moved.segments.first.control1,
      contour.segments.first.control1 * 3 + offset,
    );
    expect(moved.segments.last.end, moved.start);
    final combined = MorphOutline.combine([glyph, glyph.placed(offset)])!;
    expect(
      combined.toPath().computeMetrics(),
      hasLength(glyph.contourCount * 2),
    );
  });

  test('CFF outline also exposes closed exact curves', () {
    final cff = MorphFont.parse(TestFontBuilder.cff1());
    final glyph = cff.glyph(TestFontBuilder.cffCodePoint)!;
    expect(glyph.contours, isNotEmpty);
    expect(
      glyph.toPath().computeMetrics().every((m) => m.isClosed && m.length > 0),
      isTrue,
    );
  });
}
