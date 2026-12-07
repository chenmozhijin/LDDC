package com.cmzj.lddc

import java.util.concurrent.Executor

/** 一次provider查询的游标，只允许顺序读取有界分块。 */
internal interface SafDirectoryCursor : AutoCloseable {
    fun readChunk(limit: Int): List<Map<String, Any?>>?
}

internal class SafDirectoryClosedException : IllegalStateException("目录会话已关闭")

/**
 * 管理当前Activity的目录会话。锁只保护所有权，不覆盖可能阻塞的provider读取。
 * 销毁时把空闲游标交给后台关闭，在途游标由读取退出的 finally 关闭。
 */
internal class SafDirectorySessionRegistry {
    private class Entry(val cursor: SafDirectoryCursor) {
        var reading = false
        var closing = false
    }

    private val sessions = mutableMapOf<Long, Entry>()
    private var terminated = false
    private var nextId = 1L
    private var closingCount = 0

    fun open(create: () -> SafDirectoryCursor): Long {
        synchronized(this) { if (terminated) throw SafDirectoryClosedException() }
        val cursor = create()
        val id = synchronized(this) {
            if (terminated) null else nextId++.also { sessions[it] = Entry(cursor) }
        }
        if (id == null) {
            cursor.close()
            throw SafDirectoryClosedException()
        }
        return id
    }

    fun next(id: Long, limit: Int): List<Map<String, Any?>>? {
        require(limit in 1..512) { "目录分块上限必须为1至512" }
        val entry = synchronized(this) {
            val current = sessions[id] ?: throw SafDirectoryClosedException()
            check(!current.reading) { "同一个目录会话不能并发读取" }
            current.reading = true
            current
        }
        var failure: Throwable? = null
        try {
            val chunk = entry.cursor.readChunk(limit)
            synchronized(this) { if (entry.closing) throw SafDirectoryClosedException() }
            if (chunk == null) close(id)
            return chunk
        } catch (error: Throwable) {
            failure = error
            close(id)
            throw error
        } finally {
            val release = synchronized(this) {
                entry.reading = false
                entry.closing
            }
            if (release) {
                try {
                    closeEntry(entry)
                } catch (cleanup: Exception) {
                    if (failure == null) throw cleanup
                }
            }
        }
    }

    fun close(id: Long) {
        val entry = synchronized(this) {
            val current = sessions.remove(id) ?: return
            current.closing = true
            closingCount += 1
            if (current.reading) null else current
        }
        if (entry != null) closeEntry(entry)
    }

    fun publish(id: Long, reply: () -> Unit): Boolean {
        try {
            synchronized(this) {
                if (terminated || !sessions.containsKey(id)) return false
                // 只保护短小的会话标识回复，不在锁内执行provider读取或关闭。
                reply()
                return true
            }
        } catch (failure: Throwable) {
            try {
                close(id)
            } catch (_: Exception) {
                // 回复失败是主错误，关闭异常不能改写它，也不再次回复。
            }
            throw failure
        }
    }

    fun closeAll(executor: Executor) {
        val idle = synchronized(this) {
            terminated = true
            val snapshot = sessions.values.toList()
            sessions.clear()
            snapshot.forEach { it.closing = true }
            closingCount += snapshot.size
            snapshot.filterNot { it.reading }
        }
        if (idle.isEmpty()) return
        // 即使没有读取，远程 cursor.close 也会进入 provider 的 Binder 调用。
        // 批次只提交一次，避免 Activity 主线程等待慢提供方释放资源。
        executor.execute {
            for (entry in idle) {
                try {
                    closeEntry(entry)
                } catch (_: Exception) {
                    // 单个cursor关闭失败不能截断其余会话的清理。
                }
            }
        }
    }

    private fun closeEntry(entry: Entry) {
        try {
            entry.cursor.close()
        } finally {
            synchronized(this) { closingCount -= 1 }
        }
    }

    // 等待关闭或读取仍在途的游标都要计入，实际尝试关闭后才归还名额。
    @Synchronized fun count(): Int = sessions.size + closingCount
}
