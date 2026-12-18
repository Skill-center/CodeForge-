/// The extension host's wire protocol, version 1 (Phase 8 W5; ADR-0017,
/// docs/EXTENSION_API.md §6): the Dart mirror of
/// extension-host/src/protocol.ts. A rule changed on one side changes the
/// other, with a fixture; both run the shared files in
/// extension-host/test/fixtures/protocol/.
///
/// One JSON object per line. Envelope: `{"v": 1, "id": N, "type": T,
/// "payload": P}`, with N an integer from 1. The app sends `ext.*` requests
/// and answers the host's `api.call`s with `response`; the host answers
/// `ext.*` with `response` and sends `api.call`. Unknown fields, types and
/// methods are refused.
library;

import 'dart:convert';

const int extensionHostProtocolVersion = 1;

/// Upper bound for one serialized line, in UTF-16 code units.
const int maxExtensionHostLineChars = 2 * 1024 * 1024;

/// The source of one extension's main file (`ext.load`).
const int maxExtensionSourceChars = 1024 * 1024;

/// The serialized value of one storage entry.
const int maxStorageValueChars = 64 * 1024;

/// The most decorations one `editor.decorate` call carries.
const int maxDecorations = 1000;

/// Text an `editor.insert` carries.
const int maxInsertChars = 1024 * 1024;

/// The longest message a `response` error carries.
const int maxHostErrorChars = 1000;

const int maxExtensionIdChars = 64;
const int maxCommandIdChars = 100;

const int _maxId = 2147483647;
const int _maxSafeInteger = 9007199254740991;

final RegExp _extensionIdPattern = RegExp(
  r'^[a-z][a-z0-9]*(\.[a-z0-9][a-z0-9-]*)+$',
);
final RegExp _commandIdPattern = RegExp(
  r'^[a-z][A-Za-z0-9]*(\.[A-Za-z0-9]+)+$',
);

/// The envelope type of answers, in either direction.
const String hostResponseType = 'response';

/// The requests the app sends the host.
const List<String> appRequestTypes = [
  'ext.ping',
  'ext.load',
  'ext.activate',
  'ext.command',
  'ext.view',
  'ext.event',
  'ext.unload',
];

/// The requests the host sends the app.
const List<String> hostRequestTypes = ['api.call'];

/// The API an extension may call across the wire (EXTENSION_API §5, v1; ADR-0017).
/// Anything not listed does not exist. `workspace.writeFile` is not in v1.
const List<String> extensionApiMethods = [
  'ui.notify',
  'ui.statusBar',
  'ui.quickPick',
  'workspace.readFile',
  'workspace.list',
  'workspace.onChange',
  'editor.insert',
  'editor.selection',
  'editor.decorate',
  'storage.get',
  'storage.set',
];

/// The tones an editor.decorate range may name; the page draws only these.
const List<String> decorationTones = ['highlight', 'note', 'warning', 'error'];

/// The kinds of file change an ext.event carries.
const List<String> fileEventKinds = ['created', 'changed', 'deleted'];

/// Quotas per extension and per message (mirrors protocol.ts).
const int maxQuickPickItems = 50;
const int maxPickTextChars = 200;
const int maxWatchGlobChars = 200;
const int maxPathChars = 1024;
const int maxViewLines = 200;
const int maxViewLineChars = 300;
const int maxViewIdChars = 64;
const int maxCommands = 100;
const int maxViews = 20;
const int maxWatches = 20;
final RegExp _viewIdPattern = RegExp(r'^[a-z][a-z0-9+#.-]*$');

/// Error codes a `response` may carry.
const List<String> extensionHostErrorCodes = [
  'bad_json',
  'bad_envelope',
  'unsupported_version',
  'unknown_type',
  'bad_payload',
  'too_large',
  'unknown_extension',
  'already_loaded',
  'not_active',
  'unknown_command',
  'activation_failed',
  'handler_failed',
  'refused',
  'unavailable',
  'unloaded',
  'unknown_view',
  'quota',
  'internal',
];

/// Which side sent a message.
enum HostSide { app, host }

