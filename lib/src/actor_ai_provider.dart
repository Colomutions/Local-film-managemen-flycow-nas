import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:pointycastle/export.dart';
import 'auth.dart';
import 'library_database.dart';
import 'review_catalog.dart';

part 'actor_ai_failure.dart';

const textRates = {
  'gpt-6-luna': (0.10, 0.50, 0.01),
  'gpt-6.1-terra': (1.00, 5.00, 0.05),
  'gpt-6.3-astra': (8.00, 40.00, 0.40),
  'deepseek-flash': (0.30, 1.20, 0.006),
  'deepseek-v4-pro': (1.32, 3.96, 0.044),
};
const imageModels = [
  'gpt-image-2.6-flare',
  'gpt-image-2.6-sunburst',
  'gpt-image-2'
];
const deepSeekModels = ['deepseek-flash', 'deepseek-v4-pro'];
const _astraEfforts = ['low', 'medium', 'high', 'xhigh', 'max'];
const _efforts = {
  'gpt-6-luna': ['none', ..._astraEfforts],
  'gpt-6.1-terra': ['none', ..._astraEfforts],
  'gpt-6.3-astra': _astraEfforts,
  '*': ['none', 'minimal', ..._astraEfforts],
};
final _modelId = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_./:+@-]{0,159}$');
String _validKey(dynamic value) {
  if (value is! String || !RegExp(r'^[!-~]{8,512}$').hasMatch(value)) {
    throw ArgumentError('密钥格式无效');
  }
  return value;
}

List<String> actorModelIds(ReviewMap response, {required bool deepSeek}) {
  final data = response['data'];
  if (data is! List) throw ArgumentError('模型列表格式不兼容，需要 data 数组，请核对模型列表路径');
  final ids = <String>{};
  for (final row in data) {
    final id = row is Map ? row['id'] : row;
    if (id is! String ||
        !_modelId.hasMatch(id) ||
        (deepSeek && !deepSeekModels.contains(id))) continue;
    ids.add(id);
    if (ids.length > 5000) throw ArgumentError('模型列表过大，请直接填写模型 ID');
  }
  if (ids.isEmpty) throw ArgumentError('未找到可选模型，请核对模型权限或手填 ID');
  return ids.toList()..sort();
}

const openAiDefaults = <String, dynamic>{
  'openaiBaseUrl': 'https://api.openai.com/v1',
  'modelsPath': '/models',
  'textPath': '/responses',
  'generatePath': '/images/generations',
  'editPath': '/images/edits',
  'textProtocol': 'responses',
  'useReference': true,
  'allowHttp': false,
};

// Path fields can never change the origin that receives the credential.
String _path(dynamic raw, {bool empty = false}) {
  if (raw is! String || raw.length > 512) throw ArgumentError('请求路径无效');
  if (empty && (raw.isEmpty || raw == '/')) return '';
  final parts = raw
      .replaceFirst(RegExp(r'^/'), '')
      .replaceFirst(RegExp(r'/$'), '')
      .split('/');
  if (parts.any((s) =>
      s == '.' || s == '..' || !RegExp(r'^[a-zA-Z0-9._~-]+$').hasMatch(s))) {
    throw ArgumentError('请填写接口路径，不含完整网址、查询参数或密钥');
  }
  return '/${parts.join('/')}';
}

String _baseUrl(dynamic value, bool allowHttp) {
  final uri = value is String ? Uri.tryParse(value.trim()) : null;
  if (uri == null ||
      uri.host.isEmpty ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535 ||
      value.contains('\\') ||
      value.contains('@') ||
      value.contains('%') ||
      uri.host.contains(RegExp(r'\s'))) {
    throw ArgumentError('请填写有效的 API 基础地址，不含账号、密钥、查询参数或片段');
  }
  if (uri.scheme == 'http' && !allowHttp)
    throw ArgumentError('HTTP 会明文传输密钥和资料，请优先使用 HTTPS 或明确接受风险');
  return uri.origin + _path(uri.path, empty: true);
}

class ActorAiEndpoint {
  ActorAiEndpoint(this.config, {required this.image});
  final ReviewMap config;
  final bool image;
  String get model => config[image ? 'image' : 'text'];
  String get provider => image ? 'openai' : config['textProvider'];
  bool get deepSeek => provider == 'deepseek';
  bool get chat => !image && !deepSeek && config['textProtocol'] == 'chat';
  bool get custom =>
      !deepSeek && config['openaiBaseUrl'] != openAiDefaults['openaiBaseUrl'];
  bool get uploadReference => image && config['useReference'] == true;
  String get protocol => image
      ? 'Images'
      : chat
          ? 'Chat Completions'
          : 'Responses';
  String? get effort {
    final value = config['reasoningEffort'];
    return image || deepSeek || value == 'default' ? null : value;
  }

