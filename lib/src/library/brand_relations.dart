part of '../library_database.dart';

/// Credits suggest a relationship. Only explicit approval or an official
/// declaration establishes it. Never change a movie credit or merge profiles.
extension BrandRelations on NasLibraryDatabase {
  List<Map<String, dynamic>> brandRelations(String id) {
    final rows = _db.select('''
      WITH credits AS (
        SELECT a.company_id maker,b.company_id label,count(*) works
        FROM movie_company_links a JOIN movie_company_links b ON a.movie_id=b.movie_id
        JOIN movies m ON m.id=a.movie_id AND m.lifecycle_state='active'
        WHERE a.role='maker' AND b.role='label' AND a.company_id<>b.company_id
          AND (a.company_id=? OR b.company_id=?)
        GROUP BY a.company_id,b.company_id
      ), pairs AS (
        SELECT maker,label FROM credits UNION
        SELECT maker,label FROM publisher_brands WHERE state<>'detached' AND (maker=? OR label=?)
      )
      SELECT p.maker,p.label,a.display_name makerName,b.display_name labelName,
        coalesce(c.works,0) works, coalesce(r.state,'candidate') state, r.version, r.source
      FROM pairs p JOIN publishers a ON a.id=p.maker AND a.archived_at IS NULL
        JOIN publishers b ON b.id=p.label AND b.archived_at IS NULL
        LEFT JOIN credits c ON c.maker=p.maker AND c.label=p.label
        LEFT JOIN publisher_brands r ON r.maker=p.maker AND r.label=p.label
      WHERE NOT EXISTS (SELECT 1 FROM publisher_brands other WHERE other.label=p.label
        AND other.maker<>p.maker AND other.state<>'detached')
      ORDER BY r.state IN ('manual','official') DESC,works DESC,a.display_name,b.display_name
    ''', [id, id, id, id]);
    return [
      for (final row in rows)
        {
          ...row,
          'linked': const ['manual', 'official'].contains(row['state']),
          'version': sha256Hex(jsonEncode([
            row['maker'],
            row['label'],
            row['makerName'],
            row['labelName'],
            row['version'],
            row['works']
          ]))
        }
    ];
  }

  void setBrandRelation(String maker, String label, String version,
      {required bool link, String? officialSource}) {
    transaction(() {
      final pair = brandRelations(label)
          .where((e) => e['maker'] == maker && e['label'] == label)
          .firstOrNull;
      if (pair == null ||
          pair['version'] != version ||
          pair['linked'] == link) {
        throw ArgumentError('厂牌关系已变化，请刷新后核对');
      }
      if (officialSource != null && (!link || pair['state'] != 'candidate'))
        return;
      if (link && _db.select('''
        WITH RECURSIVE parents(id) AS (
          SELECT ? UNION SELECT r.maker FROM publisher_brands r
          JOIN parents p ON p.id=r.label WHERE r.state<>'detached'
        ) SELECT 1 FROM parents WHERE id=? LIMIT 1
      ''', [maker, label]).isNotEmpty) throw ArgumentError('不能循环关联厂牌');
      final state = !link
          ? 'detached'
          : officialSource == null
              ? 'manual'
              : 'official';
      _db.execute('''
        INSERT INTO publisher_brands(maker,label,state,source,version) VALUES(?,?,?,?,?)
        ON CONFLICT(maker,label) DO UPDATE SET
          state=excluded.state,source=excluded.source,version=excluded.version
      ''', [maker, label, state, officialSource, newUuidV4()]);
    });
  }
}
