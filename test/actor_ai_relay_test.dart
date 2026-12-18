import 'dart:convert';
import 'dart:io';
import '../lib/mujing_nas.dart';
import '../lib/src/actor_ai_provider.dart';
import '../lib/src/review_catalog.dart';
import '../lib/src/review_service.dart';
import 'review_service_test.dart' show check, rejects;

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('mujing-relay-');
  final db = NasLibraryDatabase(dir.path);
  final art = NasArtworkService(dir.path);
  var score = 0;
  final worker = ActorAi(
      db, art, ReviewCatalog(loader: (_) async => utf8.encode('{"items":[]}')),
      inspect: (_) async => score,
      compose: (bytes, n, r) async => [255, 216, 255, 1]);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final base = 'http://127.0.0.1:${server.port}/proxy/v1';
  const fakeKey = 'relay-test-only';
  final calls = <String>[];
  final bodies = <String>[];
  String? rejection;
  final photo = base64Encode([255, 216, 255, 1]);
  server.listen((req) async {
    final body = await const Utf8Decoder(allowMalformed: true).bind(req).join();
    final path = req.uri.path;
    calls.add('${req.method} $path');
    bodies.add(body);
    final r = req.response;
    r.headers.contentType = ContentType.json;
    if (req.headers.value(HttpHeaders.authorizationHeader) !=
        'Bearer $fakeKey') {
      r.statusCode = 401;
    } else if (rejection != null) {
      r.statusCode = 400;
      r.write(rejection);
    } else if (path == '/proxy/v1/catalog') {
      r.write(jsonEncode({
        'data': [
          {'id': 'artist/v2', 'other': 'hidden'},
          {'id': 'artist/v2'},
          {'id': 'gpt-6.3-astra'},
          {'id': 'bad id'},
          {'id': false},
          'test-id',
          null
        ]
      }));
    } else if (path == '/proxy/v1/create' || path == '/proxy/v1/retouch') {
      r.write(jsonEncode({
        'data': [
          {'b64_json': photo}
        ]
      }));
    } else if (path == '/proxy/v1/writer') {
      final payload = jsonDecode(body) as Map;
      final trial = body.contains('Reply with OK');
      final content = trial
          ? 'OK'
          : jsonEncode({
              'identity': 'matched',
              'fields': {'country': '日本'}
            });
      if (payload.containsKey('messages')) {
        r.write(jsonEncode({
          'choices': [
            {
              'message': {
                'content': content,
                'annotations': [
                  {
                    'type': 'url_citation',
                    'url_citation': {'url': 'https://example.org'}
                  }
                ]
              }
            }
          ],
          'usage': {'prompt_tokens': 15, 'completion_tokens': 7}
        }));
      } else {
        r.write(jsonEncode({
          'status': 'completed',
          'output': [
            {'type': 'web_search_call'},
            {
              'type': 'message',
              'content': [
                {'type': 'output_text', 'text': content}
              ]
            }
          ]
        }));
      }
    } else if (path == '/proxy/v1/redirect') {
      r.statusCode = 302;
      r.headers.set('location', '/proxy/v1/catalog');
    } else {
      r.statusCode = 404;
    }
    await r.close();
  });
  Future<ReviewMap> send(String op, [ReviewMap data = const {}]) =>
      worker.handle({'op': op, ...data});
  Future<ReviewMap> run(String actor) async {
    final id = worker.existing(actor, {});
    for (int i = 0; i < 200; i++) {
      final job = db.actorJob(id)!;
      if (!['running', 'queued'].contains(job['status'])) {
        check(
            job['status'] == 'ready' &&
                job['values']['country'] == '日本' &&
                job['poster'] != null,
            '队列处理失败 ${job['step']}');
        return job;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('queue timeout');
  }

  try {
    await db.open();
    final defaults = await send('settings');
    check(
        defaults['texts'].contains('gpt-6.3-astra') &&
            defaults['modelCatalog'] == true &&
            defaults['reasoningEffort'] == 'default',
        '预设与默认强度');
    final connection = <String, dynamic>{
      'provider': 'openai',
      'modelsPath': '/catalog',
      'openaiBaseUrl': base,
      'allowHttp': true
    };
    final draft = await send('models', {...connection, 'key': fakeKey});
    check(
        jsonEncode(draft) ==
                '{"models":["artist/v2","gpt-6.3-astra","test-id"]}' &&
            calls.single == 'GET /proxy/v1/catalog' &&
            bodies.single.isEmpty &&
            db.actorAiSettings.isEmpty &&
            db.actorSpend(aiDay) == 0,
        '手动获取去重，只返回 ID，不保存也不预留');
    calls.clear();
    bodies.clear();
    await rejects(() =>
        send('save', {'text': 'gpt-6.3-astra', 'reasoningEffort': 'none'}));
    await rejects(() => send('save', {'reasoningEffort': 'bad-value'}));
    check(
        ActorAiEndpoint(defaults, image: true).uri().toString() ==
            'https://api.openai.com/v1/images/generations',
        '默认请求');
    await rejects(() => send('save', {'openaiBaseUrl': base}));
    for (final invalid in [
      '//bad.example/a',
      '../edit',
      'http://bad.example',
      '/edit?key=1',
      '/a#b'
    ]) {
      await rejects(() => send('save', {'editPath': invalid}));
    }
    final cfg = await send('save', {
      'openaiBaseUrl': '$base/',
      'allowHttp': true,
      'openai': fakeKey,
      'modelsPath': 'catalog',
      'generatePath': '/create',
      'editPath': '/retouch',
      'textPath': '/writer',
      'text': 'writer:demo',
      'image': 'artist/v2',
      'mode': 'creative'
    });
    check(
        !jsonEncode(cfg).contains(fakeKey) &&
            !jsonEncode(db.actorAiSettings).contains(fakeKey),
        '密钥脱敏');
    await rejects(
        () => send('save', {'openaiBaseUrl': 'https://example.org/v1'}));
    await rejects(() => send('save',
        {'openaiBaseUrl': 'https://user:pw@example.org', 'openai': fakeKey}));
    await db.close();
    await db.open();
    final current = await send('settings');
    check(
        current['openaiBaseUrl'] == base &&
            current['generatePath'] == '/create',
        '配置持久化');
    await send('test', {'kind': 'image'});
    check(calls.single == 'GET /proxy/v1/catalog', '只检查模型');
    final saved = {...connection, 'version': cfg['version']};
    await rejects(
        () => send('models', {...saved, 'openaiBaseUrl': '$base/other'}));
    await rejects(() => send('models', {...saved, 'allowHttp': false}));
    await rejects(() => send('models', {...saved, 'version': 'old'}));
    await rejects(() =>
        send('models', {...saved, 'modelsPath': '//evil.example/secret'}));
    check(calls.length == 1, '连接校验失败不转发已保存的密钥');
    check(
        jsonEncode(await send('models', saved)) == jsonEncode(draft) &&
            (await send('settings'))['version'] == cfg['version'],
        '已保存的密钥只用于原地址');
    await rejects(
        () => send('trial', {'kind': 'image', 'version': cfg['version']}));
    final trial = {'confirmed': true, 'version': cfg['version']};
    await send('trial', {...trial, 'kind': 'text'});
    final sample = await send('trial', {...trial, 'kind': 'image'});
    check(
        sample['preview'] == photo &&
            jsonDecode(bodies.last)['quality'] == 'low' &&
            calls.length == 4 &&
            !bodies[2].contains('reasoning'),
        '单次低画质试用');
    final file = await art.saveManagedAsset(
        assetId: 'original',
        mimeType: 'image/jpeg',
        bytes: base64Decode(photo));
    db.addManagedAsset(
        id: 'original',
        purpose: 'actor_photo',
        fileName: file,
        mimeType: 'image/jpeg');
    final a = db.createActor(stageName: '样例', photoAssetId: 'original');
    worker.start();
    final result = await run(a.id);
    check(
        calls.last == 'POST /proxy/v1/retouch' &&
            bodies.last.contains('name="image[]"') &&
            bodies.last.contains('artist/v2'),
        '参考图编辑接口');
    check(db.actorUsage(result['id']).every((row) => row['state'] == 'unknown'),
        '中转费用未知');
    await send('save', {
      'textProtocol': 'chat',
      'useReference': false,
      'reasoningEffort': 'medium'
    });
    final other = db.createActor(stageName: '样例二', photoAssetId: 'original');
    final second = await run(other.id);
    check(
        jsonDecode(bodies[bodies.length - 2])['messages'] != null &&
            jsonDecode(bodies[bodies.length - 2])['reasoning_effort'] ==
                'medium' &&
            !bodies.last.contains('reasoning') &&
            db.actorUsage(second['id']).first['usage']['input'] == 15,
        '聊天协议与用量');
    check(
        calls.last == 'POST /proxy/v1/create' &&
            !bodies.last.contains('image[]'),
        '关闭参考图');
    final adjusted = await send('save', {
      'textProtocol': 'responses',
      'text': 'gpt-6.3-astra',
      'reasoningEffort': 'high',
      'mode': 'photo'
    });
    await send('trial',
        {'kind': 'text', 'version': adjusted['version'], 'confirmed': true});
    check(
        jsonDecode(bodies.last)['reasoning']['effort'] == 'high' &&
            !bodies.last.contains('web_search'),
        '普通试发也使用强度，不用搜索');
    final astra = db.createActor(stageName: '联网样例', photoAssetId: 'original');
    score = 165;
    final beforeSearch = calls.length;
    await run(astra.id);
    final search = jsonDecode(bodies.last) as Map;
    check(
        calls.length == beforeSearch + 1 &&
            calls.last == 'POST /proxy/v1/writer' &&
            search['model'] == 'gpt-6.3-astra' &&
            !search.containsKey('max_tool_calls') &&
            search['tools'].single['type'] == 'web_search' &&
            search['tool_choice'] == 'required' &&
            search['reasoning']['effort'] == 'high' &&
            search['store'] == false,
        '正式联网查询应省略 max_tool_calls，保留联网检索和推理强度');
    final count = calls.length;
    rejection = jsonEncode({
      'error': {
        'code': 'unsupported_parameter',
        'param': 'max_tool_calls',
        'message': '$fakeKey private-prompt https://secret.example/',
        'details': {'key': fakeKey}
      }
    });
    final failActor = db.createActor(stageName: '缺少照片');
    final failId = worker.existing(failActor.id, {});
    for (var i = 0;
        i < 200 && db.actorJob(failId)!['status'] != 'failed';
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final detail = await send('detail', {'id': failId});
    final record = jsonEncode(detail);
    check(
        detail['status'] == 'failed' &&
            calls.length == count + 1 &&
            jsonDecode(bodies.last)['reasoning']['effort'] == 'high' &&
            bodies.last.contains('web_search') &&
            detail['errors']['text'].contains('联网检索资料 · Responses') &&
            detail['errors']['poster'].contains('查找真实写真') &&
            detail['usage'].single['usage']['status'] == 400 &&
            record.contains('unsupported_parameter') &&
            record.contains('max_tool_calls') &&
            !record.contains(fakeKey) &&
            !record.contains('private-prompt') &&
            !record.contains('secret.example'),
        '正式任务分步骤显示 400，脱敏且不重试');
    for (final body in [
      jsonEncode({
        'error': {
          'code': fakeKey,
          'param': fakeKey,
          'message': '$fakeKey private-prompt'
        }
      }),
      '<html>$fakeKey</html>',
      'x' * 18000,
      jsonEncode({
        'error': {
          'message': "Unsupported parameter: 'reasoning.effort' $fakeKey"
        }
      }),
    ]) {
      rejection = body;
      try {
        await send('trial', {
          'kind': 'text',
          'version': adjusted['version'],
          'confirmed': true
        });
        throw StateError('预期试发被拒');
      } on ArgumentError catch (e) {
        final hint = e.message.toString();
        check(
            hint.contains('试发文本 · Responses') &&
                hint.contains('HTTP 400') &&
                !hint.contains(fakeKey) &&
                !hint.contains('private-prompt') &&
                (body.contains('reasoning.effort')
                    ? hint.contains('跟随模型')
                    : hint.contains('未取得可显示')),
            '上游异常、长响应与只含消息的错误安全降级');
      }
    }
    rejection = null;
    await send('save', {'modelsPath': 'redirect'});
    await rejects(() => send('test', {'kind': 'image'}));
    check(calls.last == 'GET /proxy/v1/redirect', '禁止重定向');
    final capped = await send('save', {'limit': 0.01});
    await rejects(() => send('trial',
        {'kind': 'image', 'confirmed': true, 'version': capped['version']}));
    check(calls.last == 'GET /proxy/v1/redirect', '测试受预算限制');
    final ds = await send(
        'save', {'textProvider': 'deepseek', 'text': 'deepseek-flash'});
    check(
        ActorAiEndpoint(ds, image: false).uri().host == 'api.deepseek.com' &&
            ActorAiEndpoint(ds, image: true).uri().host == '127.0.0.1',
        '独立服务商');
    stdout.writeln('actor_ai_relay_test PASS');
  } finally {
    worker.stop();
    await server.close(force: true);
    await db.close();
    await dir.delete(recursive: true);
  }
}
