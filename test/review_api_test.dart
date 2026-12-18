import 'scrape_api_test.dart' show request;
import 'dart:io';

import '../lib/mujing_nas.dart';
import 'scrape_service_test.dart' show expect;

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('mujing-review-api-');
  final media = await Directory('${temp.path}/media').create();
  final library = NasLibraryDatabase('${temp.path}/data');
  final server = NasHealthServer(
      NasConfig(
          bindHost: '127.0.0.1',
          port: 0,
          serverName: 'Test',
          advertiseUrl: null,
          pairingCode: 'test-pairing-code',
          fixtureMediaRelativePath: null,
          mediaRootName: '测试盘',
          scanOnStart: false,
          dataDir: '${temp.path}/data',
          mediaDir: media.path,
          timezone: 'Asia/Shanghai'),
      libraryDatabase: library);
  try {
    await server.start();
    final base = Uri.parse('http://127.0.0.1:${server.port}');
    final info = await request(base, 'GET', '/api/v1/server-info');
    final data = info.$2['data'] as Map;
    expect(
        (data['capabilities'] as Map)['builtinScraping'] == false &&
            (data['capabilities'] as Map)['sourceReview'] == true,
        '默认停用旧采集');
    Future<String> pair(String scope) async {
      final session = await request(base, 'POST', '/api/v1/pairing/sessions',
          body: {'serverId': data['serverId'], 'requestedScope': scope});
      final id = (session.$2['data'] as Map)['pairingSessionId'];
      final result = await request(
          base, 'POST', '/api/v1/pairing/sessions/$id/confirm',
          body: {'pairingPassword': 'test-pairing-code'});
      return (result.$2['data'] as Map)['accessToken'] as String;
    }

    final viewer = await pair('viewer'), admin = await pair('admin');
    const path = '/api/v1/admin/scraping/review';
    final aiBody = {'action': 'actorAi', 'op': 'settings'};
    expect(data['capabilities']['actorAi'] == true, '声明 AI 能力');
    expect(
        (await request(base, 'POST', path, body: aiBody, token: viewer)).$1 ==
            403,
        '禁止浏览端使用队列');
    final settings = await request(base, 'POST', path,
        body: {...aiBody, 'op': 'save', 'openai': 'test-value-000'},
        token: admin);
    expect(
        settings.$2['data']['text'] == 'gpt-6-luna' &&
            settings.$2['data']['modelCatalog'] == true &&
            settings.$2['data']['reasoningEffort'] == 'default' &&
            settings.$2['data']['reasoningOptions']['gpt-6.3-astra']
                .contains('high') &&
            settings.$2['data']['mode'] == 'photo' &&
            settings.$2['data']['deepseek'] == '' &&
            !settings.$2.toString().contains('test-value-000'),
        '加密配置及脱敏响应');
    final modelRequest = {
      ...aiBody,
      'op': 'models',
      'provider': 'openai',
      'version': settings.$2['data']['version'],
      'openaiBaseUrl': 'https://changed.example/v1',
      'modelsPath': '/models'
    };
    expect(
        (await request(base, 'POST', path, body: modelRequest, token: viewer))
                .$1 ==
            403,
        '非管理端无权获取模型列表');
    final lookup =
        await request(base, 'POST', path, body: modelRequest, token: admin);
    expect(
        lookup.$2['data']['problem'].contains('获取模型列表') &&
            !lookup.$2.toString().contains('test-value-000'),
        '获取模型列表验证地址且返回脱敏错误');
    final jobs = await request(base, 'POST', path,
        body: {...aiBody, 'op': 'list'}, token: admin);
    expect(jobs.$2['data']['jobs'].isEmpty, '管理员查看共享队列');
    await File('${media.path}/TEST-001.mp4').writeAsBytes([1, 2]);
    await File('${media.path}/TEST-001.nfo').writeAsString(
        '<movie><title>样例标题</title><actor><name>样例</name></actor></movie>');
    await library.scanConfiguredRoot(
        rootName: '测试盘',
        containerPath: media.path,
        mediaService:
            NasMediaService(mediaDir: media.path, fixtureRelativePath: null),
        metadataProbe: NasMediaMetadataProbe(
            runner: (a, b) async =>
                ProcessResult(1, 0, '{"streams":[],"format":{}}', '')));
    final movie = library.listMovies().single;
    final body = {'action': 'current', 'movieId': movie.id};
    expect((await request(base, 'POST', path, body: body)).$1 == 401, '匿名禁止');
    expect(
        (await request(base, 'POST', path, body: body, token: viewer)).$1 ==
            403,
        'viewer 禁止');
    expect(
        (await request(base, 'POST', '/api/v1/admin/scraping/jobs',
                    body: {'kind': 'actors'}, token: admin))
                .$1 ==
            503,
        '不能开启旧队列');
    final current = await request(base, 'POST', path, body: body, token: admin);
    expect(current.$2['data']['current']['id'] == movie.id, '当前影片');
    final preview = await request(base, 'POST', path,
        body: {...body, 'action': 'movie', 'source': 'mdcng'}, token: admin);
    final record = preview.$2['data'];
    expect(
        record['fields']?['title'] == '样例标题' &&
            !record.toString().contains(media.path),
        'NFO 预览与路径隔离 $record');
    final applied = await request(base, 'POST', path,
        body: {
          ...body,
          'action': 'apply',
          'fields': ['title'],
          'overwrite': ['title'],
          'token': record['token']
        },
        token: admin);
    expect(
        applied.$2['data']['current']?['title'] == '样例标题' &&
            library.listActors().isEmpty,
        '只保存选择的字段');
    stdout.writeln('review_api_test: PASS');
  } finally {
    await server.stop();
    await temp.delete(recursive: true);
  }
}
