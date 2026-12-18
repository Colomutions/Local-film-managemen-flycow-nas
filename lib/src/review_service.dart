import 'dart:async';
import 'dart:convert';
import 'actor_ai_provider.dart';
import 'actor_poster.dart';
import 'brand_logos.dart';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'library/library_values.dart'
    show
        actorSearchSpelling,
        normalizeActorSearch,
        bodyTypeFromCup,
        actorMeasurements;
import 'artwork_service.dart';
import 'auth.dart';
import 'library_database.dart';
import 'http/validation.dart';
import 'review_catalog.dart';

part 'actor_ai.dart';
part 'actor_ai_worker.dart';
part 'company_ai.dart';

typedef ReadNfo = Future<ReviewMap> Function(String movieId, String episodeId);

final _nameDelimiters = RegExp(r'[()（）、,，;；/／|\n]+');
Set<String> _spellings(ReviewMap p) {
  final roman = clean(p['romanizedName']);
  return {
    for (final n in [
      p['stageName'],
      p['originalName'],
      p['translatedName'],
      roman,
      roman.split(RegExp(r'\s+')).reversed.join(),
      ...strings(p['aliases'])
    ])
      for (final part in clean(n).split(_nameDelimiters))
        if (part.trim().isNotEmpty) part.trim()
  };
}

Set<String> _names(ReviewMap p) =>
    _spellings(p).map(normalizeActorSearch).where((s) => s.isNotEmpty).toSet();

ReviewMap _local(NasActor a) => compact({
      'actorId': a.id,
      'stageName': a.stageName,
      'originalName': a.originalName,
      'translatedName': a.translatedName,
      'romanizedName': a.romanizedName,
      'aliases': a.aliases,
      'birthDate': a.birthDate,
      'birthMonth': a.birthMonth,
      'weightKg': a.weightKg,
      'country': a.country,
      'debutMonth': a.debutMonth,
      'photoAssetId': a.photoAssetId,
      'birthplace': a.birthplace,
      'heightCm': a.heightCm,
      'measurements': a.measurements,
      'bodyType': a.bodyType ?? bodyTypeFromCup(a.cup),
      'careerPeriod': a.careerPeriod,
      'debutDescription': a.debutDescription,
      'accountUrl': a.accountUrl,
      'officialSiteUrl': a.officialSiteUrl,
      'archived': a.archivedAt != null,
      'updated': a.updatedAt,
      'gender': a.gender,
      'hasPhoto': a.photoAssetId != null,
      'movieCount': a.movieCount,
    });

class _Index {
  _Index(NasLibraryDatabase db) : bindings = db.reviewBindings() {
    final extra = db.reviewMdcngNames();
    for (final actor in db.listActors(includeArchived: true)) {
      final a = _local(actor);
      local[actor.id] = a;
      for (final raw in {
        ..._spellings(a),
        ..._spellings({'aliases': extra[actor.id]})
      }) {
        final name = normalizeActorSearch(raw);
        if (name.isEmpty) continue;
        (byName[name] ??= {}).putIfAbsent(actor.id, () => raw);
      }
    }
  }
  final Map<String, String> bindings;
  final local = <String, ReviewMap>{};
  final byName = <String, Map<String, String>>{};
  List<ReviewMap> matches(ReviewMap profile, Map<String, String> ids) {
    final bound = {for (final e in ids.entries) bindings[e.key + ':' + e.value]}
      ..remove(null);
    final names = <String, String>{};
    final variants = <String>{};
    for (final spelling in _spellings(profile)) {
      final entries = byName[normalizeActorSearch(spelling)];
      if (entries == null) continue;
      for (final entry in entries.entries) {
        if (names.containsKey(entry.key) && !variants.contains(entry.key))
          continue;
        names[entry.key] = entry.value;
        if (actorSearchSpelling(spelling) != actorSearchSpelling(entry.value)) {
          variants.add(entry.key);
        } else {
          variants.remove(entry.key);
        }
      }
    }
    return [
      for (final id in {...bound, ...names.keys})
        if (id != null && local.containsKey(id))
          {
            ...local[id]!,
            'bound': bound.contains(id),
            if (names.containsKey(id)) 'matchedName': names[id],
            if (variants.contains(id)) 'variantMatch': true,
          }
    ];
  }
}

