part of 'review_service.dart';

const _fields = {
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
  'careerPeriod',
  'debutMonth',
  'debutDescription',
  'accountUrl',
  'officialSiteUrl'
};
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
      {ActorAiProvider? provider, this.compose = composePoster})
      : provider = provider ?? ActorAiProvider(),
        settings = ActorAiSettings(db);
  final NasLibraryDatabase db;
  final NasArtworkService art;
  final ReviewCatalog catalog;
  final ActorAiProvider provider;
  final ActorAiSettings settings;
  final PosterComposer compose;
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
    if (!['creative', 'photo'].contains(mode)) throw ArgumentError('未知海报类型');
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

  String existing(String id, ReviewMap b,
      {List<ReviewMap>? active, Map<String, String>? bindings}) {
    final a = _actor(id), base = _profile(a);
    final poster = b['posterOnly'] == true, full = b['full'] == true;
    final mode = b['mode'] ?? settings.data['mode'];
    for (final j in active ?? db.actorJobs(active: true)) {
      if (j['actor'] == id &&
          (j['status'] != 'ready' ||
              _same(base, j['base']) &&
                  _same(db.actorVersions(id), j['revisions'])) &&
          j['posterOnly'] == poster &&
          j['full'] == full &&
          mode == j['mode'] &&
          j['requested'] == b['style'] &&
          ['running', 'queued', 'ready'].contains(j['status'])) return j['id'];
    }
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
        'revisions': db.actorVersions(id),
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
    final seed = _validated(values);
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
          ['cancelled', 'failed', 'undone'].contains(j['status']) ||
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

  List<ReviewMap> _hits(ReviewMap j) {
    final merged = {
      ...j['identity'] as Map,
      ...j['values'] as Map,
      ...j['seed'] as Map
    };
    merged['aliases'] = {
      ...strings(j['identity']['aliases']),
      ...strings(j['values']['aliases']),
      ...strings(j['seed']['aliases'])
    }.toList();
    return _Index(db)
        .matches(Map<String, dynamic>.from(merged),
            Map<String, String>.from(j['sources']))
        .where((m) =>
            m['bound'] == true ||
            !strings(j['excluded']).contains(m['actorId']))
        .toList();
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
    final id =
        db.createActor(stageName: values['stageName'], gender: 'female').id;
    if (values['birthDate'] != null)
      values['birthMonth'] = values['birthDate'].substring(0, 7);
    final actor =
        db.updateActor(id, _columns({...values, 'photoAssetId': j['poster']}))!;
    db.bindReviewActor(id, Map<String, String>.from(j['sources']));
    db.linkActorJob(j['id'], id);
    j.addAll(
        {'actor': id, 'after': _profile(actor), 'savedAt': actor.updatedAt});
    _finish(j, 'applied', '已创建并关联');
  }

  void _apply(ReviewMap j) {
    if (j['auto'] == true || !['ready', 'partial'].contains(j['status']))
      throw ArgumentError('当前记录不能应用');
    final id = j['actor'], now = _profile(_actor(id));
    final revisions = db.actorVersions(id);
    bool changed(String k) =>
        !_same(now[k], j['base'][k]) || revisions[k] != j['revisions']?[k];
    final keys = strings(j['selected']).toSet();
    final write = <String, dynamic>{};
    final before = <String, dynamic>{};
    for (final k in keys) {
      final v = k == 'photoAssetId' ? j['poster'] : j['values'][k];
      if (v == null || _same(now[k], v)) continue;
      if (changed(k)) throw ArgumentError('档案已修改，冲突字段 $k，请重新核对');
      write[k] = v;
      before[k] = now[k];
    }
    if (write.isEmpty) throw ArgumentError('没有选中可应用的变更');
    if (write['birthDate'] != null) {
      if (changed('birthMonth')) throw ArgumentError('出生月份已修改');
      write['birthMonth'] = write['birthDate'].substring(0, 7);
      before['birthMonth'] = now['birthMonth'];
    } else if (write['birthMonth'] != null &&
        now['birthDate'] != null &&
        !now['birthDate'].startsWith(write['birthMonth'])) {
      throw ArgumentError('出生年月与日期冲突');
    }
    if (write.keys.any([
      'stageName',
      'originalName',
      'translatedName',
      'aliases',
      'romanizedName'
    ].contains)) {
      final index = _Index(db);
      final known = index.matches(now, {}).map((m) => m['actorId']).toSet()
        ..add(id);
      if (index.matches(write, {}).any((m) => !known.contains(m['actorId'])))
        throw ArgumentError('与其他档案重名，请先核实姓名或别名');
    }
    j['before'] = before;
    final result = _profile(db.updateActor(id, _columns(write))!);
    j['after'] = {for (final k in write.keys) k: result[k]};
    j['afterRevisions'] = db.actorVersions(id);
    _finish(j, 'applied', '已按选择应用');
  }

  void _undo(ReviewMap j) {
    if (j['status'] != 'applied') throw ArgumentError('仅已生效任务可撤销');
    final a = _actor(j['actor']), now = _profile(a);
    if (j['auto'] == true) {
      db.undoActorLinks(j['id'], a.id);
      final archive = j['resolved'] != true &&
          a.updatedAt == j['savedAt'] &&
          !db.actorHasLinks(a.id) &&
          _same(now, j['after']) &&
          a.publisherIds.isEmpty;
      if (archive) db.archiveActor(a.id);
      _finish(j, 'undone', archive ? '已撤销关联并归档新档案' : '已撤销本次关联，保留档案');
      return;
    }
    final restore = <String, dynamic>{};
    final after = j['after'] as Map;
    final revisions = db.actorVersions(a.id);
    for (final k in after.keys) {
      if (_same(now[k], after[k]) && revisions[k] == j['afterRevisions']?[k]) {
        // Compact snapshots omit empty lists, but the aliases column requires
        // a list even when undoing the first alias ever added to a profile.
        final previous = j['before'][k];
        restore[k] = k == 'aliases' && previous == null ? <String>[] : previous;
      }
    }
    if (after.containsKey('birthDate') &&
        (!restore.containsKey('birthDate') ||
            !restore.containsKey('birthMonth'))) {
      restore.remove('birthDate');
      restore.remove('birthMonth');
    }
    if (restore.isNotEmpty) db.updateActor(a.id, _columns(restore));
    _finish(j, 'undone',
        '已恢复 ${restore.length} 项，保留 ${after.length - restore.length} 项后续修改');
  }

  void _draft(ReviewMap j, ReviewMap b) {
    if (j['auto'] == true || !['ready', 'partial'].contains(j['status']))
      throw ArgumentError('当前不可编辑');
    final edited = _validated(b['values'] as Map);
    if (edited.keys.any((k) => !j['values'].containsKey(k)))
      throw ArgumentError('候选字段已变化');
    j['values'] = edited;
    j['selected'] = strings(b['selected'])
        .where((k) =>
            edited.containsKey(k) || k == 'photoAssetId' && j['poster'] != null)
        .toSet()
        .toList();
    db.saveActorJob(j);
  }

  ReviewMap _summary(ReviewMap j) => {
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
          'auto',
          'style',
          'poster'
        ])
          k: j[k],
        'photo': j['base']['photoAssetId']
      };
  ReviewMap _detail(ReviewMap j) => {
        ..._summary(j),
        'missingFields': j['missingFields'] ?? const <String>[],
        for (final k in [
          'base',
          'values',
          'selected',
          'errors',
          'before',
          'after'
        ])
          k: j[k],
        'current': switch (
            j['actor'] == null ? null : db.findActor(j['actor'])) {
          null => <String, dynamic>{},
          final a => _profile(a)
        },
        'usage': db.actorUsage(j['id']),
        'movies': db.actorJobMovies(j['id']),
        if (j['status'] == 'confirm') 'matches': _hits(j)
      };
  void _reserve(
      String call, String job, ActorAiEndpoint endpoint, String prompt) {
    final day = aiDay, reserve = endpoint.reserve(prompt);
    final num limit = endpoint.config['limit'];
    if (limit > 0 && db.actorSpend(day) + reserve > limit)
      throw ArgumentError('今日额度不足，已停止请求');
    db.reserveActorCall(call, job, day, endpoint.model, reserve);
  }

  Future<ReviewMap> _models(ReviewMap b) async {
    final id = newUuidV4();
    try {
      final (endpoint, key) = settings.catalogConnection(b);
      final result = await provider
          .request(id, endpoint, key)
          .timeout(const Duration(seconds: 15));
      final ids = actorModelIds(result, deepSeek: endpoint.deepSeek);
      if (ids.any((id) => id.contains(key))) throw const FormatException();
      return {'models': ids};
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
    final image =
        b['kind'] == 'image' || b['kind'] == null && b['model'] == cfg['image'];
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
      if (trial) {
        if (b['confirmed'] != true ||
            !['text', 'image'].contains(b['kind']) ||
            !b.containsKey('version')) throw ArgumentError('请先确认测试费用');
        _reserve(id, 'trial', endpoint, prompt);
      }
      final result = await provider
          .request(id, endpoint, key,
              prompt: trial ? prompt : null, trial: trial)
          .timeout(Duration(seconds: trial ? (image ? 240 : 60) : 15));
      if (epoch != _epoch) throw ArgumentError('服务状态已变化');
      if (!trial) {
        if (!actorModelIds(result, deepSeek: endpoint.deepSeek)
            .contains(endpoint.model))
          throw ArgumentError('连接成功，模型列表中未找到该 ID，可核对后单独试用');
        return {'ok': true};
      }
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
        return {...settings.public(), 'styles': posterScenes.keys.toList()};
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
        return {
          'jobs': [
            for (final j in db.actorJobs())
              {..._summary(j), if (j['status'] == 'queued') 'position': ++pos}
          ]
        };
      case 'enqueue':
        final ids = strings(b['ids']).toSet();
        if (ids.isEmpty || ids.length > 2000)
          throw ArgumentError('请选择 1 至 2000 位女优');
        final active = db.actorJobs(active: true);
        final bindings = db.reviewBindings();
        return db.transaction(() => {
              'ids': [
                for (final id in ids)
                  existing(id, b, active: active, bindings: bindings)
              ]
            });
      case 'batch':
        final changed = <String>[], skipped = <String>[];
        for (final item in b['items'] as List) {
          final j = db.actorJob(clean(item['id']));
          if (j == null ||
              j['version'] != item['version'] ||
              !(b['cancel'] == true
                  ? ['queued', 'running'].contains(j['status'])
                  : j['status'] == 'ready')) continue;
          try {
            db.transaction(() => b['cancel'] == true ? _cancel(j) : _apply(j));
            changed.add(j['name']);
          } on ArgumentError {
            skipped.add(j['name']);
          }
        }
        return {'changed': changed, 'skipped': skipped};
    }
    final j = db.actorJob(clean(b['id']));
    if (j == null) throw ArgumentError('记录不存在');
    if (op == 'detail') return _detail(j);
    if (b['version'] != j['version']) throw ArgumentError('记录已变化，请刷新后再试');
    return db.transaction(() {
      switch (op) {
        case 'move':
          db.moveActorJob(j['id'], b['position'] as int);
        case 'cancel':
          _cancel(j);
        case 'draft':
          _draft(j, b);
        case 'apply':
          if (b.containsKey('values')) _draft(j, b);
          _apply(j);
        case 'undo':
          _undo(j);
        case 'resolve':
          if (j['status'] != 'confirm') throw ArgumentError('状态已变化');
          final hits = _hits(j);
          if (b['actor'] != null) {
            final id = _actor(b['actor']).id;
            if (!hits.any((e) => e['actorId'] == id))
              throw ArgumentError('请重新选择');
            j.addAll({'actor': id, 'resolved': true});
            db.linkActorJob(j['id'], id);
            _finish(j, 'applied', '已使用现有档案，未覆盖资料');
          } else {
            if (hits.any((e) => e['bound'] == true))
              throw ArgumentError('来源已绑定，不可重复建档');
            j['excluded'] = [
              ...strings(j['excluded']),
              for (final h in hits) h['actorId']
            ];
            _retry(j);
          }
        case 'retry':
          if (!['failed', 'partial', 'cancelled'].contains(j['status']))
            throw ArgumentError('当前不可重试');
          _retry(j);
        case 'poster':
          if (!['ready', 'partial', 'failed'].contains(j['status']))
            throw ArgumentError('当前不可重新生成');
          if (!['photo', 'creative'].contains(b['mode']))
            throw ArgumentError('海报模式无效');
          db.clearActorRender(j['id']);
          j['mode'] = b['mode'];
          j['style'] = b['mode'] == 'creative' ? _style(b['style']) : null;
          j.remove('poster');
          j.remove('rendered');
          final priorError = j['errors']['text'];
          _retry(j);
          if (j['textDone'] != true && j['posterOnly'] != true) {
            j['errors']['text'] = priorError ?? '资料未完成，请单独重试';
            db.saveActorJob(j);
          }
        default:
          throw ArgumentError('未知操作');
      }
      return {'ok': true};
    });
  }

  void _retry(ReviewMap j) {
    j.remove('call');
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
