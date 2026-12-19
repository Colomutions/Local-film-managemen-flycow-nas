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
const grokImageModels = ['grok-imagine-image-2.0', 'grok-imagine-image'];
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

List<String> actorModelIds(ReviewMap response,
    {required bool deepSeek, bool grok = false}) {
  // Grok's image-only catalog uses models, compatible relays use data.
  final imageCatalog = grok && response['models'] is List;
  final data = response[imageCatalog ? 'models' : 'data'];
  if (data is! List)
    throw ArgumentError(grok
        ? '模型列表格式不兼容，需要 models 或 data 数组，请核对模型列表路径'
        : '模型列表格式不兼容，需要 data 数组，请核对模型列表路径');
  final ids = <String>{};
  for (final row in data) {
    final id = row is Map ? row['id'] : row;
    if (id is! String ||
        !_modelId.hasMatch(id) ||
        (deepSeek && !deepSeekModels.contains(id))) continue;
    ids.add(id);
    if (imageCatalog && row is Map && row['aliases'] is List) {
      ids.addAll((row['aliases'] as List)
          .whereType<String>()
          .where(_modelId.hasMatch));
    }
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

const grokDefaults = <String, dynamic>{
  'grokBaseUrl': 'https://api.grok.com/v1',
  'grokModelsPath': '/image-generation-models',
  'grokGeneratePath': '/images/generations',
  'grokEditPath': '/images/edits',
  'grokAllowHttp': false,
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
  String get provider =>
      image ? config['imageProvider'] ?? 'openai' : config['textProvider'];
  bool get grok => image && provider == 'grok';
  String get model => config[grok
      ? 'grokImage'
      : image
          ? 'image'
          : 'text'];
  bool get deepSeek => provider == 'deepseek';
  bool get chat => !image && !deepSeek && config['textProtocol'] == 'chat';
  bool get custom => grok
      ? config['grokBaseUrl'] != grokDefaults['grokBaseUrl']
      : !deepSeek && config['openaiBaseUrl'] != openAiDefaults['openaiBaseUrl'];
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
    if (grok) {
      final base =
          _baseUrl(config['grokBaseUrl'], config['grokAllowHttp'] == true);
      final field = models
          ? 'grokModelsPath'
          : edit
              ? 'grokEditPath'
              : 'grokGeneratePath';
      return Uri.parse(base + _path(config[field]));
    }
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

  double reserve(String prompt, {bool reference = false, bool trial = false}) {
    if (grok && !custom && model == grokImageModels.first) {
      // One 1K image, plus at most one input image.
      return ((trial ? 4 : 6) + (reference ? 1 : 0)) / 100;
    }
    if (image) return 0.30;
    final rate = textRates[model];
    if (custom || rate == null) return 0.05;
    return ((utf8.encode(prompt).length + 24000) * rate.$1 + 4096 * rate.$2) /
            1e6 +
        (deepSeek ? 0 : 0.02);
  }

  double? estimate(ReviewMap usage) {
    if (grok) {
      final ticks = usage['costTicks'];
      return !custom && ticks is int && ticks >= 0 ? ticks / 1e10 : null;
    }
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
  static const textProviders = ['deepseek', 'openai'];
  static const providers = [...textProviders, 'grok'];
  ReviewMap get data {
    final stored = db.actorAiSettings;
    return {
      ...openAiDefaults,
      ...grokDefaults,
      'imageProvider': 'openai',
      'grokImage': grokImageModels.first,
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
      'grokDefaults': grokDefaults,
      'grokCatalogFallback': true,
      'grokImages': {...grokImageModels, config['grokImage']}.toList(),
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
    if (encoded == null) {
      throw ArgumentError(
          '请先设置 ${provider == 'grok' ? 'Grok' : provider} API Key');
    }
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
    final grok = provider == 'grok';
    config[grok ? 'imageProvider' : 'textProvider'] = provider;
    if (provider != 'deepseek') {
      final urlKey = grok ? 'grokBaseUrl' : 'openaiBaseUrl';
      final httpKey = grok ? 'grokAllowHttp' : 'allowHttp';
      final pathKey = grok ? 'grokModelsPath' : 'modelsPath';
      final http = b[httpKey] == true;
      final base = _baseUrl(b[urlKey], http);
      if (base != config[urlKey] && b['key'] == null) {
        throw ArgumentError('基础地址已更改，请输入对应的密钥');
      }
      config.addAll({urlKey: base, httpKey: http, pathKey: _path(b[pathKey])});
    }
    return (
      ActorAiEndpoint(config, image: grok),
      b.containsKey('key') ? _validKey(b['key']) : key(provider)
    );
  }

  void save(ReviewMap b) {
    final previous = data;
    final config = {...previous};
    if (b.containsKey('version') && b['version'] != config['version'])
      throw ArgumentError('设置已更改，请重新打开');
    final previousModel = config['text'];
    for (final k in [
      'text',
      'image',
      'imageProvider',
      'grokImage',
      ...grokDefaults.keys,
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
        config['grokAllowHttp'] is! bool ||
        config['useReference'] is! bool ||
        !['responses', 'chat'].contains(config['textProtocol']) ||
        !textProviders.contains(config['textProvider']) ||
        !['openai', 'grok'].contains(config['imageProvider'])) {
      throw ArgumentError('服务商或协议无效');
    }
    for (final provider in ['openai', 'grok']) {
      final url = '${provider}BaseUrl';
      final http = provider == 'grok' ? 'grokAllowHttp' : 'allowHttp';
      config[url] = _baseUrl(config[url], config[http]);
      if (!config[url].startsWith('http://')) config[http] = false;
      if (config[url] != previous[url] &&
          config[provider] != null &&
          !b.containsKey(provider)) {
        final label = provider == 'grok' ? 'Grok' : 'OpenAI 兼容';
        throw ArgumentError('更改基础地址时，请重新输入对应的 $label 密钥或删除旧密钥');
      }
    }
    for (final k in [
      'modelsPath',
      'textPath',
      'generatePath',
      'editPath',
      'grokModelsPath',
      'grokGeneratePath',
      'grokEditPath'
    ]) {
      config[k] = _path(config[k]);
    }
    for (final k in ['text', 'image', 'grokImage']) {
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

  // Only a manual GET may try another catalog on the same relay. Never
  // replay a generation or an edit, or change a user-defined path.
  Future<ReviewMap> modelCatalog(
      String id, ActorAiEndpoint endpoint, String key) async {
    Future<ReviewMap> lookup(ActorAiEndpoint target) =>
        request(id, target, key).timeout(const Duration(seconds: 15));
    ReviewMap response;
    try {
      response = await lookup(endpoint);
    } on AiHttpFailure catch (e) {
      if (!endpoint.grok ||
          !endpoint.custom ||
          endpoint.config['grokModelsPath'] != grokDefaults['grokModelsPath'] ||
          (e.status != 404 && e.status != 405)) rethrow;
      endpoint = ActorAiEndpoint(
          {...endpoint.config, 'grokModelsPath': '/models'},
          image: true);
      try {
        response = await lookup(endpoint);
      } on AiHttpFailure catch (second) {
        if (second.status != 404 && second.status != 405) rethrow;
        throw ArgumentError(
            '中转未提供 /image-generation-models 或 /models，请核对 Grok 请求路径或手填图片模型 ID');
      }
    }
    final ids = actorModelIds(response,
        deepSeek: endpoint.deepSeek, grok: endpoint.grok);
    if (ids.any((model) => model.contains(key))) throw const FormatException();
    return {
      'models': ids,
      if (endpoint.grok) 'grokModelsPath': endpoint.config['grokModelsPath'],
    };
  }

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
        final format = reference == null
            ? null
            : switch (reference.first) {
                137 => 'png',
                82 => 'webp',
                _ => 'jpeg',
              };
        final body = <String, dynamic>{
          'model': model,
          if (endpoint.grok) ...{
            'prompt': prompt,
            'response_format': 'b64_json',
            'aspect_ratio': '2:3',
            if (model == grokImageModels.first) ...{
              'resolution': '1k',
              'quality': trial ? 'low' : 'medium',
            },
            if (reference != null)
              'image': {
                'type': 'image_url',
                'url': 'data:image/$format;base64,${base64Encode(reference)}',
              },
          } else if (image) ...{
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
        if (reference == null || endpoint.grok) {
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

bool _imageBlocked(ReviewMap response) {
  final data = response['data'];
  final first = data is List ? data.firstOrNull : null;
  return response['respect_moderation'] == false ||
      (first is Map && first['respect_moderation'] == false);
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
    'images': image && !_imageBlocked(response) ? 1 : 0,
    if (image && u['cost_in_usd_ticks'] is int)
      'costTicks': u['cost_in_usd_ticks'],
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
  final data = response['data'];
  final item = data is List ? data.firstOrNull : null;
  if (_imageBlocked(response)) {
    throw ArgumentError('服务商的内容审核未通过，未生成可用图片');
  }
  final encoded = item is Map ? item['b64_json'] : null;
  if (encoded is! String || encoded.isEmpty) {
    throw ArgumentError('图片接口未返回 b64_json，请选择支持 Base64 的兼容接口');
  }
  return base64Decode(
      encoded.startsWith('data:image/') ? encoded.split(',').last : encoded);
}
