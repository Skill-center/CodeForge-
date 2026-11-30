/// App-wide dependency wiring (docs/ARCHITECTURE.md §2.2).
///
/// Stores are seeded synchronously at bootstrap and injected via overrides,
/// so the first frame already shows restored state — no loading flash.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/editor/journal.dart';
import '../core/errors/failure.dart';
import '../core/extensions/extension_manifest.dart';
import '../core/files/workspace_location.dart';
import '../core/logging/logger.dart';
import '../services/contracts.dart';
import '../services/extensions/extension_register.dart';
import '../services/extensions/host_extension_service.dart';
import '../services/extensions/native/pigeon_extension_installer.dart';
import '../services/files/local_file_service.dart';
import '../services/files/native/pigeon_storage_broker.dart';
import '../services/files/project_storage.dart';
import '../services/files/saf_file_service.dart';
import '../services/files/storage_broker.dart';
import '../services/git/host_git_service.dart';
import '../services/git/native/pigeon_git_host.dart';
import '../services/lsp/library_files.dart';
import '../services/lsp/native/pigeon_lsp_service.dart';
import '../services/platform/app_directories.dart';
import '../services/platform/backup_channel.dart';
import '../services/runtime/native/pigeon_runtime_service.dart';
import '../services/runtime/runtime_service.dart';
import '../services/search/native/pigeon_search_service.dart';
import '../services/search/search_service.dart';
import '../services/settings/settings_store.dart';
import '../services/shell/shell_state.dart';
import '../services/storage/app_database.dart';
import '../services/storage/drift_session_store.dart';
import '../services/storage/session_store.dart';
import '../services/terminal/native/pigeon_terminal_service.dart';
import 'shell_controller.dart';

/// Overridden in bootstrap with the real prefs-backed store.
final settingsStoreProvider = Provider<SettingsStore>((ref) {
  throw StateError('settingsStoreProvider must be overridden at bootstrap');
});

/// Overridden in bootstrap with the real prefs-backed store.
final shellStateStoreProvider = Provider<ShellStateStore>((ref) {
  throw StateError('shellStateStoreProvider must be overridden at bootstrap');
});

/// Where the open workspace lives: the project or folder the shell
/// remembers (Phase 3 W2, W3), or the demo project before any opened.
/// Changed through the workspace switcher (workspace_switcher.dart), which
/// stores the open documents first.
final currentWorkspaceProvider = Provider<WorkspaceLocation>((ref) {
  final workspace = ref.watch(
    shellControllerProvider.select((s) => s.workspace),
  );
  return workspace ?? const DemoProjectLocation();
});

/// The open workspace's files: a project's in app-private storage, or a
/// folder's through the storage broker. Tests override this with an
/// in-memory service (or override [projectFileServiceProvider],
/// [projectStorageProvider] and [storageBrokerProvider] to switch between
/// workspaces).
/// The app's files folder on the device (`Context.getFilesDir()`), asked
/// when needed: terminal links name files by their absolute paths (Phase 5
/// W4). Throws under `flutter test`, where no platform answers; tests
/// override it.
final appFilesPathProvider = Provider<Future<String> Function()>(
  (ref) => applicationFilesPath,
);

final fileServiceProvider = Provider<FileService>((ref) {
  ref.keepAlive();
  return switch (ref.watch(currentWorkspaceProvider)) {
    final ProjectLocation project when project.isDemo => ref.watch(
      projectFileServiceProvider,
    ),
    final ProjectLocation project =>
      ref.watch(projectStorageProvider).files(project),
    final FolderLocation folder => SafFileService(
      broker: ref.watch(storageBrokerProvider),
      folder: folder,
    ),
  };
});

/// The demo project's real files in app-private storage. The folder is
/// looked up (and seeded) on first use, not at bootstrap, so it never
/// delays the first frame.
final projectFileServiceProvider = Provider<FileService>((ref) {
  ref.keepAlive();
  return LocalFileService(rootPath: demoWorkspacePath);
});

/// The projects' folders, `<filesDir>/workspaces/<name>` (Phase 3 W3):
/// created, renamed and deleted from Home, and each project's file
/// service. Tests override this with an in-memory one.
final projectStorageProvider = Provider<ProjectStorage>((ref) {
  return LocalProjectStorage(rootPath: projectsRootPath);
});

/// Folders from shared storage, through the Kotlin storage broker
/// (docs/SECURITY.md §4.1). Without a host (`flutter test`) every call
/// fails as unsupported; tests override this with a fake.
final storageBrokerProvider = Provider<StorageBroker>((ref) {
  return PigeonStorageBroker();
});

/// Where the folder picker opens: null lets Android choose. The emulator
/// gate starts it in its test folder.
final folderPickerStartProvider = Provider<String?>((ref) => null);

/// Tabs, their cursor and scroll, and the hot-exit journal, in the app
/// database (ADR-0008). Like the workspace folder, the database opens on
/// first use, not at bootstrap. Tests override this with a
/// [MemorySessionStore].
final sessionStoreProvider = Provider<SessionStore>((ref) {
  ref.keepAlive();
  final store = DriftSessionStore(
    AppDatabase(openAppDatabase(applicationFilesPath)),
  );
  ref.onDispose(() => unawaited(store.close()));
  return store;
});

/// How saved texts are digested, for the journal's base and a restore's
/// check (Phase 3 W6): long texts on a background isolate. Widget tests
/// override this with [digestTextInline]: their fake clock never sees a
/// background isolate finish.
final textDigesterProvider = Provider<TextDigester>((ref) => digestText);

/// Android's backup switch (ADR-0012), over the host's channel. Tests
/// override this with a fake; without a host it reports itself unavailable.
final backupServiceProvider = Provider<BackupService>((ref) {
  return const ChannelBackupService();
});

