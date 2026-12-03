/// The Dart side of the extension host's protocol v1 against the shared
/// fixtures in extension-host/test/fixtures/protocol/ — the host runs the
/// same files under vitest, so both ends provably accept and refuse exactly
/// the same messages.
library;

import 'dart:convert';
import 'dart:io';

import 'package:codeforge/core/extensions/extension_host_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// `flutter test` runs with the package root (app/) as working directory.
const String _fixtureRoot = '../extension-host/test/fixtures/protocol';

List<(String, Map<String, Object?>)> _fixtures(String kind) {
  final files =
      Directory('$_fixtureRoot/$kind')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final file in files)
      (
        file.uri.pathSegments.last,
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
      ),
  ];
}

HostSide _sideOf(Object? name) =>
    name == 'app' ? HostSide.app : HostSide.host;

void main() {
  group('shared protocol fixtures', () {
    final valid = _fixtures('valid');
    final invalid = _fixtures('invalid');

    test('the same number of cases as the vitest suite', () {
      expect(valid, hasLength(18));
      expect(invalid, hasLength(28));
    });

    for (final (name, fixture) in valid) {
      test('accepts $name', () {
        final failure = checkHostMessage(
          fixture['message'],
          _sideOf(fixture['from']),
        );
        expect(failure, isNull, reason: '$failure');
      });
    }

    for (final (name, fixture) in invalid) {
      test('refuses $name with its code', () {
        final failure = checkHostMessage(
          fixture['message'],
          _sideOf(fixture['from']),
        );
        expect(failure, isNotNull);
        expect(failure!.code, fixture['code']);
      });
    }
  });

  group('lines', () {
    test('a line that is not JSON is bad_json', () {
      expect(
        checkHostLine('{"v":1,', HostSide.app)?.code,
        'bad_json',
      );
    });

    test('a line over 2 MiB is too_large, before it is parsed', () {
      final line = '"${'x' * maxExtensionHostLineChars}"';
      expect(checkHostLine(line, HostSide.app)?.code, 'too_large');
    });

    test('encodeHostLine writes one line that checks clean', () {
      final line = encodeHostLine({
        'v': extensionHostProtocolVersion,
        'id': 3,
        'type': 'ext.ping',
        'payload': <String, Object?>{},
      });
      expect(line.endsWith('\n'), isTrue);
      expect(line.substring(0, line.length - 1).contains('\n'), isFalse);
      expect(checkHostLine(line, HostSide.app), isNull);
    });
  });
}
