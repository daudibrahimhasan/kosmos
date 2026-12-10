import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mikro/core/controller.dart';
import 'package:mikro/core/models.dart';
import 'package:mikro/ui/app.dart';
import 'safety_test.dart' show FakeGallery, MemoryStore;

void main() {
  test('embeddings round-trip as compact float32 and legacy lists still load', () {
    final v = List.generate(512, (i) => (i - 256) / 300);
    final packed = packVector(v) as String;
    expect(packed.length, lessThan(3000));
    final back = unpackVector(packed);
    expect(back.length, 512);
    for (var i = 0; i < 512; i++) {
      expect(back[i], closeTo(v[i], 1e-6));
    }
    expect(unpackVector([0.5, 1]), [0.5, 1.0]);
    expect(unpackVector(''), isEmpty);
    final f = Features.fromJson(Features(embedding: v, hash: 'h').toJson());
    expect(f.embedding.length, 512);
  });

  testWidgets('selecting every photo in a duplicate group is refused', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = GalleryController(FakeGallery(), MemoryStore());
    await c.init();
    await c.connect();
    await c.scan();
    final group = c.groups(CleanKind.duplicates).first;
    expect(group.bestId, isNotNull);
    await tester.pumpWidget(
      MaterialApp(home: BatchScreen(c: c, kind: CleanKind.duplicates)),
    );
    await tester.pump();
    for (var i = 0; i < group.items.length; i++) {
      await tester.tap(find.byType(PhotoTile).at(i));
      await tester.pump();
    }
    await tester.tap(find.textContaining('Review deletion'));
    await tester.pump();
    expect(find.textContaining('Keep at least one photo'), findsOneWidget);
    expect(find.byType(CupertinoAlertDialog), findsNothing);
    expect(c.items.length, 3);
  });
}
