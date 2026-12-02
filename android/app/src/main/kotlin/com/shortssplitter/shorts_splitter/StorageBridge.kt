package com.shortssplitter.shorts_splitter

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.documentfile.provider.DocumentFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream

/**
 * Native Android storage helper supporting API 28 through API 35+.
 * Manages SAF tree URIs, MediaStore Video collection writes, pre-flight space probing,
 * and high-efficiency streaming of 1GB+ content URI video files.
 */
class StorageBridge(private val context: Context) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.shortssplitter.shorts_splitter/storage"
        private const val BUFFER_SIZE = 512 * 1024 // 512 KB high-throughput buffer for 1GB+ files
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSdkInt" -> {
                result.success(Build.VERSION.SDK_INT)
            }

            "takePersistableUriPermission" -> {
                val uriString = call.argument<String>("uri")
                if (uriString == null) {
                    result.error("INVALID_ARGS", "URI must not be null", null)
                    return
                }
                try {
                    val uri = Uri.parse(uriString)
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    context.contentResolver.takePersistableUriPermission(uri, flags)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SAF_PERMISSION_FAILED", "Failed to take persistable URI permission: ${e.message}", null)
                }
            }

            "isPersistedUriValid" -> {
                val uriString = call.argument<String>("uri")
                if (uriString == null) {
                    result.success(false)
                    return
                }
                try {
                    val uri = Uri.parse(uriString)
                    val requestedTreeId = if (DocumentsContract.isTreeUri(uri)) {
                        DocumentsContract.getTreeDocumentId(uri)
                    } else {
                        null
                    }
                    // Check if URI or its enclosing SAF tree root has persisted write permission
                    val persisted = context.contentResolver.persistedUriPermissions.any { perm ->
                        perm.isWritePermission && (
                            perm.uri == uri ||
                                (requestedTreeId != null &&
                                    DocumentsContract.isTreeUri(perm.uri) &&
                                    perm.uri.authority == uri.authority &&
                                    DocumentsContract.getTreeDocumentId(perm.uri) == requestedTreeId)
                            )
                    }
                    if (!persisted) {
                        result.success(false)
                        return
                    }
                    val docFile = DocumentFile.fromTreeUri(context, uri)
                    result.success(docFile != null && docFile.exists() && docFile.canWrite())
                } catch (e: Exception) {
                    result.success(false)
                }
            }

            "createSafDirectory" -> {
                val treeUriString = call.argument<String>("treeUri")
                val dirName = call.argument<String>("dirName")
                if (treeUriString == null || dirName == null) {
                    result.error("INVALID_ARGS", "treeUri and dirName must not be null", null)
                    return
                }
                Thread {
                    try {
                        val treeUri = Uri.parse(treeUriString)
                        val parentDoc = DocumentFile.fromTreeUri(context, treeUri)
                        if (parentDoc == null || !parentDoc.canWrite()) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SAF_WRITE_DENIED", "Cannot write to selected SAF directory", null)
                            }
                            return@Thread
                        }
                        val existing = parentDoc.findFile(dirName)
                        if (existing != null && existing.isDirectory) {
                            Handler(Looper.getMainLooper()).post {
                                result.success(existing.uri.toString())
                            }
                            return@Thread
                        }
                        val newDir = parentDoc.createDirectory(dirName)
                        Handler(Looper.getMainLooper()).post {
                            if (newDir != null) {
                                result.success(newDir.uri.toString())
                            } else {
                                result.error("SAF_MKDIR_FAILED", "Could not create directory $dirName", null)
                            }
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.error("SAF_MKDIR_ERROR", e.message, null)
                        }
                    }
                }.start()
            }

            "renameSafDocument" -> {
                val docUriString = call.argument<String>("documentUri")
                val newName = call.argument<String>("newName")
                if (docUriString == null || newName == null) {
                    result.error("INVALID_ARGS", "documentUri and newName required", null)
                    return
                }
                Thread {
                    try {
                        val docUri = Uri.parse(docUriString)
                        val doc = DocumentFile.fromSingleUri(context, docUri)
                        val success = doc != null && doc.renameTo(newName)
                        Handler(Looper.getMainLooper()).post {
                            result.success(success)
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.error("SAF_RENAME_ERROR", e.message, null)
                        }
                    }
                }.start()
            }

            "deleteSafDocument" -> {
                val docUriString = call.argument<String>("documentUri")
                if (docUriString == null) {
                    result.error("INVALID_ARGS", "documentUri required", null)
                    return
                }
                Thread {
                    try {
                        val docUri = Uri.parse(docUriString)
                        val doc = DocumentFile.fromSingleUri(context, docUri)
                        var success = doc != null && doc.delete()
                        if (!success) {
                            try {
                                success = context.contentResolver.delete(docUri, null, null) > 0
                            } catch (_: Exception) {}
                        }
                        Handler(Looper.getMainLooper()).post {
                            result.success(success)
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.error("SAF_DELETE_ERROR", e.message, null)
                        }
                    }
                }.start()
            }

            "writeClipToSaf" -> {
                val tempFilePath = call.argument<String>("tempFilePath")
                val treeUriString = call.argument<String>("treeUri")
                val fileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType") ?: "video/mp4"

                if (tempFilePath == null || treeUriString == null || fileName == null) {
                    result.error("INVALID_ARGS", "Missing required arguments for SAF write", null)
                    return
                }

                Thread {
                    try {
                        val sourceFile = File(tempFilePath)
                        if (!sourceFile.exists()) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SOURCE_NOT_FOUND", "Temporary source clip not found: $tempFilePath", null)
                            }
                            return@Thread
                        }

                        val treeUri = Uri.parse(treeUriString)
                        val treeDoc = DocumentFile.fromTreeUri(context, treeUri)
                        if (treeDoc == null || !treeDoc.canWrite()) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SAF_WRITE_DENIED", "Cannot write to selected SAF directory", null)
                            }
                            return@Thread
                        }

                        // Only scan tree if duplicate handling needs overwrite or clean suffixing
                        val overwrite = call.argument<Boolean>("overwrite") ?: false
                        var targetFileName = fileName
                        if (overwrite) {
                            val existingFile = treeDoc.findFile(fileName)
                            if (existingFile != null && existingFile.exists()) {
                                existingFile.delete()
                            }
                        } else {
                            targetFileName = resolveUniqueSafFileName(treeDoc, fileName)
                        }

                        val newFileDoc = treeDoc.createFile(mimeType, targetFileName)
                        if (newFileDoc == null) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SAF_CREATE_FAILED", "Failed to create document in SAF folder: $fileName", null)
                            }
                            return@Thread
                        }

                        val outputStream = context.contentResolver.openOutputStream(newFileDoc.uri)
                        if (outputStream == null) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SAF_STREAM_FAILED", "Could not open output stream for SAF URI: ${newFileDoc.uri}", null)
                            }
                            return@Thread
                        }

                        FileInputStream(sourceFile).use { input ->
                            outputStream.use { output ->
                                copyStream(input, output)
                            }
                        }

                        Handler(Looper.getMainLooper()).post {
                            result.success(newFileDoc.uri.toString())
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.error("SAF_WRITE_ERROR", "Error writing clip via SAF: ${e.message}", null)
                        }
                    }
                }.start()
            }

            "writeClipToMediaStore" -> {
                // MediaStore with RELATIVE_PATH and IS_PENDING (API 29+ only)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.error("UNSUPPORTED_API", "MediaStore RELATIVE_PATH requires API 29+", null)
                    return
                }

                val tempFilePath = call.argument<String>("tempFilePath")
                val rawRelativePath = call.argument<String>("relativePath") ?: "Movies/StoryFeed"
                val relativePath = rawRelativePath.trim('/')
                val fileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType") ?: "video/mp4"
                val overwrite = call.argument<Boolean>("overwrite") ?: false

                if (tempFilePath == null || fileName == null) {
                    result.error("INVALID_ARGS", "Missing arguments for MediaStore write", null)
                    return
                }

                Thread {
                    var itemUri: Uri? = null
                    try {
                        val sourceFile = File(tempFilePath)
                        if (!sourceFile.exists()) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("SOURCE_NOT_FOUND", "Source temp clip not found", null)
                            }
                            return@Thread
                        }

                        val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                        if (overwrite) {
                            deleteExistingMediaStoreItem(collection, relativePath, fileName)
                        }

                        val values = ContentValues().apply {
                            put(MediaStore.Video.Media.DISPLAY_NAME, fileName)
                            put(MediaStore.Video.Media.MIME_TYPE, mimeType)
                            put(MediaStore.Video.Media.RELATIVE_PATH, relativePath)
                            put(MediaStore.Video.Media.IS_PENDING, 1)
                            put(MediaStore.Video.Media.DATE_ADDED, System.currentTimeMillis() / 1000)
                        }

                        itemUri = context.contentResolver.insert(collection, values)
                        if (itemUri == null) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("MEDIASTORE_INSERT_FAILED", "Failed to insert record into MediaStore", null)
                            }
                            return@Thread
                        }

                        val outputStream = context.contentResolver.openOutputStream(itemUri)
                        if (outputStream == null) {
                            try { context.contentResolver.delete(itemUri, null, null) } catch (_: Exception) {}
                            Handler(Looper.getMainLooper()).post {
                                result.error("MEDIASTORE_STREAM_FAILED", "Could not open output stream for MediaStore item", null)
                            }
                            return@Thread
                        }

                        FileInputStream(sourceFile).use { input ->
                            outputStream.use { output ->
                                copyStream(input, output)
                            }
                        }

                        // Release pending state so gallery and players see the clip
                        values.clear()
                        values.put(MediaStore.Video.Media.IS_PENDING, 0)
                        context.contentResolver.update(itemUri, values, null, null)

                        Handler(Looper.getMainLooper()).post {
                            result.success(itemUri.toString())
                        }
                    } catch (e: Exception) {
                        if (itemUri != null) {
                            try { context.contentResolver.delete(itemUri, null, null) } catch (_: Exception) {}
                        }
                        Handler(Looper.getMainLooper()).post {
                            result.error("MEDIASTORE_WRITE_ERROR", "Error saving clip to MediaStore: ${e.message}", null)
                        }
                    }
                }.start()
            }

            "getFreeDiskSpace" -> {
                val path = call.argument<String>("path") ?: context.filesDir.absolutePath
                try {
                    val file = File(path)
                    val targetDir = if (file.isDirectory) file else (file.parentFile ?: context.filesDir)
                    val stat = StatFs(targetDir.absolutePath)
                    val availableBytes = stat.availableBlocksLong * stat.blockSizeLong
                    result.success(availableBytes)
                } catch (e: Exception) {
                    // Fallback to internal storage stat
                    try {
                        val stat = StatFs(context.filesDir.absolutePath)
                        result.success(stat.availableBlocksLong * stat.blockSizeLong)
                    } catch (e2: Exception) {
                        result.success(1024L * 1024L * 1024L) // Safe default 1GB
                    }
                }
            }

            "copyContentUriToTempFile" -> {
                val contentUriString = call.argument<String>("contentUri")
                val tempDestPath = call.argument<String>("tempDestPath")

                if (contentUriString == null || tempDestPath == null) {
                    result.error("INVALID_ARGS", "Missing arguments for copying content URI", null)
                    return
                }

                Thread {
                    val destFile = File(tempDestPath)
                    try {
                        val uri = Uri.parse(contentUriString)
                        val inputStream = context.contentResolver.openInputStream(uri)
                        if (inputStream == null) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("STREAM_OPEN_FAILED", "Could not open input stream from content URI", null)
                            }
                            return@Thread
                        }

                        destFile.parentFile?.mkdirs()

                        inputStream.use { input ->
                            FileOutputStream(destFile).use { output ->
                                copyStream(input, output)
                            }
                        }

                        Handler(Looper.getMainLooper()).post {
                            result.success(destFile.absolutePath)
                        }
                    } catch (e: Exception) {
                        try {
                            if (destFile.exists()) destFile.delete()
                        } catch (_: Exception) {}
                        Handler(Looper.getMainLooper()).post {
                            result.error("COPY_CONTENT_ERROR", "Failed to stream content URI to temp file: ${e.message}", null)
                        }
                    }
                }.start()
            }

            "resolveMediaDisplayName" -> {
                val pathOrUri = call.argument<String>("pathOrUri")
                val preferredName = call.argument<String>("preferredName")
                if (pathOrUri == null) {
                    result.success(preferredName)
                    return
                }
                Thread {
                    val resolved = resolveDisplayNameInternal(pathOrUri, preferredName)
                    Handler(Looper.getMainLooper()).post {
                        result.success(resolved)
                    }
                }.start()
            }

            "scanMediaFile" -> {
                val filePath = call.argument<String>("filePath")
                if (filePath == null) {
                    result.success(false)
                    return
                }
                MediaScannerConnection.scanFile(
                    context,
                    arrayOf(filePath),
                    arrayOf("video/mp4")
                ) { _, uri ->
                    // Scan completed
                }
                result.success(true)
            }

            "isIgnoringBatteryOptimizations" -> {
                val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                val isIgnoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    powerManager?.isIgnoringBatteryOptimizations(context.packageName) ?: true
                } else {
                    true
                }
                result.success(isIgnoring)
            }

            "listSafVideos" -> {
                val treeUriString = call.argument<String>("treeUri")
                if (treeUriString.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "treeUri is required", null)
                    return
                }
                Thread {
                    try {
                        val treeUri = Uri.parse(treeUriString)
                        val rootDoc = DocumentFile.fromTreeUri(context, treeUri)
                        if (rootDoc == null || !rootDoc.exists()) {
                            Handler(Looper.getMainLooper()).post { result.success(emptyList<Map<String, Any?>>()) }
                            return@Thread
                        }
                        val videoExts = setOf(".mp4", ".mov", ".mkv", ".webm", ".avi", ".m4v")
                        val items = mutableListOf<Map<String, Any?>>()
                        val seenUris = mutableSetOf<String>()
                        fun collectFrom(doc: DocumentFile, depth: Int) {
                            if (depth > 3) return
                            for (child in doc.listFiles()) {
                                val name = child.name ?: continue
                                if (name.startsWith(".")) continue
                                if (child.isFile) {
                                    val dotIdx = name.lastIndexOf('.')
                                    val ext = if (dotIdx >= 0) name.substring(dotIdx).lowercase() else ""
                                    if (ext in videoExts && child.length() > 512L) {
                                        val uriStr = child.uri.toString()
                                        if (!seenUris.add(uriStr)) continue
                                        val hdr = probeVideoHeader(child.uri)
                                        items.add(
                                            mapOf(
                                                "uri" to uriStr,
                                                "name" to name,
                                                "sizeBytes" to child.length(),
                                                "durationMs" to (hdr["durationMs"] ?: 0L),
                                                "width" to (hdr["width"] ?: 0),
                                                "height" to (hdr["height"] ?: 0),
                                                "lastModifiedMs" to child.lastModified(),
                                                "folderName" to (rootDoc.name ?: doc.name ?: "")
                                            )
                                        )
                                    }
                                } else if (child.isDirectory && depth < 3) {
                                    collectFrom(child, depth + 1)
                                }
                            }
                        }
                        collectFrom(rootDoc, 0)
                        Handler(Looper.getMainLooper()).post {
                            result.success(items)
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.error("SAF_LIST_ERROR", e.message, null)
                        }
                    }
                }.start()
            }

            "listMediaStoreVideoFolders" -> {
                Thread {
                    try {
                        val folderMap = linkedMapOf<String, MutableMap<String, Any?>>()
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                            val projection = arrayOf(
                                MediaStore.Video.Media._ID,
                                MediaStore.Video.Media.DISPLAY_NAME,
                                MediaStore.Video.Media.RELATIVE_PATH,
                                MediaStore.Video.Media.SIZE,
                                MediaStore.Video.Media.DATE_MODIFIED
                            )
                            context.contentResolver.query(
                                collection,
                                projection,
                                null,
                                null,
                                "${MediaStore.Video.Media.DATE_MODIFIED} DESC"
                            )?.use { cursor ->
                                val relCol = cursor.getColumnIndex(MediaStore.Video.Media.RELATIVE_PATH)
                                val modCol = cursor.getColumnIndex(MediaStore.Video.Media.DATE_MODIFIED)
                                while (cursor.moveToNext()) {
                                    val relRaw = if (relCol >= 0) (cursor.getString(relCol) ?: "") else ""
                                    val rel = relRaw.trim('/')
                                    if (rel.isEmpty()) continue
                                    val modMs = (if (modCol >= 0) cursor.getLong(modCol) else 0L) * 1000L
                                    val entry = folderMap.getOrPut(rel) {
                                        val segs = rel.split('/')
                                        mutableMapOf(
                                            "relativePath" to rel,
                                            "displayName" to (segs.lastOrNull() ?: rel),
                                            "clipCount" to 0,
                                            "lastModifiedMs" to modMs
                                        )
                                    }
                                    entry["clipCount"] = (entry["clipCount"] as Int) + 1
                                }
                            }
                        }
                        Handler(Looper.getMainLooper()).post {
                            result.success(folderMap.values.toList())
                        }
                    } catch (e: Exception) {
                        Handler(Looper.getMainLooper()).post {
                            result.success(emptyList<Map<String, Any?>>())
                        }
                    }
                }.start()
            }

            "listMediaStoreVideosInFolder" -> {
                val relRaw = call.argument<String>("relativePath") ?: ""
                val relTrimmed = relRaw.trim('/')
                if (relTrimmed.isEmpty()) {
                    result.success(emptyList<Map<String, Any?>>())
                    return
                }
                Thread {
                    val items = mutableListOf<Map<String, Any?>>()
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                            val projection = arrayOf(
                                MediaStore.Video.Media._ID,
                                MediaStore.Video.Media.DISPLAY_NAME,
                                MediaStore.Video.Media.SIZE,
                                MediaStore.Video.Media.DURATION,
                                MediaStore.Video.Media.WIDTH,
                                MediaStore.Video.Media.HEIGHT,
                                MediaStore.Video.Media.DATE_MODIFIED
                            )
                            val selection = "${MediaStore.Video.Media.RELATIVE_PATH} = ? OR ${MediaStore.Video.Media.RELATIVE_PATH} = ?"
                            val args = arrayOf("$relTrimmed/", relTrimmed)
                            context.contentResolver.query(
                                collection,
                                projection,
                                selection,
                                args,
                                "${MediaStore.Video.Media.DISPLAY_NAME} ASC"
                            )?.use { cursor ->
                                val idCol = cursor.getColumnIndex(MediaStore.Video.Media._ID)
                                val nameCol = cursor.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
                                val sizeCol = cursor.getColumnIndex(MediaStore.Video.Media.SIZE)
                                val durCol = cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
                                val wCol = cursor.getColumnIndex(MediaStore.Video.Media.WIDTH)
                                val hCol = cursor.getColumnIndex(MediaStore.Video.Media.HEIGHT)
                                val modCol = cursor.getColumnIndex(MediaStore.Video.Media.DATE_MODIFIED)
                                while (cursor.moveToNext() && idCol >= 0) {
                                    val id = cursor.getLong(idCol)
                                    val uri = Uri.withAppendedPath(collection, id.toString())
                                    var durMs = if (durCol >= 0) cursor.getLong(durCol) else 0L
                                    var w = if (wCol >= 0) cursor.getInt(wCol) else 0
                                    var h = if (hCol >= 0) cursor.getInt(hCol) else 0
                                    if (durMs <= 0L || w <= 0 || h <= 0) {
                                        val hdr = probeVideoHeader(uri)
                                        if (durMs <= 0L) durMs = (hdr["durationMs"] as? Long) ?: 0L
                                        if (w <= 0) w = (hdr["width"] as? Int) ?: 0
                                        if (h <= 0) h = (hdr["height"] as? Int) ?: 0
                                    }
                                    items.add(
                                        mapOf(
                                            "uri" to uri.toString(),
                                            "name" to (if (nameCol >= 0) cursor.getString(nameCol) else "clip_$id.mp4"),
                                            "sizeBytes" to (if (sizeCol >= 0) cursor.getLong(sizeCol) else 0L),
                                            "durationMs" to durMs,
                                            "width" to w,
                                            "height" to h,
                                            "lastModifiedMs" to ((if (modCol >= 0) cursor.getLong(modCol) else 0L) * 1000L)
                                        )
                                    )
                                }
                            }
                        }
                    } catch (_: Exception) {}
                    Handler(Looper.getMainLooper()).post {
                        result.success(items)
                    }
                }.start()
            }

            "probeMediaHeader" -> {
                val pathOrUri = call.argument<String>("pathOrUri")
                if (pathOrUri.isNullOrBlank()) {
                    result.success(null)
                    return
                }
                Thread {
                    val hdr = try {
                        val uri = if (pathOrUri.startsWith("content://") || pathOrUri.startsWith("file://")) {
                            Uri.parse(pathOrUri)
                        } else {
                            Uri.fromFile(File(pathOrUri))
                        }
                        probeVideoHeader(uri)
                    } catch (_: Exception) {
                        emptyMap<String, Any>()
                    }
                    Handler(Looper.getMainLooper()).post {
                        result.success(hdr)
                    }
                }.start()
            }

            "requestIgnoreBatteryOptimizations" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    try {
                        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                            data = Uri.parse("package:${context.packageName}")
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK
                        }
                        context.startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else {
                    result.success(true)
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun probeVideoHeader(uri: Uri): Map<String, Any> {
        val retriever = MediaMetadataRetriever()
        return try {
            if (uri.scheme == "file" && uri.path != null) {
                retriever.setDataSource(uri.path)
            } else {
                retriever.setDataSource(context, uri)
            }
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            var w = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            var h = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rot = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (rot == 90 || rot == 270) {
                val tmp = w
                w = h
                h = tmp
            }
            mapOf(
                "durationMs" to durMs,
                "width" to w,
                "height" to h
            )
        } catch (_: Exception) {
            emptyMap()
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {}
        }
    }

    private fun copyStream(input: InputStream, output: OutputStream) {
        val buffer = ByteArray(BUFFER_SIZE)
        var bytesRead: Int
        while (input.read(buffer).also { bytesRead = it } != -1) {
            output.write(buffer, 0, bytesRead)
        }
        output.flush()
    }

    private fun resolveUniqueSafFileName(treeDoc: DocumentFile, desiredName: String): String {
        if (treeDoc.findFile(desiredName) == null) return desiredName
        val dotIndex = desiredName.lastIndexOf('.')
        val stem = if (dotIndex > 0) desiredName.substring(0, dotIndex) else desiredName
        val ext = if (dotIndex > 0) desiredName.substring(dotIndex) else ""
        var counter = 1
        while (counter < 1000) {
            val candidate = "${stem}_$counter$ext"
            if (treeDoc.findFile(candidate) == null) {
                return candidate
            }
            counter++
        }
        return "${stem}_${System.currentTimeMillis()}$ext"
    }

    private fun deleteExistingMediaStoreItem(collection: Uri, relativePath: String, fileName: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val normalizedWithSlash = "${relativePath.trim('/')}/"
        val normalizedNoSlash = relativePath.trim('/')
        try {
            val projection = arrayOf(MediaStore.Video.Media._ID)
            val selection = "${MediaStore.Video.Media.DISPLAY_NAME} = ? AND " +
                "(${MediaStore.Video.Media.RELATIVE_PATH} = ? OR ${MediaStore.Video.Media.RELATIVE_PATH} = ?)"
            val args = arrayOf(fileName, normalizedWithSlash, normalizedNoSlash)
            context.contentResolver.query(collection, projection, selection, args, null)?.use { cursor ->
                val idCol = cursor.getColumnIndex(MediaStore.Video.Media._ID)
                while (cursor.moveToNext() && idCol >= 0) {
                    val id = cursor.getLong(idCol)
                    val existingUri = Uri.withAppendedPath(collection, id.toString())
                    try {
                        context.contentResolver.delete(existingUri, null, null)
                    } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {}
    }

    private fun isSyntheticOrNumericName(name: String?): Boolean {
        if (name.isNullOrBlank()) return true
        val trimmed = name.trim()
        val dotIndex = trimmed.lastIndexOf('.')
        val stem = if (dotIndex > 0) trimmed.substring(0, dotIndex) else trimmed
        return Regex("""^(?:msv_|video_|image_picker|picker_|scaled_)?\d{4,}$""", RegexOption.IGNORE_CASE)
            .matches(stem) ||
            Regex("""^video_\d+$""", RegexOption.IGNORE_CASE).matches(stem)
    }

    private fun queryMediaStoreNameById(mediaId: String): String? {
        return try {
            val projection = arrayOf(MediaStore.Video.Media.DISPLAY_NAME)
            context.contentResolver.query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Video.Media._ID} = ?",
                arrayOf(mediaId),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val col = cursor.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
                    if (col >= 0) cursor.getString(col) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun queryMediaStoreNameBySize(sizeBytes: Long): String? {
        if (sizeBytes <= 0) return null
        return try {
            val projection = arrayOf(MediaStore.Video.Media.DISPLAY_NAME)
            val candidates = linkedSetOf<String>()
            context.contentResolver.query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Video.Media.SIZE} = ?",
                arrayOf(sizeBytes.toString()),
                null
            )?.use { cursor ->
                val col = cursor.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
                while (cursor.moveToNext() && col >= 0) {
                    val value = cursor.getString(col)
                    if (!value.isNullOrBlank() && !isSyntheticOrNumericName(value)) {
                        candidates.add(value)
                    }
                }
            }
            if (candidates.size == 1) candidates.first() else null
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveDisplayNameInternal(pathOrUri: String, preferredName: String?): String? {
        if (!preferredName.isNullOrBlank() && !isSyntheticOrNumericName(preferredName)) {
            return preferredName.trim()
        }

        if (pathOrUri.startsWith("content://")) {
            val uri = Uri.parse(pathOrUri)
            var openableName: String? = null
            var openableSize = -1L
            try {
                context.contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (nameIdx >= 0) openableName = cursor.getString(nameIdx)
                        if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) openableSize = cursor.getLong(sizeIdx)
                    }
                }
            } catch (_: Exception) {}

            if (!openableName.isNullOrBlank() && !isSyntheticOrNumericName(openableName)) {
                return openableName
            }

            // Try MediaStore ID embedded in Photo Picker or MediaDocumentsProvider URIs
            val lastSeg = uri.lastPathSegment ?: ""
            val colonDigits = Regex("""\b(\d{4,})$""").find(lastSeg)?.groupValues?.get(1)
                ?: openableName?.let {
                    Regex("""^(\d{4,})(?:\.[a-z0-9]+)?$""", RegexOption.IGNORE_CASE).find(it.trim())?.groupValues?.get(1)
                }
            if (colonDigits != null) {
                val realName = queryMediaStoreNameById(colonDigits)
                if (!realName.isNullOrBlank() && !isSyntheticOrNumericName(realName)) {
                    return realName
                }
            }

            if (openableSize > 0) {
                val bySize = queryMediaStoreNameBySize(openableSize)
                if (!bySize.isNullOrBlank()) {
                    return bySize
                }
            }
            return openableName ?: preferredName
        }

        val file = File(pathOrUri)
        val localName = file.name
        if (!isSyntheticOrNumericName(localName)) {
            return localName
        }

        val dotIndex = localName.lastIndexOf('.')
        val stem = if (dotIndex > 0) localName.substring(0, dotIndex) else localName
        val numericId = Regex("""^(\d{4,})$""").find(stem)?.groupValues?.get(1)
        if (numericId != null) {
            val byId = queryMediaStoreNameById(numericId)
            if (!byId.isNullOrBlank() && !isSyntheticOrNumericName(byId)) {
                return byId
            }
        }

        if (file.exists()) {
            val bySize = queryMediaStoreNameBySize(file.length())
            if (!bySize.isNullOrBlank()) {
                return bySize
            }
        }

        return preferredName ?: localName
    }
}

