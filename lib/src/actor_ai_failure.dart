part of 'actor_ai_provider.dart';

class AiHttpFailure implements Exception {
  AiHttpFailure(this.status, [this._hint]);
  final int status;
  final String? _hint;
  bool get temporary => [429, 500, 502, 503, 504].contains(status);
  String get message => switch (status) {
        400 || 422 => 'HTTP $status · ${_hint ?? _unknownRejection}',
        403 when _hint != null && _hint != _unknownRejection =>
          'HTTP 403 · $_hint',
        401 || 403 => 'HTTP $status，请核对中转地址、对应的密钥和模型权限',
        404 || 405 => 'HTTP $status，请核对基础地址与接口路径，避免重复填写 /v1',
        429 => 'HTTP 429，请检查额度和请求频率',
        _ => '服务返回 HTTP $status，请检查接口协议、模型和内容限制'
      };

  static Future<AiHttpFailure> read(HttpClientResponse response) async {
    final status = response.statusCode;
    const limit = 16 * 1024;
    if (![400, 403, 422].contains(status) || response.contentLength > limit)
      return AiHttpFailure(status);
    Future<String?> hint() async {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > limit) return null;
        bytes.add(chunk);
      }
      final body = jsonDecode(utf8.decode(bytes.takeBytes()));
      return body is Map ? _aiErrorHint(body) : null;
    }

    try {
      return AiHttpFailure(
          status, await hint().timeout(const Duration(seconds: 2)));
    } catch (_) {
      // Preserve the HTTP status for empty, truncated, slow or non-JSON errors.
      return AiHttpFailure(status);
    }
  }
}

const _unknownRejection = '未取得可显示的错误详情，请按模型和时间核对服务商日志';

// The upstream message may contain an echoed key, photo, prompt or private URL.
// Only these static labels can cross the boundary into job history and the UI.
String _aiErrorHint(Map body) {
  const codes = {
    'unsupported_parameter': '不支持该参数',
    'unsupported_value': '不支持该参数值',
    'invalid_request_error': '请求格式或参数不符合要求',
    'invalid_parameter': '请求参数无效',
    'invalid_value': '参数值无效',
    'unknown_parameter': '无法识别该参数',
    'missing_required_parameter': '缺少必填参数',
    'model_not_found': '未找到模型，请核对模型 ID 和访问权限',
    'unsupported_model': '当前接口不支持所选模型',
    'context_length_exceeded': '输入超出模型上下文上限',
    'content_policy_violation': '服务商的内容政策拒绝了请求',
    'content_moderation': '服务商的内容审核未通过',
    'moderation_blocked': '服务商的内容审核未通过',
    'invalid_image': '图片无效，请检查格式和大小',
    'invalid_image_format': '参考图格式无效',
    'unsupported_tool': '模型或接口不支持所请求的工具',
  };
  const params = [
    'reasoning.effort',
    'reasoning_effort',
    'reasoning',
    'max_tool_calls',
    'tool_choice',
    'web_search_options',
    'web_search',
    'tools[0].type',
    'tools.0.type',
    'tools[0]',
    'tools',
    'max_completion_tokens',
    'max_output_tokens',
    'max_tokens',
    'aspect_ratio',
    'resolution',
    'output_format',
    'response_format',
    'model',
    'messages',
    'input',
    'store',
    'quality',
    'size',
    'image[]',
    'image',
    'prompt'
  ];
  final nested = body['error'];
  final error = nested is Map ? nested : body;
  final code = codes.keys.where((k) => k == error['code']).firstOrNull ??
      codes.keys.where((k) => k == error['type']).firstOrNull;
  final raw = error['message'] ?? nested;
  final message = raw is String ? raw.toLowerCase() : '';
  if (message.contains('blocked by moderation') ||
      message.contains('content moderation') ||
      message.contains('content policy violation') ||
      message.contains('safety system') ||
      message.contains('content was flagged')) {
    return '服务商的内容审核未通过';
  }
  var param = params.where((p) => p == error['param']).firstOrNull;
  if (param == null) {
    // Some relays only provide a message. Match known names in diagnostic
    // phrases, without returning any captured input or arbitrary fields.
    final match = RegExp(
            r'''(?:parameter|argument|field|tool|value for|param|参数)\s*[:=]?\s*['"\x60]?([a-z0-9_.\[\]]+)''')
        .firstMatch(message);
    param = params.where((p) => p == match?.group(1)).firstOrNull;
    if (param == null &&
        message.contains('web_search') &&
        (message.contains('not supported') ||
            message.contains('unsupported'))) {
      param = 'web_search';
    }
  }
  final action = switch (param) {
    'reasoning.effort' || 'reasoning_effort' || 'reasoning' => '请将推理强度改为跟随模型',
    'web_search_options' ||
    'web_search' ||
    'tools[0].type' ||
    'tools.0.type' ||
    'tools[0]' ||
    'tools' =>
      '请确认当前模型和接口支持联网检索',
    'max_tool_calls' || 'tool_choice' => '请核对中转对联网工具控制参数的支持',
    'model' => '请获取模型列表并核对所选 ID 和权限',
    'messages' || 'input' => '请核对文本协议与请求路径是否匹配',
    'image' || 'image[]' => '请核对参考图格式和图片编辑接口',
    _ => null,
  };
  final parts = [
    if (code != null) '${codes[code]} ($code)',
    if (param != null) '参数 $param',
    if (action != null) action,
  ];
  return parts.isEmpty ? _unknownRejection : parts.join(' · ');
}
