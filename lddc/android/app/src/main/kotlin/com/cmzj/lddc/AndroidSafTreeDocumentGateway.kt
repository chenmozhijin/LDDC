package com.cmzj.lddc

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.IOException

/** 保留原授权树构造所有 URI，文档 id 则始终来自当前目录或 provider 返回值。 */
internal class AndroidSafTreeDocumentGateway(
    private val resolver: ContentResolver,
    private val treeUri: Uri,
) : SafTreeDocumentGateway {
    override fun queryChildren(parentDocumentId: String): SafTreeDocumentCursor {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocumentId)
        val cursor = resolver.query(
            childrenUri,
            arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE),
            null, null, null,
        ) ?: throw IOException("provider 未返回目录游标")
        try {
            val idIndex = cursor.getColumnIndex(Document.COLUMN_DOCUMENT_ID)
            val nameIndex = cursor.getColumnIndex(Document.COLUMN_DISPLAY_NAME)
            val mimeIndex = cursor.getColumnIndex(Document.COLUMN_MIME_TYPE)
            return object : SafTreeDocumentCursor {
                override fun next(): SafTreeDocumentEntry? {
                    if (!cursor.moveToNext()) return null
                    fun value(index: Int): String? =
                        if (index < 0 || cursor.isNull(index)) null else cursor.getString(index)
                    return SafTreeDocumentEntry(value(idIndex), value(nameIndex), value(mimeIndex))
                }

                override fun close() = cursor.close()
            }
        } catch (error: Throwable) {
            // 包装器交给解析器之前仍由网关持有游标；读取列信息失败也必须释放，保留原错。
            try {
                cursor.close()
            } catch (closeError: Throwable) {
                error.addSuppressed(closeError)
            }
            throw error
        }
    }

    override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
        val parent = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocumentId)
        val created = DocumentsContract.createDocument(resolver, parent, mimeType, displayName)
            ?: throw IOException("创建文档失败: $displayName")
        return DocumentsContract.getDocumentId(created)
    }
}
