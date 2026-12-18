part of '../library_database.dart';

/// Review bindings are isolated from the legacy automatic cast reconciliation.
extension ReviewDatabase on NasLibraryDatabase {
  void initializeReview() {
    _db.execute('''
   CREATE TABLE IF NOT EXISTS review_actor_links(
    source TEXT NOT NULL,external_id TEXT NOT NULL,
    actor_id TEXT NOT NULL REFERENCES actors(id) ON DELETE CASCADE,
    PRIMARY KEY(source,external_id), UNIQUE(actor_id,source));
   CREATE TABLE IF NOT EXISTS review_movie_fields(
    movie_id TEXT NOT NULL REFERENCES movies(id) ON DELETE CASCADE,
    field TEXT NOT NULL,source TEXT NOT NULL,value TEXT,updated_at TEXT NOT NULL,
    PRIMARY KEY(movie_id,field));
  ''');
  }

  Map<String, String> reviewBindings() => {
        for (final r in _db.select('SELECT * FROM review_actor_links'))
          (r['source'] as String) + ':' + (r['external_id'] as String):
              r['actor_id'] as String
      };
  Map<String, List<String>> reviewMdcngNames() {
    final names = <String, List<String>>{};
    for (final row in _db
        .select('SELECT actor_id,source_name FROM mdcng_actor_source_links')) {
      (names[row['actor_id'] as String] ??= [])
          .add(row['source_name'] as String);
    }
    return names;
  }

  void bindReviewActor(String actorId, Map<String, String> sources) {
    sources.forEach((source, id) {
      final rows = _db.select(
          'SELECT * FROM review_actor_links WHERE source=? AND (external_id=? OR actor_id=?)',
          [source, id, actorId]);
      if (rows.isEmpty) {
        _db.execute('INSERT INTO review_actor_links VALUES(?,?,?)',
            [source, id, actorId]);
      } else if (rows.length != 1 ||
          rows.single['actor_id'] != actorId ||
          rows.single['external_id'] != id) {
        throw ArgumentError('该来源已绑定其他档案，请重新核对');
      }
    });
  }

  Map<String, String> reviewMovieDetails(String id) => {
        for (final r in _db.select(
            'SELECT field,value FROM review_movie_fields WHERE movie_id=?',
            [id]))
          r['field'] as String: r['value'] as String
      };

  // Avoid listPublishers/listSeries: each list item also aggregates movie counts
  // and durations. Saving one movie only needs a unique, active identity.
  // Original names may come from AI. Only the credited display name can
  // resolve a company. A label must never be folded into its maker by alias.
  String? reviewCompanyId(String name) {
    final rows = _db.select(
        'SELECT id FROM publishers WHERE archived_at IS NULL AND trim(display_name)=? COLLATE NOCASE LIMIT 2',
        [name]);
    return rows.length == 1 ? rows.single['id'] as String : null;
  }

  String _resolveReviewName(String name,
      {String? publisherId, required bool allowCreate}) {
    final series = publisherId != null;
    final kind = series ? '系列' : '发行商';
    if (name.length > 200 || ['—', '未知', '-', 'N/A'].contains(name))
      throw ArgumentError('${kind}名称无效，请取消勾选后重试');
    final rows = series
        ? _db.select(
            'SELECT id,archived_at,publisher_id FROM series WHERE (publisher_id=? OR publisher_id IS NULL) AND (trim(display_name)=? COLLATE NOCASE OR trim(original_name)=? COLLATE NOCASE OR trim(translated_name)=? COLLATE NOCASE) LIMIT 2',
            [
                publisherId,
                name,
                name,
                name
              ])
        : _db.select(
            'SELECT id,archived_at FROM publishers WHERE trim(display_name)=? COLLATE NOCASE LIMIT 2',
            [name]);
    if (rows.length > 1) throw ArgumentError('${kind}存在多个同名档案，请先核对或取消勾选');
    if (rows.isNotEmpty) {
      if (rows.single['archived_at'] != null)
        throw ArgumentError('${kind}已归档，请先恢复或取消勾选');
      if (series && rows.single['publisher_id'] == null)
        throw ArgumentError('同名系列尚未绑定发行商，请先核对');
      return rows.single['id'] as String;
    }
    if (!allowCreate) throw ArgumentError('${kind}未匹配，请升级客户端或取消勾选');
    return series
        ? createSeries(displayName: name, publisherId: publisherId).id
        : createPublisher(displayName: name).id;
  }

