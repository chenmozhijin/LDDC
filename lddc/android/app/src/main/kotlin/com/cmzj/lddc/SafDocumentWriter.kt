package com.cmzj.lddc

import io.flutter.plugin.common.MethodChannel
import java.io.FileNotFoundException
import java.io.IOException
import java.io.OutputStream

/**
 * 两个 SAF 保存入口共用普通输出流写入，只写新内容，不读取旧文档或创建备份。
 * cleanupCreated 仅由能确认本次创建文档的调用方提供，picker/已有文档不提供清理回调。
 */
internal object SafDocumentWriter {
    /** 回复异常只属于通道；不能重新解释成文件失败并再次回复。 */
    fun respond(result: MethodChannel.Result, operation: () -> Any?) {
        val value = try {
            operation()
        } catch (error: Exception) {
            result.error(errorCode(error), "写入文件失败: ${error.message}", null)
            return
        }
        result.success(value)
    }

    fun write(
        bytes: ByteArray,
        openOutput: () -> OutputStream?,
        cleanupCreated: (() -> Unit)? = null,
    ) {
        try {
            val output = openOutput() ?: throw IOException("provider 未返回输出流")
            output.use {
                it.write(bytes)
                it.flush()
            }
        } catch (error: Throwable) {
            // 写入/flush/close 都完成后才算成功；失败清理不能遮盖原始异常和堆栈。
            try {
                cleanupCreated?.invoke()
            } catch (cleanupError: Throwable) {
                if (cleanupError !== error) error.addSuppressed(cleanupError)
            }
            throw error
        }
    }

    fun errorCode(error: Exception): String = when (error) {
        is SecurityException -> "permission_denied"
        is FileNotFoundException -> "file_not_found"
        is IllegalArgumentException -> "invalid_argument"
        else -> "write_failed"
    }
}
