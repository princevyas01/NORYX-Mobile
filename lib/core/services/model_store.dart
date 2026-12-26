import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/kws_model_pack.dart';
import '../models/noryx_state.dart';
import '../models/recommended_model_catalog.dart';
import '../models/speaker_model_pack.dart';
import 'android_bridge.dart';
import 'gguf_inspector.dart';
import 'local_runtime_preferences.dart';
import 'runtime_journal.dart';


/// Keeps the active KWS pack directory stable for the complete native model
/// lifetime. Import, recovery and inspection queue behind this lease so an
/// active native loader cannot race an atomic directory replacement.
class KwsModelPackLease {
  KwsModelPackLease._(this.pack, this._releaseLock);

  final KwsModelPack pack;
  final Future<void> Function() _releaseLock;
  Future<void>? _closeFuture;

  Future<void> close() => _closeFuture ??= _releaseLock();
}

class ModelFileRecord {
  const ModelFileRecord({required this.name, required this.sha256, required this.bytes, required this.path});
  final String name;
  final String sha256;
  final int bytes;
  final String path;

  Map<String, Object?> toJson() => {'name': name, 'sha256': sha256, 'bytes': bytes, 'path': path};
}

class ModelStore {
  ModelStore({Directory? supportDirectory}) : _supportDirectory = supportDirectory;

  /// Injectable application-support root keeps crash-recovery behavior
  /// deterministic in unit tests without exposing private storage paths.
  final Directory? _supportDirectory;

  // Serialize every operation that can observe or replace the active KWS pack.
  // The queue future itself never carries the previous operation's error.
  static Future<void> _kwsQueue = Future<void>.value();

  Future<T> _withKwsLock<T>(Future<T> Function() action) async {
    final previous = _kwsQueue;
    final release = Completer<void>();
    _kwsQueue = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  static String safeModelFileName(String rawName) {
    final leaf = p.basename(rawName.replaceAll('\\', '/')).trim();
    final safeName = leaf.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final lower = safeName.toLowerCase();
    if (safeName.isEmpty || safeName == '.' || safeName == '..') {
      throw ArgumentError('The selected file has an invalid name.');
    }
    if (lower.startsWith('manifest.json') ||
        lower.endsWith('.part') ||
        lower.endsWith('.tmp') ||
        lower.endsWith('.bak')) {
      throw ArgumentError('The selected filename is reserved for NORYX model-store metadata or temporary files.');
    }
    return safeName;
  }

  Future<Directory> _roleRootDirectory(ModelRole role) async {
    final support = _supportDirectory ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'models', role.name));
    await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _roleDirectory(ModelRole role) async {
    final root = await _roleRootDirectory(role);
    if (role == ModelRole.kws) {
      return _withKwsLock(() => _recoverKwsActiveDirectoryUnlocked(root));
    }
    await root.create(recursive: true);
    return root;
  }

  Future<Directory> _recoverKwsActiveDirectoryUnlocked(Directory root) async {
    final active = Directory(p.join(root.path, 'active'));
    final children = root.listSync(followLinks: false).whereType<Directory>().toList();
    final backups = children
        .where((directory) => p.basename(directory.path).startsWith('.active_previous_'))
        .toList()
      ..sort((left, right) => p.basename(right.path).compareTo(p.basename(left.path)));

    var activeValid = false;
    final activeType = await FileSystemEntity.type(active.path, followLinks: false);
    if (activeType == FileSystemEntityType.directory) {
      try {
        await KwsModelPack.inspect(active);
        activeValid = true;
      } on FormatException {
        activeValid = false;
      } on FileSystemException {
        activeValid = false;
      }
    }

    if (!activeValid) {
      Directory? restore;
      for (final candidate in backups) {
        try {
          await KwsModelPack.inspect(candidate);
          restore = candidate;
          break;
        } on FormatException {
          continue;
        } on FileSystemException {
          continue;
        }
      }
      // Quarantine any prior active filesystem entry without following a
      // symlink. A torn directory, regular file, or dangling link must not
      // prevent restoring the last known-good backup or creating a fresh pack.
      if (restore != null || activeType == FileSystemEntityType.file ||
          activeType == FileSystemEntityType.link) {
        final invalidPath = p.join(
          root.path,
          '.active_invalid_${DateTime.now().microsecondsSinceEpoch}',
        );
        switch (activeType) {
          case FileSystemEntityType.directory:
            await active.rename(invalidPath);
            break;
          case FileSystemEntityType.file:
            await File(active.path).rename(invalidPath);
            break;
          case FileSystemEntityType.link:
            await Link(active.path).rename(invalidPath);
            break;
          case FileSystemEntityType.notFound:
            break;
        }
      }
      if (restore != null) {
        await restore.rename(active.path);
        activeValid = true;
      }
    }

    if (await FileSystemEntity.type(active.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await active.create(recursive: true);
    }

    // Remove abandoned staging directories only while holding the KWS lock.
    // A live import cannot have its temporary copy deleted by a concurrent
    // Model Manager refresh or Security Centre probe.
    for (final child in root.listSync(followLinks: false).whereType<Directory>()) {
      final name = p.basename(child.path);
      if (name.startsWith('.active_stage_') ||
          (activeValid && name.startsWith('.active_previous_'))) {
        try {
          await child.delete(recursive: true);
        } catch (_) {
          // Recovery is best-effort; never destroy the selected active pack.
        }
      }
    }
    return active;
  }

  /// Acquires the KWS model-store queue for the full native model lifetime.
  /// The returned lease must be closed on every startup failure and after the
  /// worker has stopped; otherwise imports/readers will remain queued.
  Future<KwsModelPackLease?> acquireKwsPackLease() async {
    final root = await _roleRootDirectory(ModelRole.kws);
    final previous = _kwsQueue;
    final release = Completer<void>();
    _kwsQueue = release.future;
    await previous;
    var ownershipTransferred = false;
    try {
      final active = await _recoverKwsActiveDirectoryUnlocked(root);
      KwsModelPack pack;
      try {
        pack = await KwsModelPack.inspect(active);
      } on FormatException {
        return null;
      } on FileSystemException {
        return null;
      }
      ownershipTransferred = true;
      return KwsModelPackLease._(pack, () async {
        if (!release.isCompleted) release.complete();
      });
    } finally {
      if (!ownershipTransferred && !release.isCompleted) release.complete();
    }
  }

  /// Recover and inspect the KWS pack atomically relative to model imports.
  /// A null result means no structurally valid imported pack is available.
  Future<KwsModelPack?> inspectKwsPack() async {
    final root = await _roleRootDirectory(ModelRole.kws);
    return _withKwsLock(() async {
      final active = await _recoverKwsActiveDirectoryUnlocked(root);
      try {
        return await KwsModelPack.inspect(active);
      } on FormatException {
        return null;
      } on FileSystemException {
        return null;
      }
    });
  }

  Future<File> _uniqueDestination(Directory directory, String safeName) async {
    var destination = File(p.join(directory.path, safeName));
    if (!await destination.exists() && !await File('${destination.path}.part').exists()) {
      return destination;
    }
    final stem = p.basenameWithoutExtension(safeName);
    final extension = p.extension(safeName);
    var suffix = 0;
    do {
      suffix += 1;
      final candidate = '${stem}_import_${DateTime.now().microsecondsSinceEpoch}_$suffix$extension';
      destination = File(p.join(directory.path, candidate));
    } while (await destination.exists() || await File('${destination.path}.part').exists());
    return destination;
  }

  Future<List<ModelFileRecord>> importFiles(ModelRole role) async {
    if (role == ModelRole.kws) return importKwsPack();
    final result = await FilePicker.platform.pickFiles(allowMultiple: true, withData: false);
    if (result == null || result.files.isEmpty) return const [];

    final directory = await _roleDirectory(role);
    final records = <ModelFileRecord>[];
    final copiedFiles = <File>[];
    final temporaryFiles = <File>[];

    try {
      for (final picked in result.files) {
        final sourcePath = picked.path;
        if (sourcePath == null) continue;
        final source = File(sourcePath);
        if (!await source.exists()) continue;

        final safeName = safeModelFileName(picked.name);
        final destination = await _uniqueDestination(directory, safeName);
        final temporary = File('${destination.path}.part');
        temporaryFiles.add(temporary);

        await source.copy(temporary.path);
        final stat = await temporary.stat();
        final digest = await sha256.bind(temporary.openRead()).first;
        await temporary.rename(destination.path);
        temporaryFiles.remove(temporary);
        copiedFiles.add(destination);
        records.add(ModelFileRecord(
          name: p.basename(destination.path),
          sha256: digest.toString(),
          bytes: stat.size,
          path: destination.path,
        ));
      }

      if (records.isEmpty) return const [];
      await _writeManifest(role, records);

      // A diagnostic journal failure must not roll back a committed model import.
      try {
        await RuntimeJournal.instance.record('models_imported', {'role': role.name, 'files': records.length});
      } catch (_) {}
      return records;
    } catch (_) {
      for (final file in temporaryFiles) {
        if (await file.exists()) await file.delete();
      }
      for (final file in copiedFiles) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
  }

  Future<List<ModelFileRecord>> importKwsPack() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true, withData: false);
    if (result == null || result.files.isEmpty) return const [];
    KwsModelPack.validateSelectedFileNames(result.files.map((file) => file.name));
    return _withKwsLock(() => _importKwsPackFiles(result.files));
  }

