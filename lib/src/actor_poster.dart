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
  '晚礼服': ['酒店', '宴会厅'],
  '机车服': ['夜景', '工业街区'],
  '度假装': ['海滩', '度假酒店'],
  '居家服': ['温馨卧室', '沙发'],
  '睡衣': ['柔光室内', '酒店套房'],
  '旗袍': ['中式庭院', '茶馆'],
  '风衣': ['秋日街道', '雨夜城市'],
  '婚纱': ['花园', '教堂'],
};

String posterStyle(String? requested, List<String> recent) {
  final random = Random();
  String pick(List<String> options) => options[random.nextInt(options.length)];
  const featured = [
    '空姐制服',
    '旗袍',
    '晚礼服',
    '度假装',
    '女仆服',
    '机车服',
    '日式浴衣',
    '睡衣',
    '婚纱',
  ];
  final available = featured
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
    pick(['坐在高凳边缘，双腿自然交叠，手扶椅面', '正面微微前倾，一手轻触耳饰', '倚在桌沿，一手轻扶腰侧', '正面坐姿，一手轻抚发梢']),
    '正面平视',
    pick(['柔和侧光', '逆光轮廓', '窗边漫射光']),
    pick(['暖色', '冷色', '中性']),
    pick(['浅景深', '环境清晰']),
    '取景至大腿中段'
  ].join('，');
}

typedef PosterComposer = Future<List<int>> Function(List<int>, String, String,
    {required bool creative});
typedef PortraitInspector = Future<int> Function(List<int>);

Future<int> inspectPortrait(List<int> bytes) async {
  final result = await _runPoster(bytes, ['--inspect']);
  return int.parse(ascii.decode(result).trim());
}

Future<List<int>> composePoster(List<int> bytes, String name, String roman,
        {bool creative = false}) =>
    _runPoster(bytes, [if (creative) '--creative', name, roman]);

Future<List<int>> _runPoster(List<int> bytes, List<String> arguments) async {
  final process = await Process.start(
      Platform.environment['MUJING_PYTHON'] ?? 'python3',
      ['poster.py', ...arguments]);
  final error = process.stderr.drain<void>();
  final output = process.stdout.fold<List<int>>([], (a, b) => a..addAll(b));
  try {
    process.stdin.add(bytes);
    await process.stdin.close();
    final status = await process.exitCode.timeout(const Duration(seconds: 45));
    await error;
    if (status == 20) {
      throw ArgumentError('AI 成图未检测到完整正脸和双眼，请选择「重新制作海报」');
    }
    if (status == 21) {
      throw ArgumentError('NAS 人脸检测组件不可用，请检查 OpenCV 和检测模型后重试');
    }
    if (status != 0) {
      throw ArgumentError('图片解析或排版失败，请检查 NAS 依赖和原图');
    }
    return await output;
  } finally {
    process.kill();
  }
}

String posterPrompt(String style, String name) {
  // Queued tasks can still contain the previous pose/shot variations.
  final look = style
      .split('，')
      .where((part) =>
          !const {'侧身回眸', '转身撩发', '低角度', '略微俯拍', '近景', '全身'}.contains(part))
      .join('，');
  final wardrobe = switch (style.split('，').first) {
    '空姐制服' => '深海军蓝修身短裙制服，金色短颈巾，敞开的短外套，低领心形内搭，薄黑丝袜',
    '风衣' => '敞穿的轻薄短风衣，内搭亮色低领缎面短裙，不系扣',
    '女仆服' => '黑白修身短裙，心形领口，白色蕾丝围裙，高腰剪裁，黑色长袜',
    '日式浴衣' || '和服' => '露出一侧肩线的印花短款浴衣，宽腰带，衣襟交叠固定',
    '护士制服' => '白色修身短裙，低领翻领和浅色长袜',
    '旗袍' => '无袖贴身丝绸短旗袍，精巧水滴领和侧开衩',
    '度假装' => '贴身连体泳装配轻薄敞开的度假罩衫',
    '机车服' => '短款机车皮夹克，金属拉链，贴身内搭和高腰皮短裤',
    '成年教师职业装' => '衬衫搭配修身高腰裙，细框眼镜',
    '晚礼服' || '婚纱' => '露肩心形领礼服，立体收腰剪裁和高开衩裙摆',
    '睡衣' || '居家服' => '低领吊带缎面短睡裙，细致蕾丝滚边',
    _ => '保留服装的标志性细节，采用修身收腰剪裁，突出锁骨和腿部线条',
  };
  return '为已成年女性艺人 ${jsonEncode(name)} 创作 2:3 竖幅时尚写真。服装场景及摄影要求为$look。'
      '拍成大胆的日系时尚写真杂志封面，服装采用$wardrobe。强调肩颈、自然领口曲线、腰线及大腿线条。避免高领内搭、厚重外套和冬装街拍。'
      '脸和双肩正对镜头，平视直视镜头，双眼清晰可见。完整保留头顶，脸和上半身占据主体，画面下沿在腰部至大腿中段之间，膝盖和脚在画外。'
      '参考照只用于辨认面部，重新设计服装、动作和环境。成熟、性感、自信、有动感，服装不透明，领口可以较低，保持乳头、乳晕、臀部和私密部位完全遮盖，不透视、不裸露。仅限成年人。'
      '人物居中偏右，脸避开左上角，左侧留白。无文字、无水印。';
}

typedef BrandComposer = Future<List<int>> Function(List<int>, String, String);
Future<List<int>> composeBrandPoster(
        List<int> bytes, String name, String original) =>
    _runPoster(bytes, ['--brand', name, original]);
