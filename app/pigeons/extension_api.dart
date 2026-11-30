// The typed boundary to the extension installer (Phase 8 W4;
// docs/EXTENSION_API.md §2, §8): the Kotlin side owns the files — it
// unpacks a `.cfext` into `codeforge/extensions/<id>/`, reads every Tier 0
// file in it before the marker is written, and takes the folder away again
// (android/…/extensions/ExtensionInstaller.kt, ExtensionPackage.kt,
// Tier0Content.kt). Dart owns everything the files do not say: whether an
// extension is on, what the user granted it, and why it failed
// (services/extensions/extension_register.dart).
//
// One decision shapes this file: **the manifest crosses as its own JSON
// text**, not as a mirrored class. `extension.json` already has a reader
// in each language — Kotlin's refuses a package at install, Dart's
// (core/extensions/extension_manifest.dart) is what the whole app reads —
// and a Pigeon copy of the schema would be a third, free to drift from
// both. What crosses is what the package carries plus what the install
// measured.
//
// Pigeon generates the Dart client and the Kotlin interface from this
// file, as for pigeons/storage_api.dart: CI's bootstrap mode runs
// `dart run pigeon --input pigeons/extension_api.dart` and commits the
// output, and every CI run generates it again and fails if the committed
// copies are stale (.github/workflows/ci.yml, "Generated code check").
//
// Every method answers through a callback (`@asyncCallback`), so the
// generated Kotlin needs no coroutines library; the host does its work on
// its own thread and answers on the main one. A failure crosses as a
// FlutterError whose code is the ExtensionProblem (`unreadable`,
// `malformed`, `unsafe`, `too_large`, `incompatible`, `storage`,
// `not_installed`), which Dart turns back into an ExtensionFailure with
// the message the installer wrote.
import 'package:pigeon/pigeon.dart';

/// An extension on this device, as the files say it is.
@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/services/extensions/native/extension_api.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/app/src/main/kotlin/dev/codeforge/app/extensions/ExtensionApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'dev.codeforge.app.extensions'),
    dartPackageName: 'codeforge',
  ),
)
class InstalledExtensionMessage {
  InstalledExtensionMessage({
    required this.id,
    required this.version,
    required this.manifest,
    required this.root,
    required this.files,
    required this.bytes,
    required this.installedAt,
  });

  String id;
  String version;

  /// The package's `extension.json`, exactly as it carries it.
  String manifest;

  /// The folder it was unpacked into, absolute, no trailing separator.
  String root;

  /// What the package unpacked to, from the install marker.
  int files;
  int bytes;

  /// When it was installed, in milliseconds since the epoch.
  int installedAt;
}

/// The installer (ExtensionHost.kt over ExtensionInstaller.kt). Nothing
/// here grants an extension anything or starts it: installing is not
/// enabling, and the grants live in Dart's register.
@HostApi()
abstract class ExtensionApi {
  /// Every extension at its place, by id. Leftovers from an interrupted
  /// install are swept before the first answer.
  @asyncCallback
  List<InstalledExtensionMessage> installed();

  /// Reads the manifest of the package at [path] without writing
  /// anything: what the user is shown before they decide. A package that
  /// would be refused is refused here too, with the same reason.
  @asyncCallback
  String inspect(String path);

  /// Installs the package at [path], replacing any copy of the same
  /// extension; the file at [path] is the app's own copy from the picker,
  /// and is deleted afterwards either way. It arrives switched off.
  @asyncCallback
  InstalledExtensionMessage install(String path);

  /// Removes [id]: its whole folder, at once.
  @asyncCallback
  void remove(String id);
}
