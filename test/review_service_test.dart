import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../lib/mujing_nas.dart';
import '../lib/src/review_catalog.dart';
import '../lib/src/review_service.dart';

void check(bool ok, String what) {
  if (!ok) throw StateError(what);
}

Future<void> rejects(Future<dynamic> Function() run) async {
  try {
    await run();
  } on ArgumentError {
    return;
  }
  throw StateError('预期拒绝');
}

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('review-');
  final media = await Directory('${temp.path}/media').create();
  final db = NasLibraryDatabase(temp.path);
  final calls = <Uri>[];
  final catalog = ReviewCatalog(loader: (uri) async {
    calls.add(uri);
    if (uri.path.endsWith('.png'))
      return base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    String raw;
    if (uri.path.startsWith('/api/v1/works/')) {
      raw = jsonEncode({
        'code': 'TEST-001',
        'title': '新标题',
        'cover_url': 'https://javtool.com/cover.png',
        'series': '库中无此系列',
        'maker': '独立制作商',
        'label': '测试厂牌',
        'actresses': ['测试名'],
        'actors': ['男演员']
      });
    } else if (uri.path.startsWith('/zh-hans/titles')) {
      raw =
          '<span class="work-code-value">TEST-001</span><dt>片名</dt><dd>第二个标题</dd><dt>演员</dt><dd><a href="/zh-hans/people/pabc">测试名</a></dd><a href="/zh-hans/people/pother">推荐</a>';
    } else if (uri.path == '/api/v1/actors') {
      if (uri.queryParameters['q'] == '小湊よつ葉') {
        return Uint8List.fromList(utf8.encode(jsonEncode({
          'items': [
            {'id': 'variant', 'original_name': '小湊よつ葉'}
          ]
        })));
      }
      if (uri.queryParameters['q'] == '独立名')
        return Uint8List.fromList(utf8.encode(jsonEncode({
          'items': [
            {
              'id': 2,
              'original_name': '独立名',
              'profile_image_url': '/avatar.png'
            }
          ]
        })));
      raw = jsonEncode({
        'items': [
          {
            'id': 'jt1',
            'localized_name': '中文名',
            'original_name': '测试名',
            'metadata': {
              'roman_name': 'One Two',
              'agency': '测试事务所',
              'exclusive_maker': '测试专属厂商',
              'cup': 'f',
              'bust_cm': 93,
              'waist_cm': 59.0,
              'hip_cm': '88'
            }
          }
        ]
      });
    } else if (uri.path == '/zh-hans/people') {
      raw =
          '<a class="directory-person-card" href="/zh-hans/people/pabc"><h2>测试名</h2></a>';
    } else if (uri.path == '/zh-hans/people/pabc') {
      raw =
          '<h1>测试名</h1><div class="person-gallery"><img src="/regular.jpg" alt="头像"><img src="/portrait.jpg" alt="グラビア"><img src="https://outside.invalid/image.jpg"></div><img src="/unrelated.jpg"><dt>身高</dt><dd>165 cm</dd><dt>出生年月日</dt><dd>1991-03-05</dd><dt>三围（胸／腰／臀）</dt><dd>90（F）/58/89</dd><dt>出道作品</dt><dd>首部影片</dd><dt>所属事务所</dt><dd>测试事务所</dd>';
    } else {
      throw StateError('意料外的请求 $uri');
    }
    return Uint8List.fromList(utf8.encode(raw));
  });
  try {
    for (final code in ['TEST-001', 'TEST-002']) {
      await File(media.path + '/$code.mp4').writeAsBytes([1, 2]);
    }
    await db.open();
    await db.scanConfiguredRoot(
        rootName: 'test',
        containerPath: media.path,
        mediaService:
            NasMediaService(mediaDir: media.path, fixtureRelativePath: null),
        metadataProbe: NasMediaMetadataProbe(
            runner: (a, b) async =>
                ProcessResult(1, 0, '{"streams":[],"format":{}}', '')));
    final movie = db.listMovies().first, other = db.listMovies().last;
    final id = movie.id;
    final service = ReviewService(db, NasArtworkService(temp.path),
        catalog: catalog,
        readNfo: (mid, ep) async => {
              'fields': <String, dynamic>{'title': '本地标题'},
              'hash': '0123456789',
              'file': 'x.nfo',
              'episodeId': db.episodesForMovie(mid).first.id,
              'cast': [],
              'tags': []
            });
    Future<ReviewMap> send(String action, [ReviewMap args = const {}]) =>
        service.handle({'action': action, 'movieId': id, ...args});
    await send('current');
    check(calls.isEmpty, '不预取');
    await rejects(() => catalog.fetch(Uri.parse('https://invalid.example/')));
    final p = await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    check(p['cast'].length == 1 && calls.length == 1, '仅女演员');
    await rejects(() => send('apply', {
          'token': p['token'],
          'fields': ['title']
        }));
    final search = await send('search', {'source': 'both', 'query': 'One Two'});
    final args = {
      'candidates': [for (final row in search['items']) row['token']]
    };
    final person = await send('person', args);
    final portraitProfile = await catalog.person('pabc', portraits: true);
    final portraits = portraitProfile['portraits'] as List;
    check(
        portraits.length == 2 &&
            portraits.first['url'] == 'https://avpeek.com/portrait.jpg' &&
            portraits.first['preferred'] == true &&
            portraits.last['preferred'] == false &&
            !(await catalog.person('pabc')).containsKey('portraits'),
        '只筛人物写真，拒绝站外和无关图片，非 AI 流程不增加候选字段');
    check(
        person['missingFields'].contains('debutDescription') &&
            !person['missingFields'].contains('measurements') &&
            !person['missingFields'].contains('birthMonth') &&
            person['fields']['debutDescription'] == null &&
            !person['conflicts'].contains('measurements') &&
            person['fields']['measurements'] == 'B93 / W59 / H88',
        '不将出道作品用作动机，三围不同保留第一组完整值');
    check(
        person['fields']['heightCm'] == 165 &&
            person['fields']['stageName'] == '中文名',
        '资料合并');
    for (final profile in [
      person['fields'],
      person['profiles']['avpeek'],
      person['profiles']['javtool']
    ]) {
      check(
          profile['bodyType'] == 'F 罩杯' &&
              profile['measurements'] ==
                  (profile['source'] == 'avpeek'
                      ? 'B90 / W58 / H89'
                      : 'B93 / W59 / H88') &&
              !profile.containsKey('cup') &&
              !profile.containsKey('agency') &&
              !profile.containsKey('exclusiveMaker'),
          '两站只输出身材，忽略事务所与专属厂商');
    }
    final choice = {
      'index': 0,
      'person': person['person'],
      'values': person['fields'],
      'female': true,
      'confirmed': true
    };
    final apply = {
      'token': p['token'],
      'fields': ['title'],
      'overwrite': ['title'],
      'cast': [choice]
    };
    check(db.listActors().isEmpty, '预览不写库');
    await rejects(() => send('apply', {
          ...apply,
          'cast': [
            {...choice, 'confirmed': false}
          ]
        }));
    check(db.listActors().isEmpty, '尚未确认');
    await rejects(() => send('apply', {...apply, 'movieId': other.id}));
    await rejects(() => send('apply', {
          ...apply,
          'fields': ['title', 'series'],
          'poster': true,
          'images': ['cover']
        }));
    check(
        db.listActors().isEmpty &&
            db.reviewBindings().isEmpty &&
            db.findMovie(id)!.title == movie.title &&
            db.carouselImagesForMovie(id).isEmpty,
        '演员、来源绑定和影片资料一起回滚');
    await send('apply', {
      ...apply,
      'poster': true,
      'images': ['cover']
    });
    check(
        db.findMovie(id)!.posterFileName != null &&
            db.carouselImagesForMovie(id).length == 1,
        '可选保存封面和图库');
    final a = db.listActors().single;
    check(
        a.movieCount == 1 &&
            a.gender == 'female' &&
            a.heightCm == 165 &&
            a.bodyType == 'F 罩杯' &&
            a.measurements == 'B93 / W59 / H88' &&
            a.cup == null &&
            db.actorsForMovie(other.id).isEmpty,
        '只关联当前影片');
    check(db.findMovie(id)!.title == '新标题' && db.reviewBindings().length == 2,
        '来源绑定');
    await rejects(() => send('apply', apply));
    await rejects(() => send('saveActor', choice));
    final named =
        await send('search', {'source': 'javtool', 'query': 'Two One'});
    check(named['local'].length == 1, '罗马音反查');
    final av = await send('movie', {'source': 'avpeek', 'query': 'TEST-001'});
    check(
        av['cast'].length == 1 && av['cast'][0]['matches'][0]['bound'] == true,
        '不解析推荐');
    await send('apply', {
      'token': av['token'],
      'fields': ['title'],
      'overwrite': ['title']
    });
    check(db.findMovie(id)!.title == '第二个标题', '跨来源覆盖');
    final nfo = await send('movie', {'source': 'mdcng'});
    await send('apply', {
      'token': nfo['token'],
      'fields': ['title'],
      'overwrite': ['title']
    });
    check(
        db.findMovie(id)!.title == '本地标题' && db.actorsForMovie(id).length == 1,
        '仅勾选项变更');
    check(db.findMovie(other.id)!.title == other.title, '历史影片不变');
    final stale =
        await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    final fresh =
        await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    await send('apply', {...apply, 'token': fresh['token'], 'cast': []});
    await rejects(
        () => send('apply', {...apply, 'token': stale['token'], 'cast': []}));
    check(calls.where((u) => u.path.startsWith('/api/v1/works')).length == 1,
        '缓存');
    final only = await send('search', {'source': 'javtool', 'query': '独立名'});
    final profile = await send('person', {
      'candidates': [only['items'].single['token']]
    });
    final saved = await send('saveActor', {
      'person': profile['person'],
      'female': true,
      'confirmed': true,
      'values': profile['fields'],
      'usePhoto': true
    });
    final standalone = db.findActor(saved['actorId'])!;
    check(standalone.movieCount == 0 && standalone.photoAssetId != null,
        '独立演员保存头像且无影片关联');
    final lookup = await send('search', {'source': 'javtool', 'query': '独立名'});
    final row = lookup['local'].single;
    final test =
        await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    final link = {
      'index': 0,
      'actorId': standalone.id,
      'localToken': row['localToken']
    };
    await rejects(() => send('apply', {
          'token': test['token'],
          'cast': [link]
        }));
    await send('apply', {
      'token': test['token'],
      'cast': [
        {...link, 'female': true}
      ],
      'images': ['cover']
    });
    check(
        db.findActor(standalone.id)!.updatedAt == standalone.updatedAt &&
            db.actorsForMovie(id).length == 2 &&
            db.actorsForMovie(other.id).isEmpty &&
            db.carouselImagesForMovie(id).length == 1,
        '复用演员不改档案和其他影片，重复图片不再添加');
    final source =
        await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    final identity = {
      'token': source['token'],
      'source': 'javtool',
      'query': 'TEST-001'
    };
    await rejects(() => send('apply', {
          ...identity,
          'source': 'avpeek',
          'fields': ['maker']
        }));
    await rejects(() => send('apply', {
          ...identity,
          'query': 'TEST-999',
          'fields': ['maker']
        }));
    final maker = await send('apply', {
      ...identity,
      'fields': ['maker', 'label']
    });
    check(
        maker['notice'] != null &&
            db.listPublishers().isEmpty &&
            db.reviewMovieDetails(id)['label'] == '测试厂牌',
        '无档案时仍能保存制作商原文和独立厂牌');
    final profiles = await send('movie', {
      'source': 'javtool',
      'query': 'TEST-001',
      'reuseToken': source['token']
    });
    final confirm = {
      'fields': ['publisher', 'series', 'maker'],
      'createMissingProfiles': true,
      'token': profiles['token']
    };
    await rejects(() => send('apply', confirm));
    await send('apply', {...confirm, 'useMakerAsPublisher': true});
    final company = db.listPublishers().single, series = db.listSeries().single;
    check(
        series.publisherId == company.id &&
            db.findMovie(id)!.seriesId == series.id &&
            db.findMovie(id)!.publisherId == company.id,
        '创建发行商与系列');
    final again =
        await send('movie', {'source': 'javtool', 'query': 'TEST-001'});
    await send('apply',
        {...confirm, 'token': again['token'], 'useMakerAsPublisher': true});
    check(db.listPublishers().length == 1 && db.listSeries().length == 1,
        '查重并复用');
    final original =
        db.createActor(stageName: '小凑よつ叶', translatedName: '小凑よつ叶');
    check(db.listActors(query: '小湊よつ葉').single.id == original.id, '管理页命中简繁混写');
    final lookupVariant =
        await send('search', {'source': 'javtool', 'query': '小湊よつ葉'});
    check(
        lookupVariant['local'].single['variantMatch'] == true &&
            lookupVariant['local'].single['actorId'] == original.id,
        '本地查重兼容两处不同写法');
    final variantPreview = await send('person', {
      'candidates': [lookupVariant['items'].single['token']]
    });
    check(variantPreview['matches'].single['actorId'] == original.id,
        '档案预览命中简体名');
    await rejects(() => send('saveActor', {
          'person': variantPreview['person'],
          'values': variantPreview['fields'],
          'confirmed': true,
          'female': true
        }));
    check(db.listActors(query: '小凑よつ叶').length == 1, '未排除重名不创建');
    final alternate = db.createActor(
        stageName: '其他艺名',
        aliases: ['旧名、小湊よつ葉'],
        romanizedName: 'Example Name');
    final two = await send('search', {'source': 'javtool', 'query': '小凑よつ叶'});
    check(
        two['local'].length == 2 && db.findActor(alternate.id)!.movieCount == 0,
        '别名匹配保留所有候选，不自动合并或关联');
    check(db.listActors(query: 'Name Example').single.id == alternate.id,
        '演员管理支持罗马字反序');
    print('review service passed');
  } finally {
    await db.close();
    for (var i = 0; i < 5; i++) {
      try {
        if (await temp.exists()) await temp.delete(recursive: true);
        break;
      } on FileSystemException {
        if (i == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }
}
