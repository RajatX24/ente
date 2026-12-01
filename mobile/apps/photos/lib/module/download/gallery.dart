import 'dart:io';

import "package:flutter/foundation.dart";
import 'package:logging/logging.dart';
import 'package:path/path.dart' as file_path;
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/device_files_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/local_photos_updated_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/file/file_type.dart";
import 'package:photos/models/ignored_file.dart';
import 'package:photos/module/download/decrypt.dart';
import "package:photos/module/download/file.dart";
import "package:photos/module/download/manager.dart";
import "package:photos/services/ignored_files_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/utils/apple_photos_errors.dart";
import "package:photos/utils/device_storage_error.dart";
import "package:photos/utils/gallery_save_title.dart";
import "package:photos/utils/mp4_creation_date.dart";
import "package:uuid/uuid.dart";

final _logger = Logger("file_download_util");
final _galleryDownloadsInProgress = <int, Future<void>>{};

String getDownloadSkipToastFileName(EnteFile file) {
  final title = (file.title ?? "").trim();
  final displayName = file.displayName.trim();
  return title.isNotEmpty ? title : displayName;
}

String _getGallerySaveTitle(EnteFile file, String fallbackPath) {
  final displayName = file.displayName;
  final title = displayName.trim().isNotEmpty
      ? displayName
      : ((file.title != null && file.title!.trim().isNotEmpty)
            ? file.title!
            : file_path.basename(fallbackPath));
  if (file.fileType == FileType.image &&
      file_path.extension(title).isEmpty &&
      file_path.extension(fallbackPath).toLowerCase() == ".unknown") {
    return "$title.jpg";
  }
  return title;
}

DateTime? _captureDate(EnteFile file) {
  final editedTime = file.pubMagicMetadata?.editedTime ?? 0;
  final captureTime = editedTime != 0 ? editedTime : file.creationTime ?? 0;
  return captureTime != 0
      ? DateTime.fromMicrosecondsSinceEpoch(captureTime)
      : null;
}

Future<AssetEntity> _saveVideo(EnteFile file, File video, String title) async {
  final captureDate = _captureDate(file);
  final datedCopy = Platform.isAndroid && captureDate != null
      ? await _copyWithCaptureDate(video, captureDate)
      : null;
  try {
    return await PhotoManager.editor.saveVideo(
      datedCopy ?? video,
      title: title,
      creationDate: captureDate,
    );
  } finally {
    if (datedCopy != null) await _deleteQuietly(datedCopy);
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    await file.delete();
  } catch (_) {}
}

/// Android's media scanner sets a video's DATE_TAKEN from the date inside the
/// file once it is saved, discarding the date we pass, and apps cannot change
/// it afterwards. Videos without an embedded date (WhatsApp's, for example)
/// would then show up at the download time, so write the capture date into a
/// copy of such videos. Returns null when the video needs no copy, or when
/// making one fails, in which case the original is saved as is.
Future<File?> _copyWithCaptureDate(File video, DateTime captureDate) async {
  File? copy;
  try {
    if (!await isMp4CreationDateMissing(video)) return null;
    copy = await video.copy(
      "${Configuration.instance.getTempDirectory()}"
      "${const Uuid().v4()}${file_path.extension(video.path)}",
    );
    if (await fillMissingMp4CreationDate(copy, captureDate)) return copy;
  } catch (e, s) {
    _logger.warning("Failed to write capture date into video", e, s);
  }
  if (copy != null) await _deleteQuietly(copy);
  return null;
}

Future<String?> getExistingLocalFolderNameForDownloadSkipToast(
  EnteFile file,
) async {
  if (file.localID == null) {
    return null;
  }
  final asset = await file.getAsset;
  if (asset == null || !(await asset.exists)) {
    return null;
  }
  final folderNames = await FilesDB.instance.getDeviceCollectionNamesForLocalID(
    file.localID!,
  );
  if (folderNames.isNotEmpty) {
    return folderNames.last;
  }
  // The asset exists on device but no device-collection mapping is recorded
  // yet (e.g. LocalSyncService hasn't ingested it). Treat this as "not
  // skippable" rather than crashing; a duplicate save is preferable to an
  // unhandled StateError surfacing in the download flow.
  _logger.severe(
    "No device collection name found for localID=${file.localID} "
    "despite asset existing on device.",
  );
  return null;
}

// Note: callers that tap Download repeatedly on a public-link file
// (persistToFilesDB == false) may produce duplicate on-device copies, because
// the in-memory EnteFile they hold is not updated with the saved localID and
// LocalSyncService ingests the asset as a new local row rather than marking
// the existing remote entry. Revisit if this surfaces as a user complaint.
Future<void> downloadToGallery(
  EnteFile file, {
  bool forceResumableDownload = false,
  bool persistToFilesDB = true,
}) {
  final fileID = file.uploadedFileID;
  if (fileID == null || !persistToFilesDB) {
    return _downloadToGallery(
      file,
      forceResumableDownload: forceResumableDownload,
      persistToFilesDB: persistToFilesDB,
    );
  }
  return _galleryDownloadsInProgress[fileID] ??=
      _downloadToGallery(
        file,
        forceResumableDownload: forceResumableDownload,
        persistToFilesDB: persistToFilesDB,
      ).whenComplete(() {
        _galleryDownloadsInProgress.remove(fileID);
      });
}

