/// The service that joins the installer's files with the app's register
/// (Phase 8 W4, services/extensions/host_extension_service.dart).
///
/// The installer here is a fake that answers with manifest text, exactly
/// as the Kotlin host does: these tests are about what the app decides
/// from what the files say, not about unpacking a zip (that is Kotlin's
/// ExtensionInstallerTest).
library;

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/services/contracts.dart';
import 'package:codeforge/services/extensions/extension_register.dart';
import 'package:codeforge/services/extensions/host_extension_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A theme extension asking for nothing.
String _themeManifest({
  String id = 'acme.midnight',
  String version = '1.2.0',
  String engines = '>=0.1',
}) {
  return '''
{
  "id": "$id",
  "version": "$version",
  "api": "1",
  "displayName": "Midnight",
  "description": "A quiet blue theme.",
  "publisher": "acme",
  "engines": {"codeforge": "$engines"},
  "contributes": {
    "themes": [
      {"id": "midnight", "label": "Midnight", "dark": true,
       "path": "themes/midnight.json"}
    ]
  },
  "permissions": [],
  "activationEvents": []
}
''';
}

/// Snippets, asking for the two file permissions.
String _packManifest({
  String version = '0.4.1',
  List<String> permissions = const ['workspace.read', 'workspace.write'],
}) {
  final asked = permissions.map((one) => '"$one"').join(', ');
  return '''
{
  "id": "tools.dartpack",
  "version": "$version",
  "api": "1",
  "displayName": "Dart Pack",
  "description": "Snippets and keys for Dart.",
  "publisher": "tools",
  "engines": {"codeforge": ">=0.1"},
  "contributes": {
    "snippets": [{"language": "dart", "path": "snippets/dart.json"}]
  },
  "permissions": [$asked],
  "activationEvents": []
}
''';
}

InstalledPackage _package(
  String id,
  String version,
  String manifest, {
  int files = 3,
  int bytes = 24576,
}) {
  return InstalledPackage(
    id: id,
    version: version,
    manifest: manifest,
    root: '/data/ext/$id',
    files: files,
    bytes: bytes,
    installedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
  );
}

/// The Kotlin installer, scripted.
final class _FakeInstaller implements ExtensionInstallerHost {
  _FakeInstaller([List<InstalledPackage>? packages])
    : packages = [...?packages];

  final List<InstalledPackage> packages;

  /// What `install` will answer with next.
  InstalledPackage? installs;

  /// The manifest text `inspect` reads next.
  String? inspects;

  /// Every call, in order.
  final List<String> calls = [];

  /// The next call of this name fails with this.
  final Map<String, ExtensionFailure> fails = {};

  @override
  bool get available => true;

  @override
  Future<Result<List<InstalledPackage>>> installed() async {
    calls.add('installed');
    final failure = fails.remove('installed');
    if (failure != null) {
      return Err<List<InstalledPackage>>(failure);
    }
    return Ok([...packages]);
  }

  @override
  Future<Result<String>> inspect(String path) async {
    calls.add('inspect $path');
    final failure = fails.remove('inspect');
    if (failure != null) {
      return Err<String>(failure);
    }
    return Ok(inspects!);
  }

  @override
  Future<Result<InstalledPackage>> install(String path) async {
    calls.add('install $path');
    final failure = fails.remove('install');
    if (failure != null) {
      return Err<InstalledPackage>(failure);
    }
    final installed = installs!;
    packages
      ..removeWhere((one) => one.id == installed.id)
      ..add(installed);
    return Ok(installed);
  }

  @override
  Future<Result<void>> remove(String id) async {
    calls.add('remove $id');
    final failure = fails.remove('remove');
    if (failure != null) {
      return Err<void>(failure);
    }
    packages.removeWhere((one) => one.id == id);
    return const Ok(null);
  }
}

