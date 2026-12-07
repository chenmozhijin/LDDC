package com.cmzj.lddc

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.FileNotFoundException
import java.io.IOException

class SafContentReaderTest {
    @Test
    fun exactLimitReturnsAllBytesAfterClose() {
        val payload = ByteArray(8193) { it.toByte() }
        val result = RecordingResult()
        SafContentReader.read(result, payload.size) { input(result, payload) }

        assertEquals(listOf("close", "success"), result.events)
        assertArrayEquals(payload, result.bytes)
    }

    @Test
    fun overLimitAndCloseFailureStillReplyOnceWithOriginalError() {
        val result = RecordingResult()
        // 原入口在关流前发送超限错误，随后关流失败会再发一条读取错误。
        SafContentReader.read(result, 8192) {
            input(result, ByteArray(8193), IOException("关流失败"))
        }

        assertEquals(listOf("close", "file_too_large"), result.events)
        assertEquals("读取文件超过上限: 8192 bytes", result.message)
    }

    @Test
    fun closeFailureAfterReadReturnsOnlyReadError() {
        val result = RecordingResult()
        SafContentReader.read(result, 1) { input(result, byteArrayOf(1), IOException("关流失败")) }

        assertEquals(listOf("close", "read_failed"), result.events)
    }

    @Test
    fun successReplyExceptionIsNotMappedToAnIoError() {
        val failure = IllegalStateException("通道已断开")
        val result = RecordingResult(failure)
        val caught = assertThrows(IllegalStateException::class.java) {
            SafContentReader.read(result, 1) { input(result, byteArrayOf(1)) }
        }

        assertSame(failure, caught)
        assertEquals(listOf("close", "success"), result.events)
    }

    @Test
    fun missingOrInaccessibleInputPreservesErrorCodes() {
        for ((failure, code) in listOf(
            null to "read_failed",
            SecurityException() to "permission_denied",
            FileNotFoundException() to "file_not_found",
        )) {
            val result = RecordingResult()
            SafContentReader.read(result, 1) {
                if (failure != null) throw failure
                null
            }
            assertEquals(listOf(code), result.events)
        }
    }

    private fun input(result: RecordingResult, payload: ByteArray, closeFailure: IOException? = null) =
        object : ByteArrayInputStream(payload) {
            override fun close() {
                result.events.add("close")
                closeFailure?.let { throw it }
            }
        }

    private class RecordingResult(private val replyFailure: RuntimeException? = null) : MethodChannel.Result {
        val events = mutableListOf<String>()
        var bytes: ByteArray? = null
        var message: String? = null

        override fun success(value: Any?) {
            events.add("success")
            replyFailure?.let { throw it }
            bytes = value as ByteArray
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            events.add(errorCode)
            message = errorMessage
        }

        override fun notImplemented() = throw AssertionError("读取必须有明确回复")
    }
}