/// Short-lived server previews keep remote URLs, NFO paths and source IDs out
/// of mutation requests. No background work is scheduled on navigation.
class ReviewService {
  ReviewService(this.db, this.art,
      {required this.readNfo,
      ReviewCatalog? catalog,
      ActorAiProvider? aiProvider})
      : catalog = catalog ?? ReviewCatalog() {
    ai = ActorAi(db, art, this.catalog, provider: aiProvider);
  }
  final NasLibraryDatabase db;
  final NasArtworkService art;
  final ReviewCatalog catalog;
  late final ActorAi ai;
  final ReadNfo readNfo;
  final _records = <String, ({DateTime expiry, String kind, ReviewMap data})>{};
  String _remember(String kind, ReviewMap data) {
    final now = DateTime.now();
    _records.removeWhere((k, v) => v.expiry.isBefore(now));
    while (_records.length >= 1024) {
      _records.remove(_records.keys.first);
    }
    final id = newUuidV4();
    _records[id] =
        (expiry: now.add(const Duration(minutes: 45)), kind: kind, data: data);
    return id;
  }

  ReviewMap _get(dynamic token, String kind) {
    final item = _records[token];
    if (item == null ||
        item.expiry.isBefore(DateTime.now()) ||
        item.kind != kind) throw ArgumentError('预览已失效，请重新查询');
    return item.data;
  }

  void clear() => _records.clear();

  Future<ReviewMap> handle(ReviewMap b) async {
    if (b['action'] == 'actorAi') return ai.handle(b);
    final id = clean(b['movieId']),
        source = clean(b['source']),
        query = clean(b['query']);
    switch (b['action']) {
      case 'current':
        final current = _movie(id);
        var code = clean(current['catalogNumber']);
        try {
          code = db.scrapeMovieCode(id);
        } on ArgumentError {/* user can supply it */}
        return {'current': current, 'code': code};
      case 'movie':
        final current = _movie(id);
        final cached = _records[b['reuseToken']];
        final reusable = cached != null &&
            cached.kind == 'movie' &&
            cached.expiry.isAfter(DateTime.now()) &&
            cached.data['id'] == id &&
            cached.data['source'] == source &&
            cached.data['query'] == query &&
            source != 'mdcng';
        final raw = source == 'mdcng'
            ? await readNfo(id, clean(b['episodeId']))
            : reusable
                ? cached.data['raw'] as ReviewMap
                : await catalog.movie(source, query);
        final maker = clean(raw['fields']['maker']);
        final fallbackPublisher =
            maker.isNotEmpty && clean(raw['fields']['publisher']).isEmpty;
        final index = _Index(db);
        final cast = <ReviewMap>[];
        for (final a in (raw['cast'] as List).cast<ReviewMap>()) {
          final matches = index.matches({'originalName': a['name']},
              {if (a['id'] != null) 'avpeek': a['id']});
          cast.add({...a, 'matches': matches});
        }
        final tags = [
          for (final name in strings(raw['tags']))
            {'name': name, 'id': db.findActiveTagByName(name)?.id}
        ];
        final result = {
          'current': current,
          'source': source,
          'query': query,
          if (maker.isNotEmpty && db.reviewCompanyId(maker) == null)
            'makerNotice': '制作商未唯一匹配，仅保存来源名称，保留已有厂商关联。',
          'canCreateProfiles': true,
          'canCreateLabels': true,
          'publisherFromMaker': fallbackPublisher,
          'fields': {
            ...raw['fields'] as ReviewMap,
            if (fallbackPublisher) 'publisher': maker
          },
          'cast': cast,
          'tags': tags,
          'episodes': raw['episodes'],
          'episodeId': raw['episodeId'],
          'hasCover': clean(raw['cover']).isNotEmpty,
          'gallery': strings(raw['gallery']).length
        };
        final token = _remember(
            'movie', {'id': id, 'source': source, 'raw': raw, ...result});
        return {...result, 'token': token};
      case 'search':
        final index = _Index(db);
        final results = <ReviewMap>[], warnings = <String>[];
        final sources = source == 'both' ? ['javtool', 'avpeek'] : [source];
        var name = query;
        for (final s in sources) {
          try {
            final items = await catalog.search(s, name);
            if (s == 'javtool' && items.isNotEmpty) {
              final exact = items.where(
                  (a) => _names(a).contains(normalizeActorSearch(query)));
              if (exact.length == 1 &&
                  clean(exact.first['originalName']).isNotEmpty)
                name = exact.first['originalName'];
            }
            for (final a in items) {
              results.add({
                ...a,
                'token': _remember('candidate', a),
                'matches': index.matches(a, {s: a['id']})
              });
            }
          } on ArgumentError catch (e) {
            warnings.add(e.message.toString());
          } on FormatException {
            warnings.add('$s 返回格式异常');
          } on TypeError {
            warnings.add('$s 返回字段不符合预期');
          }
        }
        final local = index.matches({'stageName': query}, {});
        return {
          'items': results,
          'warnings': warnings,
          'local': [
            for (final a in local) {...a, 'localToken': _remember('local', a)}
          ]
        };
      case 'person':
        return _person(b);
      case 'picture':
        final actor = b['person'] != null;
        final preview =
            _get(b[actor ? 'person' : 'token'], actor ? 'person' : 'movie');
        final bytes = await _picture(preview, clean(b['image']));
        return {'base64': base64Encode(bytes)};
      case 'saveActor':
        if (b['ai'] == true) {
          return db.transaction(() => {'job': _queueActor(b, null)});
        }
        final work = _Files(art);
        try {
          await _preparePhoto(b, work);
          final actor =
              db.transaction(() => _saveActor(b, work, forMovie: false));
          work.keep();
          _records.remove(b['person']);
          return {'actorId': actor};
        } finally {
          await work.cleanup();
        }
      case 'apply':
        return _apply(b);
      default:
        throw ArgumentError('未知审核操作');
    }
  }

