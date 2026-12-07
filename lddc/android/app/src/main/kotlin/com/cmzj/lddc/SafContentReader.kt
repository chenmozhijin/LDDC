package com.cmzj.lddc

import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream

internal object SafContentReader {
    fun read(result: MethodChannel.Result, maxBytes: Int, openInput: () -> InputStream?) {
        val bytes = try {
            openInput()?.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                var remaining = maxBytes
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    // 先结束读取并关闭输入流，再回复超限。关闭时也出错则保留最初的超限原因。
                    if (count > remaining) throw ContentTooLarge(maxBytes)
                    output.write(buffer, 0, count)
                    remaining -= count
                }
                output.toByteArray()
            }
        } catch (error: ContentTooLarge) {
            result.error("file_too_large", error.message, null)
            return
        } catch (error: SecurityException) {
            result.error("permission_denied", "读取文件失败，权限不足: ${error.message}", null)
            return
        } catch (error: FileNotFoundException) {
            result.error("file_not_found", "读取文件失败，文件不存在: ${error.message}", null)
            return
        } catch (error: Exception) {
            result.error("read_failed", "读取文件失败: ${error.message}", null)
            return
        }

        // 回复阶段不捕获为读取失败，通道异常不会触发第二次原生回复。
        if (bytes == null) {
            result.error("read_failed", "读取文件失败，输入流为空", null)
        } else {
            result.success(bytes)
        }
    }

    private class ContentTooLarge(maxBytes: Int) : IOException("读取文件超过上限: $maxBytes bytes")
}
