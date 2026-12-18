import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;
import 'package:html/dom.dart';

import 'library/library_values.dart' show bodyTypeFromCup, actorMeasurements;

typedef ReviewMap = Map<String, dynamic>;
String clean(Object? value) => value?.toString().trim() ?? '';
List<String> strings(dynamic v) => v is List
    ? v
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList()
    : [];
ReviewMap compact(ReviewMap v) =>
    v..removeWhere((k, x) => clean(x).isEmpty || x is List && x.isEmpty);
Map<String, Element> _facts(Document doc) => {
      for (final dt in doc.querySelectorAll('dt'))
        if (dt.nextElementSibling?.localName == 'dd')
          dt.text.trim(): dt.nextElementSibling!
    };
String? _personId(String? href) =>
    RegExp(r'^/zh-hans/people/(p[a-z0-9]+)$').firstMatch(href ?? '')?.group(1);
String _plain(Element? elem) {
  if (elem == null) return '';
  final copy = elem.clone(true);
  for (final child in copy.querySelectorAll('button,svg,script,style')) {
    child.remove();
  }
  return copy.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class ReviewCatalog {
  ReviewCatalog({this.loader});
  final Future<Uint8List> Function(Uri)? loader;
  final _cache = <Uri, ({DateTime expiry, Uint8List bytes})>{};
  final _pending = <Uri, Future<Uint8List>>{};
  final _next = <String, DateTime>{};
  final _busy = <String>{};
  static const hosts = {
    'javtool.com',
    'avpeek.com',
    'awsimgsrc.dmm.co.jp',
    'pics.dmm.co.jp',
    'image.mgstage.com',
    'image-optimizer.osusume.dmm.co.jp'
  };
  Future<Uint8List> fetch(Uri uri) async {
    if (uri.scheme != 'https' ||
        !hosts.contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443) throw ArgumentError('来源地址不受支持');
    final now = DateTime.now();
    _cache.removeWhere((_, v) => v.expiry.isBefore(now));
    final hit = _cache[uri];
    if (hit != null) return hit.bytes;
    if (_pending.containsKey(uri)) return _pending[uri]!;
    final task = _download(uri);
    _pending[uri] = task;
    try {
      final bytes = await task;
      while (_cache.isNotEmpty &&
          _cache.values.fold<int>(0, (a, v) => a + v.bytes.length) +
                  bytes.length >
              32 * 1024 * 1024) {
        _cache.remove(_cache.keys.first);
      }
      _cache[uri] = (
        expiry: DateTime.now().add(const Duration(minutes: 15)),
        bytes: bytes
      );
      return bytes;
    } finally {
      _pending.remove(uri);
    }
  }

  Future<Uint8List> _download(Uri uri) async {
    if (loader != null) return loader!(uri);
    final host = uri.host;
    if (!_busy.add(host)) throw ArgumentError('$host 正在查询，请稍后重试');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final delay = _next[host]?.difference(DateTime.now()) ?? Duration.zero;
      if (delay.inSeconds > 8) throw ArgumentError('$host 暂停请求，请稍后再试');
      if (!delay.isNegative) await Future<void>.delayed(delay);
      _next[host] = DateTime.now().add(const Duration(seconds: 2));
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      final response =
          await request.close().timeout(const Duration(seconds: 14));
      if ([429, 403, 503].contains(response.statusCode)) {
        final seconds =
            int.tryParse(response.headers.value('retry-after') ?? '') ?? 120;
        _next[host] =
            DateTime.now().add(Duration(seconds: seconds.clamp(120, 86400)));
        throw ArgumentError('$host 限制访问，已暂停请求');
      }
      if (response.statusCode == 404) throw ArgumentError('$host 未找到资料');
      if (response.statusCode != 200)
        throw ArgumentError(
            '$host 暂不可用（' + response.statusCode.toString() + '）');
      final buf = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (buf.length + chunk.length > 6 * 1024 * 1024)
          throw ArgumentError('来源响应过大');
        buf.add(chunk);
      }
      return buf.takeBytes();
    } on IOException {
      throw ArgumentError('$host 网络连接失败');
    } on TimeoutException {
      throw ArgumentError('$host 请求超时');
    } finally {
      client.close(force: true);
      _busy.remove(host);
    }
  }

  Future<String> _read(String host, String path, [String? query]) async =>
      utf8.decode(await fetch(
          Uri.https(host, path, query == null ? null : {'q': query})));

  Future<ReviewMap> movie(String source, String query) async {
    final code = query.trim().toUpperCase();
    if (!RegExp(r'^[A-Z0-9][A-Z0-9_-]{1,59}$').hasMatch(code))
      throw ArgumentError('请核对查询番号');
    final slug = code.toLowerCase();
    if (source == 'javtool') {
      final obj = jsonDecode(await _read('javtool.com', '/api/v1/works/$slug'))
          as ReviewMap;
      if (clean(obj['code']).toUpperCase() != code)
        throw ArgumentError('返回番号不一致');
      final localization = obj['localization'];
      final original = localization is Map &&
          (localization['source'] == 'original' ||
              strings(localization['fallback_fields']).contains('title'));
      return {
        'fields': compact({
          (original ? 'originalTitle' : 'title'): obj['title'],
          'catalogNumber': code,
          'summary': obj['description'],
          'published': obj['published_on'],
          'maker': obj['maker'],
          'label': obj['label'],
          'series': obj['series'],
          'director': strings(obj['directors']).join('、')
        }),
        'cast': [
          for (final name in strings(obj['actresses'])) {'name': name}
        ],
        'tags': strings(obj['genres']),
        'cover': obj['cover_url']
      };
    }
    if (source != 'avpeek') throw ArgumentError('请选择来源');
    final d = html.parse(await _read('avpeek.com', '/zh-hans/titles/$slug'));
    final f = _facts(d);
    if (_plain(d.querySelector('.work-code-value')).toUpperCase() != code)
      throw ArgumentError('未找到匹配的 AVPeek 番号');
    final cast = <ReviewMap>[];
    for (final a in f['演员']?.querySelectorAll('a') ?? <Element>[]) {
      final id = _personId(a.attributes['href']);
      if (id != null) cast.add({'name': _plain(a), 'id': id});
    }
    final title = _plain(f['片名']);
    final native = _plain(f['日文原题']);
    final japanese = RegExp(r'[ぁ-ゟァ-ヿ]').hasMatch(title) || title == native;
    final images = d
        .querySelectorAll('img[src]')
        .map((e) => e.attributes['src']!)
        .toList();
    return {
      'fields': compact({
        if (!japanese) 'title': title,
        'originalTitle': native.isNotEmpty
            ? native
            : japanese
                ? title
                : null,
        'catalogNumber': code,
        'summary': _plain(d.querySelector('#work-overview-title + p')),
        'releaseDate': _plain(f['发行日期']),
        'maker': _plain(f['制作商']),
        'label': _plain(f['发行商']),
        'series': _plain(f['系列']),
        'director': _plain(f['导演'])
      }),
      'cast': cast,
      'tags': [
        for (final a in f['类别']?.querySelectorAll('a') ?? <Element>[]) _plain(a)
      ],
      'cover': images.where((x) => x.contains('pl.jpg')).firstOrNull,
      'gallery': images
          .where((x) => RegExp(r'jp-\d+\.jpg').hasMatch(x))
          .take(20)
          .toList()
    };
  }

  Future<List<ReviewMap>> search(String source, String query) async {
    if (query.isEmpty || query.length > 80) throw ArgumentError('请输入演员姓名');
    if (source == 'javtool') {
      final obj =
          jsonDecode(await _read('javtool.com', '/api/v1/actors', query))
              as ReviewMap;
      return [
        for (final item
            in (obj['items'] as List).whereType<ReviewMap>().take(15))
          if (clean(item['id']).isNotEmpty) _javActor(item)
      ];
    }
    if (source != 'avpeek') throw ArgumentError('请选择来源');
    final doc = html.parse(await _read('avpeek.com', '/zh-hans/people', query));
    return [
      for (final card
          in doc.querySelectorAll('a.directory-person-card').take(15))
        if (_personId(card.attributes['href']) case final String id)
          {
            'id': id,
            'source': 'avpeek',
            'originalName': _plain(card.querySelector('h2')),
            'romanizedName':
                _plain(card.querySelector('.directory-person-romaji')),
            'photo': card.querySelector('img')?.attributes['src']
          }
    ];
  }

  ReviewMap _javActor(ReviewMap item) {
    final m = item['metadata'] as Map? ?? {};
    final size = [m['bust_cm'], m['waist_cm'], m['hip_cm']];
    final photo = clean(item['profile_image_url']);
    return compact({
      'id': clean(item['id']),
      'source': 'javtool',
      'originalName': item['original_name'] ?? item['display_name'],
      'translatedName': item['localized_name'],
      'aliases': strings(item['aliases']),
      'romanizedName': m['roman_name'],
      'birthDate': m['birth_date'],
      'heightCm': num.tryParse(clean(m['height_cm']))?.toInt(),
      'bodyType': bodyTypeFromCup(clean(m['cup'])),
      'accountUrl': m['x_url'],
      'officialSiteUrl': m['official_website'],
      'measurements': actorMeasurements(size
          .map((v) => v is num && v.isFinite && v == v.toInt() ? v.toInt() : v)
          .join('/')),
      if (photo.isNotEmpty)
        'photo': Uri.https('javtool.com').resolve(photo).toString()
    });
  }

  Future<ReviewMap> person(String id) async {
    if (!RegExp(r'^p[a-z0-9]{3,50}$').hasMatch(id))
      throw ArgumentError('无效演员编号');
    final doc = html.parse(await _read('avpeek.com', '/zh-hans/people/$id'));
    final f = _facts(doc);
    final name = _plain(doc.querySelector('h1'));
    if (name.isEmpty || f.isEmpty) throw ArgumentError('未读取到演员资料');
    final size = _plain(f['三围（胸／腰／臀）']);
    final cup = RegExp(r'[(（]([^()（）]+)[)）]').firstMatch(size);
    final dims = cup == null ? size : size.replaceRange(cup.start, cup.end, '');
    return compact({
      'id': id,
      'source': 'avpeek',
      'originalName': name,
      'aliases': _plain(f['别名'])
          .split(RegExp(r'[、,，/]'))
          .where((x) => x.isNotEmpty)
          .toList(),
      'birthDate': _plain(f['出生年月日']),
      'birthplace': _plain(f['出生地']),
      'heightCm': int.tryParse(_plain(f['身高']).split(' ').first),
      'measurements': actorMeasurements(dims),
      'bodyType': bodyTypeFromCup(cup?[1]),
      'careerPeriod': _plain(f['活动期间']),
      'debutDescription': _plain(f['出道原因'] ?? f['出道动机']),
      'accountUrl': f['链接']
          ?.querySelector('a[href^="https://x.com/"]')
          ?.attributes['href']
    });
  }
}
