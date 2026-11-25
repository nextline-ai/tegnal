import 'dart:io';

import '../booru/anime_boxes_import.dart';
import 'manga_viewer_import.dart';
import 'other_app_import.dart';

/// `OtherAppFile`: a file or folder picked from another app, recognized by what it holds: a comics
/// library, a comics viewer's own database, or an image viewer's backup. Nobody has to say which
/// kind of app it came from.
sealed class OtherAppFile {
  const OtherAppFile();

  /// Reads [file] far enough to know what it is. A comics viewer's database is checked first, since
  /// it may be hundreds of megabytes and is read in place later; image backups are recognized by a
  /// stricter reader than comics files, so they are tried before them.
  static OtherAppFile recognize(File file) {
    if (ViewerDatabase.recognize(file) case final kind?) return OtherAppViewerDatabase(kind, file);
    final Object imageError;
    try {
      return OtherAppImages(AnimeBoxesBackup.read(file));
    } on Object catch (error) {
      imageError = error;
    }
    try {
      return OtherAppComics(OtherAppImport.read(file));
    } on OtherAppImportError catch (error) {
      if (error == OtherAppImportError.imageAppBackup) throw imageError;
      rethrow;
    }
  }

  /// A download folder holds only comics.
  static OtherAppFile recognizeFolder(Directory folder) => OtherAppComics(OtherAppImport.readDownloadFolder(folder));
}

final class OtherAppComics extends OtherAppFile {
  const OtherAppComics(this.library);
  final OtherAppLibrary library;
}

final class OtherAppViewerDatabase extends OtherAppFile {
  const OtherAppViewerDatabase(this.kind, this.file);
  final ViewerDatabase kind;

  /// Kept until the database is imported, since it is read in place.
  final File file;
}

final class OtherAppImages extends OtherAppFile {
  const OtherAppImages(this.backup);
  final AnimeBoxesBackup backup;
}
