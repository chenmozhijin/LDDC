package com.cmzj.lddc

import java.io.IOException
import org.junit.Assert.*
import org.junit.Test

class SafTreeDocumentResolverTest {
    private val directoryMime = "vnd.android.document/directory"

    @Test
    fun selectedSubdirectoryIsTheWriteRoot() {
        val gateway = FakeGateway()
        gateway.rows["primary:Music/Chosen"] = sequenceOf(file("chosen-target", "song.lrc"))
        gateway.rows["primary:Music"] = sequenceOf(file("wrong-target", "song.lrc"))
        val pathSegments = listOf("tree", "primary:Music", "document", "primary:Music/Chosen")
        val result = SafTreeDocumentResolver(gateway).resolve(pathSegments, emptyList(), "song.lrc", "text/plain")
        assertEquals(ResolvedSafTreeDocument("chosen-target", created = false), result)
        assertEquals(listOf("primary:Music/Chosen"), gateway.queried)
        assertTrue(gateway.created.isEmpty())
        assertEquals(0, gateway.openCursors)
    }

    @Test
    fun writeRootRejectsMalformedUriShapesInsteadOfFallingBack() {
        assertEquals("root", SafTreeEntries.saveRootDocumentId(listOf("tree", "root")))
        val gateway = FakeGateway()
        for (segments in listOf(
            emptyList(), listOf("tree"), listOf("tree", ""), listOf("document", "root"),
            listOf("tree", "root", "document", ""),
            listOf("tree", "root", "children", "child"),
            listOf("tree", "root", "document", "child", "children"),
            listOf("tree", "root\u0000other"),
        )) {
            assertNull("非法路径不能退回根目录: $segments", SafTreeEntries.saveRootDocumentId(segments))
            assertThrows(IllegalArgumentException::class.java) {
                SafTreeDocumentResolver(gateway).resolve(segments, emptyList(), "song.lrc", "text/plain")
            }
        }
        assertTrue(gateway.queried.isEmpty())
    }

