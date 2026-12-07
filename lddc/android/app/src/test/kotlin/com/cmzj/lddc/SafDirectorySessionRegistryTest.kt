package com.cmzj.lddc

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

class SafDirectorySessionRegistryTest {
    private val directExecutor = Executor { it.run() }

    @Test
    fun oneOpenReadsSequentialChunksAndClosesAtEnd() {
        val registry = SafDirectorySessionRegistry()
        val cursor = FakeCursor(5)
        var opens = 0
        val id = registry.open { opens += 1; cursor }
        assertEquals(listOf(0, 1), registry.next(id, 2)!!.map { it["id"] })
        assertEquals(listOf(2, 3), registry.next(id, 2)!!.map { it["id"] })
        assertEquals(listOf(4), registry.next(id, 2)!!.map { it["id"] })
        assertNull(registry.next(id, 2))
        assertEquals(1, opens)
        assertEquals(1, cursor.closes)
        assertEquals(0, registry.count())
        registry.close(id)
        assertEquals(1, cursor.closes)
    }

    @Test
    fun earlyCloseReleasesOnlyOwnedCursor() {
        val registry = SafDirectorySessionRegistry()
        val first = FakeCursor(4)
        val second = FakeCursor(2)
        val a = registry.open { first }
        val b = registry.open { second }
        registry.next(a, 1)
        registry.close(a)
        registry.close(a)
        assertEquals(1, first.closes)
        assertEquals(0, second.closes)
        registry.close(b)
    }

    @Test
    fun readFailureClosesAndPreservesOriginalFailureEvenIfCloseFails() {
        val failure = IllegalStateException("受控读取失败")
        val cursor = FakeCursor(1).apply {
            readFailure = failure
            closeFailure = IllegalStateException("受控关闭失败")
        }
        val registry = SafDirectorySessionRegistry()
        val id = registry.open { cursor }
        assertSame(failure, runCatching { registry.next(id, 1) }.exceptionOrNull())
        assertEquals(1, cursor.closes)
        assertEquals(0, registry.count())
    }

    @Test
    fun shutdownDoesNotWaitForBlockedReadAndLateChunkIsRejected() {
        val registry = SafDirectorySessionRegistry()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val cursor = FakeCursor(2).apply {
            beforeRead = {
                started.countDown()
                check(release.await(5, TimeUnit.SECONDS))
            }
        }
        val id = registry.open { cursor }
        val failure = AtomicReference<Throwable?>()
        val worker = thread {
            failure.set(runCatching { registry.next(id, 1) }.exceptionOrNull())
        }
        try {
            assertTrue(started.await(5, TimeUnit.SECONDS))
            registry.closeAll(directExecutor)
            assertEquals(0, cursor.closes)
            assertEquals(1, registry.count())
        } finally {
            release.countDown()
            worker.join(5000)
        }
        assertFalse(worker.isAlive)
        assertTrue(failure.get() is SafDirectoryClosedException)
        assertEquals(1, cursor.closes)
        assertEquals(0, registry.count())
    }

    @Test
    fun openFinishingAfterShutdownClosesCursorAndRejectsSession() {
        val registry = SafDirectorySessionRegistry()
        val cursor = FakeCursor(1)
        val failure = runCatching {
            registry.open { registry.closeAll(directExecutor); cursor }
        }.exceptionOrNull()
        assertTrue(failure is SafDirectoryClosedException)
        assertEquals(1, cursor.closes)
        var opened = false
        assertTrue(runCatching { registry.open { opened = true; FakeCursor(1) } }.exceptionOrNull() is SafDirectoryClosedException)
        assertFalse(opened)
    }

    @Test
    fun shutdownQueuesIdleCursorsOnceAndCountsThemUntilClosed() {
        val registry = SafDirectorySessionRegistry()
        val tasks = ArrayDeque<Runnable>()
        val executor = Executor { tasks.addLast(it) }
        val first = FakeCursor(1).apply { closeFailure = IllegalStateException("关闭失败") }
        val second = FakeCursor(1)
        val firstId = registry.open { first }
        registry.open { second }
        // 模拟后台还没接到任务。会话应立即失效，排队的游标仍占用资源计数。
        registry.closeAll(executor)
        registry.closeAll(executor)
        assertFalse(registry.publish(firstId) { fail("销毁后不能再发布会话") })
        assertEquals(2, registry.count())
        assertEquals(0, first.closes)
        assertEquals(0, second.closes)
        assertEquals(1, tasks.size)
        tasks.removeFirst().run()
        assertEquals(1, first.closes)
        assertEquals(1, second.closes)
        assertEquals(0, registry.count())
    }

    @Test
    fun publicationFailureClosesAndKeepsOriginalReplyFailure() {
        val registry = SafDirectorySessionRegistry()
        val cursor = FakeCursor(1).apply { closeFailure = IllegalStateException("清理失败") }
        val id = registry.open { cursor }
        val failure = IllegalStateException("回复失败")
        assertSame(failure, runCatching { registry.publish(id) { throw failure } }.exceptionOrNull())
        assertEquals(1, cursor.closes)
        assertEquals(0, registry.count())
    }

    @Test
    fun sessionClosedBeforePublicationIsNotPublished() {
        val registry = SafDirectorySessionRegistry()
        val cursor = FakeCursor(1)
        val id = registry.open { cursor }
        registry.closeAll(directExecutor)
        var published = false
        assertFalse(registry.publish(id) { published = true })
        assertFalse(published)
        assertEquals(1, cursor.closes)
    }

    @Test
    fun invalidLimitDoesNotConsumeCursor() {
        val registry = SafDirectorySessionRegistry()
        val cursor = FakeCursor(1)
        val id = registry.open { cursor }
        assertTrue(runCatching { registry.next(id, 513) }.exceptionOrNull() is IllegalArgumentException)
        assertEquals(0, cursor.position)
        registry.close(id)
    }

    private class FakeCursor(private val total: Int) : SafDirectoryCursor {
        var position = 0
        var closes = 0
        var readFailure: Exception? = null
        var closeFailure: Exception? = null
        var beforeRead: (() -> Unit)? = null
        override fun readChunk(limit: Int): List<Map<String, Any?>>? {
            beforeRead?.invoke()
            readFailure?.let { throw it }
            if (position == total) return null
            return List(minOf(limit, total - position)) { mapOf("id" to position++) }
        }
        override fun close() {
            closes += 1
            closeFailure?.let { throw it }
        }
    }
}
