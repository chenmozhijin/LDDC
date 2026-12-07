package com.cmzj.lddc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.FileNotFoundException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

class SafFileDescriptorChannelHandlerTest {
    @Test
    fun invalidArgumentsAreRejectedBeforeGatewayAccess() {
        val gateway = FakeSafFileDescriptorGateway()
        val handler = SafFileDescriptorChannelHandler(gateway)

        val missingUri = RecordingMethodResult()
        handler.openReadOnly("  ", missingUri)
        assertEquals("invalid_argument", missingUri.errorCode)
        assertTrue(gateway.openCalls.isEmpty())

        val invalidFd = RecordingMethodResult()
        handler.close(-1, invalidFd)
        assertEquals("invalid_argument", invalidFd.errorCode)
        assertTrue(gateway.closedFds.isEmpty())
    }

    @Test
    fun gatewayExceptionsMapToStableMethodChannelErrors() {
        val cases =
            listOf(
                SecurityException("denied") to "permission_denied",
                FileNotFoundException("missing") to "file_not_found",
                IllegalStateException("broken") to "open_fd_failed",
            )
        for ((failure, expectedCode) in cases) {
            val gateway = FakeSafFileDescriptorGateway(openFailure = failure)
            val result = RecordingMethodResult()

            SafFileDescriptorChannelHandler(gateway).openReadWrite(" content://fixture/1 ", result)

            assertEquals(expectedCode, result.errorCode)
            assertEquals(listOf("content://fixture/1" to "rw"), gateway.openCalls)
        }
    }

    @Test
    fun nullDescriptorMapsToOpenFailureWithoutRegisteringOwnership() {
        val gateway = FakeSafFileDescriptorGateway(opened = null)
        val handler = SafFileDescriptorChannelHandler(gateway)
        val result = RecordingMethodResult()

        handler.openReadOnly("content://fixture/empty", result)

        assertEquals("open_fd_failed", result.errorCode)
        assertEquals(0, handler.count())
    }

    @Test
    fun successfulOpenAndIdempotentCloseTrackOnlyOwnedDescriptor() {
        val gateway = FakeSafFileDescriptorGateway(OpenedSafFileDescriptor(17, "fixture.mp3"))
        val handler = SafFileDescriptorChannelHandler(gateway)
        val opened = RecordingMethodResult()

        handler.openReadOnly("content://fixture/audio", opened)

        @Suppress("UNCHECKED_CAST")
        val payload = opened.successValue as Map<String, Any?>
        assertEquals(17, payload["fd"])
        assertEquals("fixture.mp3", payload["nameHint"])
        assertEquals(1, handler.count())

        val unknown = RecordingMethodResult()
        handler.close(18, unknown)
        assertNull(unknown.errorCode)
        assertTrue(gateway.closedFds.isEmpty())

        val closed = RecordingMethodResult()
        handler.close(17, closed)
        handler.close(17, RecordingMethodResult())
        assertEquals(listOf(17), gateway.closedFds)
        assertEquals(0, handler.count())
    }

    @Test
    fun duplicateDescriptorFailsAndClosesUnregisteredResultImmediately() {
        val gateway = FakeSafFileDescriptorGateway(OpenedSafFileDescriptor(7, null))
        val handler = SafFileDescriptorChannelHandler(gateway)
        handler.openReadOnly("content://fixture/first", RecordingMethodResult())
        val duplicate = RecordingMethodResult()

        handler.openReadOnly("content://fixture/second", duplicate)

        assertEquals("fd_registry_conflict", duplicate.errorCode)
        assertEquals(listOf(7), gateway.closedFds)
        assertEquals(1, handler.count())
    }

    @Test
    fun destroyedHandlerRejectsNewOpenBeforeAccessingProvider() {
        val gateway = FakeSafFileDescriptorGateway()
        val handler = SafFileDescriptorChannelHandler(gateway)
        handler.closeAll()
        val result = RecordingMethodResult()

        handler.openReadOnly("content://fixture/late", result)

        assertEquals("activity_destroyed", result.errorCode)
        assertTrue(gateway.openCalls.isEmpty())
        assertEquals(0, handler.count())
    }

    @Test
    fun providerOpenFinishingAfterDestroyClosesLateDescriptorWithoutPublishingIt() {
        val openStarted = CountDownLatch(1)
        val finishOpen = CountDownLatch(1)
        val gateway = FakeSafFileDescriptorGateway(OpenedSafFileDescriptor(19, "late.mp3"))
        gateway.beforeOpen = {
            openStarted.countDown()
            check(finishOpen.await(5, TimeUnit.SECONDS)) { "等待释放 provider gate 超时" }
        }
        val handler = SafFileDescriptorChannelHandler(gateway)
        val result = RecordingMethodResult()
        val workerFailure = AtomicReference<Throwable?>()
        val worker = thread {
            try {
                handler.openReadOnly("content://fixture/late", result)
            } catch (failure: Throwable) {
                workerFailure.set(failure)
            }
        }
        try {
            assertTrue("provider 未进入 open", openStarted.await(5, TimeUnit.SECONDS))
            handler.closeAll()
        } finally {
            finishOpen.countDown()
            worker.join(5000)
        }

        assertTrue("后台 open 未结束", !worker.isAlive)
        assertNull(workerFailure.get())
        assertEquals("activity_destroyed", result.errorCode)
        assertNull(result.successValue)
        assertEquals(listOf(19), gateway.closedFds)
        assertEquals(0, handler.count())
        handler.closeAll()
        assertEquals(listOf(19), gateway.closedFds)
    }

    @Test
    fun replyFailureClosesOwnedDescriptorAndDoesNotReplyAgain() {
        val gateway = FakeSafFileDescriptorGateway(OpenedSafFileDescriptor(23, null))
        val handler = SafFileDescriptorChannelHandler(gateway)
        val failure = IllegalStateException("受控成功回复失败")
        var successCalls = 0
        var errorCalls = 0
        val result = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                successCalls += 1
                throw failure
            }
            override fun error(code: String, message: String?, details: Any?) {
                errorCalls += 1
            }
            override fun notImplemented() = error("不应调用")
        }

        val actual = runCatching { handler.openReadOnly("content://fixture/audio", result) }.exceptionOrNull()

        assertTrue(actual === failure)
        assertEquals(1, successCalls)
        assertEquals(0, errorCalls)
        assertEquals(listOf(23), gateway.closedFds)
        assertEquals(0, handler.count())
    }
}

private class FakeSafFileDescriptorGateway(
    private val opened: OpenedSafFileDescriptor? = OpenedSafFileDescriptor(3, null),
    private val openFailure: Exception? = null,
) : SafFileDescriptorGateway {
    val openCalls = mutableListOf<Pair<String, String>>()
    val closedFds = mutableListOf<Int>()
    var beforeOpen: (() -> Unit)? = null

    override fun open(uriText: String, mode: String): OpenedSafFileDescriptor? {
        openCalls.add(uriText to mode)
        beforeOpen?.invoke()
        openFailure?.let { throw it }
        return opened
    }

    override fun close(fd: Int) {
        closedFds.add(fd)
    }
}