  void applyReviewMovie(String id, String source, Map<String, String> values,
      {required Set<String> actors,
      required Set<String> tags,
      required bool changeActors,
      required bool changeTags,
      bool allowCreate = false,
      bool createLabels = false,
      String? poster,
      List<String> gallery = const [],
      NasMdcngMetadataApply? nfo}) {
    final now = NasLibraryDatabase._now();
    final fields = <String>{
      ...values.keys,
      if (changeActors) 'actors',
      if (changeTags) 'tags',
      if (poster != null) 'poster',
      if (gallery.isNotEmpty) 'fanart'
    };
    if (fields.isEmpty) throw ArgumentError('请先选择要应用的内容');
    if (nfo != null) applyMdcngMetadata(nfo);
    const columns = {
      'title': 'title',
      'originalTitle': 'original_title',
      'catalogNumber': 'catalog_number',
      'summary': 'summary',
      'poster': 'poster_file_name'
    };
    if (nfo == null) {
      final changes = {...values, if (poster != null) 'poster': poster};
      for (final key in changes.keys.where(columns.containsKey)) {
        final col = columns[key]!;
        _db.execute('UPDATE movies SET $col=? WHERE id=?', [changes[key], id]);
      }
      if (changeActors) _metadata.syncMovieLinks(id, actors, actor: true);
      if (changeTags) _metadata.syncMovieLinks(id, tags, actor: false);
      for (final file in gallery) {
        addScrapeGallery(id, file);
      }
    }
    if (values.containsKey('publisher') || values.containsKey('series')) {
      final movie = _db.select(
          'SELECT publisher_id,series_id FROM movies WHERE id=?', [id]).single;
      var publisherId = movie['publisher_id'] as String?;
      if (values.containsKey('publisher')) {
        publisherId =
            _resolveReviewName(values['publisher']!, allowCreate: allowCreate);
        if (movie['series_id'] != null &&
            movie['publisher_id'] != publisherId &&
            !values.containsKey('series'))
          throw ArgumentError('当前影片已关联系列，请同时核对系列与发行商');
      }
      if (values.containsKey('series')) {
        if (publisherId == null) throw ArgumentError('请先勾选发行商，再关联系列');
        final seriesId = _resolveReviewName(values['series']!,
            publisherId: publisherId, allowCreate: allowCreate);
        _db.execute('UPDATE movies SET publisher_id=?,series_id=? WHERE id=?',
            [publisherId, seriesId, id]);
      } else {
        _db.execute(
            'UPDATE movies SET publisher_id=? WHERE id=?', [publisherId, id]);
      }
    }
    for (final role in const ['maker', 'label']) {
      final name = values[role];
      if (name == null || role == 'label' && !createLabels) continue;
      // Older clients only confirmed creation of publishers and series.
      final company = createLabels
          ? _resolveReviewName(name, allowCreate: true)
          : reviewCompanyId(name);
      if (company == null) continue;
      _db.execute(
          "DELETE FROM movie_company_links WHERE movie_id=? AND role=? AND company_id<>?",
          [id, role, company]);
      _db.execute(
          "INSERT OR IGNORE INTO movie_company_links(movie_id,company_id,role) VALUES(?,?,?)",
          [id, company, role]);
    }
    _db.execute('UPDATE movies SET updated_at=? WHERE id=?', [now, id]);
    final manual = fields
        .where((k) =>
            metadataFieldKeys.contains(k) &&
            !(nfo?.fieldKeys.contains(k) ?? false))
        .toSet();
    if (changeActors) manual.add('actors');
    markMovieMetadataFieldsManual(movieId: id, fieldKeys: manual);
    markScrapeManual('movie', id, fields.map((k) => columns[k] ?? k));
    for (final field in fields) {
      _db.execute(
          'INSERT OR REPLACE INTO review_movie_fields VALUES (?,?,?,?,?)',
          [id, field, source, values[field] ?? '', now]);
    }
  }
}