  Uri uri({bool models = false, bool edit = false}) {
    if (deepSeek)
      return Uri.https('api.deepseek.com', models ? '/models' : '/responses');
    final base = _baseUrl(config['openaiBaseUrl'], config['allowHttp'] == true);
    final field = models
        ? 'modelsPath'
        : !image
            ? 'textPath'
            : edit
                ? 'editPath'
                : 'generatePath';
    return Uri.parse(base + _path(config[field]));
  }

  double reserve(String prompt) {
    if (image) return 0.30;
    final rate = textRates[model];
    if (custom || rate == null) return 0.05;
    return ((utf8.encode(prompt).length + 24000) * rate.$1 + 4096 * rate.$2) /
            1e6 +
        (deepSeek ? 0 : 0.02);
  }

  double? estimate(ReviewMap usage) {
    if (custom ||
        (image
            ? !imageModels.take(2).contains(model)
            : !textRates.containsKey(model))) return null;
    return estimatedActorUsd(model, usage);
  }
}

String get aiDay => DateTime.now()
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .substring(0, 10);

class ActorAiSettings {
  ActorAiSettings(this.db);
  final NasLibraryDatabase db;
  static const providers = ['deepseek', 'openai'];
  ReviewMap get data {
    final stored = db.actorAiSettings;
    return {
      ...openAiDefaults,
      'textProvider':
          deepSeekModels.contains(stored['text']) ? 'deepseek' : 'openai',
      'text': 'gpt-6-luna',
      'reasoningEffort': 'default',
      'image': imageModels.first,
      'mode': 'photo',
      'limit': 0.0,
      ...stored
    };
  }

  ReviewMap public() {
    final config = data;
    for (final key in providers) {
      config[key] = config.remove(key) != null ? '••••••••' : '';
    }
    return {
      ...config,
      'today': db.actorSpend(aiDay),
      'texts': {...textRates.keys, config['text']}.toList(),
      'images': {...imageModels, config['image']}.toList(),
      'endpointDefaults': openAiDefaults,
      'modelCatalog': true,
      'reasoningOptions': _efforts,
    };
  }

  Uint8List _random(int size) {
    final r = Random.secure();
    return Uint8List.fromList(List.generate(size, (_) => r.nextInt(256)));
  }