  ReviewMap _movie(String id) {
    final m = db.findMovie(id);
    if (m == null) throw ArgumentError('影片已移除或归并');
    final extra = db.reviewMovieDetails(id);
    final companies = db
        .movieCompanies(id)
        .where((e) => e['role'] == 'maker')
        .map((e) => e['name'])
        .join('、');
    return {
      ...extra,
      'id': id,
      'title': m.title,
      'originalTitle': m.originalTitle,
      'summary': m.summary,
      'catalogNumber': m.catalogNumber,
      'maker': companies.isEmpty ? extra['maker'] : companies,
      'series': m.seriesName,
      'publisher': m.publisherName,
      'updated': m.updatedAt,
      'poster': m.posterFileName != null,
      'actors': {
        for (final a in db.actorsForMovie(id))
          a.id: a.stageName ?? a.originalName ?? a.translatedName ?? a.id
      },
      'tags': {for (final t in db.tagsForMovie(id)) t.id: t.name}
    };
  }

  Future<ReviewMap> _person(ReviewMap b) async {
    final chosen = strings(b['candidates']);
    if (chosen.isEmpty || chosen.length > 2) throw ArgumentError('请选择演员候选');
    final sources = <String, String>{};
    final profiles = <String, ReviewMap>{};
    for (final token in chosen) {
      final a = _get(token, 'candidate');
      final s = a['source'] as String;
      if (sources.containsKey(s)) throw ArgumentError('每站只能选择一位演员');
      sources[s] = a['id'];
      profiles[s] = {...a, if (s == 'avpeek') ...await catalog.person(a['id'])};
    }
    final fields = <String, dynamic>{};
    final options = <String, List<String>>{};
    for (final s in ['javtool', 'avpeek']) {
      final a = profiles[s];
      if (a == null) continue;
      for (final e in a.entries) {
        if (['id', 'source', 'aliases', 'photo'].contains(e.key) ||
            clean(e.value).isEmpty) continue;
        fields.putIfAbsent(e.key, () => e.value);
        (options[e.key] ??= []).add(clean(e.value));
      }
    }
    fields['stageName'] = fields['translatedName'] ?? fields['originalName'];
    final aliases = {for (final a in profiles.values) ...strings(a['aliases'])};
    if (aliases.isNotEmpty) fields['aliases'] = aliases.toList();
    final index = _Index(db);
    final identity = {
      ...fields,
      'aliases': {
        ...aliases,
        for (final a in profiles.values)
          ...[a['originalName'], a['translatedName'], a['romanizedName']]
              .whereType<String>()
      }.toList()
    };
    final matches = index.matches(identity, sources);
    final current = index.local[b['actorId']];
    if (b['actorId'] != null &&
        (current == null ||
            current['archived'] == true ||
            current['gender'] != null && current['gender'] != 'female')) {
      throw ArgumentError('目标演员已变更、已归档或不是女演员');
    }
    final photo = profiles['javtool']?['photo'] ?? profiles['avpeek']?['photo'];
    final result = <String, dynamic>{
      'fields': fields,
      'missingFields': [
        for (final k in _fields)
          if (fields[k] == null &&
              !(k == 'birthMonth' && fields['birthDate'] != null))
            k
      ],
      'matches': matches,
      'profiles': profiles,
      'sources': sources,
      'photo': photo,
      'current': current,
      'conflicts': [
        for (final e in options.entries)
          if (e.key != 'measurements' && e.value.toSet().length > 1) e.key
      ]
    };
    return {
      ...result,
      'person': _remember('person', {...result, 'identity': identity})
    };
  }

