part of 'review_service.dart';

const _aiFields = {
  'stageName',
  'originalName',
  'translatedName',
  'romanizedName',
  'aliases',
  'birthDate',
  'birthMonth',
  'heightCm',
  'weightKg',
  'bodyType',
  'measurements',
  'country',
  'birthplace',
  'debutMonth',
  'debutDescription',
  'accountUrl',
};
// Keep old snapshots readable, including fields no longer queried.
const _fields = {..._aiFields, 'careerPeriod', 'officialSiteUrl'};
const _extra = {
  'birthplace': 'birthplace',
  'careerPeriod': 'career_period',
  'accountUrl': 'account_url',
  'officialSiteUrl': 'official_site_url'
};
String _now() => DateTime.now().toUtc().toIso8601String();
bool _same(dynamic a, dynamic b) => jsonEncode(a) == jsonEncode(b);
ReviewMap _profile(NasActor a) => Map.from(_local(a))
  ..removeWhere((k, _) => !_fields.contains(k) && k != 'photoAssetId');

bool _unknown(String s) => const {
      '未知',
      '不详',
      'null',
      'N/A',
      '-',
      '没有查到',
      '未查到',
      '未找到',
      '暂无'
    }.contains(s.trim());

ReviewMap _validated(Map raw) {
  final out = <String, dynamic>{};
  for (final k in raw.keys) {
    if (!_fields.contains(k)) throw ArgumentError('未知资料字段');
    var v = raw[k];
    if (v == null || clean(v).isEmpty || _unknown(clean(v))) continue;
    if (k == 'aliases') {
      if (v is! List ||
          v.length > 100 ||
          v.any((s) => s is! String || s.length > 120))
        throw ArgumentError('别名格式无效');
      v = strings(v).where((s) => !_unknown(s)).toSet().toList();
      if (v.isEmpty) continue;
    } else if (k == 'heightCm' || k == 'weightKg') {
      v = int.tryParse(clean(v));
      if (v == null) throw ArgumentError('身高和体重仅支持整数');
    } else {
      if (v is! String || v.length > 2000 || v.contains('\u0000'))
        throw ArgumentError('资料格式无效');
      v = v.trim();
      if (k.endsWith('Url')) {
        final uri = Uri.tryParse(v);
        if (uri == null ||
            !['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty) throw ArgumentError('网址格式无效');
      }
      if (k == 'birthDate' &&
          DateTime.tryParse(v)?.toIso8601String().substring(0, 10) != v)
        throw ArgumentError('出生日期无效');
    }
    if (!_extra.containsKey(k)) {
      final col = nasActorInputValues({k: v}, creating: false);
      if (col == null) throw ArgumentError('字段格式无效，请检查 $k');
      if (k != 'aliases') v = col.values.first;
    }
    out[k] = v;
  }
  return out;
}

ReviewMap _columns(ReviewMap values) {
  final standard = {...values}..removeWhere((k, _) => _extra.containsKey(k));
  final result = nasActorInputValues(standard, creating: false);
  if (result == null) throw ArgumentError('资料格式无效');
  return {
    ...result,
    for (final e in _extra.entries)
      if (values.containsKey(e.key)) e.value: values[e.key]
  };
}

class ActorAi {
  ActorAi(this.db, this.art, this.catalog,
      {ActorAiProvider? provider,
      this.compose = composePoster,
      this.composeBrand = composeBrandPoster,
      this.inspect = inspectPortrait})
      : provider = provider ?? ActorAiProvider(),
        settings = ActorAiSettings(db);
  final NasLibraryDatabase db;
  final NasArtworkService art;
  final ReviewCatalog catalog;
  final ActorAiProvider provider;
  final ActorAiSettings settings;
  final PosterComposer compose;
  final BrandComposer composeBrand;
  final PortraitInspector inspect;
  int _epoch = 0;
  bool _enabled = false;
  String? _running;

  void start() {
    if (_enabled) return;
    _enabled = true;
    for (final j in db.actorJobs(active: true)) {
      if (j['status'] != 'running') continue;
      if (j['call'] != null) {
        _finish(j, 'failed', '服务重启，外部请求结果未知，请核对账单后手动重试');
      } else {
        j['status'] = 'queued';
        db.saveActorJob(j);
      }
    }
    _wake();
  }

  void stop() {
    _enabled = false;
    _epoch++;
    if (_running != null) provider.abort(_running!);
    _running = null;
  }

  void _wake() {
    if (_enabled) scheduleMicrotask(_drain);
  }

  void _finish(ReviewMap j, String state, String step) {
    j.addAll({'status': state, 'step': step, 'finished': _now()});
    db.saveActorJob(j);
  }

  NasActor _actor(String id) {
    final a = db.findActor(id);
    if (a == null ||
        a.archivedAt != null ||
        a.gender != null && a.gender != 'female')
      throw ArgumentError('档案不存在、已归档或非女优');
    return a;
  }

  String _style(dynamic style) => posterStyle(style, [
        for (final j in db.actorJobs(limit: 30))
          if (j['style'] != null) j['style']
      ]);
  ReviewMap _new(String name, String source, {String? mode, String? style}) {
    mode ??= settings.data['mode'];
    if (!['creative', 'photo', 'none'].contains(mode))
      throw ArgumentError('未知海报类型');
    return {
      'id': newUuidV4(),
      'source': source,
      'name': name,
      'status': 'queued',
      'step': '等待处理',
      'created': _now(),
      'mode': mode,
      if (mode == 'creative') 'style': _style(style),
      'base': <String, dynamic>{},
      'values': <String, dynamic>{},
      'errors': <String, dynamic>{}
    };
  }

  // Prefer an in-flight or reviewable result over an older failed attempt.
  String? _reuse(Iterable<ReviewMap> jobs, bool Function(ReviewMap) matches) {
    ReviewMap? failed;
    for (final j in jobs) {
      if (!matches(j)) continue;
      if (const {'queued', 'running', 'ready'}.contains(j['status'])) {
        return j['id'];
      }
      if (const {'partial', 'failed'}.contains(j['status'])) failed ??= j;
    }
    if (failed == null) return null;
    _retry(failed);
    return failed['id'];
  }

  String existing(String id, ReviewMap b,
      {List<ReviewMap>? active, Map<String, String>? bindings}) {
    final a = _actor(id), base = _profile(a);
    final poster = b['posterOnly'] == true, full = b['full'] == true;
    final mode = b['mode'] ?? settings.data['mode'];
    if (poster && mode == 'none') throw ArgumentError('请选择海报制作方式');
    final revisions = db.actorVersions(id);
    final reused = _reuse(
        active ?? db.actorJobs(forEnqueue: true),
        (j) =>
            j['actor'] == id &&
            (j['auto'] != true ||
                j['resolved'] == true &&
                    const {'partial', 'failed', 'queued', 'running'}
                        .contains(j['status'])) &&
            (j['posterOnly'] == true) == poster &&
            (j['full'] == true) == full &&
            mode == j['mode'] &&
            j['requested'] == b['style'] &&
            !(poster &&
                j['status'] == 'ready' &&
                j['posterSource'] == 'photo' &&
                j['portraitVersion'] != 2) &&
            (const {'queued', 'running'}.contains(j['status']) ||
                _same(base, j['base']) &&
                    _sameMap(revisions, j['revisions'] ?? {})));
    if (reused != null) return reused;
    final name = a.stageName ??
        a.originalName ??
        a.translatedName ??
        a.romanizedName ??
        a.aliases.firstOrNull;
    if (name == null) throw ArgumentError('请先补充姓名');
    final sources = <String, String>{};
    for (final e in (bindings ?? db.reviewBindings())
        .entries
        .where((e) => e.value == id)) {
      final split = e.key.indexOf(':');
      sources[e.key.substring(0, split)] = e.key.substring(split + 1);
    }
    final previous =
        a.photoAssetId == null ? null : db.actorPosterSource(a.photoAssetId!);
    final j = _new(
        name,
        poster
            ? '单独海报'
            : full
                ? '完整查询'
                : '女优管理',
        mode: mode,
        style: b['style'])
      ..addAll({
        'actor': id,
        'revisions': revisions,
        'originalAsset':
            previous == null ? a.photoAssetId : previous['original_asset'],
        'photo': previous?['original_url'],
        'base': base,
        'sources': sources,
        'full': full,
        'posterOnly': poster,
        'requested': b['style']
      });
    db.saveActorJob(j);
    _wake();
    return j['id'];
  }

  String create(ReviewMap p, ReviewMap values, bool distinct, String? movie) {
    final sources = Map<String, String>.from(p['sources']);
    if (sources.isEmpty) throw ArgumentError('请选择来源身份');
    final seed = _validated(values)
      ..removeWhere((k, _) => !_aiFields.contains(k));
    if (seed['stageName'] == null) throw ArgumentError('艺名不能为空');
    final hits = _Index(db).matches(p['identity'], sources);
    final excluded = distinct
        ? [
            for (final e in p['matches'])
              if (e['bound'] != true) e['actorId']
          ]
        : [];
    // A common site ID is required. Similar names never join jobs.
    for (final j in db.actorJobs()) {
      if (j['auto'] != true ||
          ['cancelled', 'undone'].contains(j['status']) ||
          j['resolved'] == true) continue;
      final other = Map<String, String>.from(j['sources']);
      if (!sources.entries.any((e) => other[e.key] == e.value) ||
          sources.entries
              .any((e) => other.containsKey(e.key) && other[e.key] != e.value))
        continue;
      if (j['status'] == 'applied') {
        if (sources.entries.any(
            (e) => db.reviewBindings()['${e.key}:${e.value}'] != j['actor']))
          continue;
        _actor(j['actor']);
        if (movie != null) {
          db.addActorJobMovie(j['id'], movie);
          // Applied in the review transaction after the chosen cast is saved.
        }
        return j['id'];
      }
      if (movie != null) db.addActorJobMovie(j['id'], movie);
      if (sources.keys.any((k) => !other.containsKey(k))) {
        j['sources'] = {...other, ...sources};
        db.saveActorJob(j);
      }
      if (const {'failed', 'partial'}.contains(j['status'])) {
        if (_hits(j).isNotEmpty) {
          _finish(j, 'confirm', '发现来源绑定或重名档案，请核实身份');
        } else {
          _retry(j);
        }
      }
      return j['id'];
    }
    final j = _new(seed['stageName'], movie == null ? '网络新增' : '影片审核')
      ..addAll({
        'auto': true,
        'sources': sources,
        'seed': seed,
        'identity': p['identity'],
        'profiles': p['profiles'],
        'conflicts': p['conflicts'],
        'photo': p['photo'],
        'excluded': excluded
      });
    db.saveActorJob(j);
    if (movie != null) db.addActorJobMovie(j['id'], movie);
    if (hits.any(
            (e) => e['bound'] == true || !excluded.contains(e['actorId'])) ||
        _hits(j).isNotEmpty) {
      _finish(j, 'confirm', '发现来源绑定或重名档案，请核实身份');
    }
    _wake();
    return j['id'];
  }

  List<ReviewMap> _hits(ReviewMap j, {_Index? index}) {
    final merged = {
      ...j['identity'] as Map,
      ...j['values'] as Map,
      ...j['seed'] as Map
    };
    merged['aliases'] = {
      ...strings(j['identity']['aliases']),
      ..._spellings(j['values']),
      ...strings(j['seed']['aliases'])
    }.toList();
    return (index ?? _Index(db))
        .matches(Map<String, dynamic>.from(merged),
            Map<String, String>.from(j['sources']))
        .where((m) =>
            m['bound'] == true ||
            !strings(j['excluded']).contains(m['actorId']))
        .toList();
  }

  // Snapshot the confirmed actor, never the empty profile used for creation.
  // This is also used in memory for older resolved jobs with no baseline.
  void _prepareLinked(ReviewMap j, NasActor actor) {
    if ((j['values'] as Map).isEmpty) _mergeSources(j);
    j['searched'] = true;
    j.addAll({
      'actor': actor.id,
      'resolved': true,
      'base': _profile(actor),
      'revisions': db.actorVersions(actor.id),
    });
    j.remove('selected');
    j.remove('selectionVersions');
    _selectDefaults(j);
    final errors = j['errors'] as Map;
    j['status'] = errors.isEmpty ? 'ready' : 'partial';
    j['step'] = errors.isEmpty ? '已关联已有档案，等待选择资料和海报' : errors.values.join('\n');
  }

  // Adapt the deserialized job for both previews and commands. Opening a
  // legacy record must not write the database or dispatch another AI request.
  ReviewMap _forReview(ReviewMap j, {_Index? index}) {
    if (j['resolved'] == true &&
        j['revisions'] == null &&
        j['status'] == 'applied' &&
        j['actor'] != null) {
      final actor = db.findActor(j['actor']);
      if (actor != null && actor.archivedAt == null) _prepareLinked(j, actor);
    }
    // A name or source may have matched only after a partial job completed.
    if (_pendingActor(j) && _hits(j, index: index).isNotEmpty) {
      j['status'] = 'confirm';
      j['step'] = '发现来源绑定或重名档案，请核实身份';
    }
    return j;
  }

  void _auto(ReviewMap j) {
    final hits = _hits(j);
    if (hits.isNotEmpty) {
      _finish(j, 'confirm', '存在来源冲突或未排除的重名档案');
      return;
    }
    final values = _validated(j['values']);
    if (values['stageName'] == null || j['poster'] == null)
      throw ArgumentError('未取得有效资料和海报');
    _createAndLink(j, {...values, 'photoAssetId': j['poster']});
  }

  void _createAndLink(ReviewMap j, ReviewMap values) {
    final id =
        db.createActor(stageName: values['stageName'], gender: 'female').id;
    if (values['birthDate'] != null)
      values['birthMonth'] = values['birthDate'].substring(0, 7);
    final actor = db.updateActor(id, _columns(values))!;
    db.bindReviewActor(id, Map<String, String>.from(j['sources']));
    db.linkActorJob(j['id'], id);
    j.addAll({
      'actor': id,
      'after': _profile(actor),
      'afterRevisions': db.actorVersions(id),
      'selected': <String>[]
    });
    _finish(j, 'applied', '已创建并关联');
  }

  // A preview is read-only. Compare the revisions the user actually saw
  // inside the write transaction. Older clients must match the saved baseline.
  bool _stale(ReviewMap j, Map current, Map revisions, String key) {
    final written = (j['after'] as Map?)?.containsKey(key) == true;
    final values = written ? j['after'] : j['base'];
    final baseline = written ? j['afterRevisions'] : j['revisions'];
    return !_same(current[key], values?[key]) ||
        baseline != null && (baseline[key] ?? 0) != (revisions[key] ?? 0);
  }

  Iterable<String> _candidates(ReviewMap j) sync* {
    for (final k in (j['values'] as Map).keys.cast<String>()) {
      if (_reviewKey(j, k) && k != 'photoAssetId' && j['values'][k] != null)
        yield k;
    }
    if (j['poster'] != null && !_series(j)) yield 'photoAssetId';
  }

  bool _pendingActor(ReviewMap j) =>
      j['auto'] == true &&
      j['actor'] == null &&
      j['status'] == 'partial' &&
      j['resolved'] != true &&
      clean(j['seed']?['stageName']).isNotEmpty &&
      j['sources'] is Map &&
      (j['sources'] as Map).isNotEmpty;

  bool _canReview(ReviewMap j) =>
      (_pendingActor(j) || _company(j) || j['actor'] != null) &&
      (j['resolved'] != true || j['revisions'] != null) &&
      ['ready', 'partial', 'applied'].contains(j['status']) &&
      _candidates(j).isNotEmpty;

  Map<String, int> _reviewVersions(ReviewMap j, Map revisions) => {
        for (final k in _candidates(j)) k: revisions[k] ?? 0,
        if (!_company(j) && j['values']['birthDate'] != null)
          'birthMonth': revisions['birthMonth'] ?? 0,
      };

  void _apply(ReviewMap j, [ReviewMap request = const {}]) {
    if (!_canReview(j)) throw ArgumentError('当前记录不能应用');
    final keys = strings(j['selected']).toSet();
    if (keys.isEmpty || !_candidates(j).toSet().containsAll(keys))
      throw ArgumentError('请选择有效资料或海报');
    final id = j['actor'];
    final creating = _pendingActor(j);
    final now = creating
        ? const <String, dynamic>{}
        : _company(j)
            ? _companyProfile(j)
            : _profile(_actor(id));
    final revisions = creating
        ? const <String, int>{}
        : _company(j)
            ? _versions(j)
            : db.actorVersions(id);
    final preview = request['reviewVersions'];
    if ((j['auto'] == true || j['fillOnly'] == true) &&
        (preview is! Map || !request.containsKey('selected'))) {
      throw ArgumentError('请重新打开记录，核对后再手动覆盖');
    }
    for (final k in {...keys, if (keys.contains('birthDate')) 'birthMonth'}) {
      final changed = preview == null
          ? _stale(j, now, revisions, k) ||
              (j['after']?[k] != null && j['afterRevisions'] == null)
          : preview is! Map ||
              preview[k] is! int ||
              preview[k] != (revisions[k] ?? 0);
      if (changed) throw ArgumentError('档案已修改，请重新打开记录核对后再应用');
    }
    if (_company(j)) {
      _writeCompany(j);
      return;
    }
    final write = <String, dynamic>{};
    for (final k in keys) {
      final v = k == 'photoAssetId' ? j['poster'] : j['values'][k];
      if (v == null) throw ArgumentError('候选内容无效');
      write[k] = v;
    }
    if (creating) {
      // The confirmed identity supplies the required name even for a poster-only selection.
      write['stageName'] ??= j['seed']['stageName'];
      if (_hits({...j, 'values': write}).isNotEmpty) {
        throw ArgumentError('存在来源绑定或重名档案，请核实身份后再建档');
      }
      _createAndLink(j, write);
      return;
    }
    if (write['birthDate'] != null) {
      write['birthMonth'] = write['birthDate'].substring(0, 7);
    } else if (write['birthMonth'] != null &&
        now['birthDate'] != null &&
        !now['birthDate'].startsWith(write['birthMonth'])) {
      throw ArgumentError('出生年月与日期冲突');
    }
    final changes = {...write}..removeWhere((k, v) => _same(now[k], v));
    if (changes.keys.any([
      'stageName',
      'originalName',
      'translatedName',
      'aliases',
      'romanizedName'
    ].contains)) {
      final index = _Index(db);
      final known = index.matches(now, {}).map((m) => m['actorId']).toSet()
        ..add(id);
      if (index.matches(changes, {}).any((m) => !known.contains(m['actorId'])))
        throw ArgumentError('与其他档案重名，请先核实姓名或别名');
    }
    final result = changes.isEmpty
        ? now
        : _profile(db.updateActor(id, _columns(changes))!);
    final latest = db.actorVersions(id);
    j['afterRevisions'] = {
      ...?j['afterRevisions'] as Map?,
      for (final k in write.keys) k: latest[k] ?? 0
    };
    j['after'] = {
      ...?j['after'] as Map?,
      for (final k in write.keys) k: result[k]
    };
    j['selected'] = <String>[];
    _finish(j, 'applied', '已按选择应用');
  }

  void _draft(ReviewMap j, ReviewMap b) {
    if (!_canReview(j)) throw ArgumentError('当前不可编辑');
    final raw = b['values'] ?? const {};
    if (raw is! Map) throw ArgumentError('候选资料无效');
    final edited = _company(j) ? _companyValues(j, raw) : _validated(raw);
    if (edited.keys.any((k) => !j['values'].containsKey(k)))
      throw ArgumentError('候选字段已变化');
    final selected = strings(b['selected']).toSet();
    if (!_candidates(j).toSet().containsAll(selected)) {
      throw ArgumentError('勾选内容已变化，请刷新后核对');
    }
    j['values'].addAll(edited);
    j['selectionVersions'] = b['reviewVersions'] is Map
        ? {
            for (final k in [
              ...selected,
              if (selected.contains('birthDate')) 'birthMonth'
            ])
              if (b['reviewVersions'][k] is int) k: b['reviewVersions'][k]
          }
        : null;
    j['selected'] = selected.toList();
    db.saveActorJob(j);
  }

  ReviewMap _summary(ReviewMap j, {bool listing = false}) {
    final base = j['base'] as Map, values = j['values'] as Map;
    final written = j['after'] as Map? ?? const {};
    final changes = values.keys
        .where((k) => _reviewKey(j, k) && !_same(values[k], base[k]));
    return {
      for (final k in [
        'id',
        'version',
        'actor',
        'name',
        'source',
        'step',
        'status',
        'created',
        'finished',
        'mode',
        'posterSource',
        'auto',
        'style',
        'poster',
        'full',
        'posterOnly'
      ])
        k: j[k],
      'type': j['type'] ?? 'actor',
      if (_company(j)) ...{
        'publisherId': j['publisherId'],
        'seriesId': j['seriesId'],
        'publisherName': j['publisherName'],
        'fillOnly': j['fillOnly'] == true && j['manualReview'] != true,
      },
      'updated': j['updated'] ?? j['finished'] ?? j['created'],
      'photo': base['photoAssetId'],
      'romanizedName': base['romanizedName'] ?? values['romanizedName'],
      'names': {
        if (_company(j))
          ...[
            j['publisherName'],
            base['companyOriginalName'],
            base['seriesOriginalName'],
            base['seriesTranslation'],
            values['companyOriginalName'],
            values['seriesOriginalName'],
            values['seriesTranslation']
          ].whereType<String>(),
        for (final profile in [base, values, written])
          ..._spellings(Map<String, dynamic>.from(profile))
      }.toList(),
      'canReview': _canReview(j),
      if (_pendingActor(j)) 'pendingActor': true,
      'repeatApply': true,
      'retryCount': j['retryCount'] ?? 0,
      if (!listing) 'retryOptions': true,
      if (j['resolved'] == true) 'linkedExisting': true,
      if (j['status'] == 'confirm') 'reviewAfterLink': true,
      if (j['status'] == 'applied')
        'remaining':
            _candidates(j).where((k) => !written.containsKey(k)).length,
      if (listing && j['posterOnly'] == true && _canReview(j))
        'reviewVersions': _reviewVersions(
            j, _company(j) ? _versions(j) : db.actorVersions(j['actor'])),
      'additions': changes.where((k) => base[k] == null).length,
      'replacements': changes.where((k) => base[k] != null).length,
      'appliedFields': written.keys
          .where((k) =>
              k != 'photoAssetId' &&
              !(k == 'birthMonth' && written.containsKey('birthDate')))
          .length,
      'appliedPoster': written['photoAssetId'] != null,
      'failedSteps': (j['errors'] as Map).keys.toList(),
    };
  }

  ReviewMap _safeCompanyPreview(ReviewMap j) {
    try {
      return _companyProfile(j);
    } on ArgumentError {
      return {};
    }
  }

  ReviewMap _preview(ReviewMap j) {
    final String? id = j['actor'];
    final actor = id == null ? null : db.findActor(id);
    final current = _company(j)
        ? _safeCompanyPreview(j)
        : actor == null
            ? <String, dynamic>{}
            : _profile(actor);
    final revisions = _company(j)
        ? _versions(j)
        : id == null
            ? const <String, int>{}
            : db.actorVersions(id);
    bool changed(String k) =>
        _company(j) && _identityChanged(j, current, revisions) ||
        _stale(j, current, revisions, k);
    final versions = _reviewVersions(j, revisions);
    final saved = j['selectionVersions'];
    bool staleChoice(String key) => saved is Map && saved.containsKey(key)
        ? saved[key] != versions[key]
        : changed(key) || (j['after'] as Map?)?.containsKey(key) == true;
    return {
      ..._summary(j),
      'missingFields':
          strings(j['missingFields']).where((k) => _reviewKey(j, k)).toList(),
      for (final k in ['base', 'values', 'after', 'errors']) k: j[k],
      'selected': [
        for (final k in strings(j['selected']))
          if (versions.containsKey(k) &&
              !staleChoice(k) &&
              (k != 'birthDate' || !staleChoice('birthMonth')))
            k
      ],
      'current': current,
      if (_canReview(j)) ...{
        'reviewVersions': versions,
        'conflicts': [
          for (final k in _candidates(j))
            if (changed(k) || k == 'birthDate' && changed('birthMonth')) k
        ]
      }
    };
  }

  ReviewMap _detail(ReviewMap j) => {
        ..._preview(j),
        'usage': db.actorUsage(j['id']),
        'movies': db.actorJobMovies(j['id']),
        if (j['status'] == 'confirm') 'matches': _hits(j)
      };

  // Never infer a selection from the saved draft for a reviewed submission.
  // The poster asset, base snapshot and actor always come from this job.
  void _applyReview(ReviewMap j, ReviewMap item) {
    if (!_canReview(j)) throw ArgumentError('没有可应用的结果');
    final keys = item['selected'];
    if (keys is! List ||
        keys.isEmpty ||
        keys.any((k) =>
            k is! String ||
            !_reviewKey(j, k) && k != 'photoAssetId' ||
            (k == 'photoAssetId'
                ? j['poster'] == null
                : !j['values'].containsKey(k)))) {
      throw ArgumentError('勾选内容无效，请重新核对');
    }
    if (item.containsKey('edits')) {
      final edits = item['edits'];
      if (edits is! Map ||
          edits.keys.any((k) => !keys.contains(k) || k == 'photoAssetId')) {
        throw ArgumentError('候选字段无效');
      }
      final validated =
          _company(j) ? _companyValues(j, edits) : _validated(edits);
      if (validated.length != edits.length) throw ArgumentError('候选值不能为空');
      j['values'].addAll(validated);
    }
    j['selected'] = keys.toSet().toList();
    _apply(j, item);
  }

  ReviewMap _batch(ReviewMap b) {
    final preview = b['op'] == 'batchReview',
        deleting = b['op'] == 'batchDelete',
        cancel = b['op'] == 'batch' && b['cancel'] == true;
    final retry = b['op'] == 'batchRetry';
    if (retry && !const {'missing', 'full', 'poster'}.contains(b['retry'])) {
      throw ArgumentError('请选择重试方式');
    }
    final items = b['items'];
    if (items is! List ||
        items.isEmpty ||
        items.length > 2000 ||
        items.any((item) =>
            item is! ReviewMap ||
            item['id'] is! String ||
            item['version'] is! int)) {
      throw ArgumentError('请选择 1 至 2000 条有效任务');
    }
    final jobs = <ReviewMap>[], failures = <ReviewMap>[];
    final changed = <String>[], seen = <String>{};
    for (final item in items.cast<ReviewMap>()) {
      final String id = item['id'];
      var name = '';
      void process() {
        final j = db.actorJob(id);
        if (j == null) throw ArgumentError('记录已不存在');
        _forReview(j);
        name = j['name'];
        if (!seen.add(id)) throw ArgumentError('重复的任务');
        if (j['version'] != item['version'] ||
            (retry || b['op'] == 'batchApply' || item.containsKey('actor')) &&
                item['actor'] != j['actor']) {
          throw ArgumentError('任务版本已变化，请刷新后重新核对');
        }
        if (deleting) {
          db.deleteActorJob(j);
          return;
        }
        if (_company(j) &&
            !preview &&
            !cancel &&
            (!retry && b['op'] != 'batchApply' ||
                item['type'] != 'publisher' ||
                item['publisherId'] != j['publisherId'] ||
                item['seriesId'] != j['seriesId'])) {
          throw ArgumentError('厂商或系列身份不符');
        }
        if (retry) {
          if (!const {'failed', 'partial', 'cancelled'}.contains(j['status'])) {
            throw ArgumentError('当前状态不可批量重试');
          }
          if (_company(j)) {
            _companyProfile(j);
          } else if (j['actor'] != null) {
            _actor(j['actor']);
          }
          _restart(
              j, b['retry'], {'mode': item['mode'], 'style': item['style']});
        } else if (preview) {
          if (!_canReview(j)) throw ArgumentError('没有可应用的结果');
          if (_company(j)) {
            _companyProfile(j);
          } else if (!_pendingActor(j)) {
            _actor(j['actor']);
          }
          jobs.add(_preview(j));
        } else if (cancel) {
          _cancel(j);
        } else if (b['op'] == 'batchApply' ||
            item.containsKey('selected') ||
            item.containsKey('edits')) {
          _applyReview(j, item);
        } else {
          // Legacy clients send only a reference and expect their saved choices.
          _apply(j);
        }
      }

      try {
        if (preview) {
          process();
        } else {
          db.transaction(process);
          changed.add(name);
        }
      } on ArgumentError catch (e) {
        failures.add({'id': id, 'name': name, 'reason': e.message});
      }
    }
    return {
      if (preview) 'jobs': jobs,
      'changed': changed,
      'skipped': [for (final f in failures) f['name']],
      'failures': failures,
    };
  }

  void _reserve(
      String call, String job, ActorAiEndpoint endpoint, String prompt,
      {bool trial = false, bool reference = false}) {
    final day = aiDay,
        reserve = endpoint.reserve(prompt, trial: trial, reference: reference);
    final num limit = endpoint.config['limit'];
    if (limit > 0 && db.actorSpend(day) + reserve > limit)
      throw ArgumentError('今日额度不足，已停止请求');
    db.reserveActorCall(call, job, day, endpoint.model, reserve);
  }

  Future<ReviewMap> _models(ReviewMap b) async {
    final id = newUuidV4();
    try {
      final (endpoint, key) = settings.catalogConnection(b);
      return await provider.modelCatalog(id, endpoint, key);
    } on AiHttpFailure catch (e) {
      throw ArgumentError('获取模型列表 · ${e.message}');
    } on ArgumentError catch (e) {
      throw ArgumentError('获取模型列表 · ${e.message}');
    } on TimeoutException {
      throw ArgumentError('获取模型列表超时，请检查飞牛到服务商的网络');
    } on SocketException {
      throw ArgumentError('获取模型列表 · 飞牛无法连接服务商，请检查基础地址和网络');
    } catch (_) {
      throw ArgumentError('获取模型列表 · 响应格式无效，请检查列表路径或手动填写模型 ID');
    } finally {
      provider.abort(id);
    }
  }

  Future<ReviewMap> _test(ReviewMap b, {required bool trial}) async {
    final cfg = settings.data;
    if (b.containsKey('version') && b['version'] != cfg['version'])
      throw ArgumentError('设置已变化，请重新打开');
    final image = b['kind'] == 'image' ||
        b['kind'] == null &&
            b['model'] == ActorAiEndpoint(cfg, image: true).model;
    final endpoint = ActorAiEndpoint(cfg, image: image);
    if (b['model'] != null && endpoint.model != b['model'])
      throw ArgumentError('模型设置已变化');
    final stage = !trial
        ? '检查模型列表'
        : image
            ? '试生成图片'
            : '试发文本 · ${endpoint.protocol}';
    final id = newUuidV4(), epoch = _epoch;
    final prompt = image
        ? 'A small blue ceramic teapot on a wooden table, studio lighting, no people or text.'
        : 'Reply with OK.';
    try {
      final key = settings.key(endpoint.provider);
      if (!trial) {
        final catalog = await provider.modelCatalog(id, endpoint, key);
        if (epoch != _epoch) throw ArgumentError('服务状态已变化');
        if (!(catalog['models'] as List).contains(endpoint.model)) {
          throw ArgumentError('连接成功，模型列表中未找到该 ID，可核对后单独试用');
        }
        return {'ok': true};
      }
      if (b['confirmed'] != true ||
          !['text', 'image'].contains(b['kind']) ||
          !b.containsKey('version')) throw ArgumentError('请先确认测试费用');
      if (endpoint.grok && b['imageProvider'] != 'grok') {
        throw ArgumentError('请在支持 Grok 的客户端确认生图服务商');
      }
      _reserve(id, 'trial', endpoint, prompt, trial: true);
      final result = await provider
          .request(id, endpoint, key, prompt: prompt, trial: true)
          .timeout(Duration(seconds: image ? 240 : 60));
      if (epoch != _epoch) throw ArgumentError('服务状态已变化');
      final tokens = actorTokens(result, image),
          usd = endpoint.estimate(tokens);
      db.finishActorCall(id, tokens, usd, usd == null ? 'unknown' : 'estimate');
      if (!image) {
        if (actorText(result).isEmpty) throw const FormatException();
        return {'ok': true};
      }
      final bytes = actorImage(result);
      _mime(bytes);
      return {'ok': true, 'preview': base64Encode(bytes)};
    } on AiHttpFailure catch (e) {
      if (trial && epoch == _epoch) db.finishActorCall(id, {}, 0, 'rejected');
      throw ArgumentError('$stage · ${e.message}');
    } on ArgumentError catch (e) {
      throw ArgumentError('$stage · ${e.message}');
    } on TimeoutException {
      throw ArgumentError('$stage · 测试超时，请先核对平台账单再重试');
    } on SocketException {
      throw ArgumentError('$stage · 连接失败，请检查飞牛网络和服务地址');
    } catch (_) {
      throw ArgumentError('$stage · 响应格式不兼容，请核对接口路径、协议和模型');
    } finally {
      provider.abort(id);
    }
  }

  Future<ReviewMap> handle(ReviewMap b) async {
    final op = b['op'];
    switch (op) {
      case 'settings':
        return {
          ...settings.public(),
          'companyAi': true,
          'styles': posterScenes.keys.toList()
        };
      case 'models':
        return _models(b);
      case 'save':
        settings.save(b);
        return settings.public();
      case 'test':
        return _test(b, trial: false);
      case 'trial':
        return _test(b, trial: true);
      case 'list':
        var pos = 0;
        late final index = _Index(db);
        return {
          'companyAi': true,
          'batchReview': true,
          'batchRetry': true,
          'deleteRecords': true,
          'jobs': [
            for (final j in db.actorJobs())
              if (!_company(j) || b['includeCompanies'] == true)
                {
                  ..._summary(
                      _forReview(j, index: _pendingActor(j) ? index : null),
                      listing: true),
                  if (j['status'] == 'queued') 'position': ++pos
                }
          ]
        };
      case 'brandRelation':
        if (b['link'] is! bool) throw ArgumentError('请选择关联操作');
        db.setBrandRelation(
            clean(b['maker']), clean(b['label']), clean(b['relationVersion']),
            link: b['link']);
        return {'ok': true};
      case 'enqueueCompany':
        final ids = strings(b['ids']).toSet();
        if (ids.isEmpty || ids.length > 2000) throw ArgumentError('请选择厂商或系列');
        final active = db.actorJobs(forEnqueue: true);
        return db.transaction(() => {
              'ids': [
                for (final id in ids)
                  _queueCompany(id, b,
                      series: b['series'] == true, active: active),
              ]
            });
      case 'enqueue':
        final ids = strings(b['ids']).toSet();
        if (ids.isEmpty || ids.length > 2000)
          throw ArgumentError('请选择 1 至 2000 位女优');
        final active = db.actorJobs(forEnqueue: true);
        final bindings = db.reviewBindings();
        return db.transaction(() => {
              'ids': [
                for (final id in ids)
                  existing(id, b, active: active, bindings: bindings)
              ]
            });
      case 'batchRetry':
      case 'batchDelete':
      case 'batchReview':
      case 'batchApply':
      case 'batch':
        return _batch(b);
    }
    final j = db.actorJob(clean(b['id']));
    if (j == null) throw ArgumentError('记录不存在');
    _forReview(j);
    if (op == 'detail') return _detail(j);
    if (b['version'] != j['version']) throw ArgumentError('记录已变化，请刷新后再试');
    return db.transaction(() {
      switch (op) {
        case 'delete':
          db.deleteActorJob(j);
        case 'move':
          db.moveActorJob(j['id'], b['position'] as int);
        case 'cancel':
          _cancel(j);
        case 'draft':
          _draft(j, b);
        case 'apply':
          if (b.containsKey('values') || b.containsKey('selected'))
            _draft(j, b);
          _apply(j, b);
        case 'resolve':
          if (j['status'] != 'confirm') throw ArgumentError('状态已变化');
          final hits = _hits(j);
          if (b['actor'] != null) {
            final actor = _actor(b['actor']);
            if (!hits.any((e) => e['actorId'] == actor.id))
              throw ArgumentError('请重新选择');
            if (hits.any((e) => e['bound'] == true && e['actorId'] != actor.id))
              throw ArgumentError('来源已绑定其他档案，请重新核对');
            _prepareLinked(j, actor);
            db.linkActorJob(j['id'], actor.id);
            j['finished'] = _now();
            db.saveActorJob(j);
          } else {
            if (hits.any((e) => e['bound'] == true))
              throw ArgumentError('来源已绑定，不可重复建档');
            j['excluded'] = [
              ...strings(j['excluded']),
              for (final h in hits) h['actorId']
            ];
            if ((j['errors'] as Map).isNotEmpty) {
              _finish(j, 'partial', (j['errors'] as Map).values.join('\n'));
            } else {
              _retry(j);
            }
          }
        case 'retry':
        case 'poster':
          _restart(
              j,
              op == 'poster'
                  ? 'poster'
                  : b['full'] == true
                      ? 'full'
                      : 'missing',
              b);
        default:
          throw ArgumentError('未知操作');
      }
      return {'ok': true};
    });
  }

  // Single and batch retries have the same semantics. Only an explicit
  // poster remake discards the render cache, never the last usable candidate.
  void _restart(ReviewMap j, String action, ReviewMap b) {
    final poster = action == 'poster';
    if (!const {'failed', 'partial', 'cancelled'}.contains(j['status']) &&
        !(poster && j['status'] == 'ready')) {
      throw ArgumentError('当前不可重试');
    }
    if (b.containsKey('selected')) _retryDraft(j, b);
    if (j['auto'] == true && j['actor'] == null && _hits(j).isNotEmpty) {
      _finish(j, 'confirm', '发现来源绑定或重名档案，请核实身份');
      return;
    }
    if (action == 'full') {
      if (j['actor'] == null && !_company(j) && j['auto'] != true) {
        throw ArgumentError('请先核实身份');
      }
      if (j['source'] == '单独海报') j['source'] = '完整查询';
      j['full'] = true;
      j['posterOnly'] = false;
      j['textDone'] = false;
      j['refreshText'] = true;
    }
    if (action != 'missing' && j['fillOnly'] == true) j['manualReview'] = true;
    if (!poster) {
      _retry(j);
      return;
    }
    if (_company(j)) {
      if (_series(j) || b['mode'] != 'brand') throw ArgumentError('厂商海报模式无效');
    } else {
      if (!['photo', 'creative'].contains(b['mode']) ||
          b['style'] != null && b['style'] is! String) {
        throw ArgumentError('海报模式无效');
      }
      j['requested'] = b['style'];
      j['style'] = b['mode'] == 'creative' ? _style(b['style']) : null;
      db.clearActorRender(j['id']);
      j.remove('rendered');
    }
    j['mode'] = b['mode'];
    j['remakePoster'] = true;
    final priorError = j['errors']['text'];
    _retry(j);
    if (j['textDone'] != true && j['posterOnly'] != true) {
      j['errors']['text'] = priorError ?? '资料未完成，请单独重试';
      db.saveActorJob(j);
    }
  }

  void _retryDraft(ReviewMap j, ReviewMap b) {
    // Only manual previews can carry edits into a retry. An automatic task
    // must never write client edits as a side effect of resuming the worker.
    if (_pendingActor(j) ||
        j['fillOnly'] == true && j['manualReview'] != true) {
      throw ArgumentError('自动任务请先保存选择');
    }
    _draft(j, b);
  }

  void _retry(ReviewMap j) {
    if (const {'failed', 'partial', 'cancelled'}.contains(j['status'])) {
      j['retryCount'] = (j['retryCount'] ?? 0) + 1;
    }
    j.remove('call');
    if (j['poster'] == null || j['remakePoster'] == true) {
      j.remove('portraitSearch');
      j.remove('unavailable');
    }
    j.remove('finished');
    j.addAll(
        {'status': 'queued', 'step': '等待处理', 'errors': <String, dynamic>{}});
    db.saveActorJob(j, enqueue: true);
    _wake();
  }

  void _cancel(ReviewMap j) {
    if (!['queued', 'running', 'confirm'].contains(j['status']))
      throw ArgumentError('当前不可取消');
    _finish(j, 'cancelled', j['call'] == null ? '已取消' : '已中断，外部请求可能计费');
    provider.abort(j['id']);
  }
}