  Uint8List _crypt(String provider, bool encrypt, Uint8List bytes) {
    final file = File('${db.dataDir}/actor-ai.key');
    if (encrypt && !file.existsSync()) {
      final tmp = File('${file.path}.${newUuidV4()}');
      tmp.createSync(exclusive: true);
      try {
        if (!Platform.isWindows &&
            Process.runSync('chmod', ['600', tmp.path]).exitCode != 0)
          throw ArgumentError('无法保护密钥文件');
        tmp.writeAsBytesSync(_random(32), flush: true);
        tmp.renameSync(file.path);
      } finally {
        if (tmp.existsSync()) tmp.deleteSync();
      }
    }
    final iv = encrypt ? _random(12) : bytes.sublist(0, 12);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
          encrypt,
          AEADParameters(KeyParameter(file.readAsBytesSync()), 128, iv,
              utf8.encode(provider)));
    final out = cipher.process(encrypt ? bytes : bytes.sublist(12));
    return encrypt ? Uint8List.fromList([...iv, ...out]) : out;
  }

  String key(String provider) {
    final encoded = data[provider];
    if (encoded == null) throw ArgumentError('请先设置 $provider API Key');
    try {
      return utf8.decode(_crypt(provider, false, base64Decode(encoded)));
    } catch (_) {
      throw ArgumentError('无法解密，请恢复 NAS 密钥文件或重新配置');
    }
  }

  // A manual lookup uses the connection draft without persisting it. Never
  // forward a saved credential to a different URL, even during discovery.
  (ActorAiEndpoint, String) catalogConnection(ReviewMap b) {
    final config = data;
    if (b['version'] != config['version']) throw ArgumentError('设置已更改，请重新打开');
    final provider = b['provider'];
    if (!providers.contains(provider)) throw ArgumentError('未知服务商');
    config['textProvider'] = provider;
    if (provider == 'openai') {
      final http = b['allowHttp'] == true;
      final base = _baseUrl(b['openaiBaseUrl'], http);
      if (base != config['openaiBaseUrl'] && b['key'] == null) {
        throw ArgumentError('基础地址已更改，请输入对应的密钥');
      }
      config.addAll({
        'openaiBaseUrl': base,
        'allowHttp': http,
        'modelsPath': _path(b['modelsPath'])
      });
    }
    return (
      ActorAiEndpoint(config, image: false),
      b.containsKey('key') ? _validKey(b['key']) : key(provider)
    );
  }

  void save(ReviewMap b) {
    final config = data;
    if (b.containsKey('version') && b['version'] != config['version'])
      throw ArgumentError('设置已更改，请重新打开');
    final previous = config['openaiBaseUrl'];
    final previousModel = config['text'];
    for (final k in [
      'text',
      'image',
      'limit',
      'mode',
      'textProvider',
      'reasoningEffort',
      ...openAiDefaults.keys
    ]) {
      if (b.containsKey(k)) config[k] = b[k];
    }
    if (b.containsKey('text') && !b.containsKey('textProvider')) {
      config['textProvider'] =
          deepSeekModels.contains(b['text']) ? 'deepseek' : 'openai';
    }
    if (config['allowHttp'] is! bool ||
        config['useReference'] is! bool ||
        !['responses', 'chat'].contains(config['textProtocol']) ||
        !providers.contains(config['textProvider']))
      throw ArgumentError('服务商或协议无效');
    config['openaiBaseUrl'] =
        _baseUrl(config['openaiBaseUrl'], config['allowHttp']);
    if (!config['openaiBaseUrl'].startsWith('http://'))
      config['allowHttp'] = false;
    if (config['openaiBaseUrl'] != previous &&
        config['openai'] != null &&
        !b.containsKey('openai')) {
      throw ArgumentError('更改基础地址时，请重新输入对应的 OpenAI 兼容密钥或删除旧密钥');
    }
    for (final k in ['modelsPath', 'textPath', 'generatePath', 'editPath']) {
      config[k] = _path(config[k]);
    }
    for (final k in ['text', 'image']) {
      final name = config[k];
      if (name is! String || !_modelId.hasMatch(name))
        throw ArgumentError('请填写有效的模型 ID');
    }
    if (config['textProvider'] == 'deepseek' ||
        (config['text'] != previousModel &&
            !b.containsKey('reasoningEffort'))) {
      config['reasoningEffort'] = 'default';
    }
    final effort = config['reasoningEffort'];
    if (effort != 'default' &&
        !(_efforts[config['text']] ?? _efforts['*']!).contains(effort)) {
      throw ArgumentError('当前模型不支持该推理强度，请选择跟随模型');
    }
    final limit = config['limit'];
    if ((config['textProvider'] == 'deepseek' &&
            !deepSeekModels.contains(config['text'])) ||
        !['photo', 'creative'].contains(config['mode']) ||
        limit is! num ||
        !limit.isFinite ||
        limit < 0) throw ArgumentError('模型、模式或每日限额无效');
    for (final p in providers) {
      if (!b.containsKey(p)) continue;
      final raw = b[p];
      if (raw == null) {
        config.remove(p);
        continue;
      }
      config[p] = base64Encode(_crypt(p, true, utf8.encode(_validKey(raw))));
    }
    config['version'] = newUuidV4();
    db.saveActorAiSettings(config);
  }
}

class ActorAiProvider {
  final _clients = <String, HttpClient>{};
  void abort(String id) => _clients.remove(id)?.close(force: true);

