import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';

import '../support/app_platform.dart';
import '../support/privacy_settings.dart' show AppAway;

/// One item inside a connected folder. [ref] names it to [LocalFolderFiles]: a document address
/// on the phone, a path on a computer.
class LocalFolderEntry {
  const LocalFolderEntry({required this.name, required this.isDirectory, required this.modified, required this.ref});
  final String name;
  final bool isDirectory;

  /// Milliseconds since 1970, 0 when the system doesn't say.
  final int modified;
  final String ref;
}

/// How the app reads a folder the person picked, in place and without copying: on the phone the
/// Storage Access Framework (a folder the person granted, no storage permission), on a computer
/// the file system. iOS keeps a security-scoped bookmark instead.
abstract class LocalFolderFiles {
  const LocalFolderFiles();

  /// Asks for a folder. The location is what [children] reads the folder itself with.
  Future<({String location, String name})?> pick();

  /// Whether the folder can still be read (not moved away, permission still held).
  Future<bool> isReadable(String location);

  /// What is directly inside a folder, hidden items left out. One request a folder.
  Future<List<LocalFolderEntry>> children(String ref);

  Future<Uint8List> read(String ref);

  /// A small JPEG of an image, its orientation applied, or null where the system can't make one.
  Future<Uint8List?> thumbnail(String ref, {int maxPixel = 480});

  /// Images' pixel sizes from their headers, without decoding them; (0, 0) when unknown.
  Future<List<(int, int)>> pixelSizes(List<String> refs);

  /// Lets go of the access kept for a folder.
  Future<void> release(String location);

  /// Where the folder is, for its settings page.
  String describe(String location);

  /// The phone through its folder grants, a computer through its file system.
  static LocalFolderFiles platform() => Platform.isAndroid ? const DocumentTreeFiles() : const DirectoryFiles();
}

/// The phone: `work.nextline.tegnal/files` in `MainActivity` reads a document tree the person
/// granted with `ACTION_OPEN_DOCUMENT_TREE`, through ContentResolver, off the main thread.
class DocumentTreeFiles extends LocalFolderFiles {
  const DocumentTreeFiles();
  static const _channel = MethodChannel('work.nextline.tegnal/files');

  @override
  Future<({String location, String name})?> pick() async {
    final picked = await AppAway.run(() => _channel.invokeMapMethod<String, Object?>('pickFolderTree'));
    if (picked == null) return null;
    return (location: picked['uri']! as String, name: picked['name'] as String? ?? '');
  }