void main() {
  group('what is installed', () {
    test('joins the files with what the app remembers', () async {
      final host = _FakeInstaller([
        _package('tools.dartpack', '0.4.1', _packManifest()),
        _package('acme.midnight', '1.2.0', _themeManifest()),
      ]);
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          state: ExtensionState.enabled,
          grants: {'workspace.read', 'workspace.write'},
        ),
      });
      final service = HostExtensionService(host, register);

      final listed = await service.installed();
      final extensions = listed.valueOrNull!;

      expect(extensions.map((one) => one.id), [
        'acme.midnight',
        'tools.dartpack',
      ]);
      final pack = extensions.last;
      expect(pack.state, ExtensionState.enabled);
      expect(pack.ungranted, isEmpty);
      expect(pack.root, '/data/ext/tools.dartpack');
      expect(pack.files, 3);
      expect(pack.manifest.displayName, 'Dart Pack');
      // The theme has no line yet: off, which is where everything starts.
      expect(extensions.first.state, ExtensionState.disabled);
    });

    test('writes the register only when the files changed it', () async {
      final host = _FakeInstaller([
        _package('acme.midnight', '1.2.0', _themeManifest()),
      ]);
      final register = InMemoryExtensionRegister({
        'acme.midnight': const ExtensionEntry(
          id: 'acme.midnight',
          version: '1.2.0',
        ),
      });
      final service = HostExtensionService(host, register);

      await service.installed();
      await service.installed();

      expect(register.writes, 0);
    });

    test('a line whose files are gone is dropped', () async {
      final host = _FakeInstaller();
      final register = InMemoryExtensionRegister({
        'acme.midnight': const ExtensionEntry(
          id: 'acme.midnight',
          version: '1.2.0',
          state: ExtensionState.enabled,
        ),
      });
      final service = HostExtensionService(host, register);

      final listed = await service.installed();

      expect(listed.valueOrNull, isEmpty);
      expect(register.load(), isEmpty);
      expect(register.writes, 1);
    });

    test('one built for a newer CodeForge is listed, not hidden', () async {
      final host = _FakeInstaller([
        _package(
          'acme.midnight',
          '1.2.0',
          _themeManifest(engines: '>=99.0'),
        ),
      ]);
      final service = HostExtensionService(
        host,
        InMemoryExtensionRegister(),
      );

      final listed = await service.installed();
      final extension = listed.valueOrNull!.single;

      expect(extension.state, ExtensionState.incompatible);
      expect(extension.manifest.engines, '>=99.0');
    });

    test('one this build cannot read is skipped, not the rest', () async {
      final host = _FakeInstaller([
        _package('acme.broken', '1.0.0', '{"id": "acme.broken"'),
        _package('acme.midnight', '1.2.0', _themeManifest()),
      ]);
      final service = HostExtensionService(
        host,
        InMemoryExtensionRegister(),
      );

      final listed = await service.installed();

      expect(listed.valueOrNull!.map((one) => one.id), ['acme.midnight']);
    });

    test('an extension waiting for a permission is never left on', () async {
      final host = _FakeInstaller([
        _package('tools.dartpack', '0.4.1', _packManifest()),
      ]);
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          state: ExtensionState.enabled,
          grants: {'workspace.read'},
        ),
      });
      final service = HostExtensionService(host, register);

      final listed = await service.installed();

      expect(listed.valueOrNull!.single.state, ExtensionState.disabled);
      expect(listed.valueOrNull!.single.ungranted, {'workspace.write'});
      expect(register.writes, 1);
    });

    test('the installer\'s failure is the app\'s failure', () async {
      final host = _FakeInstaller();
      host.fails['installed'] = const ExtensionFailure(
        'The app could not read its own folder.',
        problem: ExtensionProblem.storage,
      );
      final service = HostExtensionService(
        host,
        InMemoryExtensionRegister(),
      );

      final listed = await service.installed();

      expect(listed.isOk, isFalse);
      expect(
        (listed.failureOrNull! as ExtensionFailure).problem,
        ExtensionProblem.storage,
      );
    });
  });

  group('installing', () {
    test('arrives off and ungranted', () async {
      final host = _FakeInstaller()
        ..installs = _package('tools.dartpack', '0.4.1', _packManifest());
      final register = InMemoryExtensionRegister();
      final service = HostExtensionService(host, register);

      final installed = await service.install('/cache/picked/pack.cfext');
      final extension = installed.valueOrNull!;

      expect(extension.state, ExtensionState.disabled);
      expect(extension.entry.grants, isEmpty);
      expect(extension.ungranted, {'workspace.read', 'workspace.write'});
      expect(host.calls, ['install /cache/picked/pack.cfext']);
      expect(register.writes, 1);
    });

    test('a new version asking the same keeps its grants', () async {
      final host = _FakeInstaller()
        ..installs = _package(
          'tools.dartpack',
          '0.5.0',
          _packManifest(version: '0.5.0'),
        );
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          state: ExtensionState.enabled,
          grants: {'workspace.read', 'workspace.write'},
        ),
      });
      final service = HostExtensionService(host, register);

      final installed = await service.install('/cache/picked/pack.cfext');
      final extension = installed.valueOrNull!;

      expect(extension.entry.grants, {'workspace.read', 'workspace.write'});
      expect(extension.entry.version, '0.5.0');
      // Still off: installing is not enabling, upgrade or not.
      expect(extension.state, ExtensionState.disabled);
    });

    test('a new version asking for more asks the user again', () async {
      final host = _FakeInstaller()
        ..installs = _package(
          'tools.dartpack',
          '0.5.0',
          _packManifest(
            version: '0.5.0',
            permissions: ['workspace.read', 'workspace.write', 'editor.write'],
          ),
        );
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          grants: {'workspace.read', 'workspace.write'},
        ),
      });
      final service = HostExtensionService(host, register);

      final installed = await service.install('/cache/picked/pack.cfext');

      expect(installed.valueOrNull!.entry.grants, isEmpty);
      expect(installed.valueOrNull!.ungranted, hasLength(3));
    });

    test('one the app cannot read is taken away again', () async {
      final host = _FakeInstaller()
        ..installs = _package('acme.broken', '1.0.0', '{"id": "acme.broken"');
      final register = InMemoryExtensionRegister();
      final service = HostExtensionService(host, register);

      final installed = await service.install('/cache/picked/broken.cfext');

      expect(installed.isOk, isFalse);
      expect(host.calls, [
        'install /cache/picked/broken.cfext',
        'remove acme.broken',
      ]);
      expect(register.load(), isEmpty);
    });
  });

  group('inspecting', () {
    test('reads the manifest without installing anything', () async {
      final host = _FakeInstaller()..inspects = _themeManifest();
      final service = HostExtensionService(
        host,
        InMemoryExtensionRegister(),
      );

      final read = await service.inspect('/cache/picked/theme.cfext');

      expect(read.valueOrNull!.displayName, 'Midnight');
      expect(host.calls, ['inspect /cache/picked/theme.cfext']);
    });

    test('a package for a newer CodeForge is refused here', () async {
      final host = _FakeInstaller()
        ..inspects = _themeManifest(engines: '>=99.0');
      final service = HostExtensionService(
        host,
        InMemoryExtensionRegister(),
      );

      final read = await service.inspect('/cache/picked/theme.cfext');

      expect(read.isOk, isFalse);
      expect(
        (read.failureOrNull! as ExtensionFailure).problem,
        ExtensionProblem.incompatible,
      );
    });
  });

  group('turning on, granting, removing', () {
    HostExtensionService service(
      InMemoryExtensionRegister register, [
      _FakeInstaller? installer,
    ]) {
      return HostExtensionService(
        installer ??
            _FakeInstaller([
              _package('tools.dartpack', '0.4.1', _packManifest()),
            ]),
        register,
      );
    }

    test('it will not start while a permission is missing', () async {
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          grants: {'workspace.read'},
        ),
      });

      final turned = await service(register).setEnabled('tools.dartpack', true);

      expect(turned.isOk, isFalse);
      final failure = turned.failureOrNull! as ExtensionFailure;
      expect(failure.problem, ExtensionProblem.notGranted);
      expect(failure.message, contains('Dart Pack'));
      expect(register.writes, 0);
    });

    test('granted, it starts, and the register says so once', () async {
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          grants: {'workspace.read', 'workspace.write'},
        ),
      });

      final turned = await service(register).setEnabled('tools.dartpack', true);

      expect(turned.valueOrNull!.state, ExtensionState.enabled);
      expect(register.load()['tools.dartpack']!.state, ExtensionState.enabled);
      expect(register.writes, 1);
    });

    test('a permission it never asked for is refused', () async {
      final register = InMemoryExtensionRegister();

      final granted = await service(
        register,
      ).grant('tools.dartpack', {'editor.write'});

      expect(granted.isOk, isFalse);
      expect(
        (granted.failureOrNull! as ExtensionFailure).problem,
        ExtensionProblem.unsafe,
      );
      expect(register.load()['tools.dartpack']!.grants, isEmpty);
    });

    test('taking a grant back switches it off', () async {
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          state: ExtensionState.enabled,
          grants: {'workspace.read', 'workspace.write'},
        ),
      });

      final granted = await service(
        register,
      ).grant('tools.dartpack', {'workspace.read'});

      expect(granted.valueOrNull!.state, ExtensionState.disabled);
      expect(granted.valueOrNull!.ungranted, {'workspace.write'});
    });

    test('removing takes the files and the line', () async {
      final installer = _FakeInstaller([
        _package('tools.dartpack', '0.4.1', _packManifest()),
      ]);
      final register = InMemoryExtensionRegister({
        'tools.dartpack': const ExtensionEntry(
          id: 'tools.dartpack',
          version: '0.4.1',
          state: ExtensionState.enabled,
          grants: {'workspace.read', 'workspace.write'},
        ),
      });

      final removed = await service(
        register,
        installer,
      ).remove('tools.dartpack');

      expect(removed.isOk, isTrue);
      expect(installer.packages, isEmpty);
      expect(register.load(), isEmpty);
    });

    test('one that is not there says so', () async {
      final register = InMemoryExtensionRegister();

      final turned = await service(
        register,
        _FakeInstaller(),
      ).setEnabled('tools.dartpack', true);

      expect(turned.isOk, isFalse);
      expect(
        (turned.failureOrNull! as ExtensionFailure).problem,
        ExtensionProblem.notInstalled,
      );
    });
  });
}