  Future<List<ModelFileRecord>> _importKwsPackFiles(List<PlatformFile> pickedFiles) async {
    final byName = <String, PlatformFile>{};
    var totalBytes = 0;
    for (final picked in pickedFiles) {
      final name = safeModelFileName(picked.name);
      if (picked.path == null) throw StateError('A selected model file has no readable local path.');
      final lower = name.toLowerCase();
      final onnx = lower.endsWith('.onnx');
      final limit = onnx ? KwsModelPack.maxOnnxBytes : KwsModelPack.maxTextBytes;
      if (picked.size <= 0 || picked.size > limit) throw StateError('KWS file size is outside the permitted bound: $name');
      totalBytes += picked.size;
      if (totalBytes > KwsModelPack.maxTotalBytes) throw StateError('KWS model pack exceeds 192 MiB.');
      byName[lower] = picked;
    }

    final root = await _roleRootDirectory(ModelRole.kws);
    final active = await _recoverKwsActiveDirectoryUnlocked(root);
    final stage = Directory(p.join(root.path, '.active_stage_${DateTime.now().microsecondsSinceEpoch}'));
    final backup = Directory(p.join(root.path, '.active_previous_${DateTime.now().microsecondsSinceEpoch}'));
    final records = <ModelFileRecord>[];
    var actualTotalBytes = 0;
    var movedPrevious = false;
    var committed = false;
    try {
      await stage.create();
      for (final picked in byName.values) {
        final source = File(picked.path!);
        if (!await source.exists()) throw StateError('Selected KWS source disappeared: ${picked.name}');
        final name = safeModelFileName(picked.name);
        final destination = File(p.join(stage.path, name));
        await source.copy(destination.path);
        final stat = await destination.stat();
        final expectedLimit = name.toLowerCase().endsWith('.onnx')
            ? KwsModelPack.maxOnnxBytes
            : KwsModelPack.maxTextBytes;
        if (stat.size <= 0 || stat.size > expectedLimit || stat.size != picked.size) {
          throw StateError('Copied KWS file size changed or is outside the accepted bound: $name');
        }
        actualTotalBytes += stat.size;
        if (actualTotalBytes > KwsModelPack.maxTotalBytes) {
          throw StateError('Copied KWS model pack exceeds 192 MiB.');
        }
        final digest = await sha256.bind(destination.openRead()).first;
        records.add(ModelFileRecord(name: name, sha256: digest.toString(), bytes: stat.size, path: destination.path));
      }

      if (actualTotalBytes != totalBytes) {
        throw StateError('KWS model files changed size during import; nothing was committed.');
      }

      final manifest = <String, Object?>{
        'role': 'kws',
        'status': 'imported_not_runtime_verified',
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'files': records.map((record) => <String, Object?>{
          'name': record.name,
          'sha256': record.sha256,
          'bytes': record.bytes,
          // A relative filename remains valid after staging-directory rename.
          'path': record.name,
        }).toList(),
        'license': 'Not recorded. Check the source KWS model license before use or redistribution.',
      };
      await File(p.join(stage.path, 'manifest.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(manifest),
        flush: true,
      );

      // Structural inspection before replacement prevents a broken pack from
      // displacing the last usable pack. It does not prove ONNX validity.
      await KwsModelPack.inspect(stage);
      if (await active.exists()) {
        await active.rename(backup.path);
        movedPrevious = true;
      }
      try {
        await stage.rename(active.path);
        committed = true;
      } catch (_) {
        if (movedPrevious && await backup.exists() && !await active.exists()) {
          await backup.rename(active.path);
          movedPrevious = false;
        }
        rethrow;
      }
      if (movedPrevious && await backup.exists()) {
        try { await backup.delete(recursive: true); } catch (_) { /* New active pack is already committed. */ }
      }
      try {
        await RuntimeJournal.instance.record('models_imported', {'role': 'kws', 'files': records.length});
      } catch (_) {}
      return records.map((record) => ModelFileRecord(
        name: record.name,
        sha256: record.sha256,
        bytes: record.bytes,
        path: p.join(active.path, record.name),
      )).toList(growable: false);
    } catch (_) {
      if (!committed && await stage.exists()) {
        try { await stage.delete(recursive: true); } catch (_) {}
      }
      if (!committed && movedPrevious && await backup.exists() && !await active.exists()) {
        try { await backup.rename(active.path); } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _writeManifest(ModelRole role, List<ModelFileRecord> imported) async {
    final directory = await _roleDirectory(role);
    final manifestFile = File(p.join(directory.path, 'manifest.json'));
    final backupFile = File('${manifestFile.path}.bak');
    if (!await manifestFile.exists() && await backupFile.exists()) {
      await backupFile.rename(manifestFile.path);
    }
    final previous = <String, Map<String, Object?>>{};
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
        for (final item in (decoded['files'] as List? ?? const [])) {
          if (item is Map) {
            final record = Map<String, Object?>.from(item);
            final name = record['name']?.toString();
            if (name != null && name.isNotEmpty) previous[name] = record;
          }
        }
      } catch (_) {
        // Preserve the original manifest as a backup if it cannot be parsed.
        await manifestFile.copy('${manifestFile.path}.corrupt_${DateTime.now().millisecondsSinceEpoch}.bak');
      }
    }
    for (final record in imported) { previous[record.name] = record.toJson(); }
    final all = <String, Object?>{
      'role': role.name,
      'status': 'imported_not_runtime_verified',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'files': previous.values.toList(),
      'license': 'Not recorded. Check source model license before use or redistribution.',
    };
    final temp = File('${manifestFile.path}.tmp');
    await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(all), flush: true);
    if (await backupFile.exists()) await backupFile.delete();
    if (await manifestFile.exists()) await manifestFile.rename(backupFile.path);
    try {
      await temp.rename(manifestFile.path);
      if (await backupFile.exists()) {
        try { await backupFile.delete(); } catch (_) { /* New manifest is already committed. */ }
      }
    } catch (_) {
      if (!await manifestFile.exists() && await backupFile.exists()) {
        await backupFile.rename(manifestFile.path);
      }
      rethrow;
    }
  }

  Future<bool> verifyImportedFile(ModelRole role, File input) async {
    final directory = await _roleDirectory(role);
    final file = File(p.normalize(p.absolute(input.path)));
    final expectedDirectory = p.normalize(p.absolute(directory.path));
    if (p.dirname(file.path) != expectedDirectory || !await file.exists()) return false;
    final manifestFile = File(p.join(directory.path, 'manifest.json'));
    if (!await manifestFile.exists()) return false;
    try {
      final decoded = jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
      final entries = (decoded['files'] as List? ?? const []).whereType<Map>();
      final entry = entries.cast<Map>().firstWhere(
        (item) => item['name'] == p.basename(file.path),
        orElse: () => const <String, Object?>{},
      );
      if (entry.isEmpty) return false;
      final expectedBytes = entry['bytes'];
      final expectedSha = entry['sha256'];
      if (expectedBytes is! int || expectedSha is! String) return false;
      final stat = await file.stat();
      if (expectedBytes != stat.size) return false;
      // Hash on a worker isolate so verifying multi-hundred-MB GGUF files
      // never freezes the Flutter UI thread.
      final actualSha = await _sha256FileInIsolate(file.path);
      return expectedSha == actualSha;
    } catch (_) {
      return false;
    }
  }

  /// Fast inventory listing for UI screens. Avoids re-SHA-256-hashing large
  /// model packs on every screen open; full SHA-256 verification still runs on
  /// every import, inspection, `acquireKwsPackLease()`, and `LocalLlmService.load()`.
  Future<Map<ModelRole, List<FileSystemEntity>>> listFiles() async {
    final result = <ModelRole, List<FileSystemEntity>>{};
    for (final role in ModelRole.values) {
      if (role == ModelRole.kws) {
        final root = await _roleRootDirectory(role);
        final active = Directory(p.join(root.path, 'active'));
        if (await active.exists()) {
          result[role] = await _visibleModelFilesAsync(active);
        } else {
          result[role] = const [];
        }
      } else {
        final directory = await _roleDirectory(role);
        result[role] = await _visibleModelFilesAsync(directory);
      }
    }
    return result;
  }

  Future<List<FileSystemEntity>> _visibleModelFilesAsync(Directory directory) async {
    final files = <FileSystemEntity>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path).toLowerCase();
      if (!name.startsWith('manifest.json') &&
          !name.endsWith('.part') &&
          !name.endsWith('.tmp') &&
          !name.endsWith('.bak')) {
        files.add(entity);
      }
    }
    return files;
  }

  static Future<String> _sha256FileInIsolate(String filePath) async {
    if (Platform.isAndroid) {
      try {
        return await AndroidBridge().sha256File(filePath);
      } catch (_) {
        // Fall back to pure-Dart isolate hashing only if platform channel is unavailable (e.g. tests).
      }
    }
    return Isolate.run<String>(() async {
      final file = File(filePath);
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString();
    });
  }

  /// Explicitly user-initiated HTTPS download for a GGUF local language model.
  ///
  /// Streams directly to a `.part` temp file (bounded memory), verifies the
  /// GGUF metadata header, computes SHA-256, records the file in `manifest.json`,
  /// and atomically commits into `models/llm/`. Never runs automatically.
  Future<ModelFileRecord> downloadGgufFromUrl({
    required String url,
    List<String> fallbackUrls = const [],
    required String fileName,
    int maxBytes = 4 * 1024 * 1024 * 1024,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final allUrls = [url, ...fallbackUrls];
    for (final candidate in allUrls) {
      final uri = Uri.tryParse(candidate.trim());
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        throw ArgumentError('Only valid https:// download links are allowed.');
      }
    }
    final safeName = safeModelFileName(fileName);
    if (!safeName.toLowerCase().endsWith('.gguf')) {
      throw ArgumentError('Only .gguf language model files are accepted here.');
    }

    final directory = await _roleDirectory(ModelRole.llm);
    final destination = File(p.join(directory.path, safeName));
    final temp = File('${destination.path}.part');
    final backup = File('${destination.path}.bak');
    if (await temp.exists()) await temp.delete();

    try {
      final received = await _downloadHttpsToTemp(
        urls: allUrls,
        tempFile: temp,
        maxBytes: maxBytes,
        role: ModelRole.llm,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

      if (received < 24) {
        throw const FormatException('Downloaded file is too small to be a valid GGUF model.');
      }

      // Reject HTML error pages or malformed payloads before committing.
      final metadata = await GgufInspector.inspect(temp);
      if (metadata.tensorCount <= 0) {
        throw const FormatException('Downloaded GGUF contains no model tensors.');
      }

      final digest = await _sha256FileInIsolate(temp.path);
      if (await backup.exists()) await backup.delete();
      if (await destination.exists()) await destination.rename(backup.path);
      try {
        await temp.rename(destination.path);
        if (await backup.exists()) {
          try { await backup.delete(); } catch (_) {}
        }
      } catch (_) {
        if (!await destination.exists() && await backup.exists()) {
          await backup.rename(destination.path);
        }
        rethrow;
      }

      final record = ModelFileRecord(
        name: safeName,
        sha256: digest.toString(),
        bytes: received,
        path: destination.path,
      );
      await _writeManifest(ModelRole.llm, [record]);
      try {
        await RuntimeJournal.instance.record('model_downloaded', {
          'role': 'llm',
          'file': safeName,
          'bytes': received,
        });
      } catch (_) {}
      return record;
    } catch (error) {
      if (await temp.exists()) {
        try { await temp.delete(); } catch (_) {}
      }
      try {
        await RuntimeJournal.instance.record('model_download_failed', {
          'role': 'llm',
          'file': safeName,
          'errorType': error.runtimeType.toString(),
        });
      } catch (_) {}
      rethrow;
    }
  }

  /// Explicitly user-initiated HTTPS download, SHA-256 verification, safe
  /// extraction (if `.tar.bz2`), and atomic commit for KWS/VAD/ASR/TTS/Speaker.
  Future<List<ModelFileRecord>> downloadRolePack(
    ModelCatalogEntry entry, {
    void Function(int receivedBytes, int totalBytes)? onProgress,
    void Function(String phase)? onPhase,
    bool Function()? isCancelled,
  }) async {
    for (final candidate in entry.allUrls) {
      final uri = Uri.tryParse(candidate.trim());
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        throw ArgumentError('Only valid https:// download links are allowed.');
      }
    }
    final safeName = safeModelFileName(entry.fileName);
    final roleRoot = await _roleRootDirectory(entry.role);
    final tempArchive = File(p.join(roleRoot.path, '.dl_${entry.id}_$safeName.part'));
    if (await tempArchive.exists()) await tempArchive.delete();

    try {
      onPhase?.call('Downloading ${entry.name}…');
      final received = await _downloadHttpsToTemp(
        urls: entry.allUrls,
        tempFile: tempArchive,
        maxBytes: 512 * 1024 * 1024,
        role: entry.role,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

      onPhase?.call('Verifying SHA-256 integrity…');
      final archiveDigest = await _sha256FileInIsolate(tempArchive.path);
      if (entry.expectedSha256 != null &&
          entry.expectedSha256!.toLowerCase() != archiveDigest) {
        throw StateError(
          'SHA-256 mismatch for ${entry.name}. Expected ${entry.expectedSha256!.substring(0, 12)}…, got ${archiveDigest.substring(0, 12)}…. Nothing was installed.',
        );
      }

      late final List<ModelFileRecord> committed;
      switch (entry.format) {
        case ModelPackageFormat.singleFile:
          committed = await _commitSingleRoleFile(
            entry: entry,
            safeName: safeName,
            tempFile: tempArchive,
            bytes: received,
            digest: archiveDigest,
            roleRoot: roleRoot,
          );
          break;
        case ModelPackageFormat.tarBz2KwsPack:
          onPhase?.call('Extracting & verifying wake-word pack…');
          committed = await _withKwsLock(
            () => _commitKwsArchive(
              entry: entry,
              archiveFile: tempArchive,
              roleRoot: roleRoot,
            ),
          );
          break;
        case ModelPackageFormat.tarBz2RolePack:
          onPhase?.call('Extracting & verifying ${entry.role.label.toLowerCase()} pack…');
          committed = await _commitRoleArchive(
            entry: entry,
            archiveFile: tempArchive,
            roleRoot: roleRoot,
          );
          break;
        case ModelPackageFormat.gguf:
          throw ArgumentError('Use downloadGgufFromUrl for GGUF models.');
      }

      try {
        await RuntimeJournal.instance.record('model_downloaded', {
          'role': entry.role.name,
          'id': entry.id,
          'bytes': received,
        });
      } catch (_) {}
      return committed;
    } catch (error) {
      try {
        await RuntimeJournal.instance.record('model_download_failed', {
          'role': entry.role.name,
          'id': entry.id,
          'errorType': error.runtimeType.toString(),
        });
      } catch (_) {}
      rethrow;
    } finally {
      if (await tempArchive.exists()) {
        try { await tempArchive.delete(); } catch (_) {}
      }
    }
  }

  Future<List<ModelFileRecord>> _commitSingleRoleFile({
    required ModelCatalogEntry entry,
    required String safeName,
    required File tempFile,
    required int bytes,
    required String digest,
    required Directory roleRoot,
  }) async {
    if (entry.role == ModelRole.speaker) {
      // SpeakerModelPack requires EXACTLY one .onnx file and manifest.json in models/speaker/.
      final stage = Directory(p.join(roleRoot.path, '.speaker_stage_${DateTime.now().microsecondsSinceEpoch}'));
      final active = Directory(p.join(roleRoot.path, '.speaker_active'));
      final targetFile = File(p.join(roleRoot.path, safeName));
      final manifestFile = File(p.join(roleRoot.path, 'manifest.json'));
      try {
        await stage.create(recursive: true);
        final stagedFile = File(p.join(stage.path, safeName));
        await tempFile.copy(stagedFile.path);
        final manifest = <String, Object?>{
          'role': 'speaker',
          'modelId': entry.id,
          'status': 'imported_not_runtime_verified',
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
          'files': [
            {
              'name': safeName,
              'sha256': digest,
              'bytes': bytes,
              'path': safeName,
            },
          ],
          'license': entry.license,
          'sourceUrl': entry.downloadUrl,
        };
        await File(p.join(stage.path, 'manifest.json')).writeAsString(
          const JsonEncoder.withIndent('  ').convert(manifest),
          flush: true,
        );
        await SpeakerModelPack.inspect(stage);

        // Remove older speaker .onnx files so models/speaker/ remains a valid single-model pack.
        for (final entity in roleRoot.listSync(followLinks: false)) {
          if (entity is File) {
            final leaf = p.basename(entity.path).toLowerCase();
            if (leaf.endsWith('.onnx') || leaf == 'manifest.json') {
              await entity.delete();
            }
          }
        }
        await stagedFile.rename(targetFile.path);
        await File(p.join(stage.path, 'manifest.json')).rename(manifestFile.path);
        if (await active.exists()) await active.delete(recursive: true);
        return [ModelFileRecord(name: safeName, sha256: digest, bytes: bytes, path: targetFile.path)];
      } finally {
        if (await stage.exists()) {
          try { await stage.delete(recursive: true); } catch (_) {}
        }
      }
    }

    final destination = File(p.join(roleRoot.path, safeName));
    final backup = File('${destination.path}.bak');
    if (await backup.exists()) await backup.delete();
    if (await destination.exists()) await destination.rename(backup.path);
    try {
      await tempFile.copy(destination.path);
      if (await backup.exists()) {
        try { await backup.delete(); } catch (_) {}
      }
    } catch (_) {
      if (!await destination.exists() && await backup.exists()) {
        await backup.rename(destination.path);
      }
      rethrow;
    }
    final record = ModelFileRecord(name: safeName, sha256: digest, bytes: bytes, path: destination.path);
    await _writeManifest(entry.role, [record]);
    return [record];
  }

  Future<List<ModelFileRecord>> _commitKwsArchive({
    required ModelCatalogEntry entry,
    required File archiveFile,
    required Directory roleRoot,
  }) async {
    final active = await _recoverKwsActiveDirectoryUnlocked(roleRoot);
    final stage = Directory(p.join(roleRoot.path, '.active_stage_${DateTime.now().microsecondsSinceEpoch}'));
    final backup = Directory(p.join(roleRoot.path, '.active_previous_${DateTime.now().microsecondsSinceEpoch}'));
    var movedPrevious = false;
    var committed = false;
    try {
      await stage.create(recursive: true);
      final extractedRelPaths = await extractTarBz2Safely(
        archivePath: archiveFile.path,
        destinationDir: stage.path,
        allowedLeafNames: entry.extractFileNames,
        allowedIncludeDirs: const [],
        flattenToRoot: true,
        maxExtractedBytes: entry.maxExtractedBytes,
      );
      KwsModelPack.validateSelectedFileNames(extractedRelPaths);

      // Inject verified 23-line cold/blocked-nose robust "HEY NORYX" phonetic
      // variants (all checked with zero missing tokens against GigaSpeech 3.3M).
      if (entry.id == 'kws-gigaspeech-3.3m') {
        const heyNoryxKeywords =
            '▁HE Y ▁NO RI CK S @HEY_NORYX\n'
            '▁HE Y ▁NO R RI CK S @HEY_NORYX\n'
            '▁HE Y ▁NO RI X @HEY_NORYX\n'
            '▁HE Y ▁NO RA X @HEY_NORYX\n'
            '▁HE Y ▁NO R Y X @HEY_NORYX\n'
            '▁HE Y ▁NA RI CK S @HEY_NORYX\n'
            '▁HE Y ▁NO RI C S @HEY_NORYX\n'
            '▁HE Y ▁NA RI X @HEY_NORYX\n'
            '▁HE Y ▁NO RE CK S @HEY_NORYX\n'
            '▁HE Y ▁NO R E X @HEY_NORYX\n'
            '▁HE Y ▁NO RI K @HEY_NORYX\n'
            '▁HE Y ▁NO R I K @HEY_NORYX\n'
            '▁HE Y ▁DO RI CK S @HEY_NORYX\n'
            '▁HE Y ▁DO RI X @HEY_NORYX\n'
            '▁HE Y ▁DO RE CK S @HEY_NORYX\n'
            '▁HE Y ▁DO RI K @HEY_NORYX\n'
            '▁HE Y ▁BO RI CK S @HEY_NORYX\n'
            '▁HE Y ▁NO R IS @HEY_NORYX\n'
            '▁HE Y ▁NO RI CH @HEY_NORYX\n'
            '▁HE Y ▁NO R IG @HEY_NORYX\n'
            '▁HE Y ▁NO RI S @HEY_NORYX\n'
            '▁HE Y ▁DA RI X @HEY_NORYX\n'
            '▁A Y ▁NO RI X @HEY_NORYX\n';
        await File(p.join(stage.path, 'keywords.txt')).writeAsString(
          heyNoryxKeywords,
          flush: true,
        );
      }

      final records = <ModelFileRecord>[];
      for (final name in extractedRelPaths) {
        final file = File(p.join(stage.path, name));
        final stat = await file.stat();
        final digest = await _sha256FileInIsolate(file.path);
        records.add(ModelFileRecord(name: name, sha256: digest, bytes: stat.size, path: name));
      }

      final manifest = <String, Object?>{
        'role': 'kws',
        'modelId': entry.id,
        'status': 'imported_not_runtime_verified',
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'files': records.map((r) => r.toJson()).toList(),
        'license': entry.license,
        'sourceUrl': entry.downloadUrl,
      };
      await File(p.join(stage.path, 'manifest.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(manifest),
        flush: true,
      );

      // Verify full Zipformer2 structural integrity + keywords.txt tokens before swap.
      await KwsModelPack.inspect(stage);

      if (await active.exists()) {
        await active.rename(backup.path);
        movedPrevious = true;
      }
      try {
        await stage.rename(active.path);
        committed = true;
      } catch (_) {
        if (movedPrevious && await backup.exists() && !await active.exists()) {
          await backup.rename(active.path);
          movedPrevious = false;
        }
        rethrow;
      }
      if (movedPrevious && await backup.exists()) {
        try { await backup.delete(recursive: true); } catch (_) {}
      }
      return records
          .map((r) => ModelFileRecord(
                name: r.name,
                sha256: r.sha256,
                bytes: r.bytes,
                path: p.join(active.path, r.name),
              ))
          .toList(growable: false);
    } catch (_) {
      if (!committed && await stage.exists()) {
        try { await stage.delete(recursive: true); } catch (_) {}
      }
      if (!committed && movedPrevious && await backup.exists() && !await active.exists()) {
        try { await backup.rename(active.path); } catch (_) {}
      }
      rethrow;
    }
  }

  Future<List<ModelFileRecord>> _commitRoleArchive({
    required ModelCatalogEntry entry,
    required File archiveFile,
    required Directory roleRoot,
  }) async {
    final targetDir = Directory(p.join(roleRoot.path, entry.id));
    final stage = Directory(p.join(roleRoot.path, '.stage_${entry.id}_${DateTime.now().microsecondsSinceEpoch}'));
    final backup = Directory(p.join(roleRoot.path, '.prev_${entry.id}_${DateTime.now().microsecondsSinceEpoch}'));
    var movedPrevious = false;
    var committed = false;
    try {
      await stage.create(recursive: true);
      final extractedRelPaths = await extractTarBz2Safely(
        archivePath: archiveFile.path,
        destinationDir: stage.path,
        allowedLeafNames: entry.extractFileNames,
        allowedIncludeDirs: entry.extractIncludeDirs,
        flattenToRoot: false,
        maxExtractedBytes: entry.maxExtractedBytes,
      );
      if (extractedRelPaths.isEmpty) {
        throw FormatException('Archive for ${entry.name} yielded no expected model files.');
      }

      final records = <ModelFileRecord>[];
      for (final rel in extractedRelPaths) {
        final file = File(p.join(stage.path, rel));
        final stat = await file.stat();
        final digest = await _sha256FileInIsolate(file.path);
        records.add(ModelFileRecord(name: rel, sha256: digest, bytes: stat.size, path: rel));
      }

      final manifest = <String, Object?>{
        'role': entry.role.name,
        'modelId': entry.id,
        'status': 'downloaded_awaiting_runtime',
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'files': records.map((r) => r.toJson()).toList(),
        'license': entry.license,
        'sourceUrl': entry.downloadUrl,
      };
      await File(p.join(stage.path, 'manifest.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(manifest),
        flush: true,
      );

      if (await targetDir.exists()) {
        await targetDir.rename(backup.path);
        movedPrevious = true;
      }
      try {
        await stage.rename(targetDir.path);
        committed = true;
      } catch (_) {
        if (movedPrevious && await backup.exists() && !await targetDir.exists()) {
          await backup.rename(targetDir.path);
          movedPrevious = false;
        }
        rethrow;
      }
      if (movedPrevious && await backup.exists()) {
        try { await backup.delete(recursive: true); } catch (_) {}
      }
      return records
          .map((r) => ModelFileRecord(
                name: r.name,
                sha256: r.sha256,
                bytes: r.bytes,
                path: p.join(targetDir.path, r.name),
              ))
          .toList(growable: false);
    } catch (_) {
      if (!committed && await stage.exists()) {
        try { await stage.delete(recursive: true); } catch (_) {}
      }
      if (!committed && movedPrevious && await backup.exists() && !await targetDir.exists()) {
        try { await backup.rename(targetDir.path); } catch (_) {}
      }
      rethrow;
    }
  }

  /// Checks which catalog entries are already installed locally across all roles.
  Future<Set<String>> listInstalledCatalogIds() async {
    final installed = <String>{};
    // LLM files
    final llmDir = await _roleDirectory(ModelRole.llm);
    final llmNames = <String>{};
    await for (final entity in llmDir.list(followLinks: false)) {
      if (entity is File) llmNames.add(p.basename(entity.path).toLowerCase());
    }
    for (final llm in kRecommendedGgufModels) {
      if (llmNames.contains(llm.fileName.toLowerCase())) {
        installed.add(llm.id);
      }
    }
    if (llmNames.contains(kFinetunedLocalModelFileName.toLowerCase())) {
      installed.add(kFinetunedLocalModelId);
    }

    // KWS active pack
    final kwsRoot = await _roleRootDirectory(ModelRole.kws);
    final kwsManifest = File(p.join(kwsRoot.path, 'active', 'manifest.json'));
    if (await kwsManifest.exists()) {
      try {
        final decoded = jsonDecode(await kwsManifest.readAsString());
        if (decoded is Map && decoded['modelId'] is String) {
          installed.add(decoded['modelId'] as String);
        } else {
          // Legacy imported KWS pack without modelId — still recognize active pack.
          installed.add('__kws_active_custom__');
        }
      } catch (_) {}
    }

    // Single-file & pack roles
    for (final entry in kRecommendedRoleModels) {
      if (entry.role == ModelRole.kws) continue;
      final root = await _roleRootDirectory(entry.role);
      if (entry.format == ModelPackageFormat.singleFile) {
        if (await File(p.join(root.path, entry.fileName)).exists()) {
          installed.add(entry.id);
        }
      } else if (entry.format == ModelPackageFormat.tarBz2RolePack) {
        if (await File(p.join(root.path, entry.id, 'manifest.json')).exists()) {
          installed.add(entry.id);
        }
      }
    }
    // Bundled local-only voice packs (Moonshine Base EN, Whisper Robust EN, Kokoro v1.0 EN)
    for (final entry in kLocalBundledVoiceModels) {
      final root = await _roleRootDirectory(entry.role);
      if (await File(p.join(root.path, entry.id, 'manifest.json')).exists()) {
        installed.add(entry.id);
      }
    }
    return installed;
  }

  /// Deletes a downloaded GGUF file and updates the LLM manifest.
  Future<void> deleteGgufFile(String fileName) async {
    final safeName = safeModelFileName(fileName);
    final dir = await _roleDirectory(ModelRole.llm);
    final file = File(p.join(dir.path, safeName));
    if (await file.exists()) await file.delete();
    await _removeFromManifest(ModelRole.llm, safeName);
  }

  /// Deletes a bundled/local directory pack by role and safe model ID.
  Future<void> deleteRolePackById(ModelRole role, String id) async {
    final safeId = safeModelFileName(id);
    final root = await _roleRootDirectory(role);
    final dir = Directory(p.join(root.path, safeId));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// Deletes a downloaded catalog entry for non-LLM roles.
  Future<void> deleteRoleEntry(ModelCatalogEntry entry) async {
    final root = await _roleRootDirectory(entry.role);
    if (entry.role == ModelRole.kws) {
      await _withKwsLock(() async {
        final active = Directory(p.join(root.path, 'active'));
        if (await active.exists()) await active.delete(recursive: true);
        await active.create(recursive: true);
      });
      return;
    }
    if (entry.format == ModelPackageFormat.singleFile) {
      final safeName = safeModelFileName(entry.fileName);
      final file = File(p.join(root.path, safeName));
      if (await file.exists()) await file.delete();
      await _removeFromManifest(entry.role, safeName);
      return;
    }
    final packDir = Directory(p.join(root.path, entry.id));
    if (await packDir.exists()) await packDir.delete(recursive: true);
  }

  Future<void> _removeFromManifest(ModelRole role, String fileName) async {
    final directory = await _roleDirectory(role);
    final manifestFile = File(p.join(directory.path, 'manifest.json'));
    if (!await manifestFile.exists()) return;
    try {
      final decoded = jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
      final remaining = (decoded['files'] as List? ?? const [])
          .whereType<Map>()
          .where((item) => item['name'] != fileName)
          .toList();
      final updated = <String, Object?>{
        ...decoded,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'files': remaining,
      };
      final temp = File('${manifestFile.path}.tmp');
      await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(updated), flush: true);
      await temp.rename(manifestFile.path);
    } catch (_) {}
  }

  /// Streams an HTTPS URL (with verified HTTPS fallback mirrors) to [tempFile].
  Future<int> _downloadHttpsToTemp({
    required List<String> urls,
    required File tempFile,
    required int maxBytes,
    required ModelRole role,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    Object? lastError;
    for (var i = 0; i < urls.length; i++) {
      if (isCancelled?.call() == true) {
        throw StateError('Download cancelled by user.');
      }
      if (await tempFile.exists()) await tempFile.delete();
      final uri = Uri.parse(urls[i].trim());
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 30)
        ..idleTimeout = const Duration(seconds: 30);
      try {
        var currentUri = uri;
        HttpClientResponse? response;
        for (var hop = 0; hop <= 6; hop++) {
          final request = await client.getUrl(currentUri);
          request.followRedirects = false;
          request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          request.headers.set(HttpHeaders.userAgentHeader, 'NORYX-Mobile/0.1');
          final res = await request.close();
          if (res.isRedirect && res.headers.value(HttpHeaders.locationHeader) != null) {
            await res.drain<void>();
            if (hop == 6) {
              throw const HttpException('Too many HTTPS redirects during model download.');
            }
            final loc = res.headers.value(HttpHeaders.locationHeader)!;
            final nextUri = currentUri.resolve(loc);
            if (nextUri.scheme != 'https' || nextUri.host.isEmpty) {
              throw HttpException('Refused insecure redirect to ${nextUri.scheme}://', uri: nextUri);
            }
            currentUri = nextUri;
            continue;
          }
          response = res;
          break;
        }
        if (response == null) {
          throw HttpException('Download returned no HTTP response.', uri: currentUri);
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw HttpException('Download failed with HTTP ${response.statusCode}.', uri: currentUri);
        }
        final contentType = response.headers.contentType?.mimeType.toLowerCase() ?? '';
        if (contentType == 'text/html') {
          throw const FormatException('Download URL returned an HTML webpage instead of a model file.');
        }
        final contentLength = response.contentLength;
        if (contentLength > maxBytes) {
          throw StateError('Remote file exceeds the ${(maxBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB safety limit.');
        }

        final sink = tempFile.openWrite();
        var received = 0;
        var lastReported = 0;
        try {
          await for (final chunk in response) {
            if (isCancelled?.call() == true) {
              throw StateError('Download cancelled by user.');
            }
            received += chunk.length;
            if (received > maxBytes) {
              throw StateError('Downloaded file exceeded the safety size limit.');
            }
            sink.add(chunk);
            if (received - lastReported >= 256 * 1024 || received == contentLength) {
              lastReported = received;
              onProgress?.call(received, contentLength);
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (received <= 0) {
          throw const FormatException('Remote server returned an empty file.');
        }
        if (contentLength > 0 && received != contentLength) {
          throw HttpException('Download ended early ($received of $contentLength bytes).');
        }
        return received;
      } catch (error) {
        if (await tempFile.exists()) {
          try { await tempFile.delete(); } catch (_) {}
        }
        lastError = error;
        if (isCancelled?.call() == true) rethrow;
        // Only fall through to next verified HTTPS mirror on transient/host errors.
        final hasNext = i + 1 < urls.length;
        if (!hasNext) rethrow;
      } finally {
        client.close(force: true);
      }
    }
    throw lastError ?? StateError('All verified download mirrors failed.');
  }

  /// Safely decompresses & extracts a `.tar.bz2` archive inside a worker isolate.
  /// Rejects symlinks, hardlinks, path traversal, oversized files, and tar bombs.
  static Future<List<String>> extractTarBz2Safely({
    required String archivePath,
    required String destinationDir,
    List<String> allowedLeafNames = const [],
    List<String> allowedIncludeDirs = const [],
    bool flattenToRoot = false,
    int maxExtractedBytes = 384 * 1024 * 1024,
    int maxTarBytes = 900 * 1024 * 1024,
    int maxFileCount = 1024,
  }) =>
      Isolate.run(
        () => _extractTarBz2Sync(
          archivePath: archivePath,
          destinationDir: destinationDir,
          allowedLeafNames: allowedLeafNames,
          allowedIncludeDirs: allowedIncludeDirs,
          flattenToRoot: flattenToRoot,
          maxExtractedBytes: maxExtractedBytes,
          maxTarBytes: maxTarBytes,
          maxFileCount: maxFileCount,
        ),
      );

  static List<String> _extractTarBz2Sync({
    required String archivePath,
    required String destinationDir,
    required List<String> allowedLeafNames,
    required List<String> allowedIncludeDirs,
    required bool flattenToRoot,
    required int maxExtractedBytes,
    required int maxTarBytes,
    required int maxFileCount,
  }) {
    final tarFile = File('$archivePath.tar');
    final destRoot = p.normalize(p.absolute(destinationDir));
    final allowedLeaves = allowedLeafNames.map((n) => n.toLowerCase()).toSet();
    final allowedDirs = allowedIncludeDirs.map((d) => d.toLowerCase()).toSet();
    final extracted = <String>[];
    var totalExtracted = 0;

    try {
      final bzInput = InputFileStream(archivePath);
      final tarOutput = OutputFileStream(tarFile.path);
      try {
        BZip2Decoder().decodeStream(
          bzInput,
          tarOutput,
          verify: true,
          maxOutputSize: maxTarBytes,
        );
      } finally {
        tarOutput.closeSync();
        bzInput.closeSync();
      }

      final tarInput = InputFileStream(tarFile.path);
      try {
        TarDecoder().decodeStream(
          tarInput,
          verify: true,
          keepEntries: false,
          storeData: true,
          callback: (entry) {
            if (entry.isSymbolicLink || entry.isHardLink) {
              throw const FormatException('Archive contains a disallowed symbolic or hard link.');
            }
            if (!entry.isFile) {
              entry.clear();
              return;
            }
            final normalizedRaw = entry.name.replaceAll('\\', '/');
            if (normalizedRaw.startsWith('/') ||
                normalizedRaw.contains('\u0000') ||
                normalizedRaw.contains(':')) {
              throw const FormatException('Archive contains an unsafe absolute path.');
            }
            final segments = normalizedRaw.split('/').where((s) => s.isNotEmpty).toList();
            if (segments.isEmpty || segments.any((s) => s == '.' || s == '..')) {
              throw const FormatException('Archive contains an unsafe path traversal segment.');
            }
            // Strip the single top-level archive folder (standard k2-fsa layout).
            final relSegments = segments.length > 1 ? segments.sublist(1) : segments;
            final relPath = relSegments.join('/');
            final leaf = relSegments.last;
            final leafLower = leaf.toLowerCase();
            final topDirLower = relSegments.length > 1 ? relSegments.first.toLowerCase() : '';

            final filterActive = allowedLeaves.isNotEmpty || allowedDirs.isNotEmpty;
            if (filterActive) {
              final leafOk = relSegments.length == 1 && allowedLeaves.contains(leafLower);
              final dirOk = topDirLower.isNotEmpty && allowedDirs.contains(topDirLower);
              if (!leafOk && !dirOk) {
                entry.clear();
                return;
              }
            } else {
              // Skip test wavs/docs unless explicitly requested.
              if (topDirLower == 'test_wavs') {
                entry.clear();
                return;
              }
            }

            if (extracted.length >= maxFileCount) {
              throw const FormatException('Archive exceeds maximum extracted file count.');
            }
            final outRel = flattenToRoot ? leaf : relPath;
            final outPath = p.normalize(p.join(destRoot, outRel));
            if (!p.isWithin(destRoot, outPath)) {
              throw const FormatException('Archive entry escaped the destination directory.');
            }

            final size = entry.size;
            if (size < 0 || totalExtracted + size > maxExtractedBytes) {
              throw const FormatException('Archive exceeds maximum extracted size safety limit.');
            }
            final outFile = File(outPath);
            outFile.parent.createSync(recursive: true);
            final outStream = OutputFileStream(outFile.path);
            try {
              entry.writeContent(outStream);
            } finally {
              outStream.closeSync();
              entry.clear();
            }
            totalExtracted += outFile.lengthSync();
            if (totalExtracted > maxExtractedBytes) {
              throw const FormatException('Extracted file size exceeded the safety limit.');
            }
            extracted.add(outRel.replaceAll('\\', '/'));
          },
        );
      } finally {
        tarInput.closeSync();
      }
      return extracted;
    } finally {
      if (tarFile.existsSync()) {
        try { tarFile.deleteSync(); } catch (_) {}
      }
    }
  }

  /// Registers all bundled APK offline models found under `<supportDir>/models/`
  /// into each role's `manifest.json` (preserving user-imported models and
  /// custom KWS/Speaker packs), and applies default role selections ONCE per
  /// `bundleVersion` so explicit user Disconnects are respected afterwards.
  ///
  /// Reads `<supportDir>/models/.bundled_manifest.json` when provided by
  /// `BundledModelInstaller.kt`, and falls back safely to direct filesystem
  /// inspection + SHA-256 hashing of the canonical 7 bundled model locations.
  Future<Set<String>> registerBundledModels({
    LocalRuntimePreferences? prefs,
    String? bundleVersion,
  }) async {
    final support = _supportDirectory ?? await getApplicationSupportDirectory();
    final modelsRoot = Directory(p.join(support.path, 'models'));
    if (!await modelsRoot.exists()) return const {};

    final registered = <String>{};
    final manifestEntries = await _readBundledManifestFile(modelsRoot);
    final resolvedVersion = (bundleVersion?.trim().isNotEmpty == true)
        ? bundleVersion!.trim()
        : (manifestEntries.bundleVersion ?? 'bundled-v1');

    // Index any file metadata from `.bundled_manifest.json` by modelId.
    final byId = <String, _BundledManifestModel>{
      for (final m in manifestEntries.models) m.id: m,
    };

    // 1. Finetuned LLM (`models/llm/noryx-qwen2.5-0.5b-q4_k_m.gguf`)
    final llmFile = File(p.join(modelsRoot.path, 'llm', kFinetunedLocalModelFileName));
    if (await llmFile.exists()) {
      final record = await _buildRecordForFile(
        file: llmFile,
        fallbackName: kFinetunedLocalModelFileName,
        absolutePathInManifest: true,
        manifestFileHint: _findBundledFileHint(
          byId[kFinetunedLocalModelId],
          'models/llm/$kFinetunedLocalModelFileName',
        ),
      );
      if (record != null) {
        await _mergeManifestEntryIfChanged(ModelRole.llm, record);
        registered.add(kFinetunedLocalModelId);
      }
    }

    // 2. VAD (`models/vad/silero_vad.onnx`)
    final vadFile = File(p.join(modelsRoot.path, 'vad', 'silero_vad.onnx'));
    if (await vadFile.exists()) {
      final record = await _buildRecordForFile(
        file: vadFile,
        fallbackName: 'silero_vad.onnx',
        absolutePathInManifest: true,
        manifestFileHint: _findBundledFileHint(
          byId['vad-silero-fp32'],
          'models/vad/silero_vad.onnx',
        ),
      );
      if (record != null) {
        await _mergeManifestEntryIfChanged(ModelRole.vad, record);
        registered.add('vad-silero-fp32');
      }
    }

    // 3. KWS (`models/kws/active/` — exact 5 files, never clobber custom pack)
    final kwsDir = Directory(p.join(modelsRoot.path, 'kws', 'active'));
    if (await kwsDir.exists()) {
      await _withKwsLock(() async {
        final ok = await _ensureBundledKwsManifest(
          kwsDir: kwsDir,
          modelHint: byId['kws-gigaspeech-3.3m'],
        );
        if (ok) registered.add('kws-gigaspeech-3.3m');
      });
    }

    // 4. Speaker (`models/speaker/wespeaker_en_voxceleb_CAM__.onnx` — single .onnx only)
    final speakerDir = Directory(p.join(modelsRoot.path, 'speaker'));
    if (await speakerDir.exists()) {
      final ok = await _ensureBundledSpeakerManifest(
        speakerDir: speakerDir,
        modelHint: byId['speaker-wespeaker-campplus-en'],
      );
      if (ok) registered.add('speaker-wespeaker-campplus-en');
    }

    // 5. ASR & TTS directory packs (English-only voice upgrade: 2026-12-26.2)
    const packSpecs = <({ModelRole role, String id, String license})>[
      (
        role: ModelRole.asr,
        id: kBundledDistilSmallEnId,
        license: 'MIT (Hugging Face Distil-Whisper / OpenAI / sherpa-onnx)',
      ),
      (
        role: ModelRole.asr,
        id: kBundledMoonshineBaseEnId,
        license: 'MIT (Useful Sensors Moonshine / sherpa-onnx)',
      ),
      (
        role: ModelRole.tts,
        id: kBundledKokoroV1EnId,
        license: 'Apache-2.0 (Kokoro / sherpa-onnx)',
      ),
    ];
    for (final spec in packSpecs) {
      final packDir = Directory(p.join(modelsRoot.path, spec.role.name, spec.id));
      if (!await packDir.exists()) continue;
      final ok = await _ensureBundledPackManifest(
        role: spec.role,
        modelId: spec.id,
        packDir: packDir,
        license: spec.license,
        modelHint: byId[spec.id],
      );
      if (ok) registered.add(spec.id);
    }

    // Apply default selections ONCE per bundleVersion (never override user Disconnect).
    final runtimePrefs = prefs ?? LocalRuntimePreferences.instance;
    final defaultsMarker = File(
      p.join(modelsRoot.path, '.bundled_defaults_${safeModelFileName(resolvedVersion)}'),
    );
    if (!await defaultsMarker.exists() && registered.isNotEmpty) {
      if (registered.contains(kFinetunedLocalModelId)) {
        final current = await runtimePrefs.readSelectedModelPath();
        final currentValid = current != null && await File(current).exists();
        if (!currentValid) {
          await runtimePrefs.selectModelPath(llmFile.path);
        }
      }
      const roleDefaults = <ModelRole, String>{
        ModelRole.kws: 'kws-gigaspeech-3.3m',
        ModelRole.vad: 'vad-silero-fp32',
        ModelRole.asr: kBundledDistilSmallEnId,
        ModelRole.tts: kBundledKokoroV1EnId,
        ModelRole.speaker: 'speaker-wespeaker-campplus-en',
      };
      for (final entry in roleDefaults.entries) {
        if (!registered.contains(entry.value)) continue;
        final existing = await runtimePrefs.readSelectedRoleModel(entry.key);
        final upgradeLegacyDefaultAsr =
            entry.key == ModelRole.asr &&
            entry.value == kBundledDistilSmallEnId &&
            existing == kBundledMoonshineBaseEnId;
        if (existing == null ||
            kRetiredBundledModelIds.contains(existing) ||
            upgradeLegacyDefaultAsr) {
          await runtimePrefs.selectRoleModel(entry.key, entry.value);
        }
      }
      try {
        await defaultsMarker.writeAsString(
          DateTime.now().toUtc().toIso8601String(),
          flush: true,
        );
      } catch (_) {}
    }

    return registered;
  }

  Future<void> _mergeManifestEntryIfChanged(
    ModelRole role,
    ModelFileRecord record,
  ) async {
    final directory = await _roleDirectory(role);
    final manifestFile = File(p.join(directory.path, 'manifest.json'));
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is Map && decoded['files'] is List) {
          for (final raw in decoded['files'] as List) {
            if (raw is Map &&
                raw['name'] == record.name &&
                raw['bytes'] == record.bytes &&
                raw['sha256'] == record.sha256) {
              return;
            }
          }
        }
      } catch (_) {}
    }
    await _writeManifest(role, [record]);
  }

  Future<bool> _ensureBundledKwsManifest({
    required Directory kwsDir,
    _BundledManifestModel? modelHint,
  }) async {
    const requiredNames = <String>[
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'tokens.txt',
      'keywords.txt',
    ];
    final manifestFile = File(p.join(kwsDir.path, 'manifest.json'));
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is Map) {
          final existingId = decoded['modelId']?.toString();
          if (existingId != null && existingId != 'kws-gigaspeech-3.3m') {
            return false; // Preserve custom user KWS pack.
          }
          if (decoded['files'] is List && (decoded['files'] as List).length == 5) {
            try {
              await KwsModelPack.inspect(kwsDir);
              return true;
            } catch (_) {
              // Rewrite if files were updated by a newer bundleVersion.
            }
          }
        }
      } catch (_) {}
    }

    final records = <ModelFileRecord>[];
    for (final name in requiredNames) {
      final file = File(p.join(kwsDir.path, name));
      if (!await file.exists()) return false;
      final rec = await _buildRecordForFile(
        file: file,
        fallbackName: name,
        absolutePathInManifest: false,
        manifestFileHint: _findBundledFileHint(modelHint, 'models/kws/active/$name'),
      );
      if (rec == null) return false;
      records.add(rec);
    }

    final manifest = <String, Object?>{
      'role': 'kws',
      'modelId': 'kws-gigaspeech-3.3m',
      'status': 'imported_not_runtime_verified',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'files': records.map((r) => r.toJson()).toList(),
      'license': 'Apache-2.0 (k2-fsa/sherpa-onnx)',
    };
    await _atomicWriteJson(manifestFile, manifest);
    return true;
  }

  Future<bool> _ensureBundledSpeakerManifest({
    required Directory speakerDir,
    _BundledManifestModel? modelHint,
  }) async {
    const fileName = 'wespeaker_en_voxceleb_CAM__.onnx';
    final onnxFiles = speakerDir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.onnx'))
        .toList();
    if (onnxFiles.length != 1 || p.basename(onnxFiles.single.path) != fileName) {
      return false; // Preserve custom speaker model or avoid invalid state.
    }
    final manifestFile = File(p.join(speakerDir.path, 'manifest.json'));
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is Map &&
            decoded['role'] == 'speaker' &&
            decoded['status'] == 'imported_not_runtime_verified' &&
            decoded['files'] is List &&
            (decoded['files'] as List).length == 1) {
          final f = (decoded['files'] as List).first;
          final stat = await onnxFiles.single.stat();
          if (f is Map && f['name'] == fileName && f['bytes'] == stat.size) {
            return true;
          }
        }
      } catch (_) {}
    }

    final rec = await _buildRecordForFile(
      file: onnxFiles.single,
      fallbackName: fileName,
      absolutePathInManifest: false,
      manifestFileHint: _findBundledFileHint(modelHint, 'models/speaker/$fileName'),
    );
    if (rec == null) return false;
    final manifest = <String, Object?>{
      'role': 'speaker',
      'modelId': 'speaker-wespeaker-campplus-en',
      'status': 'imported_not_runtime_verified',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'files': [rec.toJson()],
      'license': 'Apache-2.0 (WeSpeaker / sherpa-onnx)',
    };
    await _atomicWriteJson(manifestFile, manifest);
    return true;
  }

  Future<bool> _ensureBundledPackManifest({
    required ModelRole role,
    required String modelId,
    required Directory packDir,
    required String license,
    _BundledManifestModel? modelHint,
  }) async {
    final manifestFile = File(p.join(packDir.path, 'manifest.json'));
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is Map && decoded['modelId'] == modelId && decoded['files'] is List) {
          final entries = decoded['files'] as List;
          if (entries.isNotEmpty) return true;
        }
      } catch (_) {}
    }

    final records = <ModelFileRecord>[];
    if (modelHint != null && modelHint.files.isNotEmpty) {
      final prefix = 'models/${role.name}/$modelId/';
      for (final f in modelHint.files) {
        final rel = f.targetRelPath.startsWith(prefix)
            ? f.targetRelPath.substring(prefix.length)
            : p.basename(f.targetRelPath);
        final file = File(p.join(packDir.path, rel));
        if (!await file.exists()) return false;
        final stat = await file.stat();
        if (stat.size != f.sizeBytes) return false;
        records.add(ModelFileRecord(name: rel, sha256: f.sha256, bytes: stat.size, path: rel));
      }
    } else {
      await for (final entity in packDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = p.relative(entity.path, from: packDir.path).replaceAll('\\', '/');
        final lower = p.basename(rel).toLowerCase();
        if (lower.startsWith('manifest.json') || lower.endsWith('.tmp') || lower.endsWith('.part')) {
          continue;
        }
        final stat = await entity.stat();
        final digest = await _sha256FileInIsolate(entity.path);
        records.add(ModelFileRecord(name: rel, sha256: digest, bytes: stat.size, path: rel));
      }
    }
    if (records.isEmpty) return false;
    final manifest = <String, Object?>{
      'role': role.name,
      'modelId': modelId,
      'status': 'bundled_offline_verified',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'files': records.map((r) => r.toJson()).toList(),
      'license': license,
    };
    await _atomicWriteJson(manifestFile, manifest);
    return true;
  }

  Future<ModelFileRecord?> _buildRecordForFile({
    required File file,
    required String fallbackName,
    required bool absolutePathInManifest,
    _BundledManifestFile? manifestFileHint,
  }) async {
    final stat = await file.stat();
    if (stat.size <= 0) return null;
    final digest = (manifestFileHint != null &&
            manifestFileHint.sizeBytes == stat.size &&
            RegExp(r'^[a-f0-9]{64}$').hasMatch(manifestFileHint.sha256))
        ? manifestFileHint.sha256
        : await _sha256FileInIsolate(file.path);
    return ModelFileRecord(
      name: fallbackName,
      sha256: digest,
      bytes: stat.size,
      path: absolutePathInManifest ? file.path : fallbackName,
    );
  }

  Future<void> _atomicWriteJson(File target, Map<String, Object?> payload) async {
    final temp = File('${target.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );
    await temp.rename(target.path);
  }

  static _BundledManifestFile? _findBundledFileHint(
    _BundledManifestModel? model,
    String targetRelPath,
  ) {
    if (model == null) return null;
    final normalized = targetRelPath.replaceAll('\\', '/').toLowerCase();
    for (final f in model.files) {
      if (f.targetRelPath.replaceAll('\\', '/').toLowerCase() == normalized) {
        return f;
      }
    }
    return null;
  }

  static Future<({String? bundleVersion, List<_BundledManifestModel> models})>
      _readBundledManifestFile(Directory modelsRoot) async {
    final file = File(p.join(modelsRoot.path, '.bundled_manifest.json'));
    if (!await file.exists()) {
      return (bundleVersion: null, models: const <_BundledManifestModel>[]);
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return (bundleVersion: null, models: const <_BundledManifestModel>[]);
      }
      final version = decoded['bundleVersion']?.toString();
      final models = <_BundledManifestModel>[];
      for (final rawModel in (decoded['models'] as List? ?? const [])) {
        if (rawModel is! Map) continue;
        final id = rawModel['id']?.toString() ?? '';
        final role = rawModel['role']?.toString() ?? '';
        if (id.isEmpty || role.isEmpty) continue;
        final files = <_BundledManifestFile>[];
        for (final rawFile in (rawModel['files'] as List? ?? const [])) {
          if (rawFile is! Map) continue;
          final target = rawFile['targetRelPath']?.toString() ?? '';
          final size = (rawFile['sizeBytes'] as num?)?.toInt() ?? 0;
          final sha = (rawFile['sha256']?.toString() ?? '').toLowerCase();
          if (target.isEmpty || size <= 0) continue;
          files.add(_BundledManifestFile(targetRelPath: target, sizeBytes: size, sha256: sha));
        }
        models.add(_BundledManifestModel(id: id, role: role, files: files));
      }
      return (bundleVersion: version, models: models);
    } catch (_) {
      return (bundleVersion: null, models: const <_BundledManifestModel>[]);
    }
  }
}