Future<void> _downloadToGallery(
  EnteFile file, {
  required bool forceResumableDownload,
  required bool persistToFilesDB,
}) async {
  try {
    final FileType type = file.fileType;
    final bool downloadLivePhotoOnDroid =
        type == FileType.livePhoto && Platform.isAndroid;
    AssetEntity? savedAsset;
    final File? fileToSave = await getFile(
      file,
      forGalleryDownload: forceResumableDownload,
    );
    if (fileToSave == null) {
      throw DownloadFailedError("Unable to fetch file for gallery download");
    }
    final galleryTitle = _getGallerySaveTitle(file, fileToSave.path);
    final mediaStoreTitle = await getMediaStoreCompatibleTitle(galleryTitle);
    // Keep sync from seeing the saved asset before it is inserted into FilesDB.
    // https://github.com/ente/ente/issues/4296
    await LocalSyncService.instance.getLock().synchronized(() async {
      await PhotoManager.stopChangeNotify();
      if (type == FileType.image) {
        savedAsset = await PhotoManager.editor.saveImageWithPath(
          fileToSave.path,
          title: mediaStoreTitle,
        );
      } else if (type == FileType.video) {
        savedAsset = await _saveVideo(file, fileToSave, mediaStoreTitle);
      } else if (type == FileType.livePhoto) {
        final File? liveVideoFile = await getFileFromServer(
          file,
          liveVideo: true,
          forGalleryDownload: forceResumableDownload,
        );
        if (liveVideoFile == null) {
          throw AssertionError("Live video can not be null");
        }
        if (downloadLivePhotoOnDroid) {
          await _saveLivePhotoOnDroid(
            fileToSave,
            liveVideoFile,
            mediaStoreTitle,
          );
        } else {
          savedAsset = await PhotoManager.editor.darwin.saveLivePhoto(
            imageFile: fileToSave,
            videoFile: liveVideoFile,
            title: galleryTitle,
          );
        }
      }

      if (savedAsset != null) {
        // Public-link downloads should be discovered by local sync so they are
        // materialized as true on-device files instead of remote/shared
        // entries in FilesDB.
        if (persistToFilesDB) {
          file.localID = savedAsset!.id;
          await FilesDB.instance.insert(file);
          Bus.instance.fire(
            LocalPhotosUpdatedEvent([file], source: "download"),
          );
        }
      } else if (!downloadLivePhotoOnDroid && savedAsset == null) {
        _logger.severe('Failed to save assert of type $type');
      }
    });
  } catch (e, s) {
    if (forceResumableDownload && isDeviceStorageFullError(e)) {
      _logger.severe("Failed to save file due to storage limit", e, s);
      throw const DeviceStorageFullException();
    }
    if (isPHPhotosUnsupportedResourceError(e)) {
      _logger.warning(
        "Failed to save file because Apple Photos rejected the resource",
        e,
        s,
      );
      throw DownloadFailedError(
        DownloadManager.applePhotosUnsupportedResourceError,
      );
    }
    _logger.severe("Failed to save file", e, s);
    rethrow;
  } finally {
    await PhotoManager.startChangeNotify();
    LocalSyncService.instance.checkAndSync().ignore();
  }
}

Future<void> _saveLivePhotoOnDroid(
  File image,
  File video,
  String imageTitle,
) async {
  debugPrint("Downloading LivePhoto on Droid");
  var savedAsset = await PhotoManager.editor.saveImageWithPath(
    image.path,
    title: imageTitle,
  );
  IgnoredFile ignoreVideoFile = IgnoredFile(
    savedAsset.id,
    savedAsset.title ?? '',
    savedAsset.relativePath ?? 'remoteDownload',
    "remoteDownload",
  );
  await IgnoredFilesService.instance.cacheAndInsert([ignoreVideoFile]);
  final videoTitle = await getMediaStoreCompatibleTitle(
    file_path.basenameWithoutExtension(imageTitle) +
        file_path.extension(video.path),
  );
  savedAsset = await PhotoManager.editor.saveVideo(video, title: videoTitle);

  ignoreVideoFile = IgnoredFile(
    savedAsset.id,
    savedAsset.title ?? videoTitle,
    savedAsset.relativePath ?? 'remoteDownload',
    "remoteDownload",
  );
  await IgnoredFilesService.instance.cacheAndInsert([ignoreVideoFile]);
}
