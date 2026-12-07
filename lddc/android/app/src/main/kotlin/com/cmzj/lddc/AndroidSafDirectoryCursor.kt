package com.cmzj.lddc

import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document

/** 只保留一个原生Cursor和一块输出，不重新query或跳过之前的行。 */
internal class AndroidSafDirectoryCursor(
    private val treeUri: Uri,
    private val cursor: Cursor,
) : SafDirectoryCursor {
    private val idIndex = cursor.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
    private val nameIndex = cursor.getColumnIndex(Document.COLUMN_DISPLAY_NAME)
    private val mimeIndex = cursor.getColumnIndex(Document.COLUMN_MIME_TYPE)
    private val sizeIndex = cursor.getColumnIndex(Document.COLUMN_SIZE)
    private val modifiedIndex = cursor.getColumnIndex(Document.COLUMN_LAST_MODIFIED)

    override fun readChunk(limit: Int): List<Map<String, Any?>>? {
        val entries = ArrayList<Map<String, Any?>>(limit)
        var scanned = 0
        while (scanned < limit) {
            if (!cursor.moveToNext()) return if (scanned == 0) null else entries
            scanned += 1
            check(!cursor.isNull(idIndex)) { "provider目录项缺少documentId" }
            val id = cursor.getString(idIndex)
            val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)
            val mime = text(mimeIndex)
            val directory = SafTreeEntries.isDirectoryMime(mime)
            entries.add(mapOf(
                "uri" to uri.toString(),
                "displayName" to (SafChannelArguments.nonBlank(text(nameIndex)) ?: uri.lastPathSegment ?: id),
                "mimeType" to mime,
                "isDirectory" to directory,
                "isFile" to !directory,
                "sizeBytes" to number(sizeIndex),
                "lastModifiedMs" to number(modifiedIndex),
            ))
        }
        return entries
    }

    private fun text(index: Int): String? = if (index < 0 || cursor.isNull(index)) null else cursor.getString(index)
    private fun number(index: Int): Long? = if (index < 0 || cursor.isNull(index)) null else SafTreeEntries.nonNegativeOrNull(cursor.getLong(index))
    override fun close() = cursor.close()
}