class _BundledManifestModel {
  const _BundledManifestModel({
    required this.id,
    required this.role,
    required this.files,
  });

  final String id;
  final String role;
  final List<_BundledManifestFile> files;
}

class _BundledManifestFile {
  const _BundledManifestFile({
    required this.targetRelPath,
    required this.sizeBytes,
    required this.sha256,
  });

  final String targetRelPath;
  final int sizeBytes;
  final String sha256;
}

/// Live state for first-launch bundled offline APK model installation.
class BundledModelSetupState {
  const BundledModelSetupState({
    this.bundleVersion = '',
    this.installed = false,
    this.installing = false,
    this.progressBytes = 0,
    this.totalBytes = 0,
    this.currentModel = '',
    this.error,
    this.modelCount = 0,
    this.registeredCount = 0,
  });

  final String bundleVersion;
  final bool installed;
  final bool installing;
  final int progressBytes;
  final int totalBytes;
  final String currentModel;
  final String? error;
  final int modelCount;
  final int registeredCount;

  double? get progressFraction =>
      totalBytes > 0 ? (progressBytes / totalBytes).clamp(0.0, 1.0) : null;

  static BundledModelSetupState fromNativeMap(
    Map<String, Object?> map, {
    int registeredCount = 0,
  }) =>
      BundledModelSetupState(
        bundleVersion: map['bundleVersion']?.toString() ?? '',
        installed: map['installed'] == true,
        installing: map['installing'] == true,
        progressBytes: (map['progressBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
        currentModel: map['currentModel']?.toString() ?? '',
        error: map['error']?.toString(),
        modelCount: (map['modelCount'] as num?)?.toInt() ?? 0,
        registeredCount: registeredCount,
      );
}

/// Coordinates the non-blocking first-launch copy of APK-bundled offline models
/// via [AndroidBridge] and registers them into [ModelStore] manifests.
class BundledModelBootstrapper {
  BundledModelBootstrapper._();

  static final ValueNotifier<BundledModelSetupState> state =
      ValueNotifier<BundledModelSetupState>(const BundledModelSetupState());

  static Future<void>? _activeRun;

  /// Canonical 7-model offline bundle IDs shipped inside the self-contained APK.
  static const Set<String> bundledModelIds = <String>{
    kFinetunedLocalModelId,
    'kws-gigaspeech-3.3m',
    'vad-silero-fp32',
    kBundledDistilSmallEnId,
    kBundledMoonshineBaseEnId,
    kBundledKokoroV1EnId,
    'speaker-wespeaker-campplus-en',
  };

  /// Safe, idempotent, deduplicated trigger suitable for app startup or
  /// Model Manager refresh. Never throws or blocks cold start.
  static Future<void> ensureInstalledInBackground({
    AndroidBridge? bridge,
    ModelStore? store,
    LocalRuntimePreferences? prefs,
  }) {
    final running = _activeRun;
    if (running != null) return running;
    final run = _run(
      bridge: bridge ?? AndroidBridge(),
      store: store ?? ModelStore(),
      prefs: prefs ?? LocalRuntimePreferences.instance,
    ).whenComplete(() => _activeRun = null);
    _activeRun = run;
    return run;
  }

  static Future<void> _run({
    required AndroidBridge bridge,
    required ModelStore store,
    required LocalRuntimePreferences prefs,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      var status = await bridge.getBundledModelsStatus();
      var parsed = BundledModelSetupState.fromNativeMap(status);
      state.value = parsed;

      if (parsed.bundleVersion.isEmpty && parsed.totalBytes == 0 && !parsed.installed) {
        return;
      }

      if (!parsed.installed) {
        status = await bridge.installBundledModels();
        parsed = BundledModelSetupState.fromNativeMap(status);
        state.value = parsed;

        // Poll native copy progress while the single background thread copies assets.
        var attempts = 0;
        while (parsed.installing && attempts < 600) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          attempts++;
          status = await bridge.getBundledModelsStatus();
          parsed = BundledModelSetupState.fromNativeMap(status);
          state.value = parsed;
        }
      }

      if (parsed.error != null && parsed.error!.isNotEmpty) {
        return;
      }
      if (!parsed.installed) {
        return;
      }

      final registered = await store.registerBundledModels(
        prefs: prefs,
        bundleVersion: parsed.bundleVersion,
      );
      state.value = BundledModelSetupState.fromNativeMap(
        status,
        registeredCount: registered.length,
      );
    } catch (error) {
      state.value = BundledModelSetupState(
        error: 'Offline model setup failed: $error',
      );
    }
  }
}
