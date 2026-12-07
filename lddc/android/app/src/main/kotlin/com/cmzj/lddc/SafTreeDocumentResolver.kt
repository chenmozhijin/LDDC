package com.cmzj.lddc

import java.io.Closeable
import java.io.IOException

internal data class SafTreeDocumentEntry(
    val documentId: String?,
    val displayName: String?,
    val mimeType: String?,
)

/** 每次仅持有一个原生游标；定位结束或异常时由解析器负责关闭。 */
internal interface SafTreeDocumentCursor : Closeable {
    fun next(): SafTreeDocumentEntry?
}

internal interface SafTreeDocumentGateway {
    fun queryChildren(parentDocumentId: String): SafTreeDocumentCursor
    fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String
}

internal data class ResolvedSafTreeDocument(val documentId: String, val created: Boolean)

/**
 * 预检与写入共用的原生落点解析。查询失败绝不能当成“不存在”后再创建，目录名不能改写。
 * 不缓存整目录；只保留当前匹配，完整扫描用于拒绝同名歧义，游标通过 use 配对关闭。
 */
internal class SafTreeDocumentResolver(private val gateway: SafTreeDocumentGateway) {
    fun resolve(
        treePathSegments: List<String>,
        directorySegments: List<String>,
        displayName: String,
        mimeType: String,
    ): ResolvedSafTreeDocument {
        val segments = SafTreeEntries.normalizeSegments(directorySegments)
            ?: throw IllegalArgumentException("directorySegments 含非法目录段")
        // 由唯一解析入口解释实际 URI，调用方不能误传 getTreeDocumentId 后丢掉所选子目录。
        val rootDocumentId = SafTreeEntries.saveRootDocumentId(treePathSegments)
            ?: throw IllegalArgumentException("treeUri 必须是有效的授权目录 URI")
        require(SafTreeEntries.isSafeSegment(displayName)) { "displayName 含非法路径段" }
        var parentId = rootDocumentId
        for (segment in segments) {
            parentId = findChild(parentId, segment, expectDirectory = true)
                ?: gateway.createDocument(parentId, DIRECTORY_MIME, segment)
        }
        val existing = findChild(parentId, displayName, expectDirectory = false)
        if (existing != null) return ResolvedSafTreeDocument(existing, created = false)
        return ResolvedSafTreeDocument(
            gateway.createDocument(parentId, mimeType, displayName),
            created = true,
        )
    }

    private fun findChild(parentId: String, name: String, expectDirectory: Boolean): String? {
        var found: String? = null
        gateway.queryChildren(parentId).use { cursor ->
            while (true) {
                val row = cursor.next() ?: break
                // 无法识别的行也可能就是目标。静默跳过会把未知状态变成“可安全创建”。
                val id = row.documentId?.takeIf(String::isNotEmpty)
                    ?: throw IOException("provider 返回的文档 id 缺失")
                val rowName = row.displayName
                    ?: throw IOException("provider 返回的文件名缺失")
                if (rowName != name) continue
                val rowMime = row.mimeType
                    ?: throw IOException("provider 返回的目标类型缺失")
                if (SafTreeEntries.isDirectoryMime(rowMime) != expectDirectory) {
                    throw IOException("目标名称已被不同类型的文档占用: $name")
                }
                if (found != null) throw IOException("provider 返回多个同名目标: $name")
                found = id
            }
        }
        return found
    }

    private companion object {
        const val DIRECTORY_MIME = "vnd.android.document/directory"
    }
}
