import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lib/mujing_nas.dart';
import '../lib/src/review_catalog.dart';
import '../lib/src/brand_logos.dart';
import '../lib/src/review_service.dart';
import 'actor_ai_test.dart' show FakeProvider;
import 'review_service_test.dart' show check, rejects;

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('company-ai-');
  final db = NasLibraryDatabase(dir.path);
  final art = NasArtworkService(dir.path);
  final provider = FakeProvider()
    ..fields = {
      'companyOriginalName': '原名候选',
      'companyWebsite': 'https://brand.example/',
      'countryRegion': '日本',
      'companySummary': '测试简介',
      'foundedDate': '2001-02-29',
      'seriesOriginalName': '試験シリーズ',
      'seriesTranslation': '测试系列',
      'seriesReleaseDate': '2009-04',
    };
  final catalog = ReviewCatalog(loader: (uri) async {
    if (uri.toString() == officialBrandSite('SODクリエイト')) {
      return utf8.encode('''<script type="application/ld+json">
        {"@graph":[
          {"@type":"Organization","name":"Other","url":"https://corporate.sod.co.jp/","brand":{"@type":"Brand","name":"Wrong"}},
          {"@type":"Organization","name":"SODクリエイト株式会社","url":"https://corporate.sod.co.jp/","brand":[{"@type":"Brand","name":"Test Label"}]}
        ]}</script>''');
    }
    if (uri.path == '/api/v1/works/test-999')
      return utf8.encode(jsonEncode({
        'code': 'TEST-999',
        'maker': 'SODクリエイト',
        'label': 'Test Label',
        'maker_logo_url': '/logo.png',
        'label_logo_url': '/damaged.png'
      }));
    if (uri.path == '/damaged.png')
      return Uint8List.fromList([255, 216, 255, 1]);
    if (uri.path == '/zh-hans/titles/test-999') return utf8.encode('''
      <span class="work-code-value">TEST-999</span>
      <dl><dt>制作商</dt><dd>OTHER</dd><dt>发行商</dt>
      <dd><a href="/zh-hans/labels/test">Test Label</a></dd></dl>''');
    if (uri.path == '/zh-hans/labels/test') return utf8.encode('''
      <main><section><h1>Test Label</h1><img data-entity-image data-src="/logo.png" src="/blank.gif"></section></main>
      <script type="application/ld+json">{"@type":"Organization","name":"Site","logo":"/site.png"}</script>''');
    if (uri.path == '/logo.png' ||
        uri.toString() == officialBrandLogo('SODクリエイト')) {
      return base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAEAAAAAgCAYAAACinX6EAAAA6klEQVR4nOWXSQqFMBBEK+/+d/bzF4KIQ4Ye1LyFoCZdVQ2apCzSoomhSEUTw/8yaxOKVNjeaCLWvBw9/DrbnFy9/CL7fNQM+gpHuWgZ/GbO8tAz6W1c5WBk8hu4849FkadS4xvLYk+i1i8eRbNp8Yln8Qxa/REhEkWPLyLFPOn1Q4aoNSM+yBS3YFSfJ5jI1MXGSnwTrPSQIVFNsNRBxng3wbo+csCrCR51kRPWZr2aihyxMu35WSFnRs17/1NQAL0hIlYVFERrmKglFQVSGypyU4WCuQsXvaNECZyFzDhTEC24sg+bdaD6AW+bArheHTDmAAAAAElFTkSuQmCC');
    }
    if (uri.path.contains('/actors'))
      return Uint8List.fromList(utf8.encode('{"items":[]}'));
    if (uri.path == '/zh-hans/people')
      return Uint8List.fromList(utf8.encode('<body></body>'));
    if (uri.path.endsWith('/test-456'))
      return Uint8List.fromList(utf8.encode(
          '{"code":"TEST-456","maker":"BETA","maker_logo_url":"/logo.png"}'));
    if (!uri.path.contains('/works/')) throw StateError('意外访问');
    return Uint8List.fromList(utf8.encode(jsonEncode({
      'code': 'TEST-123',
      'title': '示例',
      'published_on': '2020-02-03',
      'maker': 'ALPHA',
      'label': 'ALPHA STAR',
      'series': '试验',
      'maker_logo_url': '/logo.png',
      'label_logo_url': 'https://other.invalid/logo.png',
    })));
  });
  final service = ReviewService(db, art,
      catalog: catalog, aiProvider: provider, readNfo: (_, __) async => {});
  final worker = service.ai;
  Future<ReviewMap> send(String op, [ReviewMap b = const {}]) =>
      worker.handle({'op': op, ...b});
  ReviewMap ref(String id) =>
      {'id': id, 'version': db.actorJob(id)!['version']};
  Future<ReviewMap> wait(String id, String expected) async {
    for (var i = 0; i < 1000; i++) {
      final j = db.actorJob(id)!;
      if (j['status'] == expected) return j;
      if (!['queued', 'running'].contains(j['status']))
        throw StateError('期望 $expected，得到 ${j["status"]}，${j["step"]}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw StateError('超时');
  }

  try {
    await db.open();
    final cat = db.createCategory('样例');
    final mid = db.createEmptySeries(title: '示例', categoryId: cat.id).id;
    final maker = db.createPublisher(
        displayName: 'ALPHA', originalName: 'ALPHA STAR', countryRegion: '保留');
    Future<void> apply(
        {List<String> fields = const [
          'publisher',
          'maker',
          'label',
          'series'
        ]}) async {
      final preview = await service.handle({
        'action': 'movie',
        'movieId': mid,
        'query': 'TEST-123',
        'source': 'javtool'
      });
      await service.handle({
        'action': 'apply',
        'movieId': mid,
        'token': preview['token'],
        'fields': fields,
        'useMakerAsPublisher': true,
        'createMissingProfiles': true,
        'createLabels': true
      });
    }

    await apply();
    final label = db.reviewCompanyId('ALPHA STAR')!,
        series = db.listSeries().single;
    check(
        db.listPublishers().length == 2 &&
            label != maker.id &&
            series.publisherId == maker.id,
        '厂牌不按别名归并');
    check(
        db
            .movieCompanies(mid)
            .any((e) => e['role'] == 'label' && e['id'] == label),
        '厂牌关联');
    final relation = db.brandRelations(label).single;
    check(
        relation['maker'] == maker.id &&
            relation['state'] == 'candidate' &&
            relation['works'] == 1 &&
            !relation['linked'],
        '共同署名只提示候选');
    Future<void> decide(Map pair, bool link) async {
      await send('brandRelation', {
        'maker': pair['maker'],
        'label': pair['label'],
        'relationVersion': pair['version'],
        'link': link,
      });
    }

    await decide(relation, true);
    final confirmed = db.brandRelations(maker.id).single;
    check(
        confirmed['label'] == label &&
            confirmed['linked'] &&
            confirmed['state'] == 'manual',
        '主牌详情可查看已关联子牌');
    await decide(confirmed, false);
    check(
        db.brandRelations(label).single['state'] == 'detached' &&
            db.movieCompanies(mid).length == 2,
        '解除不删除影片署名');
    final jobs = db.actorJobs();
    check(
        jobs.length == 3 &&
            (await send('list'))['jobs'].isEmpty &&
            (await send('list', {'includeCompanies': true}))['jobs'].length ==
                3,
        '兼容旧版列表');
    String auto(String name) =>
        jobs.singleWhere((j) => j['name'] == name)['id'];
    await apply();
    check(db.actorJobs().length == 3, '排队去重');
    db.updatePublisher(label, {'country_region': '人工'});
    db.updatePublisher(label, {'country_region': null});
    db.updatePublisher(label, {'original_name': '人工原名'});
    await send('save', {'openai': 'fixture-only', 'deepseek': 'fixture-only'});
    worker.start();
    final mainJob = await wait(auto('ALPHA'), 'applied');
    final subJob = await wait(auto('ALPHA STAR'), 'applied');
    final seriesJob = await wait(auto('试验'), 'applied');
    final a = db.findPublisher(maker.id)!, b = db.findPublisher(label)!;
    check(
        a.logoAssetId != null &&
            a.logoAssetId != b.logoAssetId &&
            b.logoAssetId != null &&
            mainJob['posterSource'] == 'logo' &&
            subJob['posterSource'] == 'wordmark',
        '独立标志与本地字标 ${mainJob["posterSource"]}');
    check(
        a.countryRegion == '保留' &&
            a.originalName == 'ALPHA STAR' &&
            a.foundedDate == null &&
            db.companyInfo(a.id)['companySummary'] == '测试简介',
        '只补空缺，拒绝无效日期');
    check(b.countryRegion == null && b.originalName == '人工原名', '保留排队后的人工修改及改回');
    final s = db.findSeries(series.id)!;
    check(
        s.originalName == '試験シリーズ' &&
            s.translatedName == '测试系列' &&
            s.releaseDate == '2009-04' &&
            seriesJob['poster'] == null,
        '系列日期与影片独立');
    await apply();
    check(
        db.actorJobs().length == 3 &&
            provider.text == 3 &&
            provider.pictures == 0,
        '未查到的资料不重复请求');
    await send('delete', ref(subJob['id']));
    await apply(fields: ['label']);
    check(
        db.actorJob(subJob['id']) == null &&
            db.actorJobs().length == 2 &&
            db.isBrandPoster(b.logoAssetId!) &&
            db.findPublisher(label)!.logoAssetId == b.logoAssetId &&
            db.movieCompanies(mid).any((e) => e['id'] == label) &&
            provider.text == 3,
        '删除后保留厂牌关联、品牌海报来源与自动补缺去重');
    db.updatePublisher(a.id, {'founded_date': '1999'});
    await apply(fields: ['publisher']);
    check(
        db.findPublisher(a.id)!.logoAssetId == a.logoAssetId &&
            db.actorJobs().length == 2,
        '保留已有海报');
    db.updateCompanyFields(a.id, {'companySummary': '手动修改'}, series: false);
    await rejects(() => send('undo', ref(mainJob['id'])));
    check(
        db.companyInfo(a.id)['companySummary'] == '手动修改' &&
            db.findPublisher(a.id)!.logoAssetId == a.logoAssetId,
        '自动补缺无需撤销');
    Future<String> enqueue(String id, ReviewMap options) async =>
        (await send('enqueueCompany', {
          'ids': [id],
          ...options
        }))['ids']
            .single;
    final manual = await enqueue(a.id, {'full': true});
    final ready = await wait(manual, 'ready');
    check(ready['posterSource'] == 'logo', '手动重做保留来源标志');
    final item = {
      ...ref(manual),
      'type': 'publisher',
      'publisherId': a.id,
      'selected': ['companySummary'],
      'edits': {'companySummary': '勾选修改'}
    };
    final preview = await send('batchReview', {
      'items': [ref(manual)]
    });
    check(preview['jobs'].single['publisherId'] == a.id, '批量预览');
    Future<ReviewMap> submit(ReviewMap data) => send('batchApply', {
          'items': [data]
        });
    check(
        (await submit({...item, 'publisherId': label}))['failures'].length == 1,
        '不能跨厂商应用');
    check(
        (await submit(item))['changed'].length == 1 &&
            db.companyInfo(a.id)['companySummary'] == '勾选修改' &&
            db.findPublisher(a.id)!.logoAssetId == a.logoAssetId,
        '仅应用勾选字段');
    await send('apply', {
      ...ref(manual),
      'selected': ['photoAssetId']
    });
    check(
        db.findPublisher(a.id)!.logoAssetId == ready['poster'] &&
            db.companyInfo(a.id)['companySummary'] == '勾选修改' &&
            db.actorJob(manual)!['after'].length == 2,
        '从同一厂商记录补选海报，不重复写入资料');
    final sj = await enqueue(series.id, {'series': true, 'full': true});
    await wait(sj, 'ready');
    db.updateSeries(series.id, {'translated_name': '人工译名'});
    final attempt = await submit({
      ...ref(sj),
      'type': 'publisher',
      'publisherId': a.id,
      'seriesId': series.id,
      'selected': ['seriesTranslation'],
      'edits': {'seriesTranslation': '候选译名'}
    });
    check(
        attempt['failures'].length == 1 &&
            db.findSeries(series.id)!.translatedName == '人工译名',
        '系列冲突');
    await rejects(
        () => enqueue(series.id, {'series': true, 'posterOnly': true}));
    final poster = await enqueue(label, {'posterOnly': true});
    final pending = await wait(poster, 'ready');
    check(
        pending['selected'].isEmpty &&
            (await send('batchReview', {
                  'items': [ref(poster)]
                }))['jobs']
                    .length ==
                1,
        '只做海报默认不覆盖也可审核');
    check(provider.pictures == 0, '品牌海报不用生图接口');
    final before = provider.text;
    await send('save', {'openai': null, 'deepseek': null});
    final second = db.createEmptySeries(title: '第二部', categoryId: cat.id).id;
    final extra = await service.handle({
      'action': 'movie',
      'movieId': second,
      'query': 'TEST-456',
      'source': 'javtool'
    });
    await service.handle({
      'action': 'apply',
      'movieId': second,
      'token': extra['token'],
      'fields': ['maker', 'catalogNumber'],
      'createLabels': true
    });
    final beta = db.reviewCompanyId('BETA')!;
    final partial =
        await wait(db.lastCompanyFill(beta, series: false)!['id'], 'partial');
    final preserved = db.findPublisher(beta)!.logoAssetId;
    check(
        partial['after']['photoAssetId'] == preserved &&
            preserved != null &&
            db.findMovie(second)!.publisherId == null &&
            provider.text == before,
        '只勾选制作商独立建档，不改发行商。未配置时仍能落地海报');
    final failedBrand = await enqueue(beta, {'mode': 'none', 'full': true});
    await wait(failedBrand, 'failed');
    final total = db.actorJobs().length;
    check(await enqueue(beta, {'mode': 'none', 'full': true}) == failedBrand,
        '厂商失败后原地重试');
    await wait(failedBrand, 'failed');
    check(
        db.actorJobs().length == total &&
            db.actorJob(failedBrand)!['retryCount'] == 1,
        '厂商重试次数和失败记录保留');
    final withoutKey = await enqueue(beta, {'posterOnly': true});
    check(
        (await wait(withoutKey, 'ready'))['posterSource'] == 'logo' &&
            provider.text == before,
        '单做品牌海报无需密钥');
    check(
        await catalog
                .companyLogos('javtool', 'TEST-123', 'ALPHA STAR')
                .isEmpty &&
            !await catalog.companyLogos('javtool', 'TEST-123', 'ALPHA').isEmpty,
        '厂牌不能挪用制作商的标志');
    await send('save', {'openai': 'fixture-only'});
    final batchRetry = await send('batchRetry', {
      'retry': 'missing',
      'items': [
        {...ref(partial['id']), 'type': 'publisher', 'publisherId': beta},
        {...ref(failedBrand), 'type': 'publisher', 'publisherId': a.id},
      ]
    });
    check(
        batchRetry['changed'].length == 1 &&
            batchRetry['failures'].length == 1 &&
            db.actorJob(failedBrand)!['status'] == 'failed',
        '批量重试厂商按 ID 核对，错配跳过');
    await wait(partial['id'], 'applied');
    check(
        db.findPublisher(beta)!.logoAssetId == preserved &&
            db.companyInfo(beta)['companySummary'] == '测试简介',
        '仅重试失败项');
    provider.fields = {'heightCm': 167};
    final actor = db.createActor(stageName: 'ALPHA STAR', gender: 'female');
    final actorJob = worker.existing(actor.id, {'mode': 'none'});
    await wait(actorJob, 'ready');
    final batch = [
      {
        ...ref(actorJob),
        'actor': actor.id,
        'selected': ['heightCm']
      },
      {
        ...ref(poster),
        'type': 'publisher',
        'publisherId': label,
        'selected': ['photoAssetId']
      }
    ];
    check((await send('batchReview', {'items': batch}))['jobs'].length == 2,
        '同名不同类型独立审核');
    check(
        (await send('batchApply', {'items': batch}))['changed'].length == 2 &&
            db.findActor(actor.id)!.heightCm == 167 &&
            db.findPublisher(label)!.logoAssetId == pending['poster'],
        '混合勾选准确落地');
    final revisited = await send('detail', {'id': manual});
    await send('apply', {
      ...ref(manual),
      'reviewVersions': revisited['reviewVersions'],
      'selected': ['companySummary', 'photoAssetId'],
      'values': {'companySummary': '再改一次'}
    });
    check(
        db.companyInfo(maker.id)['companySummary'] == '再改一次' &&
            db.findPublisher(maker.id)!.logoAssetId == ready['poster'],
        '已应用的厂商资料和海报可重复选');
    provider.fields = {'companySummary': '新厂商资料'};
    final web = db.createEmptySeries(title: '标志验证', categoryId: cat.id).id;
    final query = await service.handle({
      'action': 'movie',
      'movieId': web,
      'query': 'TEST-999',
      'source': 'javtool'
    });
    await service.handle({
      'action': 'apply',
      'movieId': web,
      'token': query['token'],
      'fields': ['maker', 'label', 'catalogNumber'],
      'createLabels': true
    });
    final primary = db.reviewCompanyId('SODクリエイト')!,
        child = db.reviewCompanyId('Test Label')!;
    final markJob = await wait(
        db.lastCompanyFill(primary, series: false)!['id'], 'applied');
    final childJob =
        await wait(db.lastCompanyFill(child, series: false)!['id'], 'applied');
    check(
        markJob['logoUrl'] == officialBrandLogo('SODクリエイト') &&
            childJob['logoUrl'] == 'https://avpeek.com/logo.png' &&
            childJob['posterSource'] == 'logo',
        '官网原图优先，子牌坏图后继续尝试其独立详情页的懒加载标志');
    check(
        await catalog.linkedCompanyLogo('/zh-hans/labels/test', 'Bad Name') ==
                null &&
            await catalog.linkedCompanyLogo(
                    '/zh-hans/labels/test', 'Test Label',
                    role: 'maker') ==
                null &&
            officialBrandLogo('SODSTAR') != officialBrandLogo('SODクリエイト') &&
            officialBrandLogo('SODSTAR SECOND') == null,
        '拒绝错名、错角色和同前缀');
    await rejects(() => catalog.fetch(
        Uri.parse('https://corporate.sod.co.jp/not-a-logo'),
        companyLogo: true));
    check((await catalog.officialLabels('SODクリエイト')).single == 'test label',
        '只信任具名机构明确列出的品牌');
    final autoRelation = db.brandRelations(child).single;
    check(
        autoRelation['linked'] &&
            autoRelation['state'] == 'official' &&
            autoRelation['source'] == officialBrandSite('SODクリエイト'),
        '模拟官网声明正向关联');
    await decide(autoRelation, false);
    final lookup = await enqueue(child, {'mode': 'none', 'full': true});
    await wait(lookup, 'ready');
    await send('apply', {
      ...ref(lookup),
      'selected': ['companySummary']
    });
    check(
        db.brandRelations(child).single['state'] == 'detached', '手动解除后不再自动关联');
    final png = await catalog.fetch(Uri.https('javtool.com', '/logo.png'));
    final assetFile = await art.saveManagedAsset(
        assetId: 'logo-local', mimeType: 'image/png', bytes: png);
    db.addManagedAsset(
        id: 'logo-local',
        purpose: 'publisher_logo',
        fileName: assetFile,
        mimeType: 'image/png');
    final own = db.createPublisher(displayName: '上传原图');
    db.updatePublisher(own.id, {'logo_asset_id': 'logo-local'});
    final initial = await enqueue(own.id, {'posterOnly': true});
    await wait(initial, 'ready');
    await send('apply', {
      ...ref(initial),
      'selected': ['photoAssetId']
    });
    await send('delete', ref(initial));
    final repeat =
        await wait(await enqueue(own.id, {'posterOnly': true}), 'ready');
    check(
        repeat['logoOriginal'] == 'logo-local' &&
            repeat['posterSource'] == 'logo',
        '删记录后重做仍用本地原图，不套海报');
    stdout.writeln('company_ai_test PASS');
  } finally {
    worker.stop();
    await db.close();
    await dir.delete(recursive: true);
  }
}