/// Terminal sessions on the sealed runtime (Phase 5 W2–W3), through the
/// Kotlin terminal host (android/…/terminal/TerminalHost.kt). Without a host
/// (`flutter test`) every call fails as unavailable; tests override this
/// with the honest fake (services/fakes.dart) or a scripted service.
final terminalServiceProvider = Provider<TerminalService>((ref) {
  ref.keepAlive();
  final service = PigeonTerminalService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

/// The language servers' host (Phase 6 W4, docs/LSP_ARCHITECTURE.md),
/// through the Kotlin host (android/…/lsp/LanguageServerHost.kt). Without a
/// host (`flutter test`) every call fails as unavailable; tests override
/// this with the honest fake (services/fakes.dart) or a scripted service.
final lspServiceProvider = Provider<LspService>((ref) {
  ref.keepAlive();
  final service = PigeonLspService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

/// What the app remembers about its extensions: on or off, granted, and
/// what failed last (Phase 8 W2). Bootstrap overrides it with the real
/// prefs-backed register, beside the settings and the shell's state.
///
/// Unlike those two it does not throw when a scope forgets it — an
/// integration test that builds the app by hand would lose the Extensions
/// screen rather than its register. It falls back to one that remembers
/// nothing until the app closes, and says so in the log: everything is
/// then simply off, which is the safe end of the mistake.
final extensionRegisterProvider = Provider<ExtensionRegister>((ref) {
  appLogger.warn('extensions', 'register_not_wired');
  return InMemoryExtensionRegister();
});

/// Extensions on this device (Phase 8 W2–W4): what is installed, over the
/// Kotlin installer (android/…/extensions/ExtensionHost.kt), joined with
/// the register above — the files say what is there, the register says
/// what the user allowed. Without a host (`flutter test`) every call
/// fails as unavailable and the screen says so; tests override this with
/// a scripted service.
final extensionServiceProvider = Provider<ExtensionService>((ref) {
  ref.keepAlive();
  return HostExtensionService(
    PigeonExtensionInstaller(),
    ref.watch(extensionRegisterProvider),
  );
});

/// Android's document picker for a `.cfext`, for Settings → Extensions.
/// Null where there is none — `flutter test` — and then the screen does
/// not offer Install. What comes back is the app's own copy of the file,
/// inside its cache; the installer deletes it once it has read it.
typedef ExtensionFilePicker = Future<Result<String?>> Function();

final extensionFilePickerProvider = Provider<ExtensionFilePicker?>((ref) {
  final broker = ref.watch(storageBrokerProvider);
  return () async {
    final picked = await broker.pickDocument(
      mimeType: extensionPackageMimeType,
      suffix: extensionPackageSuffix,
      maxBytes: maxExtensionPackageBytes,
    );
    return switch (picked) {
      Ok<PickedFile?>(:final value) => Ok<String?>(value?.path),
      Err<PickedFile?>(:final failure) => Err<String?>(_pickRefused(failure)),
    };
  };
});

/// The picker's refusal, in the words of the screen that asked. The broker
/// speaks about files in a folder ("It is not the kind of item expected");
/// here the user chose a file to install, and the two things it can be
/// wrong about — the suffix and the size — are worth saying plainly.
Failure _pickRefused(Failure failure) {
  if (failure is! FileFailure) {
    return failure;
  }
  const megabytes = maxExtensionPackageBytes ~/ (1024 * 1024);
  return switch (failure.problem) {
    FileProblem.wrongType => const ExtensionFailure(
      'That file is not a CodeForge extension: its name does not end '
      'in $extensionPackageSuffix.',
      problem: ExtensionProblem.malformed,
    ),
    FileProblem.tooLarge => const ExtensionFailure(
      'That file is larger than $megabytes MB, which is more than an '
      'extension may be.',
      problem: ExtensionProblem.tooLarge,
    ),
    FileProblem.unsupported => ExtensionFailure(
      failure.message,
      problem: ExtensionProblem.unavailable,
      cause: failure,
    ),
    _ => ExtensionFailure(
      failure.message,
      problem: ExtensionProblem.storage,
      cause: failure,
    ),
  };
}

/// The language servers' own files (Phase 6 W5): a definition in Python's
/// stubs or TypeScript's `lib.d.ts` opens read-only. Tests override this.
final libraryFilesProvider = Provider<LibraryFiles>(
  (ref) => const IoLibraryFiles(),
);

/// The sealed runtime, through the Kotlin runtime host (Phase 4 W3,
/// docs/RUNTIME_INTEGRATION.md §3). Without a host (`flutter test`) every
/// call fails as unsupported; tests override this with a fake.
final runtimeServiceProvider = Provider<RuntimeService>((ref) {
  ref.keepAlive();
  final service = PigeonRuntimeService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

/// The runtime's git (Phase 7 W2, docs/GIT_ARCHITECTURE.md), through the
/// Kotlin host (android/…/git/GitHost.kt). Without a host (`flutter test`)
/// every run fails as unavailable; tests override [gitServiceProvider].
final gitHostProvider = Provider<GitHost>((ref) {
  ref.keepAlive();
  final host = PigeonGitHost();
  ref.onDispose(() => unawaited(host.dispose()));
  return host;
});

/// Git for the app over [gitHostProvider]. Tests override this with the
/// honest fake (services/fakes.dart) or a scripted repository.
final gitServiceProvider = Provider<GitService>((ref) {
  return HostGitService(ref.watch(gitHostProvider));
});

/// Search across files (Phase 4 W6), through the Kotlin search host
/// (android/…/search/SearchHost.kt). Without a host (`flutter test`) every
/// search fails at once; tests override this with a fake.
final searchServiceProvider = Provider<SearchService>((ref) {
  ref.keepAlive();
  final service = PigeonSearchService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});
