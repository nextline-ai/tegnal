package work.nextline.tegnal

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/// Folders on this device the person connected like a website (Dart `DocumentTreeFiles`). The
/// folder comes from ACTION_OPEN_DOCUMENT_TREE and its read grant is kept with
/// takePersistableUriPermission, so the app needs no storage permission; files are read in place
/// through ContentResolver, never copied. Every call runs off the main thread.
class LocalFolderFiles(private val context: Context) {
    private val resolver: ContentResolver get() = context.contentResolver
    private val executor = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())

    fun run(result: MethodChannel.Result, work: () -> Any?) {
        executor.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (error: Exception) {
                main.post { result.error("io", error.localizedMessage ?: error.toString(), null) }
            }
        }
    }

    /// Keeps reading access to a picked tree across launches; answers its address and name.
    fun keep(tree: Uri): Map<String, Any?> {
        resolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val document = document(tree)
        val name = resolver.query(document, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
        return mapOf("uri" to tree.toString(), "name" to (name ?: tree.lastPathSegment ?: ""))
    }

    /// A tree address names its top folder; a document address inside it names itself.
    private fun document(uri: Uri): Uri =
        if (DocumentsContract.isDocumentUri(context, uri)) uri
        else DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri))

    private fun documentId(uri: Uri): String =
        if (DocumentsContract.isDocumentUri(context, uri)) DocumentsContract.getDocumentId(uri) else DocumentsContract.getTreeDocumentId(uri)

    fun readable(location: String): Boolean {
        val tree = Uri.parse(location)
        val granted = resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }
        if (!granted) return false
        return try {
            resolver.query(document(tree), arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE), null, null, null)?.use { cursor ->
                cursor.moveToFirst() && cursor.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR
            } ?: false
        } catch (error: Exception) {
            false
        }
    }

    /// One query for a folder's children: name, kind, modification time and address.
    fun children(ref: String): List<Map<String, Any?>> {
        val uri = Uri.parse(ref)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, documentId(uri))
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        val found = mutableListOf<Map<String, Any?>>()
        resolver.query(children, columns, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getString(0) ?: continue
                val name = cursor.getString(1) ?: continue
                found.add(mapOf(
                    "name" to name,
                    "isDirectory" to (cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR),
                    "modified" to (if (cursor.isNull(3)) 0L else cursor.getLong(3)),
                    "uri" to DocumentsContract.buildDocumentUriUsingTree(uri, id).toString(),
                ))
            }
        }
        return found
    }

    fun read(ref: String): ByteArray =
        resolver.openInputStream(Uri.parse(ref))?.use { it.readBytes() } ?: throw IllegalStateException("Unable to read the file.")

    /// A JPEG no larger than [maxPixel] on its longer side, turned as the camera held it.
    fun thumbnail(ref: String, maxPixel: Int): ByteArray? {
        val uri = Uri.parse(ref)
        val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // ImageDecoder applies the EXIF orientation and reads HEIF and AVIF where the system can.
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
                val (width, height) = info.size.width to info.size.height
                val scale = minOf(1.0, maxPixel.toDouble() / maxOf(width, height, 1))
                decoder.setTargetSize(maxOf(1, (width * scale).toInt()), maxOf(1, (height * scale).toInt()))
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } else {
            val (width, height) = bounds(uri)
            var sample = 1
            while (maxOf(width, height) / (sample * 2) >= maxPixel) sample *= 2
            val decoded = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample }) }
                ?: return null
            val scale = minOf(1f, maxPixel.toFloat() / maxOf(decoded.width, decoded.height, 1))
            val matrix = Matrix().apply {
                postScale(scale, scale)
                postRotate(rotation(uri).toFloat())
            }
            Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
        }
        val output = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 82, output)
        bitmap.recycle()
        return output.toByteArray()
    }

    /// Pixel sizes from the files' headers, without decoding them, turned as they are shown.
    fun sizes(refs: List<String>): List<List<Int>> = refs.map { ref ->
        try {
            val uri = Uri.parse(ref)
            val (width, height) = bounds(uri)
            if (rotation(uri) % 180 != 0) listOf(height, width) else listOf(width, height)
        } catch (error: Exception) {
            listOf(0, 0)
        }
    }

    private fun bounds(uri: Uri): Pair<Int, Int> {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
        return maxOf(options.outWidth, 0) to maxOf(options.outHeight, 0)
    }

    private fun rotation(uri: Uri): Int = try {
        resolver.openInputStream(uri)?.use {
            when (ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90, ExifInterface.ORIENTATION_TRANSPOSE -> 90
                ExifInterface.ORIENTATION_ROTATE_180 -> 180
                ExifInterface.ORIENTATION_ROTATE_270, ExifInterface.ORIENTATION_TRANSVERSE -> 270
                else -> 0
            }
        } ?: 0
    } catch (error: Exception) {
        0
    }

    fun release(location: String) {
        try {
            resolver.releasePersistableUriPermission(Uri.parse(location), Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (error: SecurityException) {
            // Already gone.
        }
    }
}
