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
  String? lastPrompt, lastImagePrompt;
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
      lastImagePrompt = prompt;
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
  var offline = false;
  var portraitRequests = 0;
  final catalog = ReviewCatalog(loader: (uri) async {
    if (offline) throw ArgumentError('模拟限流');
    if (uri.path == '/ordinary.jpg') return Uint8List.fromList([...jpeg, 1]);
    if (uri.path == '/portrait.jpg') {
      portraitRequests++;
      return Uint8List.fromList([...jpeg, 2]);
    }
    if (uri.path == '/zh-hans/people') return utf8.encode('<body></body>');
    if (uri.path.endsWith('.jpg')) return jpeg;
    return utf8.encode(jsonEncode(uri.path.contains('actors')
        ? {
            'items': [
              {
                'id': 'one',
                'original_name': '新女优',
                'metadata': {
                  'bust_cm': 89,
                  'waist_cm': 61,
                  'hip_cm': 90,
                  'official_website': 'https://example.org',
                  'birth_date': '1991-01-02'
                },
                'portraits': [
                  {'url': '/ordinary.jpg', 'title': '头像'},
                  {'url': '/portrait.jpg', 'title': '性感写真'}
                ],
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
  var lastCreative = false;
  var localScore = 0, ordinaryScore = 90, taggedScore = 75;
  final worker = ActorAi(db, art, catalog,
      provider: provider,
      inspect: (bytes) async => bytes.length == 5
          ? (bytes.last == 2 ? taggedScore : ordinaryScore)
          : localScore,
      compose: (bytes, n, r, {required bool creative}) async {
        lastCreative = creative;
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
            !missing.contains('officialSiteUrl') &&
            !missing.contains('careerPeriod') &&
            !provider.lastPrompt!.contains('officialSiteUrl') &&
            !provider.lastPrompt!.contains('careerPeriod') &&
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
    await rejects(() => command(first, 'undo'));
    final left = await command(first, 'detail');
    check(
        left['canReview'] == true &&
            left['selected'].isEmpty &&
            left['conflicts'].contains('heightCm') &&
            left['conflicts'].contains('bodyType'),
        '旧基线与上次应用后再次被修改的资料提示核对');
    await rejects(() => command(first, 'apply', {
          'selected': ['heightCm']
        }));
    await rejects(() => command(first, 'apply', {
          'selected': ['bodyType']
        }));
    await command(first, 'apply', {
      'selected': ['measurements']
    });
    check(
        db.findActor(a.id)!.bodyType == 'F 罩杯' &&
            db.findActor(a.id)!.aliases.single == '新增别名' &&
            db.findActor(a.id)!.measurements == 'B91 / W56 / H88' &&
            db.actorJob(first)!['after'].containsKey('birthDate') &&
            provider.text == 1,
        '同条二次应用不重查、不重写旧项，保留人工编辑');
    final posters = worker.existing(a.id, {'posterOnly': true, 'style': '和服'});
    final result = await wait(posters, 'ready');
    check(provider.text == 1 && result['style'].startsWith('和服，'), '仅海报');
    check(
        lastCreative &&
            result['posterSource'] == 'creative' &&
            provider.lastImagePrompt!.contains('正对镜头') &&
            provider.lastImagePrompt!.contains('大腿中段'),
        '找不到写真才按正面半身构图创作');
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
    ReviewMap ref(String id) {
      final j = db.actorJob(id)!;
      return {'id': id, 'actor': j['actor'], 'version': j['version']};
    }

    final onlyPoster = ref(next);
    final batchPreview = await send('batchReview', {
      'items': [onlyPoster]
    });
    check(
        batchPreview['jobs'].single['selected'].isEmpty &&
            batchPreview['jobs'].single['current']['photoAssetId'] ==
                result['poster'] &&
            ref(next)['version'] == onlyPoster['version'],
        '仅海报可审核且预览不写入');
    final submitted = await send('batchApply', {
      'items': [
        {
          ...onlyPoster,
          'selected': ['photoAssetId']
        }
      ]
    });
    check(
        submitted['changed'].length == 1 &&
            db.findActor(a.id)!.photoAssetId == db.actorJob(next)!['poster'],
        '审核独立替换海报');
    check((await command(next, 'detail'))['canReview'] == true, '海报已生效仍能勾选');
    final posterRow =
        (await send('list'))['jobs'].singleWhere((j) => j['id'] == posters);
    final reapplied = await send('batchApply', {
      'items': [
        {
          ...ref(posters),
          'reviewVersions': posterRow['reviewVersions'],
          'selected': ['photoAssetId']
        }
      ]
    });
    check(
        reapplied['changed'].length == 1 &&
            db.findActor(a.id)!.photoAssetId == result['poster'],
        '列表可重新覆盖旧海报');
    provider.gate = Completer<void>();
    await command(second, 'retry');
    await wait(second, 'running');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await rejects(() => command(second, 'delete'));
    check(db.actorJob(second)!['status'] == 'running', '删除不能意外中断执行中任务');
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
    final beforeAuto = provider.pictures;
    worker.start();
    await wait(shared, 'partial');
    check(
        db.listActors().length == 2 &&
            db.findMovie(movies.first.id)!.title == '新片名',
        '部分失败不占位且保留影片');
    check(
        db.actorJob(shared)!['posterSource'] == 'photo' &&
            provider.pictures == beforeAuto &&
            portraitRequests == 1,
        '自动建档优先使用同一身份写真');
    provider.invalid = false;
    provider.fields = {
      'heightCm': 164,
      'bodyType': 'd',
      'measurements': '91-56-88'
    };
    final spent = provider.pictures;
    final queuedAgain =
        await service.handle({'action': 'saveActor', ...choice});
    check(queuedAgain['job'] == shared && db.actorJobs().length == count + 1,
        '相同来源的部分失败重新排原任务');
    // The preview service enqueues, the isolated fake worker executes.
    worker.stop();
    worker.start();
    final created = await wait(shared, 'applied');
    check(
        db.listActors().length == 3 &&
            provider.pictures == spent &&
            movies.every(
                (m) => db.actorsForMovie(m.id).single.id == created['actor']),
        '单次建档并关联两片');
    final autoView = await command(shared, 'detail');
    check(autoView['canReview'] == true && autoView['selected'].isEmpty,
        '自动建档保留可用候选，重开后空选');
    await command(shared, 'apply', {
      'selected': ['heightCm', 'photoAssetId'],
      'reviewVersions': autoView['reviewVersions']
    });
    check(db.listActors().length == 3 && provider.pictures == spent,
        '自动建档手动重复应用，无新建或生图请求');
    final duplicate = await service.handle({'action': 'saveActor', ...choice});
    check(duplicate['job'] == shared && db.listActors().length == 3, '跨端重复请求');
    final full = (await send('enqueue', {
      'ids': [created['actor']],
      'full': true,
      'posterOnly': false
    }))['ids']
        .single as String;
    provider.fields = null;
    final preview = await wait(full, 'ready');
    check(
        !provider.lastPrompt!.contains('officialSiteUrl') &&
            !preview['values'].containsKey('officialSiteUrl'),
        '核实资料不再查询官网');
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
    await command(shared, 'delete');
    check(
        db.findActor(created['actor'])!.archivedAt == null &&
            movies.every(
                (m) => db.actorsForMovie(m.id).single.id == created['actor']),
        '移除自动记录保留档案及影片关联');
    final conflict = await service.handle({'action': 'saveActor', ...choice});
    await wait(conflict['job'], 'confirm');
    await rejects(() => command(conflict['job'], 'resolve'));
    await command(conflict['job'], 'resolve', {'actor': created['actor']});
    check(db.listActors().length == 3, '来源已绑定时只接受已有档案');
    final direct = await command(conflict['job'], 'detail');
    check(
        direct['canReview'] &&
            direct['linkedExisting'] &&
            direct['status'] == 'ready' &&
            direct['values']['stageName'] != null &&
            direct['values']['measurements'] != null &&
            direct['selected'].isEmpty,
        '联网前发现重名也能对比已确认的来源资料，已有值不默认覆盖');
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
    await rejects(() => command(again, 'apply', {
          'selected': ['aliases']
        }));
    check(
        db.findActor(b.id)!.aliases.single == '人工别名' &&
            db.findActor(b.id)!.country == '日本',
        '旧客户端无最新预览不能直接覆盖人工修改');
    final aliasView = await command(again, 'detail');
    await command(again, 'apply', {
      'selected': ['aliases'],
      'reviewVersions': aliasView['reviewVersions']
    });
    check(
        db.findActor(b.id)!.aliases.single == '第二轮别名' &&
            provider.text == beforeRepeat + 1,
        '重新查看后能覆盖同一字段，不重查');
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
    provider.fields = {'birthDate': '2021-02-31', 'heightCm': 165};
    final mixedFields = worker.existing(legacy.id, {'mode': 'none'});
    await wait(mixedFields, 'partial');
    final good = await command(mixedFields, 'detail');
    check(
        good['values']['heightCm'] == 165 &&
            good['values']['birthDate'] == null,
        '个别格式错误不丢弃其余已核实的字段');
    await command(mixedFields, 'apply', {
      'selected': ['heightCm']
    });
    check(db.findActor(legacy.id)!.heightCm == 165, '保留的有效字段可单独应用');
    provider.fields = null;
    final cold = db.createActor(stageName: '仅使用 OpenAI', gender: 'female');
    final prior = provider.text;
    provider.failures = 3;
    final capped = worker.existing(cold.id, {});
    await wait(capped, 'partial');
    check((await command(capped, 'detail'))['missingFields'].isEmpty,
        '请求失败不误报查无资料');
    check(provider.text - prior == 3, '最多自动重试两次');
    final initialPoster = db.actorJob(capped)!['poster'];
    final oldRef = ref(capped);
    compositionFails = true;
    final remake = await send('batchRetry', {
      'retry': 'poster',
      'items': [
        {...oldRef, 'mode': 'creative', 'style': '机车服'},
        oldRef,
        ref(again)
      ]
    });
    final remakeFailed = await wait(capped, 'partial');
    check(
        remake['changed'].length == 1 &&
            remake['failures'].length == 2 &&
            remakeFailed['poster'] == initialPoster &&
            remakeFailed['errors']['poster'] != null &&
            db.actorJob(again)!['status'] == 'applied' &&
            provider.lastImagePrompt!.contains('机车服'),
        '批量海报重试跳过重复、已生效记录，重制失败保留上次海报');
    compositionFails = false;
    await command(capped, 'poster', {'mode': 'creative'});
    await wait(capped, 'partial');
    check(provider.text - prior == 3, '单独重做海报不重跑失败的文本');
    final partialPoster = db.actorJob(capped)!['poster'];
    final priorJobs = db.actorJobs().length;
    check(
        (await send('enqueue', {
              'ids': [cold.id],
              'mode': 'creative'
            }))['ids']
                .single ==
            capped,
        '从档案再次完善复用部分失败的任务');
    await wait(capped, 'ready');
    final retried = await command(capped, 'detail');
    check(
        db.actorJobs().length == priorJobs &&
            retried['retryCount'] == 3 &&
            partialPoster != initialPoster &&
            retried['poster'] == partialPoster &&
            retried['usage'].length == db.actorUsage(capped).length,
        '原记录保留候选海报和历史调用，重试次数可见');
    check(db.actorUsage(capped).every((e) => e['model'].startsWith('gpt-')),
        '只配置 OpenAI');
    final imagesBefore = provider.pictures;
    final textOnly = worker.existing(cold.id, {'mode': 'none', 'full': true});
    final textReady = await wait(textOnly, 'ready');
    check(textReady['poster'] == null && imagesBefore == provider.pictures,
        '仅查资料不制作海报');
    final named = db.createActor(stageName: '新女优', birthDate: '1991-01-02');
    final otherName = db.createActor(stageName: '新女优', birthDate: '1993-06-14');
    final beforePortraits = provider.pictures;
    final otherPoster = await wait(
        worker.existing(otherName.id, {'mode': 'creative', 'posterOnly': true}),
        'ready');
    check(
        otherPoster['posterSource'] == 'creative' &&
            provider.pictures == beforePortraits + 1,
        '仅同名且生日不同不能复用别人的写真');
    final delayed = db.createActor(stageName: '限流');
    offline = true;
    final blocked =
        worker.existing(delayed.id, {'mode': 'creative', 'posterOnly': true});
    await wait(blocked, 'failed');
    check(provider.pictures == beforePortraits + 1, '来源暂时不可用不能自动计费生图');
    final failedSize = db.actorJobs().length;
    check(
        worker.existing(delayed.id, {'mode': 'creative', 'posterOnly': true}) ==
            blocked,
        '失败的仅海报任务复用原记录');
    await wait(blocked, 'failed');
    check(
        db.actorJobs().length == failedSize &&
            (await command(blocked, 'detail'))['retryCount'] == 1,
        '再次失败仍然只有一条记录');
    offline = false;
    const retired = {'职业西装', '赛车服', '运动服', '芭蕾舞服'};
    final available = (await send('settings'))['styles'] as List;
    check(available.contains('机车服') && !available.any(retired.contains),
        '手动名单保留机车服，移除四款');
    final closeActor = db.createActor(stageName: '只有大头照');
    final photoOnly =
        worker.existing(closeActor.id, {'mode': 'photo', 'posterOnly': true});
    db.saveActorJob(db.actorJob(photoOnly)!
      ..['photo'] = 'https://javtool.com/close.jpg'
      ..['style'] = '赛车服，维修区，正面平视'
      ..['requested'] = '赛车服');
    final generated = await wait(photoOnly, 'ready');
    check(
        generated['posterSource'] == 'creative' &&
            generated['style'] != null &&
            generated['requested'] == null &&
            !retired.any(provider.lastImagePrompt!.contains) &&
            provider.pictures == beforePortraits + 2,
        '真实写真仅大头照时改用 AI');
    ordinaryScore = 125;
    taggedScore = 95;
    final half = await wait(
        worker.existing(named.id, {'mode': 'photo', 'posterOnly': true}),
        'ready');
    check(
        half['photo'].endsWith('/ordinary.jpg') &&
            provider.pictures == beforePortraits + 2,
        '半身优先于有写真标签的全身照');
    await command(half['id'], 'delete');
    ordinaryScore = 0;
    final wide = await wait(
        worker.existing(named.id, {'mode': 'photo', 'posterOnly': true}),
        'ready');
    check(
        wide['photo'].endsWith('/portrait.jpg') &&
            provider.pictures == beforePortraits + 2,
        '全身优先于大头照和生图');
    await command(wide['id'], 'delete');
    ordinaryScore = 90;
    taggedScore = 75;
    await send('save', {'openai': null, 'mode': 'photo'});
    final portraitJob =
        worker.existing(named.id, {'mode': 'creative', 'posterOnly': true});
    final found = await wait(portraitJob, 'ready');
    check(
        found['values'].isEmpty &&
            found['posterSource'] == 'photo' &&
            db.actorPosterSource(found['poster'])!['mode'] == 'photo' &&
            (await command(portraitJob, 'detail'))['posterSource'] == 'photo' &&
            found['photo'].endsWith('/portrait.jpg') &&
            provider.pictures == beforePortraits + 2 &&
            db.actorUsage(portraitJob).isEmpty,
        '单做海报先找写真，无需密钥，不查个人字段');
    await command(portraitJob, 'poster', {'mode': 'creative', 'style': '和服'});
    check((await wait(portraitJob, 'ready'))['posterSource'] == 'photo',
        '指定创作风格重做也优先真人写真');
    final filename = await art.saveManagedAsset(
        assetId: 'test-photo', mimeType: 'image/jpeg', bytes: jpeg);
    db.addManagedAsset(
        id: 'test-photo',
        purpose: 'actor_photo',
        fileName: filename,
        mimeType: 'image/jpeg');
    localScore = 158;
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
    check(
        !lastCreative &&
            db.findActor(noKey.id)!.photoAssetId == localJob['poster'],
        '替换真实原图');
    for (var i = 0; i < 60; i++) {
      final generated = posterStyle(null, []);
      check(
          !retired.any(generated.startsWith) &&
              generated.contains('正面平视') &&
              !generated.startsWith('风衣') &&
              !RegExp('全身|转身|侧身').hasMatch(generated) &&
              (generated.endsWith('半身') || generated.endsWith('大腿中段')),
          '正面半身');
    }
    check(!RegExp('全身|转身|侧身').hasMatch(posterPrompt('和服，侧身回眸，全身', '测试')),
        '兼容旧任务的构图');
    final uniform = posterPrompt(posterStyle('空姐制服', []), '示例');
    check(
        ['金色短颈巾', '低领', '薄黑丝袜', '直视镜头', '大腿中段', '不裸露', '仅限成年人']
            .every(uniform.contains),
        '成年写真服装与构图');
    final style = posterStyle('晚礼服', []);
    check(posterStyle('晚礼服', [style]).split('，')[1] != style.split('，')[1],
        '搭配变化');
    await send('save', {'openai': secret, 'mode': 'creative'});
    final target = db.createActor(
        stageName: '库中旧名',
        gender: 'female',
        country: '原资料',
        photoAssetId: 'test-photo');
    provider.fields = {
      'aliases': ['库中旧名'],
      'country': '新资料',
      'heightCm': 166,
      'weightKg': 49,
    };
    final linked = worker.create({
      'sources': {'javtool': 'after-lookup'},
      'identity': {'stageName': '艺名变更'},
      'profiles': {},
    }, {
      'stageName': '艺名变更'
    }, false, movies.first.id);
    final matched = await wait(linked, 'confirm');
    final paid = provider.text + provider.pictures;
    final countBeforeLink = db.listActors().length;
    await rejects(() => command(linked, 'resolve', {'actor': b.id}));
    await command(linked, 'resolve', {'actor': target.id});
    final compare = await command(linked, 'detail');
    check(
        compare['canReview'] &&
            compare['actor'] == target.id &&
            compare['poster'] != null &&
            compare['poster'] == matched['poster'] &&
            compare['current']['country'] == '原资料' &&
            compare['values']['country'] == '新资料' &&
            compare['selected'].contains('heightCm') &&
            !compare['selected'].contains('country') &&
            !compare['selected'].contains('photoAssetId') &&
            db.findActor(target.id)!.heightCm == null &&
            db.actorsForMovie(movies.first.id).any((a) => a.id == target.id),
        'AI 查询后按别名发现已有档案，仅关联影片，候选资料默认只勾空缺');
    await command(linked, 'apply', {
      'selected': ['country', 'weightKg'],
      'reviewVersions': compare['reviewVersions']
    });
    final firstWrite = db.findActor(target.id)!;
    check(
        firstWrite.country == '新资料' &&
            firstWrite.weightKg == 49 &&
            firstWrite.heightCm == null &&
            firstWrite.stageName == '库中旧名' &&
            firstWrite.photoAssetId == 'test-photo',
        '按勾选覆盖，不写入未选项');
    final review = (await send('batchReview', {
      'items': [ref(linked)]
    }))['jobs']
        .single;
    final linkedResult = await send('batchApply', {
      'items': [
        {
          ...ref(linked),
          'actor': target.id,
          'selected': ['photoAssetId'],
          'reviewVersions': review['reviewVersions']
        }
      ]
    });
    check(
        linkedResult['failures'].isEmpty &&
            db.findActor(target.id)!.photoAssetId == matched['poster'] &&
            db.listActors().length == countBeforeLink &&
            provider.text + provider.pictures == paid,
        '同条记录能批量单选海报，无需重复查询或创建档案');

    final retarget = db.createActor(stageName: '仅有名字', gender: 'female');
    final oldJob = worker.create({
      'sources': {'javtool': 'old-job'},
      'identity': {'stageName': '仅有名字'},
      'profiles': {},
    }, {
      'stageName': '仅有名字'
    }, false, null);
    db.saveActorJob(db.actorJob(oldJob)!
      ..addAll({
        'actor': retarget.id,
        'resolved': true,
        'status': 'applied',
        'values': {'stageName': '仅有名字', 'heightCm': 165},
        'poster': matched['poster']
      }));
    final oldView = await command(oldJob, 'detail');
    check(
        oldView['status'] == 'ready' &&
            oldView['canReview'] &&
            oldView['selected'].length == 2 &&
            db.actorJob(oldJob)!['revisions'] == null,
        '只读恢复历史关联记录的候选值');
    await command(oldJob, 'apply', {
      'selected': ['heightCm'],
      'reviewVersions': oldView['reviewVersions']
    });
    check(
        db.findActor(retarget.id)!.heightCm == 165 &&
            db.findActor(retarget.id)!.photoAssetId == null,
        '旧记录中只有名字的档案可以直接应用');

    provider.fields = {'heightCm': 167, 'birthDate': '2020-02-31'};
    final partialFull =
        worker.existing(retarget.id, {'mode': 'none', 'full': true});
    await wait(partialFull, 'partial');
    final beforeRetry = await command(partialFull, 'detail');
    provider.fields = {'heightCm': 169, 'country': '日本'};
    await command(partialFull, 'retry', {
      'selected': ['heightCm'],
      'values': {'heightCm': 168},
      'reviewVersions': beforeRetry['reviewVersions']
    });
    await wait(partialFull, 'ready');
    final afterRetry = await command(partialFull, 'detail');
    check(
        afterRetry['values']['heightCm'] == 168 &&
            afterRetry['selected'].contains('heightCm') &&
            afterRetry['selected'].contains('country') &&
            db.findActor(retarget.id)!.heightCm == 165,
        '重试只补失败的字段，保留手动编辑勾选，未提前写入');
    worker.stop();
    // A failed poster must not block the selected profile, or vice versa.
    String partialActor(String name, {bool poster = false}) {
      final id = worker.create({
        'sources': {'javtool': name},
        'identity': {'stageName': name},
        'profiles': {},
      }, {
        'stageName': name
      }, false, movies.first.id);
      db.saveActorJob(db.actorJob(id)!
        ..addAll({
          'status': 'partial',
          'errors': {if (poster) 'text': '查询失败' else 'poster': '排版失败'},
          'values': {'stageName': name, 'heightCm': 163, 'country': '日本'},
          if (poster) 'poster': result['poster'],
        }));
      return id;
    }

    final lateMatch = partialActor('稍后建档', poster: true);
    final newlyAdded = db.createActor(stageName: '稍后建档', gender: 'female');
    final lateList =
        (await send('list'))['jobs'].firstWhere((e) => e['id'] == lateMatch);
    final blockedBatch = await send('batchReview', {
      'items': [ref(lateMatch)]
    });
    check(
        lateList['status'] == 'confirm' &&
            !lateList['canReview'] &&
            blockedBatch['jobs'].isEmpty &&
            blockedBatch['failures'].length == 1 &&
            (await command(lateMatch, 'detail'))['matches'].single['actorId'] ==
                newlyAdded.id,
        '部分失败后新出现重名，列表和批量审核都先要求确认');
    await command(lateMatch, 'resolve', {'actor': newlyAdded.id});
    final lateView = await command(lateMatch, 'detail');
    check(
        lateView['status'] == 'partial' &&
            lateView['canReview'] &&
            lateView['selected'].contains('photoAssetId') &&
            !lateView['selected'].contains('stageName'),
        '部分失败确认后可直接选资料和海报');
    provider.fields = {'country': '查询更新', 'weightKg': 50};
    final callsBeforeFull = provider.text;
    final fullRetry = await send('batchRetry', {
      'retry': 'full',
      'items': [
        ref(lateMatch),
        {...ref(blocked), 'version': 0}
      ]
    });
    check(
        fullRetry['changed'].length == 1 &&
            fullRetry['failures'].length == 1 &&
            db.actorJob(blocked)!['status'] == 'failed',
        '完整重查逐条校验版本，过期记录保持原样');
    worker.start();
    final refetched = await wait(lateMatch, 'ready');
    worker.stop();
    check(
        refetched['retryCount'] == 1 &&
            refetched['actor'] == newlyAdded.id &&
            refetched['poster'] == lateView['poster'] &&
            refetched['values']['country'] == '查询更新' &&
            provider.text == callsBeforeFull + 1 &&
            db.findActor(newlyAdded.id)!.country == null,
        '已关联的部分失败任务完整重查时保留海报，不再自动建档或写入');

    final sameJobCount = db.actorJobs().length;
    await rejects(() => send('batchRetry', {
          'items': [ref(blocked)],
          'retry': 'invalid'
        }));
    final resumed = await send('batchRetry', {
      'items': [ref(blocked), ref(lateMatch)],
      'retry': 'missing'
    });
    check(
        resumed['changed'].length == 1 &&
            resumed['failures'].length == 1 &&
            db.actorJob(blocked)!['status'] == 'queued' &&
            db.actorJobs().length == sameJobCount &&
            db.actorJob(lateMatch)!['status'] == 'ready',
        '批量 AI 完善只重试失败任务且不新增记录');
    await command(blocked, 'cancel');
    final originalCount = db.listActors().length;
    final noPhoto = partialActor('资料可用');
    final photo = partialActor('海报可用', poster: true);
    final view = await command(noPhoto, 'detail');
    await command(noPhoto, 'draft', {
      'selected': ['heightCm'],
      'reviewVersions': view['reviewVersions']
    });
    final pendingBatch = await send('batchReview', {
      'items': [ref(noPhoto), ref(photo)]
    });
    check(
        view['canReview'] == true &&
            view['pendingActor'] == true &&
            pendingBatch['jobs'].length == 2 &&
            db.listActors().length == originalCount,
        '部分失败的任务允许预览和保存草稿，不提前写入');
    await rejects(() => command(noPhoto, 'apply', {
          'values': {'stageName': '甲'},
          'selected': ['stageName'],
          'reviewVersions': view['reviewVersions']
        }));
    await command(noPhoto, 'apply', {
      'selected': ['heightCm'],
      'reviewVersions': view['reviewVersions']
    });
    final partialView = await command(noPhoto, 'detail');
    final createdActor = db.findActor(partialView['actor'])!;
    check(
        createdActor.stageName == '资料可用' &&
            createdActor.heightCm == 163 &&
            createdActor.country == null &&
            createdActor.photoAssetId == null &&
            db
                .actorsForMovie(movies.first.id)
                .any((a) => a.id == createdActor.id),
        '海报失败只写入选中资料并保留影片关联');
    await command(noPhoto, 'apply', {
      'selected': ['country'],
      'reviewVersions': partialView['reviewVersions']
    });
    final photoBatch = await send('batchApply', {
      'items': [
        {
          ...ref(photo),
          'selected': ['photoAssetId'],
          'reviewVersions': pendingBatch['jobs'].last['reviewVersions'],
        }
      ]
    });
    final photoActor = db.findActor(db.actorJob(photo)!['actor'])!;
    check(
        photoBatch['changed'].length == 1 &&
            photoActor.photoAssetId == result['poster'] &&
            photoActor.heightCm == null &&
            db.listActors().length == originalCount + 2 &&
            db.findActor(createdActor.id)!.country == '日本',
        '批量只选海报可建档，重复应用复用原档案');
    final c = db.createActor(stageName: '丙', gender: 'female');
    final d = db.createActor(stageName: '丁', gender: 'female');
    final e = db.createActor(stageName: '戊', gender: 'female');
    final reviewed = [
      for (final actor in [c, d, e]) worker.existing(actor.id, {})
    ];
    for (final id in reviewed) {
      db.saveActorJob(db.actorJob(id)!
        ..addAll({
          'status': id == reviewed.last ? 'ready' : 'partial',
          'values': {'heightCm': 166, 'country': '日本'},
          'selected': ['country'],
          'errors': {'poster': '排版失败'}
        }));
    }
    final refs = reviewed.map(ref).toList();
    final rows = (await send('batchReview', {'items': refs}))['jobs'];
    check(rows.length == 3 && rows.first['selected'].single == 'country',
        '部分失败有资料也可审核');
    final invalid = await send('batchApply', {
      'items': [
        refs.first,
        {...refs[1], 'selected': []},
        {
          ...refs.last,
          'selected': ['photoAssetId']
        }
      ]
    });
    check(invalid['changed'].isEmpty && invalid['failures'].length == 3,
        '无效或缺少勾选时不能回退到旧草稿');
    db.updateActor(d.id, {'height_cm': 170});
    db.updateActor(d.id, {'height_cm': null});
    await command(reviewed.last, 'draft',
        {'values': rows.last['values'], 'selected': []});
    final mixed = await send('batchApply', {
      'items': [
        {
          ...refs.first,
          'selected': ['heightCm'],
          'edits': {'heightCm': '165'}
        },
        {
          ...refs[1],
          'selected': ['country', 'heightCm']
        },
        {
          ...refs.last,
          'selected': ['country']
        },
        {
          ...onlyPoster,
          'selected': ['photoAssetId']
        }
      ]
    });
    check(
        mixed['changed'].single == '丙' &&
            mixed['failures'].length == 3 &&
            db.findActor(c.id)!.heightCm == 165 &&
            db.findActor(c.id)!.country == null &&
            db.findActor(d.id)!.country == null &&
            db.findActor(e.id)!.country == null &&
            db.actorJob(reviewed[1])!['selected'].single == 'country' &&
            db.actorJob(reviewed.last)!['selected'].isEmpty &&
            (await command(reviewed[1], 'detail'))['conflicts']
                .contains('heightCm'),
        '逐人应用，字段改回原值、任务版本冲突时整条跳过，保留原草稿');
    final lateReview = await send('batchReview', {
      'items': [ref(reviewed.first)]
    });
    check(
        lateReview['jobs'].single['remaining'] == 1 &&
            lateReview['jobs'].single['after']['heightCm'] == 165,
        '已生效的记录可继续批量审核');
    final extra = await send('batchApply', {
      'items': [
        {
          ...ref(reviewed.first),
          'selected': ['country']
        }
      ]
    });
    final complete = await command(reviewed.first, 'detail');
    check(
        extra['changed'].length == 1 &&
            complete['canReview'] == true &&
            complete['appliedFields'] == 2 &&
            db.findActor(c.id)!.heightCm == 165 &&
            db.findActor(c.id)!.country == '日本',
        '跨轮应用剩余候选，累计字段');
    final chosen = {
      'selected': ['heightCm', 'country'],
      'reviewVersions': complete['reviewVersions']
    };
    await command(reviewed.first, 'apply', chosen);
    final saved = await command(reviewed.first, 'detail');
    check(
        saved['canReview'] &&
            saved['conflicts'].isEmpty &&
            saved['selected'].isEmpty,
        '相同值全选可重复应用');
    final beforeEdit = await send('batchReview', {
      'items': [ref(reviewed.first)]
    });
    final old = beforeEdit['jobs'].single;
    db.updateActor(c.id, {'height_cm': 173});
    db.updateActor(c.id, {'height_cm': 165});
    Future<ReviewMap> reapply(Map view) => send('batchApply', {
          'items': [
            {
              ...ref(reviewed.first),
              ...chosen,
              'reviewVersions': view['reviewVersions'],
              'edits': {'heightCm': '168', 'country': '中国'}
            }
          ]
        });
    check(
        (await reapply(old))['failures'].length == 1 &&
            db.findActor(c.id)!.country == '日本',
        '预览后修改再改回，整条跳过');
    final fresh = await command(reviewed.first, 'detail');
    check(
        (await reapply(fresh))['changed'].length == 1 &&
            db.findActor(c.id)!.heightCm == 168 &&
            db.findActor(c.id)!.country == '中国',
        '批量可重新编辑、覆盖所有已生效项');
    final stopped = await send('batch', {
      'cancel': true,
      'items': [ref(reviewed.last)]
    });
    check(stopped['changed'].isEmpty, '不能取消已完成结果');
    final legacyBatch = await send('batch', {
      'items': [
        {
          ...ref(reviewed[1]),
          'selected': ['country']
        },
        {
          ...ref(reviewed.last),
          'selected': ['heightCm']
        }
      ]
    });
    check(
        legacyBatch['changed'].length == 2 &&
            db.findActor(d.id)!.country == '日本' &&
            db.findActor(e.id)!.heightCm == 166,
        '原批量接口也支持逐条勾选和部分结果');
    check((await send('list'))['deleteRecords'] == true, '列表声明删除能力');
    final pending = worker.existing(c.id, {'posterOnly': true});
    db.storeActorRender(pending, [2, 3, 4]);
    final removeApplied = ref(reviewed[1]);
    await rejects(() => send('delete', {...removeApplied, 'version': 0}));
    final del = await send('batchDelete', {
      'items': [
        ref(pending),
        removeApplied,
        removeApplied,
        {...ref(reviewed.last), 'version': 0}
      ]
    });
    check(
        del['changed'].length == 2 &&
            del['failures'].length == 2 &&
            db.actorJob(pending) == null &&
            db.actorRender(pending) == null &&
            db.actorJob(reviewed[1]) == null &&
            db.actorJob(reviewed.last) != null &&
            db.findActor(d.id)!.country == '日本',
        '按版本删除且保留正式资料');
    await rejects(() => send('detail', removeApplied));
    final stalePoster = ref(portraitJob);
    final originalPhoto = db.findActor(named.id)!.photoAssetId;
    await send('delete', stalePoster);
    final replay = await send('batchApply', {
      'items': [
        {
          ...stalePoster,
          'selected': ['photoAssetId']
        }
      ]
    });
    check(
        replay['failures'].length == 1 &&
            db.findActor(named.id)!.photoAssetId == originalPhoto &&
            worker.existing(
                    named.id, {'mode': 'creative', 'posterOnly': true}) !=
                portraitJob,
        '已删除候选不能应用或复用');
    final preserved = db.findActor(a.id)!.photoAssetId;
    final usage = db.actorUsage(posters);
    await command(posters, 'delete');
    await db.close();
    await db.open();
    check(
        db.actorJob(posters) == null &&
            db.actorJobs().every((j) => j['id'] != posters) &&
            db.findActor(a.id)!.photoAssetId == preserved &&
            db.findManagedAsset(result['poster']) != null &&
            db.actorUsage(posters).length == usage.length,
        '删除跨重启有效，保留海报和账单');
    stdout.writeln('actor_ai_test PASS');
  } finally {
    worker.stop();
    await db.close();
    await dir.delete(recursive: true);
  }
}