  Future<List<int>> _picture(ReviewMap p, String key) async {
    final raw = p['raw'] as ReviewMap?;
    if (key == 'currentPoster') {
      final m = db.findMovie(p['id']);
      final f = await art.poster(m?.posterFileName);
      if (f == null) throw ArgumentError('当前海报不可用');
      return f.file.readAsBytes();
    }
    final gallery = strings(raw?['gallery']);
    final position = int.tryParse(key) ?? -1;
    final image = raw == null
        ? p['photo']
        : key == 'cover'
            ? raw['cover']
            : position >= 0 && position < gallery.length
                ? gallery[position]
                : null;
    if (image is! String || image.isEmpty) throw ArgumentError('图片不可用，请重新核对');
    if (p['source'] == 'mdcng')
      return await (raw!['load'] as Future<List<int>> Function(String))(image);
    return catalog.fetch(Uri.parse(image));
  }

  Future<void> _preparePhoto(ReviewMap b, _Files files) async {
    if (b['usePhoto'] != true) return;
    if (b['confirmed'] != true || b['female'] != true) {
      throw ArgumentError('请先核实演员身份');
    }
    if (files.photos.containsKey(b['person']))
      throw ArgumentError('请勿重复选择同一位演员');
    final person = _get(b['person'], 'person');
    final bytes = await _picture(person, 'photo');
    final mime = _mime(bytes);
    final id = newUuidV4();
    final file =
        await art.saveManagedAsset(assetId: id, mimeType: mime, bytes: bytes);
    files.photos[b['person']] = (id: id, name: file, mime: mime);
    files.undo.add(() => art.deleteManagedAsset(file));
  }

  String _queueActor(ReviewMap b, String? movie) {
    final p = _get(b['person'], 'person');
    final values = Map<String, dynamic>.from(b['values'] as Map? ?? {});
    if (b['actorId'] != null ||
        p['current'] != null ||
        b['female'] != true ||
        b['confirmed'] != true ||
        clean(values['stageName']).isEmpty ||
        values.keys.any((k) => !(p['fields'] as Map).containsKey(k))) {
      throw ArgumentError('请核实新建女优身份及艺名');
    }
    return ai.create(p, values, b['distinct'] == true, movie);
  }