  @override
  Future<bool> isReadable(String location) async {
    try {
      return await _channel.invokeMethod<bool>('folderReadable', {'uri': location}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<LocalFolderEntry>> children(String ref) async {
    final rows = await _channel.invokeListMethod<Object?>('folderChildren', {'uri': ref}) ?? const [];
    return [
      for (final row in rows.whereType<Map<Object?, Object?>>())
        if (row['name'] is String && !(row['name']! as String).startsWith('.'))
          LocalFolderEntry(
            name: row['name']! as String,
            isDirectory: row['isDirectory'] == true,
            modified: (row['modified'] as num?)?.toInt() ?? 0,
            ref: row['uri']! as String,
          ),
    ];
  }

  @override
  Future<Uint8List> read(String ref) async {
    final data = await _channel.invokeMethod<Uint8List>('folderRead', {'uri': ref});
    if (data == null) throw const FileSystemException('Unable to read the file.');
    return data;
  }

  @override
  Future<Uint8List?> thumbnail(String ref, {int maxPixel = 480}) async {
    try {
      return await _channel.invokeMethod<Uint8List>('folderThumbnail', {'uri': ref, 'maxPixel': maxPixel});
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<List<(int, int)>> pixelSizes(List<String> refs) async {
    if (refs.isEmpty) return const [];
    try {
      final sizes = await _channel.invokeListMethod<Object?>('folderImageSizes', {'uris': refs}) ?? const [];
      return [
        for (var index = 0; index < refs.length; index++)
          switch (index < sizes.length ? sizes[index] : null) {
            [final num width, final num height] => (width.toInt(), height.toInt()),
            _ => (0, 0),
          },
      ];
    } on PlatformException {
      return [for (final _ in refs) (0, 0)];
    }
  }

  @override
  Future<void> release(String location) async {
    try {
      await _channel.invokeMethod<void>('releaseFolder', {'uri': location});
    } on PlatformException {
      // A grant already gone needs no release.
    }
  }

  /// The tree's document ID reads as "primary:Comics/Mine": the shared storage's own folders
  /// show without the volume, a memory card's under its name.
  @override
  String describe(String location) {
    final uri = Uri.tryParse(location);
    final segments = uri?.pathSegments ?? const <String>[];
    final tree = segments.indexOf('tree');
    if (tree < 0 || tree + 1 >= segments.length) return location;
    final id = segments[tree + 1];
    final colon = id.indexOf(':');
    if (colon < 0) return id;
    final volume = id.substring(0, colon), path = id.substring(colon + 1);
    return volume.toLowerCase() == 'primary' ? '/$path' : '$volume/$path';
  }
}

/// A computer, and the tests: plain directories.
class DirectoryFiles extends LocalFolderFiles {
  const DirectoryFiles();

  @override
  Future<({String location, String name})?> pick() async {
    if (!AppPlatform.isDesktop) return null;
    final path = await FileSelectorPlatform.instance.getDirectoryPathWithOptions(const FileDialogOptions());
    if (path == null) return null;
    return (location: path, name: path.split(Platform.pathSeparator).where((part) => part.isNotEmpty).lastOrNull ?? path);
  }

  @override
  Future<bool> isReadable(String location) async {
    try {
      final directory = Directory(location);
      if (!await directory.exists()) return false;
      await directory.list().isEmpty;
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<List<LocalFolderEntry>> children(String ref) async {
    final entries = <LocalFolderEntry>[];
    try {
      await for (final entity in Directory(ref).list(followLinks: true)) {
        final name = entity.uri.pathSegments.where((part) => part.isNotEmpty).lastOrNull ?? '';
        if (name.isEmpty || name.startsWith('.')) continue;
        final stat = await entity.stat();
        entries.add(
          LocalFolderEntry(
            name: name,
            isDirectory: stat.type == FileSystemEntityType.directory,
            modified: stat.modified.millisecondsSinceEpoch,
            ref: entity.path,
          ),
        );
      }
    } on FileSystemException {
      return const [];
    }
    return entries;
  }

  @override
  Future<Uint8List> read(String ref) => File(ref).readAsBytes();

  /// The page is downscaled where it is shown.
  @override
  Future<Uint8List?> thumbnail(String ref, {int maxPixel = 480}) async => null;

  @override
  Future<List<(int, int)>> pixelSizes(List<String> refs) async => [for (final ref in refs) await _size(ref)];

  static Future<(int, int)> _size(String path) async {
    RandomAccessFile? file;
    try {
      file = await File(path).open();
      return ImageHeader.size(await file.read(64 * 1024));
    } on FileSystemException {
      return (0, 0);
    } finally {
      await file?.close();
    }
  }

  @override
  Future<void> release(String location) async {}

  @override
  String describe(String location) => location;
}

/// An image's pixel size from the first bytes of its file: PNG, GIF, BMP, WebP and JPEG (its
/// EXIF orientation applied, as the system's own readers do).
abstract final class ImageHeader {
  static (int, int) size(Uint8List data) {
    final bytes = ByteData.sublistView(data);
    int u16(int at, {Endian endian = Endian.big}) => at + 2 <= data.length ? bytes.getUint16(at, endian) : 0;
    int u32(int at, {Endian endian = Endian.big}) => at + 4 <= data.length ? bytes.getUint32(at, endian) : 0;
    bool starts(List<int> magic, [int at = 0]) {
      if (data.length < at + magic.length) return false;
      for (var index = 0; index < magic.length; index++) {
        if (data[at + index] != magic[index]) return false;
      }
      return true;
    }

    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return (u32(16), u32(20));
    if (starts('GIF'.codeUnits)) return (u16(6, endian: Endian.little), u16(8, endian: Endian.little));
    if (starts('BM'.codeUnits)) return (u32(18, endian: Endian.little), (bytes.getInt32(22, Endian.little)).abs());
    if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) {
      if (starts('VP8X'.codeUnits, 12) && data.length >= 30) {
        return (1 + (data[24] | data[25] << 8 | data[26] << 16), 1 + (data[27] | data[28] << 8 | data[29] << 16));
      }
      if (starts('VP8 '.codeUnits, 12)) return (u16(26, endian: Endian.little) & 0x3FFF, u16(28, endian: Endian.little) & 0x3FFF);
      if (starts('VP8L'.codeUnits, 12) && data.length >= 25) {
        final bits = u32(21, endian: Endian.little);
        return (1 + (bits & 0x3FFF), 1 + ((bits >> 14) & 0x3FFF));
      }
      return (0, 0);
    }
    if (starts(const [0xFF, 0xD8])) return _jpeg(data, bytes);
    return (0, 0);
  }

  static (int, int) _jpeg(Uint8List data, ByteData bytes) {
    var orientation = 1;
    var at = 2;
    while (at + 4 <= data.length) {
      if (data[at] != 0xFF) return (0, 0);
      final marker = data[at + 1];
      final length = bytes.getUint16(at + 2);
      if (marker == 0xE1 && at + 10 <= data.length && String.fromCharCodes(data.sublist(at + 4, at + 8)) == 'Exif') {
        orientation = _orientation(data, bytes, at + 10, at + 2 + length);
      }
      final isFrame = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
      if (isFrame && at + 9 <= data.length) {
        final height = bytes.getUint16(at + 5), width = bytes.getUint16(at + 7);
        return orientation >= 5 ? (height, width) : (width, height);
      }
      at += 2 + length;
    }
    return (0, 0);
  }

  static int _orientation(Uint8List data, ByteData bytes, int tiff, int end) {
    if (tiff + 8 > data.length) return 1;
    final endian = data[tiff] == 0x49 ? Endian.little : Endian.big;
    final directory = tiff + bytes.getUint32(tiff + 4, endian);
    if (directory + 2 > data.length) return 1;
    final count = bytes.getUint16(directory, endian);
    for (var index = 0; index < count; index++) {
      final entry = directory + 2 + index * 12;
      if (entry + 12 > data.length || entry + 12 > end) break;
      if (bytes.getUint16(entry, endian) == 0x0112) return bytes.getUint16(entry + 8, endian);
    }
    return 1;
  }
}
