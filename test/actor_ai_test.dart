import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lib/mujing_nas.dart';
import '../lib/src/actor_ai_provider.dart';
import '../lib/src/actor_poster.dart';
import '../lib/src/review_catalog.dart';
import '../lib/src/review_service.dart';
import 'review_service_test.dart' show check, rejects;

final jpeg = Uint8List.fromList([255, 216, 255, 1]);

class FakeProvider extends ActorAiProvider {
  List<String>? aliases;
  ReviewMap? fields;
  String? lastPrompt;
  int text = 0, pictures = 0, failures = 0;
  Completer<void>? gate;
  bool invalid = false;
  @override
  Future<ReviewMap> request(String id, ActorAiEndpoint endpoint, String key,
      {String? prompt, List<int>? reference, bool trial = false}) async {
    final model = endpoint.model;
    if (prompt == null)
      return {
        'data': [
          {'id': model}
        ]
      };
    if (endpoint.image) {
      pictures++;
      return {
        'usage': {'input_tokens': 150, 'output_tokens': 3040},
        'data': [
          {'b64_json': base64Encode(jpeg)}
        ]
      };
    }
    text++;
    lastPrompt = prompt;
    await gate?.future;
    if (failures > 0) {
      failures--;
      throw AiHttpFailure(429);
    }
    return {
      'status': 'completed',
      'usage': {'input_tokens': 800, 'output_tokens': 100},
      'output': [
        {'type': 'web_search_call', 'status': 'completed'},
        {
          'type': 'message',
          'content': [
            {
              'type': 'output_text',
              'text': jsonEncode({
                'identity': 'matched',
                'fields': fields ??
                    (invalid
                        ? {'birthDate': '2021-02-31'}
                        : {
                            'heightCm': 164,
                            if (aliases != null) 'aliases': aliases,
                            'bodyType': 'd',
                            'measurements': '91-56-88',
                            'birthDate': '1991-01-02'
                          })
              })
            }
          ]
        }
      ]
    };
  }
}

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('actor-ai-');
  final db = NasLibraryDatabase(dir.path);
  final art = NasArtworkService(dir.path);
  final provider = FakeProvider();
  final catalog = ReviewCatalog(loader: (uri) async {
    if (uri.path.endsWith('.jpg')) return jpeg;
    return utf8.encode(jsonEncode(uri.path.contains('actors')
        ? {
            'items': [
              {
                'id': 'one',
                'original_name': '新女优',
                'metadata': {'bust_cm': 89, 'waist_cm': 61, 'hip_cm': 90},
                'profile_image_url': '/photo.jpg'
              }
            ]
          }
        : {
            'code': 'TEST-001',
            'title': '新片名',
            'actresses': ['新女优']
          }));
  });
  var compositionFails = false;
  final worker = ActorAi(db, art, catalog, provider: provider,
      compose: (bytes, n, r) async {
    if (compositionFails) throw ArgumentError('排版失败');
    return jpeg;
  });
  final service =
      ReviewService(db, art, catalog: catalog, readNfo: (_, __) async => {});
  Future<ReviewMap> send(String op, [ReviewMap body = const {}]) =>
      worker.handle({'op': op, ...body});
  Future<ReviewMap> wait(String id, String status) async {
    for (var i = 0; i < 650; i++) {
      final j = db.actorJob(id)!;
      if (j['status'] == status) return j;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('expected $status, got ${db.actorJob(id)}');
  }

  Future<ReviewMap> command(String id, String op,
          [ReviewMap extra = const {}]) =>
      send(op, {'id': id, 'version': db.actorJob(id)!['version'], ...extra});
  try {
    await db.open();
    final a = db.createActor(stageName: '甲', gender: 'female', country: '日本');
    final b = db.createActor(stageName: '乙', gender: 'female');
    const secret = 'test-key-fixture';
    await send(
        'save', {'deepseek': secret, 'openai': secret, 'mode': 'creative'});
    check(
        !jsonEncode(db.actorAiSettings).contains(secret) &&
            !jsonEncode(await send('settings')).contains(secret),
        '密钥脱敏');
    check((await send('test', {'model': 'gpt-6-luna'}))['ok'] == true, '连接测试');
    final ids = (await send('enqueue', {
      'ids': [a.id, b.id, a.id]
    }))['ids'];
    final String first = ids.first, second = ids.last;
    check(ids.length == 2 && worker.existing(a.id, {}) == first, '去重');
    await command(second, 'move', {'position': 0});
    check(db.nextActorJob()!['id'] == second, '调整下一位');
    await command(second, 'cancel');
    await db.close();
    await db.open();
    check(worker.settings.key('deepseek') == secret, '重启解密');
    provider.aliases = ['新增别名'];
    worker.start();
    final ready = await wait(first, 'ready');
    final missing = (await command(first, 'detail'))['missingFields'] as List;
    check(
        missing.contains('debutDescription') &&
            !missing.contains('birthMonth') &&
            !missing.contains('country') &&
            !missing.contains('measurements') &&
            provider.lastPrompt!.contains('出道原因') &&
            provider.lastPrompt!.contains('AV 专业资料库'),
        '仅显示已查询的缺失项，明确动机和三围来源');
    provider.aliases = null;
    check(
        db.findActor(a.id)!.heightCm == null &&
            db.findActor(a.id)!.photoAssetId == null,
        '预览前不写');
    check(
        ready['values']['bodyType'] == 'D 罩杯' &&
            ready['values']['measurements'] == 'B91 / W56 / H88' &&
            ready['selected'].contains('photoAssetId'),
        '默认选项与身材规范');
    db.updateActor(a.id, {'height_cm': 166});
    await rejects(() => command(first, 'apply'));
    await command(first, 'draft', {
      'values': {...ready['values'], 'bodyType': 'E'},
      'selected': ['bodyType', 'birthDate', 'aliases']
    });
    final batch = await send('batch', {
      'items': [db.actorJob(first), db.actorJob(second)]
    });
    check(
        batch['changed'].length == 1 &&
            db.findActor(a.id)!.heightCm == 166 &&
            db.findActor(a.id)!.bodyType == 'E 罩杯' &&
            db.findActor(a.id)!.aliases.single == '新增别名' &&
            db.findActor(a.id)!.photoAssetId == null,
        '批量尊重选择');
    db.updateActor(a.id, {'body_type': 'F'});
    check(db.actorJob(first)!['before']['aliases'] == null, '旧快照中空别名记为 null');
    await command(first, 'undo');
    check(
        db.findActor(a.id)!.bodyType == 'F 罩杯' &&
            db.findActor(a.id)!.aliases.isEmpty &&
            db.findActor(a.id)!.birthDate == null,
        '撤销恢复原空别名，并保护后续编辑');
    final posters = worker.existing(a.id, {'posterOnly': true, 'style': '和服'});
    final result = await wait(posters, 'ready');
    check(provider.text == 1 && result['style'].startsWith('和服，'), '仅海报');
    await command(posters, 'apply');
    check(db.findActor(a.id)!.photoAssetId == result['poster'], '仅替换海报');
    final applied = await send('detail', {'id': posters});
    check(applied['missingFields'].isEmpty, '单独海报不显示缺失资料');
    final repeat = <String, dynamic>{
      'ids': [applied['actor']],
      'posterOnly': true,
      'mode': 'creative',
      'style': '和服'
    };
    final next = (await send('enqueue', repeat))['ids'].single as String;
    await wait(next, 'ready');
    check(
        next != posters &&
            db.actorJob(posters)!['status'] == 'applied' &&
            db.findActor(a.id)!.photoAssetId == result['poster'] &&
            provider.text == 1 &&
            (await send('enqueue', repeat))['ids'].single == next,
        '再次制作只生成一份海报候选，保留生效记录');
    check(db.actorJob(next)!['selected'].isEmpty, '已有海报默认保留');
    await command(next, 'apply', {
      'values': <String, dynamic>{},
      'selected': ['photoAssetId']
    });
    await command(next, 'undo');
    check(db.findActor(a.id)!.photoAssetId == result['poster'], '恢复原海报');
    provider.gate = Completer<void>();
    await command(second, 'retry');
    await wait(second, 'running');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await command(second, 'cancel');
    provider.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    check(
        db.actorJob(second)!['status'] == 'cancelled' &&
            db.findActor(b.id)!.heightCm == null,
        '迟到响应');
    provider.gate = null;
    await send('save', {'limit': 0.00001});
    final calls = provider.text;
    await command(second, 'retry');
    await wait(second, 'failed');
    check(provider.text == calls, '费用上限');
    await send('save', {'limit': 0});
    compositionFails = true;
    await command(second, 'retry');
    await wait(second, 'partial');
    final pictures = provider.pictures;
    worker.stop();
    await db.close();
    await db.open();
    check(db.actorRender(second) != null, '排版失败后重启仍保留已生成的原图');
    worker.start();
    compositionFails = false;
    await command(second, 'retry');
    await wait(second, 'ready');
    check(
        provider.pictures == pictures &&
            provider.text == calls + 1 &&
            db.actorRender(second) == null,
        '重启后重试只排版，保存成功后释放缓存');
    await command(second, 'apply', {
      'values': db.actorJob(second)!['values'],
      'selected': ['heightCm']
    });
    check(
        db.findActor(b.id)!.heightCm == 164 &&
            db.findActor(b.id)!.bodyType == null,
        '单字段');

    worker.stop();
    final interrupted = worker.existing(b.id, {'full': true});
    db.saveActorJob(db.actorJob(interrupted)!
      ..addAll({'status': 'running', 'call': 'pending'}));
    worker.start();
    await wait(interrupted, 'failed');
    check(provider.text == calls + 1, '重启不自动重发未决请求');
    worker.stop();
    final category = db.createCategory('样例');
    final movies = [
      for (final name in ['影片一', '影片二'])
        db.createEmptySeries(title: name, categoryId: category.id)
    ];
    final search = await service
        .handle({'action': 'search', 'query': '新女优', 'source': 'javtool'});
    final profile = await service.handle({
      'action': 'person',
      'candidates': [search['items'].single['token']]
    });
    final choice = {
      'person': profile['person'],
      'female': true,
      'confirmed': true,
      'ai': true,
      'values': profile['fields'],
      'index': 0
    };
    final count = db.actorJobs().length;
    for (final movie in movies) {
      final preview = await service.handle({
        'action': 'movie',
        'source': 'javtool',
        'movieId': movie.id,
        'query': 'TEST-001'
      });
      if (movie == movies.first)
        check(db.actorJobs().length == count, '取消、预览无副作用');
      await service.handle({
        'action': 'apply',
        'token': preview['token'],
        'fields': ['title'],
        'overwrite': ['title'],
        'cast': [choice]
      });
      check(db.actorsForMovie(movie.id).isEmpty, '不能提前关联');
    }
    final String shared = db.nextActorJob()!['id'];
    check(
        db.actorJobs().length == count + 1 &&
            db.actorJobMovies(shared).length == 2,
        '复用身份');
    provider.invalid = true;
    worker.start();
    await wait(shared, 'partial');
    check(
        db.listActors().length == 2 &&
            db.findMovie(movies.first.id)!.title == '新片名',
        '部分失败不占位且保留影片');
    provider.invalid = false;
    final spent = provider.pictures;
    await command(shared, 'retry');
    final created = await wait(shared, 'applied');
    check(
        db.listActors().length == 3 &&
            provider.pictures == spent &&
            movies.every(
                (m) => db.actorsForMovie(m.id).single.id == created['actor']),
        '单次建档并关联两片');
    final duplicate = await service.handle({'action': 'saveActor', ...choice});
    check(duplicate['job'] == shared && db.listActors().length == 3, '跨端重复请求');
    final full = (await send('enqueue', {
      'ids': [created['actor']],
      'full': true,
      'posterOnly': false
    }))['ids']
        .single as String;
    final preview = await wait(full, 'ready');
    check(
        preview['values']['measurements'] == 'B89 / W61 / H90' &&
            db.findActor(created['actor'])!.measurements == 'B89 / W61 / H90',
        '专业库完整三围优先，重查也不会被模型覆盖');
    check(
        preview['auto'] != true &&
            preview['actor'] == created['actor'] &&
            db.actorJob(shared)!['status'] == 'applied' &&
            db.listActors().length == 3 &&
            movies.every(
                (m) => db.actorsForMovie(m.id).single.id == created['actor']),
        '自动建档后重查已有档案，保留关联并等待预览');
    db.updateActor(created['actor'], {'country': '保留'});
    await command(shared, 'undo');
    check(
        db.findActor(created['actor'])!.archivedAt == null &&
            db.actorsForMovie(movies.first.id).isEmpty,
        '新档案撤销保护修改');
    final conflict = await service.handle({'action': 'saveActor', ...choice});
    await wait(conflict['job'], 'confirm');
    await rejects(() => command(conflict['job'], 'resolve'));
    await command(conflict['job'], 'resolve', {'actor': created['actor']});
    check(db.listActors().length == 3, '来源已绑定时只接受已有档案');
    final missingRequest = <String, dynamic>{
      'ids': [b.id],
      'full': false,
      'posterOnly': false
    };
    provider.fields = {
      'country': '日本',
      'debutDescription': '没有查到',
      'aliases': ['第二轮别名']
    };
    final beforeRepeat = provider.text;
    final again =
        (await send('enqueue', missingRequest))['ids'].single as String;
    final repeated = await wait(again, 'ready');
    check(
        repeated['values']['debutDescription'] == null &&
            repeated['missingFields'].contains('debutDescription'),
        '占位文字不能成为候选');
    provider.fields = null;
    check(
        again != second &&
            repeated['base']['heightCm'] == 164 &&
            repeated['selected'].contains('country') &&
            db.findActor(b.id)!.country == null &&
            db.actorJob(second)!['status'] == 'applied' &&
            (await send('enqueue', missingRequest))['ids'].single == again &&
            provider.text == beforeRepeat + 1,
        '生效后再次 AI 完善基于最新档案补缺，待应用时去重');
    await command(again, 'apply');
    final updated = db.findActor(b.id)!;
    check(
        updated.country == '日本' &&
            updated.heightCm == 164 &&
            updated.aliases.single == '第二轮别名',
        '二次应用保留首次资料');
    db.updateActor(b.id, {
      'aliases_json': jsonEncode(['人工别名'])
    });
    await command(again, 'undo');
    final reverted = db.findActor(b.id)!;
    check(
        reverted.country == null &&
            reverted.heightCm == 164 &&
            reverted.aliases.single == '人工别名' &&
            db.actorJob(second)!['status'] == 'applied',
        '二次撤销只恢复本轮变更，保留新别名和原记录');
    await send('save', {'deepseek': null});
    check((await send('settings'))['deepseek'] == '', '删除密钥');
    final legacy = db.createActor(
        stageName: '历史资料', gender: 'female', debutDescription: '历史出道经历');
    provider.fields = {'measurements': '89/61', 'country': '日本'};
    final incomplete = worker.existing(legacy.id, {'full': true});
    final refreshed = await wait(incomplete, 'ready');
    check(
        refreshed['values']['country'] == '日本' &&
            refreshed['missingFields'].contains('measurements') &&
            refreshed['missingFields'].contains('debutDescription') &&
            !provider.lastPrompt!.contains('历史出道经历'),
        '三围不完整不影响其他字段，旧描述不引导新动机');
    await command(incomplete, 'apply');
    check(db.findActor(legacy.id)!.debutDescription == '历史出道经历', '未查到动机不清空历史');
    provider.fields = null;
    final cold = db.createActor(stageName: '仅使用 OpenAI', gender: 'female');
    final prior = provider.text;
    provider.failures = 3;
    final capped = worker.existing(cold.id, {});
    await wait(capped, 'partial');
    check((await command(capped, 'detail'))['missingFields'].isEmpty,
        '请求失败不误报查无资料');
    check(provider.text - prior == 3, '最多自动重试两次');
    await command(capped, 'poster', {'mode': 'creative'});
    await wait(capped, 'partial');
    check(provider.text - prior == 3, '单独重做海报不重跑失败的文本');
    await command(capped, 'retry');
    await wait(capped, 'ready');
    check(db.actorUsage(capped).every((e) => e['model'].startsWith('gpt-')),
        '只配置 OpenAI');
    await send('save', {'openai': null, 'mode': 'photo'});
    final filename = await art.saveManagedAsset(
        assetId: 'test-photo', mimeType: 'image/jpeg', bytes: jpeg);
    db.addManagedAsset(
        id: 'test-photo',
        purpose: 'actor_photo',
        fileName: filename,
        mimeType: 'image/jpeg');
    final noKey = db.createActor(stageName: '无密钥', photoAssetId: 'test-photo');
    final local = worker.existing(noKey.id, {'posterOnly': true});
    final localJob = await wait(local, 'ready');
    check(
        db.actorUsage(local).isEmpty &&
            localJob['poster'] != null &&
            localJob['selected'].isEmpty,
        '不配置任何密钥即可制作写真海报');
    await command(local, 'apply', {
      'values': {},
      'selected': ['photoAssetId']
    });
    await command(local, 'undo');
    check(db.findActor(noKey.id)!.photoAssetId == 'test-photo', '恢复真实原图');
    final style = posterStyle('晚礼服', []);
    check(posterStyle('晚礼服', [style]).split('，')[1] != style.split('，')[1],
        '搭配变化');
    stdout.writeln('actor_ai_test PASS');
  } finally {
    worker.stop();
    await db.close();
    await dir.delete(recursive: true);
  }
}
