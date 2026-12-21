import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/noryx_state.dart';
import '../models/kws_model_pack.dart';
import 'gguf_inspector.dart';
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
      final stat = await file.stat();
      if (entry['bytes'] != stat.size) return false;
      final digest = await sha256.bind(file.openRead()).first;
      return entry['sha256'] == digest.toString();
    } catch (_) {
      return false;
    }
  }

  Future<Map<ModelRole, List<FileSystemEntity>>> listFiles() async {
    final result = <ModelRole, List<FileSystemEntity>>{};
    for (final role in ModelRole.values) {
      if (role == ModelRole.kws) {
        final root = await _roleRootDirectory(role);
        result[role] = await _withKwsLock(() async {
          final directory = await _recoverKwsActiveDirectoryUnlocked(root);
          return _visibleModelFiles(directory);
        });
      } else {
        final directory = await _roleDirectory(role);
        result[role] = _visibleModelFiles(directory);
      }
    }
    return result;
  }

  List<FileSystemEntity> _visibleModelFiles(Directory directory) =>
      directory.listSync().where((entity) {
        if (entity is! File) return false;
        final name = p.basename(entity.path).toLowerCase();
        return !name.startsWith('manifest.json') &&
            !name.endsWith('.part') &&
            !name.endsWith('.tmp') &&
            !name.endsWith('.bak');
      }).toList();

  /// Explicitly user-initiated HTTPS download for a GGUF local language model.
  ///
  /// Streams directly to a `.part` temp file (bounded memory), verifies the
  /// GGUF metadata header, computes SHA-256, records the file in `manifest.json`,
  /// and atomically commits into `models/llm/`. Never runs automatically.
  Future<ModelFileRecord> downloadGgufFromUrl({
    required String url,
    required String fileName,
    int maxBytes = 4 * 1024 * 1024 * 1024,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw ArgumentError('Only valid https:// download links are allowed.');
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

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30);

    try {
      var currentUri = uri;
      HttpClientResponse? response;
      for (var hop = 0; hop <= 6; hop++) {
        final request = await client.getUrl(currentUri);
        request.followRedirects = false;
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
        throw const FormatException('Download URL returned an HTML webpage instead of a GGUF file.');
      }
      final contentLength = response.contentLength;
      if (contentLength > maxBytes) {
        throw StateError('Remote file exceeds the ${(maxBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB safety limit.');
      }

      final sink = temp.openWrite();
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
          if (received - lastReported >= 512 * 1024 || received == contentLength) {
            lastReported = received;
            onProgress?.call(received, contentLength);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (received < 24) {
        throw const FormatException('Downloaded file is too small to be a valid GGUF model.');
      }

      // Reject HTML error pages or malformed payloads before committing.
      final metadata = await GgufInspector.inspect(temp);
      if (metadata.tensorCount <= 0) {
        throw const FormatException('Downloaded GGUF contains no model tensors.');
      }

      final digest = await sha256.bind(temp.openRead()).first;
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
          'bytes': received,
        });
      } catch (_) {}
      return record;
    } catch (_) {
      if (await temp.exists()) {
        try { await temp.delete(); } catch (_) {}
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}
