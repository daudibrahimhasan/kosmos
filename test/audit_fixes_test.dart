import 'package:flutter_test/flutter_test.dart';
import 'package:mikro/core/controller.dart';
import 'package:mikro/core/models.dart';
import 'package:mikro/ml/engine.dart';
import 'safety_test.dart' show FakeGallery, MemoryStore;

class ManyGallery extends FakeGallery {
  final bool fail;
  double shift = 0;
  ManyGallery({this.fail = false});
  @override
  Future<List<MediaItem>> load() async => [
    for (var i = 0; i < 25; i++)
      MediaItem(id: 'p$i', created: now, modified: now, bytes: 10),
  ];
  @override
  Future<Features> analyze(MediaItem a, {Features? cached}) async {
    analyses++;
    if (fail) throw StateError('model failed');
    return Features(
      hash: a.id,
      bytes: 10,
      faceVersion: peopleEnabled ? AiEngine.faceVersion : null,
      faces: peopleEnabled && a.id == 'p0'
          ? [
              FaceSample(
                [.2 + shift, .2, .3, .3],
                List.generate(128, (i) => i == 0 ? 1.0 : 0.0),
                .9,
              ),
            ]
          : const [],
    );
  }
}

void main() {
  test('deleting photos keeps what the model learned from them', () async {
    final c = GalleryController(FakeGallery(), MemoryStore());
    await c.init();
    await c.connect();
    await c.scan();
    await c.decide(c.items.firstWhere((a) => a.id == 'a'), Decision.delete);
    await c.decide(c.items.firstWhere((a) => a.id == 'b'), Decision.keep);
    expect(c.model.labels, 2);
    await c.deleteReviewed({'a'});
    expect(c.items.any((a) => a.id == 'a'), false);
    expect(c.model.labels, 2);
    // Survives a restart.
    final again = GalleryController(FakeGallery(), c.store);
    await again.init();
    await again.connect();
    expect(again.model.labels, 2);
  });

  test('an interrupted delete is not left looking pending', () async {
    final store = MemoryStore()
      ..value = {
        'audit': [
          {'status': 'requested', 'requested': 3},
        ],
      };
    final c = GalleryController(FakeGallery(), store);
    await c.init();
    expect(c.audit.single['status'], 'interrupted');
  });

  test('scan stops after 10 failures in a row', () async {
    final gallery = ManyGallery(fail: true);
    final c = GalleryController(gallery, MemoryStore());
    await c.init();
    await c.connect();
    await c.scan();
    expect(gallery.analyses, 10);
    expect(c.error, contains('stopped'));
    expect(c.scanning, false);
  });

  test('a failed delete is recorded as failed', () async {
    final c = GalleryController(_ThrowingDelete(), MemoryStore());
    await c.init();
    await c.connect();
    await expectLater(c.deleteReviewed({'a'}), throwsStateError);
    expect(c.audit.last['status'], 'failed');
    expect(c.items.length, 3);
  });

  test('person names survive a rescan that shifts the face box', () async {
    final gallery = ManyGallery();
    final store = MemoryStore()..value = {'peopleEnabled': true};
    final c = GalleryController(gallery, store);
    await c.init();
    await c.connect();
    expect(c.peopleGroups.length, 1);
    await c.renamePerson(c.peopleGroups.keys.first, 'Ann');
    gallery.shift = .01;
    for (final id in c.features.keys.toList()) {
      c.features[id] = c.features[id]!.withAi(faceVersion: 'old');
    }
    await c.scan();
    expect(c.personNames.values, contains('Ann'));
    expect(c.peopleGroups.length, 1);
  });
}

class _ThrowingDelete extends FakeGallery {
  @override
  Future<DeleteResult> delete(Set<String> ids) async =>
      throw StateError('no trash');
}
