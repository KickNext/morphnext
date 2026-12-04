// Capture: many icon pairs morphing with the fluid engine's real shader.
// flutter test tool/zz_fluid_grid_capture_test.dart --dart-define=OUT=<dir> --dart-define=STYLE=soft
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:morphnext/morphnext.dart';
// ignore: implementation_imports
import 'package:morphnext/src/fluid/fluid_field.dart' show FluidFieldStore;
import 'package:morphnext_example/icon_catalog.dart';

const _out = String.fromEnvironment('OUT');
const _styleName = String.fromEnvironment('STYLE', defaultValue: 'soft');
const _boundary = ValueKey('capture');

const _curated = <(IconData, IconData)>[
  (Icons.lock_open, Icons.lock),
  (Icons.visibility, Icons.visibility_off),
  (Icons.menu, Icons.close),
  (Icons.play_arrow, Icons.pause),
  (Icons.search, Icons.close),
  (Icons.settings, Icons.tune),
  (Icons.wifi, Icons.wifi_off),
  (Icons.notifications, Icons.notifications_off),
  (Icons.info_outline, Icons.help_outline),
  (Icons.radio_button_unchecked, Icons.circle),
  (Icons.favorite_border, Icons.favorite),
  (Icons.star_border, Icons.star),
  (Icons.check, Icons.close),
  (Icons.add, Icons.remove),
  (Icons.arrow_back, Icons.arrow_forward),
  (Icons.mic, Icons.mic_off),
  (Icons.volume_up, Icons.volume_off),
  (Icons.light_mode, Icons.dark_mode),
  (Icons.bookmark_border, Icons.bookmark),
  (Icons.thumb_up_outlined, Icons.thumb_up),
  (Icons.home_outlined, Icons.home),
  (Icons.cloud, Icons.cloud_off),
  (Icons.check_box_outline_blank, Icons.check_box),
  (Icons.expand_more, Icons.expand_less),
  (Icons.person_outline, Icons.person),
  (Icons.delete_outline, Icons.delete),
  (Icons.shopping_cart_outlined, Icons.shopping_cart),
  (Icons.edit, Icons.check),
];

void main() {
  setUpAll(() async {
    final manifest = jsonDecode(
      await rootBundle.loadString('FontManifest.json', cache: false),
    ) as List<Object?>;
    for (final rawFamily in manifest) {
      final family = rawFamily! as Map<String, Object?>;
      final loader = FontLoader(family['family']! as String);
      for (final rawFace in family['fonts']! as List<Object?>) {
        loader.addFont(rootBundle.load((rawFace! as Map)['asset']! as String));
      }
      await loader.load();
    }
  });

  testWidgets('fluid grid', (tester) async {
    Directory(_out).createSync(recursive: true);
    final style = switch (_styleName) {
      'crisp' => FluidMorphEngine.crisp,
      'liquid' => FluidMorphEngine.liquid,
      _ => FluidMorphEngine.soft,
    };
    final random = math.Random(7);
    final pairs = <(IconData, IconData)>[..._curated];
    for (final family in [
      IconCatalogFamily.lucide,
      IconCatalogFamily.fontAwesome,
      IconCatalogFamily.tabler,
      IconCatalogFamily.remix,
      IconCatalogFamily.cupertino,
      IconCatalogFamily.material,
    ]) {
      final entries = heroIconCatalog.where((e) => e.family == family).toList();
      for (var i = 0; i < 8; i++) {
        pairs.add((
          entries[random.nextInt(entries.length)].icon,
          entries[random.nextInt(entries.length)].icon,
        ));
      }
    }
    for (var i = 0; i < 8; i++) {
      pairs.add((
        heroIconCatalog[random.nextInt(heroIconCatalog.length)].icon,
        heroIconCatalog[random.nextInt(heroIconCatalog.length)].icon,
      ));
    }

    const cols = 12, cell = 64.0, icon = 48.0;
    final rows = (pairs.length / cols).ceil();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = Size(cols * cell, rows * cell) * 2;
    var showTo = false;
    late StateSetter set;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return RepaintBoundary(
              key: _boundary,
              child: ColoredBox(
                color: const Color(0xff15191f),
                child: Wrap(
                  children: [
                    for (final (a, b) in pairs)
                      SizedBox.square(
                        dimension: cell,
                        child: Center(
                          child: AnimatedMorphIcon(
                            engine: style,
                            spring: _styleName == 'bouncy'
                                ? MorphSprings.bouncy
                                : MorphSprings.snappy,
                            icon: showTo ? b : a,
                            size: icon,
                            color: const Color(0xffe8eaed),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 4000; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 1));
        if (i > 20 && FluidFieldStore.instance.pending == 0) break;
      }
    }

    await settle();
    var frame = 0;
    Future<void> snap() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_boundary),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        File('$_out/g${(frame++).toString().padLeft(4, '0')}.png')
            .writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    for (var i = 0; i < 12; i++) {
      await snap();
    }
    for (final target in [true, false]) {
      set(() => showTo = target);
      // Let the target fields resolve without advancing the animation.
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
        if (i > 10 && FluidFieldStore.instance.pending == 0) break;
      }
      for (var ms = 0; ms < 720; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        await snap();
      }
      for (var i = 0; i < 12; i++) {
        await snap();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
