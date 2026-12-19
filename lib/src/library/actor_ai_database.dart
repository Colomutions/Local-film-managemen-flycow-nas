part of '../library_database.dart';

typedef _Job = Map<String, dynamic>;

/// All actor and review writes use the same connection/savepoint as this queue.
extension ActorAiDatabase on NasLibraryDatabase {
  void initializeActorAi() {
    _db.execute('''
 CREATE TABLE IF NOT EXISTS actor_ai_jobs(
 id TEXT PRIMARY KEY, status TEXT NOT NULL, priority INTEGER NOT NULL, payload TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS actor_ai_order ON actor_ai_jobs(status, priority);
 CREATE TABLE IF NOT EXISTS actor_ai_movies(
 job TEXT NOT NULL REFERENCES actor_ai_jobs(id) ON DELETE CASCADE,
 movie TEXT NOT NULL REFERENCES movies(id) ON DELETE CASCADE,
 linked TEXT, PRIMARY KEY(job,movie));
 CREATE TRIGGER IF NOT EXISTS actor_ai_forget_removed_link AFTER DELETE ON movie_actor_links
 BEGIN
 DELETE FROM actor_ai_movies WHERE movie=OLD.movie_id AND linked=OLD.actor_id;
 END;
 CREATE TABLE IF NOT EXISTS actor_ai_settings(id INTEGER PRIMARY KEY CHECK(id=1), payload TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS actor_ai_usage(
 id TEXT PRIMARY KEY, job TEXT NOT NULL, day TEXT NOT NULL, model TEXT NOT NULL,
 state TEXT NOT NULL, usd REAL NOT NULL, usage TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS actor_ai_spending ON actor_ai_usage(day);
 CREATE INDEX IF NOT EXISTS actor_ai_history ON actor_ai_usage(job);
 CREATE TABLE IF NOT EXISTS actor_ai_renders(job TEXT PRIMARY KEY, bytes BLOB NOT NULL);
 CREATE TABLE IF NOT EXISTS actor_ai_posters(asset TEXT PRIMARY KEY, mode TEXT NOT NULL,
 original_asset TEXT, original_url TEXT);
 CREATE TABLE IF NOT EXISTS actor_ai_versions(actor TEXT NOT NULL REFERENCES actors(id) ON DELETE CASCADE,
 field TEXT NOT NULL, revision INTEGER NOT NULL, PRIMARY KEY(actor,field));
 ''');
    // Compare field revisions as well as values. A user can change a field
    // twice and end up with its original value between preview and apply.
    const fields = {
      'stageName': 'stage_name',
      'originalName': 'original_name',
      'translatedName': 'translated_name',
      'romanizedName': 'romanized_name',
      'aliases': 'aliases_json',
      'birthDate': 'birth_date',
      'birthMonth': 'birth_month',
      'heightCm': 'height_cm',
      'weightKg': 'weight_kg',
      'bodyType': 'body_type',
      'measurements': 'measurements',
      'country': 'country',
      'birthplace': 'birthplace',
      'careerPeriod': 'career_period',
      'debutMonth': 'debut_month',
      'debutDescription': 'debut_description',
      'accountUrl': 'account_url',
      'officialSiteUrl': 'official_site_url',
      'photoAssetId': 'photo_asset_id'
    };
    fields.forEach((field, column) {
      _db.execute(
          '''CREATE TRIGGER IF NOT EXISTS actor_ai_track_$column AFTER UPDATE OF $column ON actors
      WHEN OLD.$column IS NOT NEW.$column BEGIN
        INSERT INTO actor_ai_versions VALUES(NEW.id,'$field',1)
        ON CONFLICT(actor,field) DO UPDATE SET revision=revision+1;
      END''');
    });
  }

  Map<String, int> actorVersions(String id) => {
        for (final r in _db.select(
            'SELECT field,revision FROM actor_ai_versions WHERE actor=?', [id]))
          r['field'] as String: r['revision'] as int
      };
  void rememberActorPoster(String asset, _Job j) => _db.execute(
      'INSERT INTO actor_ai_posters VALUES(?,?,?,?)',
      [asset, j['posterSource'] ?? j['mode'], j['originalAsset'], j['photo']]);
  _Job? actorPosterSource(String asset) => _db.select(
      'SELECT * FROM actor_ai_posters WHERE asset=?', [asset]).firstOrNull;

  _Job get actorAiSettings {
    final row = _db.select('SELECT payload FROM actor_ai_settings').firstOrNull;
    return row == null ? {} : jsonDecode(row['payload']);
  }

  void saveActorAiSettings(_Job data) => _db.execute(
      'INSERT OR REPLACE INTO actor_ai_settings VALUES(1,?)',
      [jsonEncode(data)]);
  _Job? actorJob(String id) {
    final row = _db.select(
        "SELECT payload FROM actor_ai_jobs WHERE id=? AND status<>'deleted'",
        [id]).firstOrNull;
    return row == null ? null : jsonDecode(row['payload']);
  }

  List<_Job> actorJobs(
          {bool active = false, bool forEnqueue = false, int? limit}) =>
      [
        for (final row in _db.select('''SELECT payload FROM actor_ai_jobs
 WHERE status<>'deleted'
 ${active || forEnqueue ? "AND status NOT IN ('cancelled','undone','applied')" : ''}
 ${active && !forEnqueue ? "AND status <> 'failed'" : ''}
 ORDER BY (status='running') DESC,(status='queued') DESC,
 CASE WHEN status='queued' THEN priority ELSE -rowid END LIMIT ?''',
            [limit ?? -1]))
          jsonDecode(row['payload'])
      ];
  _Job? nextActorJob() {
    final row = _db
        .select(
            "SELECT payload FROM actor_ai_jobs WHERE status='queued' ORDER BY priority,rowid LIMIT 1")
        .firstOrNull;
    return row == null ? null : jsonDecode(row['payload']);
  }

