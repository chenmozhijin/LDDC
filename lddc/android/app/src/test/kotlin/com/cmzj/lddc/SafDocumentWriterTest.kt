package com.cmzj.lddc

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SafDocumentWriterTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test
    fun successWritesFlushesAndClosesWithoutCleanup() {
        val output = RecordingOutput()
        var cleaned = false
        val bytes = "歌词".toByteArray(Charsets.UTF_8)
        SafDocumentWriter.write(bytes, { output }, { cleaned = true })
        assertArrayEquals(bytes, output.bytes.toByteArray())
        assertEquals(listOf("write", "flush", "close"), output.events)
        assertFalse(cleaned)
    }

    @Test
    fun nullOutputIsAWriteFailureAndCleansOnlyTheProvidedNewTarget() {
        var cleanupCalls = 0
        assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { null }, { cleanupCalls++ })
        }
        assertEquals(1, cleanupCalls)
    }

    @Test
    fun openFailurePreservesTheOriginalExceptionAndCleansNewTarget() {
        val failure = SecurityException("provider 拒绝写入")
        var cleanupCalls = 0
        val caught = assertThrows(SecurityException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { throw failure }, { cleanupCalls++ })
        }
        assertSame(failure, caught)
        assertEquals(1, cleanupCalls)
    }

    @Test
    fun partialWriteFailureClosesBeforeCleaningTheNewTarget() {
        val failure = IOException("写入中断")
        val output = RecordingOutput(writeFailure = failure)
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1, 2, 3), { output }, { output.events.add("cleanup") })
        }
        assertSame(failure, caught)
        assertEquals(listOf("write", "close", "cleanup"), output.events)
        assertArrayEquals(byteArrayOf(1), output.bytes.toByteArray())
    }

    @Test
    fun flushFailureIsNotReportedAsSuccessfulWrite() {
        val failure = IOException("flush 失败")
        val output = RecordingOutput(flushFailure = failure)
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { output }, { output.events.add("cleanup") })
        }
        assertSame(failure, caught)
        assertEquals(listOf("write", "flush", "close", "cleanup"), output.events)
    }

    @Test
    fun closeFailureIsNotReportedAsSuccessfulWrite() {
        val failure = IOException("关闭输出流失败")
        val output = RecordingOutput(closeFailure = failure)
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { output }, { output.events.add("cleanup") })
        }
        assertSame(failure, caught)
        assertEquals(listOf("write", "flush", "close", "cleanup"), output.events)
    }

    @Test
    fun existingDocumentFailureLeavesTheDocumentAndDoesNotPretendToRestoreIt() {
        val document = temporary.newFile("existing.lrc").apply { writeText("OLD") }
        val failure = IOException("磁盘写到一半失败")
        var closed = false
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(78, 69, 87), {
                val output = FileOutputStream(document)
                object : OutputStream() {
                    override fun write(value: Int) {
                        output.write(value)
                        throw failure
                    }
                    override fun close() { output.close(); closed = true }
                }
            })
        }
        assertSame(failure, caught)
        assertTrue(closed)
        assertTrue(document.isFile)
        assertEquals("N", document.readText())
        assertEquals(listOf("existing.lrc"), temporary.root.list()?.toList())
    }

    @Test
    fun ownedNewDocumentIsRemovedAfterItsOutputIsClosed() {
        val document = File(temporary.root, "new.lrc")
        val failure = IOException("新文档写入中断")
        var closed = false
        assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1, 2), {
                val output = FileOutputStream(document)
                object : OutputStream() {
                    override fun write(value: Int) { output.write(value); throw failure }
                    override fun close() { output.close(); closed = true }
                }
            }, {
                assertTrue(closed)
                assertTrue(document.delete())
            })
        }
        assertFalse(document.exists())
    }

    @Test
    fun cleanupFailureDoesNotReplaceTheWriteFailure() {
        val failure = IOException("原始写入错误")
        val cleanupFailure = SecurityException("清理时权限失效")
        val output = RecordingOutput(writeFailure = failure)
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { output }, { throw cleanupFailure })
        }
        assertSame(failure, caught)
        assertEquals(listOf(cleanupFailure), caught.suppressed.toList())
        assertEquals(1, output.events.count { it == "close" })
    }

    @Test
    fun writeCloseAndCleanupErrorsPreserveTheFirstFailure() {
        val failure = IOException("写入错误")
        val closeFailure = IOException("关闭错误")
        val cleanupFailure = IOException("清理错误")
        val output = RecordingOutput(writeFailure = failure, closeFailure = closeFailure)
        val caught = assertThrows(IOException::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { output }, { throw cleanupFailure })
        }
        assertSame(failure, caught)
        assertEquals(listOf(closeFailure, cleanupFailure), caught.suppressed.toList())
    }

    @Test
    fun programmingErrorStillClosesAndCleansWithoutBecomingAnIoException() {
        val failure = AssertionError("受控内部错误")
        val output = RecordingOutput(writeFailure = failure)
        var cleanupCalls = 0
        val caught = assertThrows(AssertionError::class.java) {
            SafDocumentWriter.write(byteArrayOf(1), { output }, { cleanupCalls++ })
        }
        assertSame(failure, caught)
        assertEquals(1, cleanupCalls)
        assertEquals(listOf("write", "close"), output.events)
    }

    @Test
    fun nativeErrorsKeepStableMethodChannelCodes() {
        for ((error, code) in listOf(
            SecurityException() to "permission_denied",
            FileNotFoundException() to "file_not_found",
            IllegalArgumentException() to "invalid_argument",
            IOException() to "write_failed",
            IllegalStateException() to "write_failed",
        )) {
            assertEquals(code, SafDocumentWriter.errorCode(error))
        }
    }

    @Test
    fun successfulWriteIsNotDeletedOrRepliedTwiceWhenSuccessReplyThrows() {
        val output = RecordingOutput()
        val replyFailure = IllegalStateException("通道已经关闭")
        var successCalls = 0
        var errorCalls = 0
        var cleanupCalls = 0
        val result = object : MethodChannel.Result {
            override fun success(value: Any?) { successCalls++; throw replyFailure }
            override fun error(code: String, message: String?, details: Any?) { errorCalls++ }
            override fun notImplemented() { fail("保存不能变成未实现回复") }
        }
        val caught = assertThrows(IllegalStateException::class.java) {
            SafDocumentWriter.respond(result) {
                SafDocumentWriter.write(byteArrayOf(1, 2), { output }, { cleanupCalls++ })
                mapOf("uri" to "content://fixture/document/new")
            }
        }
        assertSame(replyFailure, caught)
        assertEquals(1, successCalls)
        assertEquals(0, errorCalls)
        assertEquals(0, cleanupCalls)
        assertArrayEquals(byteArrayOf(1, 2), output.bytes.toByteArray())
        assertEquals(listOf("write", "flush", "close"), output.events)
    }

    @Test
    fun failedWriteGetsOneErrorReplyEvenWhenErrorReplyThrows() {
        val writeFailure = SecurityException("provider 权限不足")
        val replyFailure = IllegalStateException("错误回复失败")
        val output = RecordingOutput(writeFailure = writeFailure)
        var successCalls = 0
        var errorCalls = 0
        var cleanupCalls = 0
        val result = object : MethodChannel.Result {
            override fun success(value: Any?) { successCalls++ }
            override fun error(code: String, message: String?, details: Any?) {
                errorCalls++
                assertEquals("permission_denied", code)
                throw replyFailure
            }
            override fun notImplemented() { fail("保存不能变成未实现回复") }
        }
        val caught = assertThrows(IllegalStateException::class.java) {
            SafDocumentWriter.respond(result) {
                SafDocumentWriter.write(byteArrayOf(1), { output }, { cleanupCalls++ })
            }
        }
        assertSame(replyFailure, caught)
        assertEquals(0, successCalls)
        assertEquals(1, errorCalls)
        assertEquals(1, cleanupCalls)
        assertEquals(listOf("write", "close"), output.events)
    }

    @Test
    fun internalErrorKeepsItsTypeAndDoesNotBecomeAProviderFailureReply() {
        val failure = AssertionError("内部错误不能伪装成普通保存失败")
        val result = RecordingMethodResult()
        val caught = assertThrows(AssertionError::class.java) {
            SafDocumentWriter.respond(result) { throw failure }
        }
        assertSame(failure, caught)
        assertNull(result.errorCode)
        assertNull(result.successValue)
    }

    private class RecordingOutput(
        val writeFailure: Throwable? = null,
        val flushFailure: IOException? = null,
        val closeFailure: IOException? = null,
    ) : OutputStream() {
        val bytes = ByteArrayOutputStream()
        val events = mutableListOf<String>()
        override fun write(value: Int) { bytes.write(value) }
        override fun write(data: ByteArray, offset: Int, count: Int) {
            events.add("write")
            if (writeFailure != null) {
                if (count > 0) bytes.write(data[offset].toInt())
                throw writeFailure
            }
            bytes.write(data, offset, count)
        }
        override fun flush() { events.add("flush"); flushFailure?.let { throw it } }
        override fun close() { events.add("close"); closeFailure?.let { throw it } }
    }
}
