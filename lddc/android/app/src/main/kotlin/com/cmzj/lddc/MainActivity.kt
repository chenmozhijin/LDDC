package com.cmzj.lddc

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

class MainActivity : FlutterActivity() {
    companion object {
        private const val SAF_FD_CHANNEL = "lddc/android_saf_fd"
        private const val SAF_TREE_CHANNEL = "lddc/android_saf_tree"
        private const val SAF_CONTENT_CHANNEL = "lddc/android_saf_content"
        private const val SEARCH_FILE_CHANNEL = "lddc/android_search_file"
        private const val DEFAULT_SAF_CONTENT_MAX_BYTES = 1024 * 1024
        // FlutterActivity 当前没有直接暴露 AndroidX Activity Result API。
        // 这里使用固定 requestCode 接收系统回调，避免为了三个文件选择入口额外扩大 AndroidX 依赖面。
        private const val REQUEST_PICK_TREE = 0x4C01
        private const val REQUEST_PICK_AUDIO_FILE = 0x4C02
        private const val REQUEST_SAVE_TEXT_FILE = 0x4C03
    }

    private val pendingPickers = PickerPendingRequestRegistry()
    private val directorySessions = SafDirectorySessionRegistry()
    private lateinit var safFileDescriptors: SafFileDescriptorChannelHandler
    @Volatile private var destroyed = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // SAF 查询、流读取和写入共用 Flutter 管理的单线程串行队列，避免额外线程池和并发访问同一 provider。
        val safIoTaskQueue = messenger.makeBackgroundTaskQueue()
        safFileDescriptors =
            SafFileDescriptorChannelHandler(
                AndroidSafFileDescriptorGateway(contentResolver, ::queryDisplayName),
            )
        MethodChannel(
            messenger,
            SAF_FD_CHANNEL,
            StandardMethodCodec.INSTANCE,
            safIoTaskQueue,
        )
            .setMethodCallHandler { call, result ->
                if (rejectDestroyed(result)) return@setMethodCallHandler
                when (call.method) {
                    "openReadOnlyFd" ->
                        safFileDescriptors.openReadOnly(call.argument<String>("uri"), result)
                    "openReadWriteFd" ->
                        safFileDescriptors.openReadWrite(call.argument<String>("uri"), result)
                    "closeFd" -> safFileDescriptors.close(call.argument<Int>("fd"), result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(
            messenger,
            SAF_TREE_CHANNEL,
            StandardMethodCodec.INSTANCE,
            safIoTaskQueue,
        )
            .setMethodCallHandler { call, result ->
                if (rejectDestroyed(result)) return@setMethodCallHandler
                when (call.method) {
                    // System picker 只能从 Activity 主线程启动；目录查询与文件 IO 留在串行后台队列。
                    "pickTree" -> runOnUiThread {
                        if (!rejectDestroyed(result)) pickTree(call, result)
                    }
                    "persistTreePermission" -> persistTreePermission(call, result)
                    "releaseTreePermission" -> releaseTreePermission(call, result)
                    "listPersistedTrees" -> listPersistedTrees(result)
                    "openDirectory" -> openDirectory(call, result)
                    "nextDirectoryChunk" -> nextDirectoryChunk(call, result)
                    "closeDirectory" -> closeDirectory(call, result)
                    "writeDocument" -> writeDocument(call, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(
            messenger,
            SAF_CONTENT_CHANNEL,
            StandardMethodCodec.INSTANCE,
            safIoTaskQueue,
        )
            .setMethodCallHandler { call, result ->
                if (rejectDestroyed(result)) return@setMethodCallHandler
                when (call.method) {
                    "queryDisplayName" -> queryPickedDisplayName(call, result)
                    "readBytes" -> readContentBytes(call, result)
                    "writePickedDocument" -> writePickedDocument(call, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(messenger, SEARCH_FILE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (rejectDestroyed(result)) return@setMethodCallHandler
                when (call.method) {
                    "pickAudioFile" -> pickAudioFile(call, result)
                    "saveTextFile" -> saveTextFile(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun pickAudioFile(call: MethodCall, result: MethodChannel.Result) {
        if (!pendingPickers.beginAudio(result)) {
            return
        }
        try {
            val intent =
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "audio/*"
                }
            tryApplyInitialUri(intent, call.argument<String>("initialDirectory"))
            startActivityForResult(intent, REQUEST_PICK_AUDIO_FILE)
        } catch (error: Exception) {
            pendingPickers.takeAudio()
            result.error("pick_audio_failed", "打开音频选择器失败: ${error.message}", null)
        }
    }

    private fun saveTextFile(call: MethodCall, result: MethodChannel.Result) {
        val fileName = SafChannelArguments.nonBlank(call.argument<String>("fileName"))
        val mimeType = SafChannelArguments.mimeType(call.argument<String>("mimeType"))
        if (fileName == null) {
            result.error("invalid_argument", "fileName 不能为空", null)
            return
        }
        if (!pendingPickers.beginSave(
                PendingSaveTextFile(result = result, fileName = fileName),
            )
        ) {
            return
        }
        try {
            val intent =
                Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mimeType
                    putExtra(Intent.EXTRA_TITLE, fileName)
                }
            tryApplyInitialUri(intent, call.argument<String>("initialDirectory"))
            startActivityForResult(intent, REQUEST_SAVE_TEXT_FILE)
        } catch (error: Exception) {
            pendingPickers.takeSave()
            result.error("write_failed", "打开文件保存器失败: ${error.message}", null)
        }
    }

    private fun pickTree(call: MethodCall, result: MethodChannel.Result) {
        if (!pendingPickers.beginTree(result)) {
            return
        }
        try {
            val intent =
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                    )
                }
            tryApplyInitialUri(intent, call.argument<String>("initialUri"))
            startActivityForResult(intent, REQUEST_PICK_TREE)
        } catch (error: Exception) {
            pendingPickers.takeTree()
            result.error("pick_tree_failed", "打开目录选择器失败: ${error.message}", null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        when (requestCode) {
            REQUEST_PICK_TREE -> handlePickTreeResult(resultCode, data)
            REQUEST_PICK_AUDIO_FILE -> handlePickAudioFileResult(resultCode, data)
            REQUEST_SAVE_TEXT_FILE -> handleSaveTextFileResult(resultCode, data)
            else -> super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        destroyed = true
        // Flutter engine 分离前先结束所有 pending Future，并释放仍归当前 Activity
        // 所有的 raw fd。每个请求都先从注册表取走，再回调错误，回调重入也不会
        // 看见陈旧 busy 状态。
        pendingPickers.completeDestroyedRequests()
        directorySessions.closeAll(FlutterInjector.instance().executorService())
        if (::safFileDescriptors.isInitialized) {
            safFileDescriptors.closeAll()
        }
        super.onDestroy()
    }

    internal fun resourceSnapshot(): Map<String, Int> =
        mapOf(
            "openFdCount" to if (::safFileDescriptors.isInitialized) safFileDescriptors.count() else 0,
            "pendingPickerCount" to pendingPickers.count(),
            "directorySessionCount" to directorySessions.count(),
        )

    private fun handlePickTreeResult(resultCode: Int, data: Intent?) {
        val result = pendingPickers.takeTree()
        if (result == null) {
            return
        }
        if (resultCode != Activity.RESULT_OK) {
            result.error("cancelled", "用户取消目录选择", null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.error("pick_tree_failed", "未获取到目录 URI", null)
            return
        }
        result.success(
            mapOf(
                "uri" to uri.toString(),
            )
        )
    }

    private fun handlePickAudioFileResult(resultCode: Int, data: Intent?) {
        val result = pendingPickers.takeAudio()
        if (result == null) {
            return
        }
        if (resultCode != Activity.RESULT_OK) {
            result.error("cancelled", "用户取消文件选择", null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.error("pick_audio_failed", "未获取到音频文件 URI", null)
            return
        }
        result.success(
            mapOf(
                "identifier" to uri.toString(),
            )
        )
    }

    private fun handleSaveTextFileResult(resultCode: Int, data: Intent?) {
        val request = pendingPickers.takeSave()
        if (request == null) {
            return
        }
        val result = request.result
        if (resultCode != Activity.RESULT_OK) {
            result.error("cancelled", "用户取消文件保存", null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.error("write_failed", "未获取到保存目标 URI", null)
            return
        }
        // Activity result 阶段只返回授权 URI；ContentResolver IO 由后续 SAF 后台调用执行。
        result.success(mapOf("uri" to uri.toString(), "displayName" to request.fileName))
    }

    private fun writePickedDocument(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        val fileName = SafChannelArguments.nonBlank(call.argument<String>("fileName"))
        val bytes = call.argument<ByteArray>("bytes")
        if (uriText.isNullOrBlank() || fileName == null || bytes == null) {
            result.error("invalid_argument", "uri/fileName/bytes 不能为空", null)
            return
        }
        val uri = Uri.parse(uriText)
        if (uri.scheme != "content" || uri.authority.isNullOrBlank()) {
            result.error("invalid_argument", "保存目标必须是有效的 content URI", null)
            return
        }
        SafDocumentWriter.respond(result) {
            // picker 返回 URI 不代表本次创建了该文档，失败时不能自动删除用户文件。
            SafDocumentWriter.write(
                bytes = bytes,
                openOutput = { contentResolver.openOutputStream(uri, "rwt") },
            )
            mapOf(
                "uri" to uri.toString(),
                "displayName" to (queryDisplayName(uri) ?: fileName),
            )
        }
    }

    private fun rejectDestroyed(result: MethodChannel.Result): Boolean {
        if (!destroyed) return false
        result.error("activity_destroyed", "Activity 已销毁", null)
        return true
    }

    private fun queryPickedDisplayName(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        val uri = uriText?.let(Uri::parse)
        if (uri == null || uri.scheme != "content" || uri.authority.isNullOrBlank()) {
            result.error("invalid_argument", "显示名查询需要有效的 content URI", null)
            return
        }
        // 系统 picker 回调只交付 URI；Dart 的第二阶段在共享后台队列查询名称，
        // 无需增加线程或把主线程回调保留为一个后台作业。
        val name = if (call.argument<Boolean>("tree") == true) {
            resolveTreeDisplayName(uri)
        } else {
            queryDisplayName(uri)
        }
        if (!rejectDestroyed(result)) result.success(name)
    }

    private fun persistTreePermission(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        if (uriText.isNullOrBlank()) {
            result.error("invalid_argument", "uri 不能为空", null)
            return
        }
        val uri = Uri.parse(uriText)
        try {
            // 优先申请读写权限，失败后回退只读权限，避免在只读树授权场景直接失败。
            try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            } catch (_: SecurityException) {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            result.success(null)
        } catch (error: SecurityException) {
            result.error("permission_denied", "持久化目录授权失败: ${error.message}", null)
        } catch (error: Exception) {
            result.error("persist_permission_failed", "持久化目录授权失败: ${error.message}", null)
        }
    }

    private fun releaseTreePermission(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        if (uriText.isNullOrBlank()) {
            result.error("invalid_argument", "uri 不能为空", null)
            return
        }
        val uri = Uri.parse(uriText)
        try {
            // 只释放系统实际保留的读写位；只读授权不能假设同时拥有写授权。
            // Dart 已等待使用中的作业完成清理；授权已被系统移除时按幂等成功处理。
            val permission = contentResolver.persistedUriPermissions.firstOrNull { it.uri == uri }
            if (permission != null) {
                var flags = 0
                if (permission.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (permission.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                if (flags != 0) contentResolver.releasePersistableUriPermission(uri, flags)
            }
        } catch (error: Exception) {
            result.error("release_permission_failed", "释放目录授权失败: ${error.message}", null)
            return
        }
        // 回复不属于文件操作，回复失败不能导致再次回复或重试撤权。
        if (!rejectDestroyed(result)) result.success(null)
    }

    private fun listPersistedTrees(result: MethodChannel.Result) {
        try {
            val trees =
                contentResolver.persistedUriPermissions.map { permission ->
                    mapOf(
                        "uri" to permission.uri.toString(),
                        "displayName" to resolveTreeDisplayName(permission.uri),
                        "persistedTimeMs" to permission.persistedTime,
                        "readable" to permission.isReadPermission,
                        "writable" to permission.isWritePermission,
                    )
                }
            result.success(trees)
        } catch (error: Exception) {
            result.error("list_persisted_failed", "获取持久授权目录失败: ${error.message}", null)
        }
    }

    internal fun openDirectory(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        if (uriText.isNullOrBlank()) {
            result.error("invalid_argument", "uri不能为空", null)
            return
        }
        val treeUri = Uri.parse(uriText)
        val session = try {
            // 传入 uri 可能是树根，也可能是子目录文档。枚举子目录必须用"当前目录"的文档 id：
            // getTreeDocumentId() 对子目录文档 URI 也只会返回树根 id，会让枚举子目录退化成
            // 再枚举一次树根，子目录永远进不去（递归扫描失效，且不产生任何错误）。
            val currentDocumentId =
                SafTreeEntries.currentDocumentId(treeUri.pathSegments)
                    ?: DocumentsContract.getTreeDocumentId(treeUri)
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, currentDocumentId)
            directorySessions.open {
                val cursor = contentResolver.query(
                    childrenUri,
                    arrayOf(
                        Document.COLUMN_DOCUMENT_ID,
                        Document.COLUMN_DISPLAY_NAME,
                        Document.COLUMN_MIME_TYPE,
                        Document.COLUMN_SIZE,
                        Document.COLUMN_LAST_MODIFIED,
                    ),
                    null,
                    null,
                    "${Document.COLUMN_DISPLAY_NAME} ASC",
                ) ?: throw IllegalStateException("provider未返回目录cursor")
                try {
                    AndroidSafDirectoryCursor(treeUri, cursor)
                } catch (failure: Throwable) {
                    cursor.close()
                    throw failure
                }
            }
        } catch (error: SecurityException) {
            result.error("permission_denied", "列举目录失败，权限不足: ${error.message}", null)
            return
        } catch (error: FileNotFoundException) {
            result.error("file_not_found", "列举目录失败，目录不存在: ${error.message}", null)
            return
        } catch (error: Exception) {
            result.error("list_children_failed", "列举目录失败: ${error.message}", null)
            return
        }
        if (!directorySessions.publish(session) { result.success(session) }) {
            result.error("activity_destroyed", "目录会话因Activity销毁而结束", null)
        }
    }

    private fun nextDirectoryChunk(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Number>("session")?.toLong()
        val limit = call.argument<Int>("limit") ?: 128
        if (id == null || limit !in 1..512) {
            result.error("invalid_argument", "会话或分块上限非法", null)
            return
        }
        val chunk = try {
            directorySessions.next(id, limit)
        } catch (error: Exception) {
            result.error("list_children_failed", "目录读取失败: ${error.message}", null)
            return
        }
        try {
            result.success(chunk)
        } catch (replyFailure: Throwable) {
            directorySessions.close(id)
            throw replyFailure
        }
    }

    private fun closeDirectory(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Number>("session")?.toLong()
        if (id == null) {
            result.error("invalid_argument", "目录会话非法", null)
            return
        }
        directorySessions.close(id)
        result.success(null)
    }

    private fun readContentBytes(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        if (uriText.isNullOrBlank()) {
            result.error("invalid_argument", "uri 不能为空", null)
            return
        }
        val maxBytes = call.argument<Int>("maxBytes") ?: DEFAULT_SAF_CONTENT_MAX_BYTES
        if (maxBytes <= 0) {
            result.error("invalid_argument", "maxBytes 必须大于 0", null)
            return
        }
        SafContentReader.read(result, maxBytes) {
            contentResolver.openInputStream(Uri.parse(uriText))
        }
    }

    internal fun writeDocument(call: MethodCall, result: MethodChannel.Result) {
        val treeUriText = call.argument<String>("treeUri")
        val displayName = call.argument<String>("displayName")
        val mimeType = call.argument<String>("mimeType")
        val bytes = call.argument<ByteArray>("bytes")
        // Dart 侧只传"相对授权树的目录名"，这里不接受任何外部 document id，
        // 因此写回永远落在用户授权的子树内。
        val rawSegments = call.argument<List<Any?>>("directorySegments")
        if (treeUriText.isNullOrBlank() || displayName.isNullOrBlank() ||
            !SafTreeEntries.isSafeSegment(displayName) || mimeType.isNullOrBlank() || bytes == null) {
            result.error("invalid_argument", "treeUri/displayName/mimeType/bytes 不能为空", null)
            return
        }
        val directorySegments =
            SafTreeEntries.normalizeSegments(rawSegments?.map { it?.toString() ?: "" })
        if (directorySegments == null) {
            result.error("invalid_argument", "directorySegments 含非法目录段", null)
            return
        }

        val treeUri = Uri.parse(treeUriText)
        if (treeUri.scheme != "content" || treeUri.authority.isNullOrBlank()) {
            result.error("invalid_argument", "treeUri 必须是有效的授权目录 URI", null)
            return
        }
        SafDocumentWriter.respond(result) {
            // 选中子目录时从该文档开始定位，不能把 tree/document URI 重新解释为树根。
            // 查询故障、同名歧义或文件/目录冲突均停止，不能当作“不存在”创建另一个目标。
            val resolved = SafTreeDocumentResolver(
                AndroidSafTreeDocumentGateway(contentResolver, treeUri),
            ).resolve(treeUri.pathSegments, directorySegments, displayName, mimeType)
            val resolvedUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, resolved.documentId)

            // 歌词保存必须由原生侧一次完成“定位/创建/写入”，避免拆分调用在
            // 创建成功、写入失败时留下半成品文件。
            SafDocumentWriter.write(
                bytes = bytes,
                openOutput = { contentResolver.openOutputStream(resolvedUri, "rwt") },
                cleanupCreated = if (resolved.created) {
                    {
                        if (!DocumentsContract.deleteDocument(contentResolver, resolvedUri)) {
                            throw IOException("清理本次新建文档失败")
                        }
                    }
                } else null,
            )
            mapOf(
                "uri" to resolvedUri.toString(),
                "displayName" to (queryDisplayName(resolvedUri) ?: displayName),
            )
        }
    }

    private fun resolveTreeDisplayName(treeUri: Uri): String? {
        return try {
            val documentUri =
                DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    DocumentsContract.getTreeDocumentId(treeUri),
                )
            queryDisplayName(documentUri)
        } catch (_: Exception) {
            treeUri.lastPathSegment
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) {
                    return@use null
                }
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0 && !cursor.isNull(index)) {
                    return@use cursor.getString(index)
                }
                null
            }
                ?: contentResolver.query(
                    uri,
                    arrayOf(Document.COLUMN_DISPLAY_NAME),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (!cursor.moveToFirst()) {
                        return@use null
                    }
                    val index = cursor.getColumnIndex(Document.COLUMN_DISPLAY_NAME)
                    if (index >= 0 && !cursor.isNull(index)) {
                        cursor.getString(index)
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    private fun tryApplyInitialUri(intent: Intent, initialDirectory: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || initialDirectory.isNullOrBlank()) {
            return
        }
        val initialUri =
            when {
                initialDirectory.startsWith("content://") ||
                    initialDirectory.startsWith("file://") -> Uri.parse(initialDirectory)
                else -> Uri.fromFile(File(initialDirectory))
            }
        intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, initialUri)
    }

}