  Future<ReviewMap> request(String id, ActorAiEndpoint endpoint, String key,
      {String? prompt, List<int>? reference, bool trial = false}) async {
    final ds = endpoint.deepSeek,
        image = endpoint.image,
        model = endpoint.model;
    if (!endpoint.uploadReference) reference = null;
    final url = endpoint.uri(models: prompt == null, edit: reference != null);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    _clients[id] = client;
    try {
      final req = await client.openUrl(prompt == null ? 'GET' : 'POST', url);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      if (prompt != null) {
        final body = <String, dynamic>{
          'model': model,
          if (image) ...{
            'prompt': prompt,
            'size': '1024x1536',
            'quality': trial ? 'low' : 'medium',
            if (!endpoint.custom) 'output_format': 'jpeg'
          } else if (endpoint.chat) ...{
            if (endpoint.effort != null) 'reasoning_effort': endpoint.effort,
            'messages': [
              {'role': 'user', 'content': prompt}
            ],
            if (!trial) 'web_search_options': <String, dynamic>{},
            if (trial && endpoint.effort == null) 'max_tokens': 64,
            if (trial && endpoint.effort != null) 'max_completion_tokens': 512,
          } else ...{
            'input': prompt,
            if (endpoint.effort != null)
              'reasoning': {'effort': endpoint.effort},
            'max_output_tokens': trial ? 512 : 4096,
            if (!trial)
              'tools': [
                {
                  'type': ds && model == 'deepseek-flash'
                      ? 'deepseek_web_search'
                      : 'web_search'
                }
              ],
            if (!ds && !trial) ...{'store': false, 'tool_choice': 'required'},
          }
        };
        if (reference == null) {
          req.headers.contentType = ContentType.json;
          req.add(utf8.encode(jsonEncode(body)));
        } else {
          final boundary = newUuidV4();
          req.headers.set(HttpHeaders.contentTypeHeader,
              'multipart/form-data; boundary=$boundary');
          void line(String text) => req.add(utf8.encode('$text\r\n'));
          for (final e in body.entries) {
            line('--$boundary');
            line('Content-Disposition: form-data; name="${e.key}"\r\n');
            line(e.value);
          }
          final format = reference.first == 137
              ? 'png'
              : reference.first == 82
                  ? 'webp'
                  : 'jpeg';
          line('--$boundary');
          line(
              'Content-Disposition: form-data; name="image[]"; filename="portrait.$format"');
          line('Content-Type: image/$format\r\n');
          req.add(reference);
          line('\r\n--$boundary--');
        }
      }
      final response = await req.close();
      if (response.statusCode != 200) {
        throw await AiHttpFailure.read(response);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        bytes.add(chunk);
        if (bytes.length > (prompt == null ? 4 : 32) * 1024 * 1024)
          throw const FormatException();
      }
      final responseText = utf8.decode(bytes.takeBytes());
      if (responseText.contains(key)) throw const FormatException();
      final data = jsonDecode(responseText) as ReviewMap;
      if (data['error'] != null) {
        throw ArgumentError('服务返回错误 · ${_aiErrorHint(data)}');
      }
      return data;
    } finally {
      if (_clients[id] == client) _clients.remove(id);
      client.close(force: true);
    }
  }
}

ReviewMap actorTokens(ReviewMap response, bool image) {
  final u = response['usage'] as Map? ?? {};
  final details =
      (u['input_tokens_details'] ?? u['prompt_tokens_details']) as Map? ?? {};
  int count(dynamic v) => v is int && v >= 0 ? v : 0;
  return {
    'input': count(u['input_tokens'] ?? u['prompt_tokens']),
    'output': count(u['output_tokens'] ?? u['completion_tokens']),
    'cached': count(details['cached_tokens']),
    'imageInput': count(details['image_tokens']),
    'images': image ? 1 : 0,
    'searches': max(
        max(count(u['server_tool_use']?['web_search_requests']),
            actorHasCitation(response) ? 1 : 0),
        (response['output'] as List? ?? [])
            .where((v) =>
                const {
                  'web_search_call',
                  'deepseek_web_search_call',
                  'web_search_tool_result'
                }.contains(v['type']) &&
                v['status'] != 'failed')
            .length),
  };
}

double? estimatedActorUsd(String model, ReviewMap usage) {
  final int input = usage['input'],
      output = usage['output'],
      cached = usage['cached'],
      images = usage['imageInput'];
  if (input + output == 0 || cached > input || images > input) return null;
  final rate = textRates[model];
  if (rate == null) return (input * 5 + images * 3 + output * 30) / 1e6;
  return ((input - cached) * rate.$1 + output * rate.$2 + cached * rate.$3) /
          1e6 +
      (!deepSeekModels.contains(model) ? usage['searches'] * 0.01 : 0);
}

bool actorHasCitation(ReviewMap response) {
  final msg = (response['choices'] as List?)?.firstOrNull?['message'];
  return (msg?['annotations'] as List? ?? []).any((a) =>
      a['type'] == 'url_citation' &&
      clean(a['url_citation']?['url']).isNotEmpty);
}

String actorText(ReviewMap response) {
  if (response['choices'] is List) {
    final choice = response['choices'].first;
    if (choice['finish_reason'] != null && choice['finish_reason'] != 'stop')
      throw const FormatException();
    return (choice['message']['content'] as String).trim();
  }
  if (response['status'] != 'completed') throw const FormatException();
  final content = (response['output'] as List)
      .where((v) => v['type'] == 'message')
      .last['content'] as List;
  return content
      .where((v) => v['type'] == 'output_text')
      .map((v) => v['text'])
      .join()
      .trim();
}

ReviewMap actorAnswer(ReviewMap response) {
  final text = actorText(response);
  return jsonDecode(text
      .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
      .replaceFirst(RegExp(r'\s*```$'), '')) as ReviewMap;
}

Uint8List actorImage(ReviewMap response) {
  final item = response['data'].first;
  final encoded = item['b64_json'];
  if (encoded is! String || encoded.isEmpty) {
    throw ArgumentError('图片接口未返回 b64_json，请选择支持 Base64 的兼容接口');
  }
  return base64Decode(
      encoded.startsWith('data:image/') ? encoded.split(',').last : encoded);
}