  String _saveActor(ReviewMap b, _Files files, {required bool forMovie}) {
    final profile = _get(b['person'], 'person');
    final sources = profile['sources'] as Map<String, String>;
    final actorId = clean(b['actorId']);
    final creating = actorId.isEmpty;
    final index = _Index(db);
    final current = index.local[actorId];
    final values = Map<String, dynamic>.from(b['values'] as Map? ?? {});
    final duplicate = index.matches(profile['identity'], sources);
    if (!creating &&
        (current == null ||
            current['archived'] == true ||
            current['gender'] != null && current['gender'] != 'female'))
      throw ArgumentError('演员已变更、已归档或不是女演员');
    if (!creating && forMovie) {
      if (b['female'] != true ||
          !duplicate.any((m) =>
              m['actorId'] == actorId &&
              (profile['matches'] as List).any((before) =>
                  before['actorId'] == actorId &&
                  before['updated'] == m['updated'])))
        throw ArgumentError('本地演员选择无效');
      return actorId;
    }
    if (!creating && profile['current']?['updated'] != current!['updated'])
      throw ArgumentError('档案已更改，请重新查询');
    if (!creating && profile['current']?['actorId'] != actorId)
      throw ArgumentError('演员预览不匹配');
    if (b['confirmed'] != true || b['female'] != true)
      throw ArgumentError('请逐位确认女演员身份');
    if (!creating &&
        duplicate.any((m) => m['actorId'] != actorId) &&
        b['distinct'] != true) throw ArgumentError('有其他疑似重复档案，请先核对');
    if (creating) {
      final hits = {...duplicate, ...index.matches(values, sources)};
      final shown =
          (profile['matches'] as List).map((m) => m['actorId']).toSet();
      if (hits.any(
              (m) => m['bound'] == true || !shown.contains(m['actorId'])) ||
          hits.isNotEmpty && b['distinct'] != true)
        throw ArgumentError('存在重复或新建的演员档案，请重新核对');
      if (clean(values['stageName']).isEmpty) throw ArgumentError('艺名不能为空');
      values['gender'] = 'female';
    }
    if (values.keys.any((k) =>
            k != 'gender' && !(profile['fields'] as Map).containsKey(k)) ||
        (!creating && values.containsKey('gender')) ||
        values.values.any((v) => clean(v).isEmpty || clean(v).length > 2000))
      throw ArgumentError('字段或内容无效');
    final more = <String, Object?>{};
    for (final e in const {
      'birthplace': 'birthplace',
      'careerPeriod': 'career_period',
      'accountUrl': 'account_url',
      'officialSiteUrl': 'official_site_url'
    }.entries) {
      if (values.containsKey(e.key)) {
        final v = clean(values.remove(e.key));
        if (e.key.endsWith('Url') &&
            !['http', 'https'].contains(Uri.tryParse(v)?.scheme))
          throw ArgumentError('网址格式无效');
        more[e.value] = v;
      }
    }
    final columns = nasActorInputValues(values, creating: creating);
    if (columns == null) throw ArgumentError('请核对姓名、生日和身高格式');
    columns.addAll(more);
    if (values['birthDate'] case final String date) {
      if (DateTime.tryParse(date)?.toIso8601String().substring(0, 10) != date)
        throw ArgumentError('请核对出生日期');
      columns['birth_month'] = date.substring(0, 7);
    }
    final photo = files.photos[b['person']];
    if (photo != null) {
      db.addManagedAsset(
          id: photo.id,
          purpose: 'actor_photo',
          fileName: photo.name,
          mimeType: photo.mime);
      columns['photo_asset_id'] = photo.id;
    }
    final id = creating
        ? db.createActor(stageName: values['stageName'], gender: 'female').id
        : actorId;
    db.updateActor(id, columns);
    db.bindReviewActor(id, sources);
    return id;
  }

