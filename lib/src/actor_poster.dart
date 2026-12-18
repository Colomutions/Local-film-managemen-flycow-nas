import 'dart:convert';
import 'dart:io';
import 'dart:math';

const posterScenes = {
  '空姐制服': ['客舱', '机场贵宾厅'],
  '成年教师职业装': ['讲台', '办公室', '图书馆'],
  '护士制服': ['医院走廊', '诊室'],
  '女仆服': ['欧式客厅', '复古咖啡厅'],
  '日式浴衣': ['温泉旅馆', '日式庭院'],
  '和服': ['京都街道', '樱花庭院'],
  '职业西装': ['商务办公室', '落地窗'],
  '晚礼服': ['酒店', '宴会厅'],
  '机车服': ['夜景', '工业街区'],
  '运动服': ['健身房', '运动场'],
  '度假装': ['海滩', '度假酒店'],
  '居家服': ['温馨卧室', '沙发'],
  '睡衣': ['柔光室内', '酒店套房'],
  '旗袍': ['中式庭院', '茶馆'],
  '风衣': ['秋日街道', '雨夜城市'],
  '婚纱': ['花园', '教堂'],
  '芭蕾舞服': ['舞蹈室', '舞台'],
  '赛车服': ['维修区', '赛道'],
};

String posterStyle(String? requested, List<String> recent) {
  final random = Random();
  String pick(List<String> options) => options[random.nextInt(options.length)];
  final available = posterScenes.keys
      .where((s) => !recent.take(6).any((v) => v.startsWith('$s，')))
      .toList();
  final outfit = requested ?? pick(available);
  final scenes = posterScenes[outfit] ?? (throw ArgumentError('未知海报风格'));
  final alternatives = scenes
      .where((s) => !recent.take(1).any((v) => v.startsWith('$outfit，$s，')))
      .toList();
  return [
    outfit,
    pick(alternatives),
    pick(['低马尾', '自然长发', '盘发', '卷发']),
    pick(['自信凝视', '浅笑', '微抬下巴']),
    pick(['微微俯身', '轻触衣领', '侧身回眸', '靠近镜头', '转身撩发']),
    pick(['低角度', '平视', '略微俯拍']),
    pick(['柔和侧光', '逆光轮廓', '窗边漫射光']),
    pick(['暖色', '冷色', '中性']),
    pick(['浅景深', '环境清晰']),
    pick(['近景', '半身', '全身'])
  ].join('，');
}

typedef PosterComposer = Future<List<int>> Function(List<int>, String, String);
Future<List<int>> composePoster(
    List<int> bytes, String name, String roman) async {
  final process = await Process.start(
      Platform.environment['MUJING_PYTHON'] ?? 'python3',
      ['poster.py', name, roman]);
  final error = process.stderr.drain<void>();
  final output = process.stdout.fold<List<int>>([], (a, b) => a..addAll(b));
  try {
    process.stdin.add(bytes);
    await process.stdin.close();
    if (await process.exitCode.timeout(const Duration(seconds: 45)) != 0)
      throw ArgumentError('图片解析或排版失败，请检查 NAS 依赖和原图');
    await error;
    return await output;
  } finally {
    process.kill();
  }
}

String posterPrompt(String style, String name) =>
    '为已成年女性艺人 ${jsonEncode(name)} 创作竖幅时尚写真。服装场景及摄影要求为$style。成熟、性感、自信、有动感，服装不透明，完整遮盖胸部、臀部及所有私密部位。仅限成年人。人物居中偏右，脸避开左上角，左侧留白。无文字、无水印。';
