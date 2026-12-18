// Public logo images linked by the corresponding official sites. Pin the
// asset, not the whole host. Never infer a label from a parent name, an
// original-name candidate, or a partial match. No IDs are merged here.
const sodstarAnnouncement =
    'https://news.sod.co.jp/wp-content/uploads/2025/02/6070a9e7fc34b355b2f59ff348d65e82.webp';
const _marks = {
  ('https://news.sod.co.jp/adultvideo/whats-new/133643/', sodstarAnnouncement):
      <String>['sodstar'],
  (
    'https://corporate.sod.co.jp/business/sodcreate/',
    'https://corporate.sod.co.jp/wp-content/uploads/2026/03/sodc_logo.png'
  ): <String>['sodクリエイト', 'sodクリエイト株式会社', 'sod create'],
  (
    'https://wanz-factory.com/',
    'https://cdn.up-timely.com/image/31/site_design/base/logo_image/f7q28pRKxBOEtdNdEj2dNcdWXW7gtVjq2LYtolvC.png'
  ): <String>['ワンズファクトリー', 'wanz factory'],
  (
    'https://s1s1s1.com/',
    'https://cdn.up-timely.com/image/2/site_design/base/logo_image/Z9ZZskoDQRlTE4UBVQKiEvxlrU1h9tSRW4TIYP96.png'
  ): <String>['s1 no.1 style', 'エスワン ナンバーワンスタイル'],
  (
    'https://attackers.net/',
    'https://cdn.up-timely.com/image/15/site_design/base/logo_image/PYOm4S3qP5RvzUzJsu8oGttaYT6TdkCPl4OlUj4W.png'
  ): <String>['attackers', 'アタッカーズ', 'attackers（攻击者）'],
  (
    'https://moodyz.com/',
    'https://cdn.up-timely.com/image/30/site_design/base/logo_image/XPZsYJz1mWS2gZWiHe8ItKzyI78SuHhFrbk5Umyk.png'
  ): <String>['moodyz', 'ムーディーズ'],
  (
    'https://ideapocket.com/',
    'https://cdn.up-timely.com/image/4/site_design/base/logo_image/g3mwbZSWpdR7apWDpXfPjTVw9zaHJ575QRPXd6AS.png'
  ): <String>['ideapocket', 'アイデアポケット'],
  (
    'https://madonna-av.com/',
    'https://cdn.up-timely.com/image/10/ico_madonna_logo.png'
  ): <String>['マドンナ'],
  (
    'https://premium-beauty.com/',
    'https://cdn.up-timely.com/image/8/site_design/base/logo_image/F59I1xFYE2IeMt0OLIgpxH3biYHFZ2RvWfjdMGUj.png'
  ): <String>['プレミアム', 'premium'],
  (
    'https://kawaiikawaii.jp/',
    'https://cdn.up-timely.com/image/32/site_design/base/logo_image/xXVXwl8XDs7BXXmCuJidKQttQ67jyuVvQsEPGFWO.png'
  ): <String>['kawaii*'],
  (
    'https://fitch-av.com/',
    'https://cdn.up-timely.com/image/12/site_design/base/logo_image/jCFXRA4RmpNkl01XKzCjX4wVeQK27ivsyvMaNwq2.png'
  ): <String>['fitch', 'フィッチ'],
  (
    'https://av-e-body.com/',
    'https://cdn.up-timely.com/image/6/site_design/base/logo_image/411Drwym11l7sTHwe22Vn70WQcM1aQapfRDsGL7F.png'
  ): <String>['e-body', 'イーボディ'],
  ('https://bi-av.com/', 'https://cdn.up-timely.com/image/7/index_logo.jpg'):
      <String>['痴女ヘブン'],
  (
    'https://mvg.jp/',
    'https://cdn.up-timely.com/image/18/site_design/base/logo_image/wGCQpuri3a3j8KQiomRH9mjNHKKgbS22OBoOcPaN.png'
  ): <String>['mvg', 'エムズビデオグループ'],
};

(String, String)? _officialBrand(String name) {
  final normalized = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  for (final e in _marks.entries) {
    if (e.value.contains(normalized)) return e.key;
  }
  return null;
}

String? officialBrandLogo(String name) => _officialBrand(name)?.$2;
String? officialBrandSite(String name) => _officialBrand(name)?.$1;
bool isOfficialLogoUrl(Uri uri) =>
    _marks.keys.any((e) => e.$2 == uri.toString());
bool isOfficialSite(Uri uri) => _marks.keys.any((e) => e.$1 == uri.toString());