  Future<ReviewMap> _apply(ReviewMap b) async {
    final p = _get(b['token'], 'movie');
    final id = p['id'] as String, source = p['source'] as String;
    if (p['applied'] == true ||
        (b['source'] != null && b['source'] != source) ||
        (b['query'] != null && clean(b['query']) != p['query'])) {
      throw ArgumentError('来源、番号或预览已变化，请重新查询');
    }
    if (b['movieId'] != null && b['movieId'] != id)
      throw ArgumentError('影片与预览不符');
    final raw = p['raw'] as ReviewMap, current = p['current'] as ReviewMap;
    final chosen = strings(b['fields']).toSet();
    if (!chosen.every((key) => (p['fields'] as Map).containsKey(key)))
      throw ArgumentError('存在不属于当前来源的字段');
    if (chosen.contains('publisher') &&
        p['publisherFromMaker'] == true &&
        b['useMakerAsPublisher'] != true) throw ArgumentError('请确认使用制作商作为发行商');
    final fields = <String, String>{};
    for (final entry in (p['fields'] as Map).entries) {
      if (!chosen.contains(entry.key)) continue;
      final value = clean(entry.value);
      if (value.isEmpty) continue;
      if (clean(current[entry.key]).isNotEmpty &&
          current[entry.key] != value &&
          !strings(b['overwrite']).contains(entry.key))
        throw ArgumentError('请确认覆盖已有字段');
      fields[entry.key] = value;
    }
    final actors = (current['actors'] as Map).keys.cast<String>().toSet();
    final tags = (current['tags'] as Map).keys.cast<String>().toSet();
    final remove = strings(b['removeActors']);
    final removeTags = strings(b['removeTags']);
    actors.removeAll(remove);
    tags.removeAll(removeTags);
    final selected = strings(b['tags']);
    for (final tag in selected) {
      if (!(p['tags'] as List).any((e) => e['id'] == tag) ||
          db.findTag(tag)?.archivedAt != null ||
          db.findTag(tag) == null) throw ArgumentError('标签已变更');
      tags.add(tag);
    }
    final cast = (b['cast'] as List? ?? []).cast<ReviewMap>();
    final rows = p['cast'] as List;
    if (cast.map((e) => e['index']).toSet().length != cast.length ||
        cast.length > rows.length) throw ArgumentError('演员名单无效');
    final changeActors = cast.isNotEmpty || remove.isNotEmpty;
    final changeTags = selected.isNotEmpty || removeTags.isNotEmpty;
    void verify() {
      if (_get(b['token'], 'movie')['applied'] == true)
        throw ArgumentError('已应用，请重新查询');
      if (jsonEncode(_movie(id)) != jsonEncode(current))
        throw ArgumentError('影片资料已变化，请重新预览');
    }

    verify();
    final work = _Files(art);
    try {
      String? poster;
      final gallery = <String>[];
      if (b['poster'] == true) {
        if (current['poster'] == true &&
            !strings(b['overwrite']).contains('poster'))
          throw ArgumentError('请确认替换海报');
        final bytes = await _picture(p, 'cover');
        final file = await art.savePoster(
            movieId: newUuidV4(), mimeType: _mime(bytes), bytes: bytes);
        work.undo.add(() => art.deletePoster(file));
        poster = file;
      }
      final images = strings(b['images']).toSet();
      if (images.length > 21) throw ArgumentError('图片数量过多');
      if (images.isNotEmpty) {
        final hashes = <String>{};
        for (final old in db.carouselImagesForMovie(id)) {
          final existing = await art.carouselImage(old.fileName);
          if (existing != null)
            hashes.add(
                (await sha256.bind(existing.file.openRead()).first).toString());
        }
        for (final key in images) {
          final bytes = await _picture(p, key);
          if (!hashes.add(sha256.convert(bytes).toString())) continue;
          final file = await art.saveCarouselImage(
              movieId: id, mimeType: _mime(bytes), bytes: bytes);
          gallery.add(file);
          work.undo.add(() => art.deleteCarouselImage(file));
        }
      }
      for (final actor in cast) {
        if (actor['ai'] == true) continue;
        if (actor['usePhoto'] == true &&
            (actor['actorId'] != null || actor['person'] == null)) {
          throw ArgumentError('影片审核只能为新建演员保存头像');
        }
        await _preparePhoto(actor, work);
      }
      if (source == 'mdcng' &&
          (await readNfo(id, p['episodeId']))['hash'] != raw['hash'])
        throw ArgumentError('NFO 已更新，请重新读取');
      db.transaction(() {
        verify();
        final completed = <String>[];
        for (final choice in cast) {
          final position = choice['index'];
          if (position is! int || position < 0 || position >= rows.length)
            throw ArgumentError('无效的演员序号');
          final row = rows[position];
          if (choice['ai'] == true) {
            final job = _queueActor(choice, id);
            if (db.actorJob(job)?['status'] == 'applied') completed.add(job);
            continue;
          }
          String actor;
          if (choice['person'] != null) {
            actor = _saveActor(choice, work, forMovie: true);
          } else {
            actor = clean(choice['actorId']);
            final local = db.findActor(actor);
            final allowed = choice['localToken'] == null
                ? row['matches'] as List
                : [_get(choice['localToken'], 'local')];
            if (choice['female'] != true ||
                local == null ||
                local.archivedAt != null ||
                local.gender != null && local.gender != 'female' ||
                !allowed.any((v) =>
                    v['actorId'] == actor && v['updated'] == local.updatedAt))
              throw ArgumentError('演员已变更，请重新预览');
          }
          actors.add(actor);
        }
        final nfoKeys = [
          ...fields.keys.where(
              ['title', 'originalTitle', 'catalogNumber', 'summary'].contains),
          if (changeActors) 'actors',
          if (changeTags) 'tags',
          if (poster != null) 'poster',
          if (gallery.isNotEmpty) 'fanart'
        ];
        final nfo = source == 'mdcng' && nfoKeys.isNotEmpty
            ? NasMdcngMetadataApply(
                movieId: id,
                episodeId: p['episodeId'],
                nfoFileName: raw['file'],
                nfoContentHash: raw['hash'],
                fieldKeys: nfoKeys,
                title: fields['title'],
                originalTitle: fields['originalTitle'],
                catalogNumber: fields['catalogNumber'],
                summary: fields['summary'],
                actorIds: changeActors ? actors.toList() : null,
                tagIds: changeTags ? tags.toList() : null,
                posterFileName: poster,
                fanartFileName: gallery.firstOrNull)
            : null;
        db.applyReviewMovie(id, source, fields,
            actors: actors,
            tags: tags,
            changeActors: changeActors,
            changeTags: changeTags,
            allowCreate: b['createMissingProfiles'] == true,
            createLabels: b['createLabels'] == true,
            poster: poster,
            gallery: gallery,
            nfo: nfo);
        if (fields.keys
            .any(const {'series', 'publisher', 'maker', 'label'}.contains)) {
          ai._queueMovieCompanies(id, fields, raw);
        }
        for (final job in completed) {
          db.linkActorJob(job, db.actorJob(job)!['actor']);
        }
        if (nfo != null) {
          for (final file in gallery.skip(1)) {
            db.addScrapeGallery(id, file);
          }
        }
      });
      work.keep();
      p['applied'] = true;
      final updated = _movie(id);
      final maker = clean(raw['fields']['maker']);
      final unresolved = maker.isNotEmpty && db.reviewCompanyId(maker) == null;
      return {
        'current': updated,
        if (!changeActors)
          'nextToken':
              _remember('movie', {...p, 'current': updated, 'applied': false}),
        if (unresolved) 'makerNotice': '制作商未唯一匹配，仅保存来源名称，保留已有厂商关联。',
        if (fields.containsKey('maker') && unresolved)
          'notice': '制作商仅保存来源名称，未修改厂商关联。'
      };
    } finally {
      await work.cleanup();
    }
  }
}

String _mime(List<int> bytes) =>
    ['image/jpeg', 'image/png', 'image/webp'].firstWhere(
        (m) => NasArtworkService.isValidPosterBytes(mimeType: m, bytes: bytes),
        orElse: () => throw ArgumentError('图片无效'));

class _Files {
  _Files(this.art);
  final NasArtworkService art;
  final photos = <String, ({String id, String name, String mime})>{};
  final undo = <Future<void> Function()>[];
  void keep() => undo.clear();
  Future<void> cleanup() async {
    for (final fn in undo) {
      try {
        await fn();
      } on IOException {/* best effort */}
    }
  }
}
