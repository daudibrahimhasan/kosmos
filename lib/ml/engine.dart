import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../core/models.dart';
import '../core/vectors.dart';
import 'vision.dart';

// Runs in a worker isolate: decode once, produce every tensor this photo needs.
Map<String, Object?> prepareInputs(Map<String, Object?> job) {
  final image = decodePhoto(job['bytes'] as Uint8List);
  return {
    'clip': job['clip'] == true ? clipPixels(image) : null,
    'det': job['det'] == true ? detectorPixels(image) : null,
    'w': image.width,
    'h': image.height,
  };
}

// Aligns and measures each detected face off the UI isolate. A bad face yields null.
List<Map<String, Object?>?> alignFaces(Map<String, Object?> job) {
  final image = decodePhoto(job['bytes'] as Uint8List);
  return [
    for (final landmarks in job['landmarks'] as List)
      () {
        try {
          final pixels = alignedFace(image, List<double>.from(landmarks));
          return <String, Object?>{
            'pixels': pixels,
            'sharp': faceSharpness(pixels),
          };
        } on FormatException {
          return null;
        }
      }(),
  ];
}

class AiEngine {
  // v2: preprocessing now matches the reference resize; v1 embeddings are recomputed.
  static const version = 'tinyclip-vit8m-v2';
  static const faceVersion = 'yunet320-sface-v1';
  final OnnxRuntime _runtime = OnnxRuntime();
  OrtSession? _image, _detector, _face;
  Future<void>? _loading;
  Map<String, List<double>> _categories = {};
  String? lastError;
  String _modelAsset(String filename) =>
      kIsWeb ? 'assets/assets/models/$filename' : 'assets/models/$filename';
  Future<void> load() => _loading ??= _load().catchError((Object e) {
    _loading = null;
    lastError = e.toString();
    throw e;
  });
  Future<void> _load() async {
    final data = jsonDecode(
      await rootBundle.loadString('assets/models/categories.json'),
    ) as Map<String, dynamic>;
    _categories = (data['vectors'] as Map).map(
      (k, v) => MapEntry(k.toString(), unitVector(List<num>.from(v))),
    );
    _image = await _open('tinyclip-image.onnx');
    lastError = null;
  }

  final Map<String, String> _errors = {};
  Future<OrtSession> _open(String file) async {
    try {
      final session = await _runtime.createSessionFromAsset(
        _modelAsset(file),
        options: OrtSessionOptions(
          intraOpNumThreads: 1,
          interOpNumThreads: 1,
          useArena: false,
        ),
      );
      _errors.remove(file);
      return session;
    } catch (e) {
      _errors[file] = e.toString();
      rethrow;
    }
  }

  // Real runtime state, not a description of what is bundled.
  Map<String, String> get status {
    String of(OrtSession? s, String file, {String idle = 'not loaded yet'}) =>
        s != null
        ? 'loaded'
        : _errors[file] != null
        ? 'failed: ${_errors[file]}'
        : idle;
    return {
      'TinyCLIP': _image != null
          ? 'loaded'
          : lastError != null
          ? 'failed: $lastError'
          : 'not loaded yet',
      'YuNet': of(_detector, 'yunet.onnx', idle: 'loads when People is used'),
      'SFace': of(_face, 'sface.onnx', idle: 'loads when a face is found'),
    };
  }

  Future<Map<String, List<double>>> _run(
    OrtSession session,
    Float32List pixels,
    List<int> shape,
  ) async {
    final input = await OrtValue.fromList(pixels, shape);
    Map<String, OrtValue> outputs = {};
    try {
      outputs = await session.run({session.inputNames.first: input});
      final result = <String, List<double>>{};
      for (final entry in outputs.entries) {
        result[entry.key] = List<double>.from(
          (await entry.value.asFlattenedList()).map(
            (v) => (v as num).toDouble(),
          ),
        );
      }
      return result;
    } finally {
      await input.dispose();
      for (final output in outputs.values) {
        await output.dispose();
      }
    }
  }

  Future<Features> analyze(
    Uint8List bytes,
    Features base, {
    bool people = false,
    bool video = false,
  }) async {
    await load();
    final needClip = !(base.version == version && base.embedding.length == 512);
    final needFaces = people && !video && base.faceVersion != faceVersion;
    final prep = needClip || needFaces
        ? await compute(prepareInputs, <String, Object?>{
            'bytes': bytes,
            'clip': needClip,
            'det': needFaces,
          })
        : null;
    final embedding = needClip
        ? Float32List.fromList(
            unitVector(
              (await _run(_image!, prep!['clip'] as Float32List, [
                1,
                3,
                224,
                224,
              ])).values.first,
            ),
          )
        : base.embedding;
    if (embedding.length != 512) throw StateError('Invalid TinyCLIP output.');
    final scores = _categories.map((k, v) => MapEntry(k, cosine(embedding, v)));
    final ranked = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final category =
        ranked.first.value < .18 || ranked.first.value - ranked[1].value < .005
        ? 'Other'
        : ranked.first.key;
    List<FaceSample> faces = [];
    if (people && !video) {
      if (!needFaces) {
        faces = base.faces;
      } else {
        final width = prep!['w'] as int, height = prep['h'] as int;
        _detector ??= await _open('yunet.onnx');
        final detections = decodeYuNet(
          await _run(_detector!, prep['det'] as Float32List, [1, 3, 320, 320]),
          width,
          height,
        );
        // Never load or run SFace on a photo without an accepted face detection.
        if (detections.isNotEmpty) {
          final aligned = await compute(alignFaces, <String, Object?>{
            'bytes': bytes,
            'landmarks': [for (final d in detections) d.landmarks],
          });
          for (var i = 0; i < detections.length; i++) {
            final item = aligned[i];
            if (item == null) continue;
            final sharpness = item['sharp'] as double;
            if (sharpness < 20) continue;
            _face ??= await _open('sface.onnx');
            final vector = Float32List.fromList(
              unitVector(
                (await _run(_face!, item['pixels'] as Float32List, [
                  1,
                  3,
                  112,
                  112,
                ])).values.first,
              ),
            );
            if (vector.length != 128) continue;
            final detection = detections[i], box = detection.box;
            faces.add(
              FaceSample(
                [
                  box[0] / width,
                  box[1] / height,
                  box[2] / width,
                  box[3] / height,
                ],
                vector,
                detection.score * (sharpness / 300).clamp(0.0, 1.0),
              ),
            );
          }
        }
      }
    }
    return base.withAi(
      embedding: embedding,
      scores: scores,
      category: category,
      faces: faces,
      faceVersion: people ? faceVersion : null,
      clearFaces: !people,
      version: version,
    );
  }

  Future<void> closeFaces() async {
    await _detector?.close();
    await _face?.close();
    _detector = null;
    _face = null;
  }
}