    @Test
    fun directoryNamesWithOuterSpacesRemainExact() {
        val gateway = FakeGateway()
        gateway.rows["root"] = sequenceOf(
            SafTreeDocumentEntry("other", "Album", directoryMime),
            SafTreeDocumentEntry("exact", " Album ", directoryMime),
        )
        gateway.rows["exact"] = sequenceOf(file("lyrics", " song.lrc "))
        val result = SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), listOf(" Album "), " song.lrc ", "text/plain")
        assertEquals("lyrics", result.documentId)
        assertEquals(listOf("root", "exact"), gateway.queried)
        assertTrue(gateway.created.isEmpty())
        assertEquals(2, gateway.closedCursors)
    }

    @Test
    fun missingDirectoriesAreCreatedOnceUnderTheSelectedRoot() {
        val gateway = FakeGateway()
        val result = SafTreeDocumentResolver(gateway).resolve(listOf("tree", "chosen"), listOf(" Album ", "Disc"), "song.lrc", "text/plain")
        assertEquals(listOf(
            Creation("chosen", directoryMime, " Album "),
            Creation("created-1", directoryMime, "Disc"),
            Creation("created-2", "text/plain", "song.lrc"),
        ), gateway.created)
        assertEquals(ResolvedSafTreeDocument("created-3", created = true), result)
        assertEquals(1, gateway.peakCursors)
        assertEquals(0, gateway.openCursors)
    }

    @Test
    fun permissionFailureIsPreservedAndNeverCreatesAReplacement() {
        val failure = SecurityException("授权被撤销")
        val gateway = FakeGateway().apply { queryFailure = failure }
        val caught = assertThrows(SecurityException::class.java) {
            SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain")
        }
        assertSame(failure, caught)
        assertTrue(gateway.created.isEmpty())
    }

    @Test
    fun queryIterationFailureClosesCursorAndNeverCreatesAReplacement() {
        val failure = IOException("provider 读取到一半失败")
        val gateway = FakeGateway().apply {
            rows["root"] = sequenceOf(file("unrelated", "other.lrc"), file("lyrics", "song.lrc"))
            iterationFailure = failure
        }
        val caught = assertThrows(IOException::class.java) {
            SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain")
        }
        assertSame(failure, caught)
        assertEquals(1, gateway.closedCursors)
        assertEquals(0, gateway.openCursors)
        assertTrue(gateway.created.isEmpty())
    }

    @Test
    fun directoryWithTheTargetFileNameIsAConflict() {
        val gateway = FakeGateway()
        gateway.rows["root"] = sequenceOf(SafTreeDocumentEntry("directory", "song.lrc", directoryMime))
        assertThrows(IOException::class.java) {
            SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain")
        }
        assertTrue(gateway.created.isEmpty())
        assertEquals(0, gateway.openCursors)
    }

    @Test
    fun fileWithTheTargetDirectoryNameIsAConflict() {
        val gateway = FakeGateway()
        gateway.rows["root"] = sequenceOf(file("file", "Album"))
        assertThrows(IOException::class.java) {
            SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), listOf("Album"), "song.lrc", "text/plain")
        }
        assertTrue(gateway.created.isEmpty())
        assertEquals(listOf("root"), gateway.queried)
    }

    @Test
    fun ambiguousNamesFailInsteadOfOverwritingAnArbitraryDocument() {
        val gateway = FakeGateway()
        gateway.rows["root"] = sequenceOf(file("one", "song.lrc"), file("two", "song.lrc"))
        assertThrows(IOException::class.java) {
            SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain")
        }
        assertTrue(gateway.created.isEmpty())
        assertEquals(1, gateway.closedCursors)
    }

    @Test
    fun malformedRowsCannotBeInterpretedAsAnEmptyDirectory() {
        for (row in listOf(
            SafTreeDocumentEntry(null, "song.lrc", "text/plain"),
            SafTreeDocumentEntry("id", null, "text/plain"),
            SafTreeDocumentEntry("id", "song.lrc", null),
        )) {
            val gateway = FakeGateway()
            gateway.rows["root"] = sequenceOf(row)
            assertThrows(IOException::class.java) {
                SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain")
            }
            assertTrue(gateway.created.isEmpty())
            assertEquals(0, gateway.openCursors)
        }
    }

    @Test
    fun invalidNamesFailBeforeAnyProviderCall() {
        val gateway = FakeGateway()
        for (name in listOf("", " ", ".", "..", "a/b", "a\\b", "a\u0000b")) {
            assertThrows(IllegalArgumentException::class.java) {
                SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), emptyList(), name, "text/plain")
            }
            assertThrows(IllegalArgumentException::class.java) {
                SafTreeDocumentResolver(gateway).resolve(listOf("tree", "root"), listOf(name), "song.lrc", "text/plain")
            }
        }
        assertTrue(gateway.queried.isEmpty())
        assertTrue(gateway.created.isEmpty())
    }

    @Test
    fun largeDirectoryUsesOneCursorAndKeepsNoDirectoryCache() {
        val gateway = FakeGateway()
        gateway.rows["root"] = sequence {
            repeat(10000) { yield(file("id-$it", "$it.lrc")) }
            yield(file("lyrics", "song.lrc"))
        }
        val resolver = SafTreeDocumentResolver(gateway)
        assertEquals("lyrics", resolver.resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain").documentId)
        // 第二次读取应看见外部删除后的状态；解析器不保留第一次的整目录名称快照。
        gateway.rows["root"] = emptySequence()
        assertTrue(resolver.resolve(listOf("tree", "root"), emptyList(), "song.lrc", "text/plain").created)
        assertEquals(1, gateway.peakCursors)
        assertEquals(2, gateway.closedCursors)
        assertEquals(0, gateway.openCursors)
    }

    private fun file(id: String, name: String) = SafTreeDocumentEntry(id, name, "text/plain")

    private data class Creation(val parentId: String, val mimeType: String, val displayName: String)

    private class FakeGateway : SafTreeDocumentGateway {
        val rows = mutableMapOf<String, Sequence<SafTreeDocumentEntry>>()
        val queried = mutableListOf<String>()
        val created = mutableListOf<Creation>()
        var queryFailure: RuntimeException? = null
        var iterationFailure: IOException? = null
        var openCursors = 0
        var closedCursors = 0
        var peakCursors = 0

        override fun queryChildren(parentDocumentId: String): SafTreeDocumentCursor {
            queried.add(parentDocumentId)
            queryFailure?.let { throw it }
            val iterator = (rows[parentDocumentId] ?: emptySequence()).iterator()
            openCursors++
            peakCursors = maxOf(peakCursors, openCursors)
            return object : SafTreeDocumentCursor {
                var read = 0
                override fun next(): SafTreeDocumentEntry? {
                    if (read++ == 1) iterationFailure?.let { throw it }
                    return if (iterator.hasNext()) iterator.next() else null
                }
                override fun close() {
                    openCursors--
                    closedCursors++
                }
            }
        }

        override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
            created.add(Creation(parentDocumentId, mimeType, displayName))
            return "created-${created.size}"
        }
    }
}