  void saveActorJob(_Job job, {bool enqueue = false}) {
    job['updated'] = DateTime.now().toUtc().toIso8601String();
    job['version'] = (job['version'] ?? 0) + 1;
    _db.execute(
        '''INSERT INTO actor_ai_jobs VALUES(?,?,(SELECT coalesce(max(priority),0)+1 FROM actor_ai_jobs),?)
 ON CONFLICT(id) DO UPDATE SET status=excluded.status,payload=excluded.payload,
 priority=CASE WHEN ? THEN excluded.priority ELSE priority END''',
        [job['id'], job['status'], jsonEncode(job), enqueue ? 1 : 0]);
  }

  // Delete the task without undoing the writes it made. Never remove managed
  // assets, movie_actor_links or the independent usage ledger here.
  void deleteActorJob(_Job job) {
    final id = job['id'];
    if (job['status'] == 'running') throw ArgumentError('正在处理，请先取消任务');
    clearActorRender(id);
    if (job['type'] == 'publisher' &&
        (job['fillOnly'] == true || job['poster'] != null)) {
      // Retain only provenance and the automatic lookup fingerprint. Losing
      // them could rebill a search or use a composed poster as a raw logo.
      final metadata = <String, dynamic>{
        for (final k in const [
          'id',
          'type',
          'publisherId',
          'seriesId',
          'name',
          'logoUrl',
          'logoOriginal',
          'poster',
          'fillOnly',
          'revisions',
          'afterRevisions',
          'needsConfig'
        ])
          if (job[k] != null) k: job[k],
        'status': 'deleted',
      };
      _db.execute(
          "UPDATE actor_ai_jobs SET status='deleted',payload=? WHERE id=?",
          [jsonEncode(metadata), id]);
    } else {
      // Only the queue's own movie references cascade from this row.
      _db.execute('DELETE FROM actor_ai_jobs WHERE id=?', [id]);
    }
  }

  void moveActorJob(String id, int position) {
    final ids = _db
        .select(
            "SELECT id FROM actor_ai_jobs WHERE status='queued' ORDER BY priority,rowid")
        .map((r) => r['id'])
        .toList();
    if (!ids.remove(id)) throw ArgumentError('仅等待任务可调整顺序');
    ids.insert(position.clamp(0, ids.length), id);
    saveActorJob(actorJob(id)!);
    for (final e in ids.asMap().entries) {
      _db.execute('UPDATE actor_ai_jobs SET priority=? WHERE id=?',
          [e.key + 1, e.value]);
    }
  }

  void addActorJobMovie(String job, String movie) => _db.execute(
      'INSERT OR IGNORE INTO actor_ai_movies(job,movie) VALUES(?,?)',
      [job, movie]);
  List<String> actorJobMovies(String job) => [
        for (final r in _db
            .select('SELECT movie FROM actor_ai_movies WHERE job=?', [job]))
          r['movie'] as String
      ];
  void linkActorJob(String job, String actor) {
    for (final movie in actorJobMovies(job)) {
      if (findMovie(movie) == null) continue;
      _db.execute('INSERT OR IGNORE INTO movie_actor_links VALUES(?,?)',
          [movie, actor]);
      if (_db.updatedRows == 0) continue;
      _db.execute('UPDATE actor_ai_movies SET linked=? WHERE job=? AND movie=?',
          [actor, job, movie]);
      _touchCast(movie);
    }
  }

  void _touchCast(String movie) {
    _db.execute('UPDATE movies SET updated_at=? WHERE id=?',
        [NasLibraryDatabase._now(), movie]);
    markMovieMetadataFieldsManual(movieId: movie, fieldKeys: {'actors'});
    markScrapeManual('movie', movie, ['actors']);
  }

  double actorSpend(String day) => (_db.select(
          'SELECT coalesce(sum(usd),0) AS total FROM actor_ai_usage WHERE day=?',
          [day]).single['total'] as num)
      .toDouble();
  void reserveActorCall(
          String id, String job, String day, String model, double usd) =>
      _db.execute("INSERT INTO actor_ai_usage VALUES(?,?,?,?,'unknown',?,'{}')",
          [id, job, day, model, usd]);
  void finishActorCall(String id, _Job usage, double? usd, String state) =>
      _db.execute(
          'UPDATE actor_ai_usage SET usage=?,usd=coalesce(?,usd),state=? WHERE id=? AND state=\'unknown\'',
          [jsonEncode(usage), usd, state, id]);
  List<_Job> actorUsage(String job) => [
        for (final r in _db.select(
            'SELECT day,model,state,usd,usage FROM actor_ai_usage WHERE job=? ORDER BY rowid',
            [job]))
          {...r, 'usage': jsonDecode(r['usage'])}
      ];
  void storeActorRender(String id, List<int> bytes) => _db.execute(
      'INSERT OR REPLACE INTO actor_ai_renders VALUES(?,?)', [id, bytes]);
  List<int>? actorRender(String id) => _db.select(
      'SELECT bytes FROM actor_ai_renders WHERE job=?',
      [id]).firstOrNull?['bytes'] as List<int>?;
  void clearActorRender(String id) =>
      _db.execute('DELETE FROM actor_ai_renders WHERE job=?', [id]);
}
