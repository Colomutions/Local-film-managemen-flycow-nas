import 'dart:convert';
import 'dart:io';
import '../lib/mujing_nas.dart';
import '../lib/src/review_catalog.dart';
import '../lib/src/review_service.dart';

/// Real Python renderer, real managed assets, no credentials and no network.
Future<void> main() async {
  final path = await Directory.systemTemp.createTemp('mujing-local-photo-');
  final db = NasLibraryDatabase(path.path);
  final art = NasArtworkService(path.path);
  final worker = ActorAi(
      db, art, ReviewCatalog(loader: (_) async => utf8.encode('{"items":[]}')),
      // The PNG is synthetic. Geometry is exercised in poster_test.py.
      inspect: (_) async => 165);
  try {
    await db.open();
    final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final file = await art.saveManagedAsset(
        assetId: 'original', mimeType: 'image/png', bytes: image);
    db.addManagedAsset(
        id: 'original',
        purpose: 'actor_photo',
        fileName: file,
        mimeType: 'image/png');
    final actor = db.createActor(
        stageName: '测试', romanizedName: 'Test', photoAssetId: 'original');
    worker.start();
    final id = worker.existing(actor.id, {'posterOnly': true});
    for (int i = 0; i < 500; i++) {
      if (!['running', 'queued'].contains(db.actorJob(id)!['status'])) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final job = db.actorJob(id)!;
    if (job['status'] != 'ready' ||
        db.actorUsage(id).isNotEmpty ||
        db.findActor(actor.id)!.photoAssetId != 'original')
      throw StateError(job.toString());
    final poster =
        await art.managedAsset(db.findManagedAsset(job['poster'])!.fileName);
    final jpeg = await poster!.file.readAsBytes();

    if (jpeg.isEmpty || jpeg[0] != 255 || jpeg[1] != 216)
      throw StateError('not JPEG');
    final sof = List.generate(jpeg.length - 9, (i) => i)
        .firstWhere((i) => jpeg[i] == 255 && jpeg[i + 1] == 192);
    final bytes = jpeg.buffer.asByteData();
    if (bytes.getUint16(sof + 5) != 900 || bytes.getUint16(sof + 7) != 600)
      throw StateError('invalid size');
    stdout.writeln(
        'actor_ai_local_photo_test PASS, 600x900 JPEG, zero provider calls');
  } finally {
    worker.stop();
    await db.close();
    await path.delete(recursive: true);
  }
}
