// Explicit live smoke check using only public samples, never the local library.
import '../lib/src/review_catalog.dart';

Future<void> main() async {
  final catalog = ReviewCatalog();
  for (final source in ['javtool', 'avpeek']) {
    final film = await catalog.movie(source, 'SSIS-001');
    final names = (film['cast'] as List).map((a) => a['name']).toSet();
    if (!names.containsAll(['葵つかさ', '乙白さやか']))
      throw StateError('$source cast mismatch');
    final people = await catalog.search(source, 'Kanna Seto');
    final selected = people.firstWhere((a) => a['originalName'] == '瀬戸環奈');
    if (source == 'avpeek') {
      final profile = await catalog.person(selected['id']);
      if (profile['heightCm'] != 170) throw StateError('profile mismatch');
    }
    print('$source movie, cast and person OK');
  }
}