/// A message the protocol refuses: its code, and why in words.
final class HostProtocolFailure {
  const HostProtocolFailure(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

HostProtocolFailure _fail(String code, String message) =>
    HostProtocolFailure(code, message);

/// Checks one decoded message sent by [from]. Null when it is well formed.
HostProtocolFailure? checkHostMessage(Object? raw, HostSide from) {
  if (raw is! Map<String, Object?>) {
    return _fail('bad_envelope', 'a message is an object');
  }
  final extra = _exactKeys(raw, const ['v', 'id', 'type', 'payload']);
  if (extra != null) {
    return _fail('bad_envelope', extra);
  }
  if (raw['v'] != extensionHostProtocolVersion) {
    return _fail(
      'unsupported_version',
      'version ${raw['v']} is not $extensionHostProtocolVersion',
    );
  }
  if (!_isInteger(raw['id'], 1, _maxId)) {
    return _fail('bad_envelope', 'id is an integer from 1');
  }
  final type = raw['type'];
  if (type is! String) {
    return _fail('bad_envelope', 'type is a string');
  }
  final payload = raw['payload'];
  if (payload is! Map<String, Object?>) {
    return _fail('bad_envelope', 'payload is an object');
  }
  if (type == hostResponseType) {
    return _checkResponse(payload);
  }
  final allowed = from == HostSide.app ? appRequestTypes : hostRequestTypes;
  if (!allowed.contains(type)) {
    return _fail(
      'unknown_type',
      '"$type" is not a ${from == HostSide.app ? 'app' : 'host'} request',
    );
  }
  final problem = from == HostSide.app
      ? _checkAppRequest(type, payload)
      : checkApiPayload(payload);
  return problem == null ? null : _fail('bad_payload', problem);
}

/// Parses one line, then checks it. A line that is not JSON is `bad_json`.
HostProtocolFailure? checkHostLine(String line, HostSide from) {
  if (line.length > maxExtensionHostLineChars) {
    return _fail('too_large', 'a message is larger than 2 MiB');
  }
  final decoded = _decodeLine(line);
  if (!decoded.ok) {
    return _fail('bad_json', 'the line is not JSON');
  }
  return checkHostMessage(decoded.value, from);
}

({bool ok, Object? value}) _decodeLine(String line) {
  try {
    return (ok: true, value: jsonDecode(line));
  } on FormatException {
    return (ok: false, value: null);
  }
}

/// One envelope as a line: JSON, with a line break after it.
String encodeHostLine(Map<String, Object?> envelope) =>
    '${jsonEncode(envelope)}\n';

/// Whether [value] is JSON, as jsonDecode would make it.
bool isHostJson(Object? value, [int depth = 0]) {
  if (depth > 64) {
    return false;
  }
  if (value == null || value is String || value is bool) {
    return true;
  }
  if (value is num) {
    return value.isFinite;
  }
  if (value is List<Object?>) {
    return value.every((item) => isHostJson(item, depth + 1));
  }
  if (value is Map<String, Object?>) {
    return value.values.every((item) => isHostJson(item, depth + 1));
  }
  return false;
}

/// Whether [value] is an extension id (the manifest's rule).
bool isExtensionId(Object? value) =>
    value is String &&
    value.length <= maxExtensionIdChars &&
    _extensionIdPattern.hasMatch(value);

/// Whether [value] is a command id (the manifest's rule).
bool isCommandId(Object? value) =>
    value is String &&
    value.length <= maxCommandIdChars &&
    _commandIdPattern.hasMatch(value);

/// Whether [value] is a view name (the manifest's name rule, at most 64).
bool isViewId(Object? value) =>
    value is String &&
    value.length <= maxViewIdChars &&
    _viewIdPattern.hasMatch(value);

/// The value an ext.view answers with: `{lines}`. Null when well formed; the
/// host checks it before it sends it, and the app checks it again.
String? viewValueProblem(Object? value) {
  if (value is! Map<String, Object?>) {
    return 'a view is an object';
  }
  final shape = _exactKeys(value, const ['lines']);
  if (shape != null) {
    return shape;
  }
  final lines = value['lines'];
  if (lines is! List<Object?> || lines.length > maxViewLines) {
    return 'lines is a list of up to $maxViewLines';
  }
  for (final line in lines) {
    if (!_isText(line, maxViewLineChars)) {
      return 'a line is text up to $maxViewLineChars characters';
    }
  }
  return null;
}

/// The payload of an `api.call`, checked per method: null when well formed.
String? checkApiPayload(Map<String, Object?> payload) {
  final shape = _exactKeys(payload, const ['extensionId', 'method', 'params']);
  if (shape != null) {
    return shape;
  }
  if (!isExtensionId(payload['extensionId'])) {
    return 'extensionId is not an extension id';
  }
  final method = payload['method'];
  if (method is! String || !extensionApiMethods.contains(method)) {
    return 'method "$method" is not in the API';
  }
  final params = payload['params'];
  if (params is! Map<String, Object?>) {
    return 'params is an object';
  }
  return checkApiParams(method, params);
}

/// The params of one API method (EXTENSION_API §5): null when well formed.
String? checkApiParams(String method, Map<String, Object?> params) {
  switch (method) {
    case 'ui.notify':
      {
        final shape = _exactKeys(params, const ['message']);
        if (shape != null) {
          return shape;
        }
        return _isText(params['message'], maxHostErrorChars)
            ? null
            : 'message is text up to 1000 characters';
      }
    case 'ui.statusBar':
      {
        final shape = _exactKeys(params, const ['text']);
        if (shape != null) {
          return shape;
        }
        return _isText(params['text'], 200)
            ? null
            : 'text is text up to 200 characters';
      }
    case 'workspace.readFile':
    case 'workspace.list':
      {
        final shape = _exactKeys(params, const ['path']);
        if (shape != null) {
          return shape;
        }
        return _isText(params['path'], maxPathChars)
            ? null
            : 'path is text up to 1024 characters';
      }
    case 'workspace.onChange':
      {
        final shape = _exactKeys(params, const ['glob']);
        if (shape != null) {
          return shape;
        }
        return _isNonEmpty(params['glob'], maxWatchGlobChars)
            ? null
            : 'glob is text from 1 to 200 characters';
      }
    case 'ui.quickPick':
      {
        final shape = _exactKeys(params, const ['title', 'items']);
        if (shape != null) {
          return shape;
        }
        if (!_isText(params['title'], maxPickTextChars)) {
          return 'title is text up to 200 characters';
        }
        final items = params['items'];
        if (items is! List<Object?> ||
            items.isEmpty ||
            items.length > maxQuickPickItems) {
          return 'items is a list of 1 to $maxQuickPickItems';
        }
        for (final item in items) {
          if (item is! Map<String, Object?>) {
            return 'an item is an object';
          }
          final itemShape = _exactKeys(item, const ['label', 'value']);
          if (itemShape != null) {
            return itemShape;
          }
          if (!_isNonEmpty(item['label'], maxPickTextChars)) {
            return 'label is text from 1 to 200 characters';
          }
          if (!_isNonEmpty(item['value'], maxPickTextChars)) {
            return 'value is text from 1 to 200 characters';
          }
        }
        return null;
      }
    case 'editor.insert':
      {
        final shape = _exactKeys(params, const ['text']);
        if (shape != null) {
          return shape;
        }
        return _isText(params['text'], maxInsertChars)
            ? null
            : 'text is text up to 1 MiB';
      }
    case 'editor.selection':
      return _exactKeys(params, const []);
    case 'editor.decorate':
      return _checkDecorate(params);
    case 'storage.get':
      {
        final shape = _exactKeys(params, const ['key']);
        if (shape != null) {
          return shape;
        }
        return _isKey(params['key'])
            ? null
            : 'key is text from 1 to 128 characters';
      }
    case 'storage.set':
      {
        final shape = _exactKeys(params, const ['key', 'value']);
        if (shape != null) {
          return shape;
        }
        if (!_isKey(params['key'])) {
          return 'key is text from 1 to 128 characters';
        }
        if (!isHostJson(params['value'])) {
          return 'value is not JSON';
        }
        if (jsonEncode(params['value']).length > maxStorageValueChars) {
          return 'value is larger than 64 KiB';
        }
        return null;
      }
    default:
      return 'no check for $method';
  }
}

String? _checkDecorate(Map<String, Object?> params) {
  final shape = _exactKeys(params, const ['ranges']);
  if (shape != null) {
    return shape;
  }
  final ranges = params['ranges'];
  if (ranges is! List<Object?> || ranges.length > maxDecorations) {
    return 'ranges is a list of up to $maxDecorations';
  }
  for (final range in ranges) {
    if (range is! Map<String, Object?>) {
      return 'a range is an object';
    }
    final rangeShape = _exactKeys(range, const ['from', 'to', 'tone']);
    if (rangeShape != null) {
      return rangeShape;
    }
    if (!_isInteger(range['from'], 0, _maxSafeInteger)) {
      return 'from is a position';
    }
    final from = range['from'] as num;
    if (!_isInteger(range['to'], 0, _maxSafeInteger) ||
        (range['to'] as num) < from) {
      return 'to is a position from from on';
    }
    final tone = range['tone'];
    if (tone is! String || !decorationTones.contains(tone)) {
      return 'tone is highlight, note, warning or error';
    }
  }
  return null;
}

HostProtocolFailure? _checkResponse(Map<String, Object?> payload) {
  if (payload['ok'] == true) {
    for (final key in payload.keys) {
      if (key != 'ok' && key != 'value') {
        return _fail('bad_payload', 'unknown field "$key"');
      }
    }
    if (payload.containsKey('value') && !isHostJson(payload['value'])) {
      return _fail('bad_payload', 'value is not JSON');
    }
    return null;
  }
  if (payload['ok'] == false) {
    final extra = _exactKeys(payload, const ['ok', 'error']);
    if (extra != null) {
      return _fail('bad_payload', extra);
    }
    final error = payload['error'];
    if (error is! Map<String, Object?>) {
      return _fail('bad_payload', 'error is an object');
    }
    final shape = _exactKeys(error, const ['code', 'message']);
    if (shape != null) {
      return _fail('bad_payload', shape);
    }
    final code = error['code'];
    if (code is! String || !extensionHostErrorCodes.contains(code)) {
      return _fail('bad_payload', 'error.code is not a protocol code');
    }
    if (!_isText(error['message'], maxHostErrorChars)) {
      return _fail(
        'bad_payload',
        'error.message is text up to 1000 characters',
      );
    }
    return null;
  }
  return _fail('bad_payload', 'ok is true or false');
}

String? _checkAppRequest(String type, Map<String, Object?> payload) {
  switch (type) {
    case 'ext.ping':
      return _exactKeys(payload, const []);
    case 'ext.load':
      {
        final shape = _exactKeys(payload, const ['extensionId', 'source']);
        if (shape != null) {
          return shape;
        }
        if (!isExtensionId(payload['extensionId'])) {
          return 'extensionId is not an extension id';
        }
        return _isText(payload['source'], maxExtensionSourceChars)
            ? null
            : 'source is text up to 1 MiB';
      }
    case 'ext.activate':
    case 'ext.unload':
      {
        final shape = _exactKeys(payload, const ['extensionId']);
        if (shape != null) {
          return shape;
        }
        return isExtensionId(payload['extensionId'])
            ? null
            : 'extensionId is not an extension id';
      }
    case 'ext.command':
      {
        final shape = _exactKeys(payload, const ['extensionId', 'commandId']);
        if (shape != null) {
          return shape;
        }
        if (!isExtensionId(payload['extensionId'])) {
          return 'extensionId is not an extension id';
        }
        return isCommandId(payload['commandId'])
            ? null
            : 'commandId is not a command id';
      }
    case 'ext.view':
      {
        final shape = _exactKeys(payload, const ['extensionId', 'viewId']);
        if (shape != null) {
          return shape;
        }
        if (!isExtensionId(payload['extensionId'])) {
          return 'extensionId is not an extension id';
        }
        return isViewId(payload['viewId'])
            ? null
            : 'viewId is not a view name';
      }
    case 'ext.event':
      {
        final shape = _exactKeys(
          payload,
          const ['extensionId', 'glob', 'path', 'kind'],
        );
        if (shape != null) {
          return shape;
        }
        if (!isExtensionId(payload['extensionId'])) {
          return 'extensionId is not an extension id';
        }
        if (!_isNonEmpty(payload['glob'], maxWatchGlobChars)) {
          return 'glob is text from 1 to 200 characters';
        }
        if (!_isText(payload['path'], maxPathChars)) {
          return 'path is text up to 1024 characters';
        }
        final kind = payload['kind'];
        return kind is String && fileEventKinds.contains(kind)
            ? null
            : 'kind is created, changed or deleted';
      }
    default:
      return 'no check for $type';
  }
}

/// Null when [map] has exactly [keys], else the first thing that differs.
String? _exactKeys(Map<String, Object?> map, List<String> keys) {
  for (final key in map.keys) {
    if (!keys.contains(key)) {
      return 'unknown field "$key"';
    }
  }
  for (final key in keys) {
    if (!map.containsKey(key)) {
      return 'missing field "$key"';
    }
  }
  return null;
}

bool _isText(Object? value, int max) => value is String && value.length <= max;

bool _isKey(Object? value) =>
    _isText(value, 128) && (value as String).isNotEmpty;

bool _isNonEmpty(Object? value, int max) =>
    _isText(value, max) && (value as String).isNotEmpty;

bool _isInteger(Object? value, int min, int max) =>
    value is num &&
    value.isFinite &&
    value == value.truncate() &&
    value >= min &&
    value <= max;
