part of '../library_database.dart';

// The same review controls are used for a company logo and an actor portrait.
// The wire key photoAssetId always maps to the correct asset column here.
const companyAiColumns = {
  'companyOriginalName': 'original_name',
  'countryRegion': 'country_region',
  'foundedDate': 'founded_date',
  'photoAssetId': 'logo_asset_id',
  'companySummary': 'summary',
  'companyWebsite': 'website',
};
const seriesAiColumns = {
  'seriesOriginalName': 'original_name',
  'seriesTranslation': 'translated_name',
  'seriesReleaseDate': 'release_date',
};

extension CompanyAiDatabase on NasLibraryDatabase {
  void initializeCompanyAi() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS publisher_brands(
        maker TEXT NOT NULL REFERENCES publishers(id) ON DELETE CASCADE,
        label TEXT NOT NULL REFERENCES publishers(id) ON DELETE CASCADE,
        state TEXT NOT NULL CHECK(state IN ('official','manual','detached')),
        source TEXT, version TEXT NOT NULL, PRIMARY KEY(maker,label), CHECK(maker<>label));
      CREATE UNIQUE INDEX IF NOT EXISTS publisher_brand_parent
        ON publisher_brands(label) WHERE state<>'detached';
      CREATE INDEX IF NOT EXISTS company_credit_role ON movie_company_links(company_id,role,movie_id);
      CREATE TABLE IF NOT EXISTS company_ai_info(
        id TEXT PRIMARY KEY REFERENCES publishers(id) ON DELETE CASCADE,
        summary TEXT, website TEXT);
      CREATE TABLE IF NOT EXISTS company_ai_versions(
        kind TEXT NOT NULL, entity TEXT NOT NULL, field TEXT NOT NULL, revision INTEGER NOT NULL,
        PRIMARY KEY(kind,entity,field));
    ''');
    void track(String table, String kind, String field, String column) {
      _db.execute('''CREATE TRIGGER IF NOT EXISTS ai_track_${table}_$column
        AFTER UPDATE OF $column ON $table WHEN OLD.$column IS NOT NEW.$column BEGIN
        INSERT INTO company_ai_versions VALUES('$kind', NEW.id, '$field', 1)
        ON CONFLICT(kind,entity,field) DO UPDATE SET revision=revision+1;
        END''');
    }

    for (final e in {
      ...companyAiColumns,
      'name': 'display_name',
      'archived': 'archived_at'
    }.entries) {
      track(
          ['summary', 'website'].contains(e.value)
              ? 'company_ai_info'
              : 'publishers',
          'publisher',
          e.key,
          e.value);
    }
    for (final e in {
      ...seriesAiColumns,
      'name': 'display_name',
      'owner': 'publisher_id',
      'archived': 'archived_at'
    }.entries) {
      track('series', 'series', e.key, e.value);
    }
  }

  Map<String, int> companyVersions(String id, {required bool series}) => {
        for (final r in _db.select(
            'SELECT field, revision FROM company_ai_versions WHERE kind=? AND entity=?',
            [series ? 'series' : 'publisher', id]))
          r['field'] as String: r['revision'] as int,
      };

  Map<String, dynamic> companyInfo(String id) {
    final row = _db.select(
        'SELECT summary, website FROM company_ai_info WHERE id=?',
        [id]).firstOrNull;
    return {
      'companySummary': row?['summary'],
      'companyWebsite': row?['website']
    };
  }

  void updateCompanyFields(String id, Map<String, dynamic> changes,
      {required bool series}) {
    final columns = series ? seriesAiColumns : companyAiColumns;
    final values = {for (final e in changes.entries) columns[e.key]!: e.value};
    if (series) {
      updateSeries(id, values);
      return;
    }
    for (final column in const ['summary', 'website']) {
      if (!values.containsKey(column)) continue;
      _db.execute('INSERT OR IGNORE INTO company_ai_info(id) VALUES(?)', [id]);
      _db.execute('UPDATE company_ai_info SET $column=? WHERE id=?',
          [values.remove(column), id]);
    }
    if (values.isEmpty) {
      _db.execute('UPDATE publishers SET updated_at=? WHERE id=?',
          [NasLibraryDatabase._now(), id]);
    } else {
      updatePublisher(id, values);
    }
  }

  List<String> companyExampleCodes(String id) => [
        for (final r in _db.select('''
      SELECT trim(m.catalog_number) AS code FROM movies m
      WHERE m.lifecycle_state='active' AND trim(m.catalog_number)<>''
      AND (m.publisher_id=? OR EXISTS(SELECT 1 FROM movie_company_links cl
        WHERE cl.movie_id=m.id AND cl.company_id=?))
      GROUP BY code ORDER BY max(m.updated_at) DESC LIMIT 3''', [id, id]))
          r['code'] as String
      ];

  _Job? companyLogoSource(String id, String name) => _db.select('''
    SELECT json_extract(payload,'\$.logoUrl') AS url,
           json_extract(payload,'\$.logoOriginal') AS asset FROM actor_ai_jobs
    WHERE json_extract(payload,'\$.publisherId')=?
    AND json_extract(payload,'\$.name')=? AND json_extract(payload,'\$.seriesId') IS NULL
    AND (json_extract(payload,'\$.logoUrl') IS NOT NULL
      OR json_extract(payload,'\$.logoOriginal') IS NOT NULL)
    ORDER BY rowid DESC LIMIT 1''', [id, name]).firstOrNull;

  bool isBrandPoster(String id) => _db.select('''SELECT 1 FROM actor_ai_jobs
    WHERE json_extract(payload,'\$.type')='publisher' AND json_extract(payload,'\$.poster')=? LIMIT 1''',
      [id]).isNotEmpty;

  // Skip repeated automatic lookups for every movie credited to the same brand.
  // A manual job can always request a fresh search.
  _Job? lastCompanyFill(String id, {required bool series}) {
    final key = series ? 'seriesId' : 'publisherId';
    final r = _db.select('''SELECT payload FROM actor_ai_jobs
      WHERE json_extract(payload,'\$.fillOnly')=1
      AND json_extract(payload,'\$.$key')=?
      AND (json_extract(payload,'\$.seriesId') IS NOT NULL)=?
      ORDER BY rowid DESC LIMIT 1''', [id, series ? 1 : 0]).firstOrNull;
    return r == null ? null : jsonDecode(r['payload']);
  }
}
