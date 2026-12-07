package com.cmzj.lddc

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Base64
import android.util.Log
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

class DocumentsUiPlatformPocTest {
    companion object {
        private const val NAV_OPEN_LYRICS = "lddc.nav.open_lyrics"
        private const val NAV_LOCAL_MATCH = "lddc.nav.local_match"
        private const val NAV_BATCH_CONVERT = "lddc.nav.batch_convert"
        private const val BATCH_TOGGLE_CONTROLS = "lddc.batch_convert.toggle_controls"
        private const val BATCH_PICK_DIRECTORIES = "lddc.batch_convert.pick_directories"
        private const val BATCH_START = "lddc.batch_convert.start_or_cancel"
        private const val LOCAL_MATCH_START = "lddc.local_match.start_or_cancel"
        private const val NAV_SETTINGS = "lddc.nav.settings"
        private const val RELEASE_TREE = "lddc.settings.release_saf_tree"
        private val EMPTY_ACTIVITY_RESOURCES =
            mapOf("openFdCount" to 0, "pendingPickerCount" to 0, "directorySessionCount" to 0)
        private const val OPEN_SONG_FILE = "lddc.open_lyrics.open_song_file"
        private const val OPEN_LYRICS_PREVIEW = "lddc.open_lyrics.preview"
        private const val CONVERT_OPEN_LYRICS = "lddc.open_lyrics.convert"
        private const val SAVE_LYRICS_FILE = "lddc.open_lyrics.save_file"
        private const val SAVE_LYRICS_TAG = "lddc.open_lyrics.save_tag"
        private const val PICK_TREE = "lddc.local_match.pick_tree"
        private const val SAVE_TAG_SUCCEEDED = "lddc.open_lyrics.notice.saveTagSucceeded"
        private const val SAVE_TAG_FAILED = "lddc.open_lyrics.notice.saveTagFailed"
        private const val CONVERT_FAILED = "lddc.open_lyrics.notice.convertFailed"
        private const val EMBEDDED_LYRICS = "Hello LDDC"
        private const val FIXTURE_DIRECTORY = "LDDCPlatformTest"
        private const val FIXTURE_PROVIDER_TITLE = "LDDC Platform Fixtures"
        private const val TIMEOUT_MS = 15_000L
        private const val RESOURCE_SETTLE_TIMEOUT_MS = 10_000L
        private const val RESOURCE_SAMPLE_INTERVAL_MS = 100L
        private const val RESOURCE_STABLE_SAMPLE_COUNT = 3
        private const val EVIDENCE_LOG_TAG = "LDDC_NATIVE_EVIDENCE"
        private const val EVIDENCE_LOG_PREFIX = "LDDC_EVIDENCE"
        private const val EVIDENCE_LOG_CHUNK_SIZE = 2_400
        private val DOCUMENTS_UI_PACKAGES =
            setOf("com.google.android.documentsui", "com.android.documentsui")
    }

    private lateinit var device: UiDevice
    private lateinit var appPackage: String
    private var scenario: ActivityScenario<MainActivity>? = null
    private var seededAudioUri: Uri? = null
    private var seededExportUri: Uri? = null
    private lateinit var seededAudioName: String
    private lateinit var runId: String
    private lateinit var initialPersistedTreeUris: Set<String>
    private val capabilityEvidence = linkedMapOf<String, MutableList<Map<String, Any?>>>()
    private val artifacts = mutableListOf<Map<String, Any?>>()
    private var hostedSystemAnrDetected = false

    @Before
    fun setUp() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        device = UiDevice.getInstance(instrumentation)
        // 使用 instrumentation 的目标包名，同时支持 CI 默认包和真机专用测试包。
        appPackage = instrumentation.targetContext.packageName
        runId =
            InstrumentationRegistry.getArguments().getString("lddcRunId")
                ?: "local-${UUID.randomUUID()}"
        capabilityEvidence.clear()
        artifacts.clear()
        hostedSystemAnrDetected = false
        initialPersistedTreeUris = persistedTreeUris()
        seededAudioName = "lddc-platform-${UUID.randomUUID().toString().take(8)}.mp3"
        val fixtureBytes =
            instrumentation.context.assets.open("audio_sample.mp3").use { input -> input.readBytes() }
        seededAudioUri = seedFixtureFile(seededAudioName, fixtureBytes)
        // test APK 在 connectedAndroidTest 启动前才安装，DocumentsUI 进程可能仍持有
        // 安装前的 provider 根缓存。只终止系统 Picker 进程让它下次按 PackageManager
        // 和 roots URI 重建状态，不修改应用数据，也不注入任何选择结果。
        DOCUMENTS_UI_PACKAGES.forEach { packageName ->
            device.executeShellCommand("am force-stop $packageName")
        }
        scenario = ActivityScenario.launch(MainActivity::class.java)
        assertTrue("LDDC 未进入前台", waitForLddcForeground())
    }

    @After
    fun tearDown() {
        try {
            scenario?.close()
        } finally {
            callFixtureSeedProvider(
                PlatformFixtureSeedProvider.METHOD_CLEANUP_RUN,
                Bundle().apply { putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId) },
            )
            seededExportUri?.let { uri ->
                // 场景异常退出时仍尽力删除已经由系统保存器创建的测试文件；主流程
                // 会对相同 helper 的返回值做强断言，这里不能用清理异常覆盖原始失败。
                deleteSavedDocument(uri)
            }
            releaseNewPersistedTreePermissions()
        }
    }

    @Test
    fun semanticsIdentifierCanOpenDocumentsUiAndSelectRealAudio() {
        runReported("android_documentsui_select") {
            verifySafFileDescriptorErrorMappings()
            selectSeededAudio()
            recordCapability(
                "filePicker",
                "documentsui_select_audio",
                mapOf("selectedName" to seededAudioName, "uriScheme" to "content"),
            )
            recordCapability("nativeChannels", "flutter_picker_round_trip")
            recordCapability("media", "saf_fd_taglib_read_embedded_lyrics")

            waitForObjectWithBoundedScroll(By.res(CONVERT_OPEN_LYRICS), "Flutter 未暴露歌词转换动作").click()
            waitForEnabledObject(By.res(SAVE_LYRICS_TAG), "歌词转换后写入歌曲标签按钮仍不可用").click()
            waitForSaveTagOutcome()
            recordCapability("media", "saf_read_write_fd_tag_saved")

            // 音频页会在会话期间持有只读 fd。重建 Activity 可直接验证旧实例的
            // onDestroy 是否把 registry 清零，而不是把合法会话 fd 误判为泄漏。
            scenario?.recreate()
            assertTrue("Activity 重建后 LDDC 未恢复", waitForLddcForeground())
            selectSeededAudio()
            recordCapability("media", "saved_tag_reopened_after_activity_recreation")
            recordSelectedArtifact()

            // 第二次打开留下的会话 fd 也必须在场景结束前由 Activity 生命周期释放。
            scenario?.recreate()
            assertTrue("第二次 Activity 重建后 LDDC 未恢复", waitForLddcForeground())
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun selectingAnotherSongDoesNotRetainAndroidFileDescriptors() {
        runReported("android_audio_descriptor_replacement") {
            selectSeededAudio()
            assertEquals(
                "第一首歌曲读取完成后不应残留临时 fd",
                0,
                activityResourceSnapshot()["openFdCount"],
            )

            val nextSongName = "lddc-platform-switch-${UUID.randomUUID().toString().take(8)}.mp3"
            val nextSongBytes = InstrumentationRegistry.getInstrumentation().context.assets
                .open("audio_sample.mp3").use { it.readBytes() }
            seedFixtureFile(nextSongName, nextSongBytes)
            selectSeededAudio(nextSongName)
            // Android picker 保留 URI，TagLib 读取用的 fd 在每次读取后都应关闭。
            assertEquals(
                "连续换歌后仍残留音频 fd",
                0,
                activityResourceSnapshot()["openFdCount"],
            )

            scenario?.recreate()
            assertTrue("重建后的 LDDC 没有恢复", waitForLddcForeground())
            assertEquals(
                "Activity 重建后仍保留已替换歌曲的 fd",
                EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES),
            )
            recordCapability("media", "saf_audio_replacement_kept_fd_count_zero")
        }
    }

    @Test
    fun documentsUiCancellationReturnsToSameFlutterAction() {
        runReported("android_documentsui_cancel") {
            openSongPicker()
            device.pressBack()

            assertTrue("取消后没有返回 LDDC", waitForLddcForeground())
            assertNotNull(
                "取消后打开歌曲动作不可再次发现",
                device.wait(Until.findObject(By.res(OPEN_SONG_FILE)), TIMEOUT_MS),
            )
            recordCapability("filePicker", "documentsui_cancel")
            recordCapability("nativeChannels", "flutter_picker_cancel_round_trip")
        }
    }

    @Test
    fun documentsUiSavesLyricsAndReadsBackRealOutput() {
        runReported("android_documentsui_save") {
            val outputName = "lddc-export-${UUID.randomUUID()}.lrc"
            saveFixtureLyrics(outputName)
            assertTrue("保存后没有返回 LDDC", waitForLddcForeground())
            val output = waitForSavedDocumentFromStore(outputName)
            seededExportUri = output.first
            assertTrue("真实 ACTION_CREATE_DOCUMENT 输出没有歌词正文", output.second.toString(Charsets.UTF_8).contains(EMBEDDED_LYRICS))
            recordArtifact(outputName, output.second)
            recordCapability("filePicker", "documentsui_create_document")
            recordCapability("nativeChannels", "flutter_save_text_round_trip")

            // 打开歌曲后仍持有只读 fd；重建 Activity 后再做最终资源快照，证明保存流程
            // 没有用残留媒体句柄掩盖文件导出结果。
            scenario?.recreate()
            assertTrue("保存后的 Activity 重建没有恢复 LDDC", waitForLddcForeground())
            assertTrue(
                "真实 ACTION_CREATE_DOCUMENT 输出未能通过 DocumentsContract 删除",
                deleteSavedDocument(output.first),
            )
            seededExportUri = null
        }
    }

    @Test
    fun documentsUiReportsProviderWriteDenied() {
        runReported("android_saf_save_permission_denied") {
            val outputName = "lddc-denied-export-${UUID.randomUUID()}.lrc"
            saveFixtureLyrics(outputName)
            waitForAppMessage("fixture_write_denied", "保存失败未显示提供方错误", TIMEOUT_MS)
            val (uri, bytes) = waitForSavedDocumentFromStore(outputName)
            seededExportUri = uri
            assertTrue("被拒绝写入的文档包含意外内容", bytes.isEmpty())
            recordCapability("filePicker", "documentsui_provider_write_denied")
            recordCapability("nativeChannels", "provider_error_reaches_save_notice")
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun documentsUiReportsInterruptedWriteWithPartialOutput() {
        runReported("android_saf_save_interrupted_write") {
            val outputName = "${PlatformFixtureDocumentsProvider.INTERRUPTED_EXPORT}${UUID.randomUUID()}.lrc"
            saveFixtureLyrics(outputName)
            waitForAppMessage("EIO", "保存界面没有显示写入中断", TIMEOUT_MS)
            val (uri, bytes) = waitForSavedDocumentFromStore(outputName)
            seededExportUri = uri
            assertEquals("测试提供方应该在报告 EIO 前写入一个字节", 1, bytes.size)
            recordArtifact(outputName, bytes)
            recordCapability("nativeChannels", "provider_eio_reaches_save_notice")
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun treeSaveDeletesNewFileAndPreservesExistingFileOnNoSpace() {
        runReported("android_saf_tree_write_no_space") {
            val grant = selectFixtureTree()
            assertTrue("目录授权没有写权限", grant.isWritePermission)
            val outputName = "${PlatformFixtureDocumentsProvider.FULL_EXPORT}${UUID.randomUUID()}.lrc"
            val call = MethodCall(
                "writeDocument",
                mapOf(
                    "treeUri" to grant.uri.toString(),
                    "directorySegments" to emptyList<String>(),
                    "displayName" to outputName,
                    "mimeType" to "application/x-lrc",
                    "bytes" to "[00:00.00] Hello LDDC\n".toByteArray(),
                ),
            )
            // 复用 MethodChannel 的生产处理器，像正常的后台队列一样离开 UI 线程做 SAF IO。
            val activity = requireNotNull(scenario).let { current ->
                lateinit var running: MainActivity
                current.onActivity { running = it }
                running
            }
            val newResult = RecordingNativeResult()
            activity.writeDocument(call, newResult)
            assertNoSpaceWriteError(newResult)
            assertNull(
                "失败后留下了本次新建的文件",
                fixtureOutput(outputName).getString(PlatformFixtureSeedProvider.EXTRA_URI),
            )
            recordCapability("nativeChannels", "tree_enospc_deletes_created_document")

            // 由夹具直接准备已有内容，让生产入口仍收到同样的 ENOSPC；回读正文可发现误删或截断。
            val originalBytes = "[00:00.00] Existing lyrics\n".toByteArray()
            val existingUri = seedFixtureFile(outputName, originalBytes)
            val existingResult = RecordingNativeResult()
            activity.writeDocument(call, existingResult)
            assertNoSpaceWriteError(existingResult)
            val (savedUri, bytes) = waitForSavedDocumentFromStore(outputName)
            assertEquals("已有文档 URI 发生变化", existingUri, savedUri)
            assertArrayEquals("写入前报告空间不足时没有保留已有内容", originalBytes, bytes)
            recordCapability("nativeChannels", "tree_enospc_preserves_existing_document")
        }
    }

    private fun assertNoSpaceWriteError(result: RecordingNativeResult) {
        assertEquals("写入未报告失败", "write_failed", result.errorCode)
        assertTrue(
            "错误详情未保留 ENOSPC: ${result.errorMessage}",
            result.errorMessage.orEmpty().contains("ENOSPC"),
        )
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun batchConvertReportsNoSpaceAndCompletesOtherFile() {
        runReported("android_batch_convert_no_space") {
            val suffix = UUID.randomUUID().toString().take(8)
            val failed = "${PlatformFixtureDocumentsProvider.FULL_EXPORT}$suffix"
            val normal = "lddc-batch-normal-$suffix"
            val bytes = "1\n00:00:01,000 --> 00:00:02,000\nHello LDDC\n\n".toByteArray()
            // 夹具按修改时间倒序返回。让故障项排第一，也能验证它没有打断下一项。
            seedFixtureFile("$normal.srt", bytes)
            seedFixtureFile("$failed.srt", bytes)

            waitForObject(By.res(NAV_BATCH_CONVERT), "找不到批量转换导航").click()
            val toggleControls = By.res(BATCH_TOGGLE_CONTROLS)
            waitForObject(toggleControls, "找不到批量转换设置开关").click()
            waitForObjectWithBoundedScroll(
                By.res(BATCH_PICK_DIRECTORIES), "找不到批量转换目录导入",
            ).click()
            val grant = confirmFixtureTreeInDocumentsUi()
            assertTrue("批量转换目录缺少写授权", grant.isWritePermission)
            waitForObjectWithBoundedScroll(
                toggleControls, "选完目录后找不到设置开关", Direction.UP,
            ).click()
            val start = By.res(BATCH_START)
            waitForEnabledObject(start, "扫描后不能开始转换")
            // 导入完成的浮动提示在横屏会挡住底部按钮。按实际提示消失同步后再点击。
            val imported = Regex(
                "(?s).*(?:已从文件夹导入|已從資料夾匯入|Imported 2 lyrics files|フォルダーからインポート|가사 파일을 가져왔습니다|Импортированы файлы).*",
            ).toPattern()
            assertTrue("导入提示没有退出", device.wait(Until.gone(By.desc(imported)), TIMEOUT_MS))
            waitForEnabledObject(start, "扫描后不能开始转换").click()

            // 同批次正常项验证格式与保存目标，ENOSPC 只由失败项实际打开目标后的写入引发。
            val (_, output) = try {
                waitForSavedDocumentFromStore("$normal.lrc")
            } catch (failure: AssertionError) {
                val page = device.findObjects(By.pkg(appPackage))
                    .mapNotNull { it.contentDescription?.replace('\n', ' ') }
                    .filter { it.isNotBlank() }
                    .take(18)
                throw AssertionError("${failure.message}。批量转换界面：$page", failure)
            }
            assertTrue("同批正常项缺少歌词正文", output.toString(Charsets.UTF_8).contains(EMBEDDED_LYRICS))
            assertNull(
                "空间不足后留下了空的转换输出",
                fixtureOutput("$failed.lrc").getString(PlatformFixtureSeedProvider.EXTRA_URI),
            )
            waitForObjectWithBoundedScroll(
                By.descContains("$failed.srt"), "批量转换队列未显示故障源文件",
            )
            waitForAppMessage("ENOSPC", "批量转换队列没有显示空间不足详情", TIMEOUT_MS)
            recordArtifact("$normal.lrc", output)
            recordCapability("nativeChannels", "batch_tree_enospc_reaches_failed_item")
            recordCapability("nativeChannels", "batch_tree_enospc_cleans_failed_output")
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun safWriterResolvesNestedPathsWithOpaqueProviderIds() {
        runReported("android_saf_nested_opaque_paths") {
            val grant = selectFixtureTree()
            assertTrue("目录授权没有写权限", grant.isWritePermission)
            val activity = requireNotNull(scenario).let { current ->
                lateinit var running: MainActivity
                current.onActivity { running = it }
                running
            }
            val modes = listOf(
                "song" to listOf("Album", "Disc 1"),
                "mirror" to listOf("Album", "Disc 1"),
                "specify" to emptyList(),
            )
            val names = listOf(
                "song" to "a.lrc",
                "formatBySong" to "Local.lrc",
                "formatByLyrics" to "Cloud.lrc",
            )
            for ((saveMode, segments) in modes) {
                for ((fileNameMode, displayName) in names) {
                    val relativePath = (segments + displayName).joinToString("/")
                    val bytes = "[$saveMode/$fileNameMode] $relativePath\n".toByteArray()
                    val result = RecordingNativeResult()
                    activity.writeDocument(
                        MethodCall(
                            "writeDocument",
                            mapOf(
                                "treeUri" to grant.uri.toString(),
                                "directorySegments" to segments,
                                "displayName" to displayName,
                                "mimeType" to "application/x-lrc",
                                "bytes" to bytes,
                            ),
                        ),
                        result,
                    )
                    assertNull("SAF 写入失败 ${relativePath}: ${result.errorMessage}", result.errorCode)
                    val response = result.successValue as? Map<*, *>
                    assertNotNull("SAF 写入没有返回成功结果 $relativePath", response)
                    assertEquals(
                        "SAF 返回的文件名不匹配 $relativePath",
                        displayName,
                        response?.get("displayName"),
                    )
                    assertEquals(
                        "SAF 返回的 URI 不是 content URI",
                        "content",
                        Uri.parse(response?.get("uri") as? String ?: "").scheme,
                    )
                    val saved = waitForSavedDocumentFromStore(displayName, relativePath)
                    assertArrayEquals("嵌套目标正文不匹配 ${relativePath}", bytes, saved.second)
                    recordArtifact(relativePath, saved.second)
                    recordCapability(
                        "nativeChannels",
                        "saf_nested_path_written",
                        mapOf(
                            "saveMode" to saveMode,
                            "fileNameMode" to fileNameMode,
                            "relativePath" to relativePath,
                            "byteCount" to saved.second.size,
                        ),
                    )
                }
            }
        }
    }

    private fun saveFixtureLyrics(outputName: String) {
        selectSeededAudio()
        // 转换后才会以 LRC MIME 类型启动系统保存器。
        waitForObjectWithBoundedScroll(
            By.res(CONVERT_OPEN_LYRICS), "Flutter 未暴露歌词转换动作",
        ).click()
        waitForEnabledObject(
            By.res(SAVE_LYRICS_FILE), "歌词转换后文件保存按钮仍不可用",
        ).click()
        waitForDocumentsUi()
        // DocumentsUI 会记住上次目录，所有测试输出必须写入本次夹具目录。
        openFixtureRunDirectoryInDocumentsUi()
        waitForDocumentsUiFileNameInput().text = outputName
        assertTrue(
            "DocumentsUI 未接受目标文件名",
            device.wait(Until.hasObject(By.clazz("android.widget.EditText").text(outputName)), TIMEOUT_MS),
        )
        waitForDocumentsUiResource(
            listOf("action_menu_save", "button1"), "DocumentsUI 没有暴露保存动作",
        ).click()
    }

    @Test
    fun documentsUiPersistsAndReleasesTreePermission() {
        runReported("android_documentsui_tree") {
            val persisted = selectFixtureTree()
            recordCapability("filePicker", "documentsui_open_document_tree")
            recordCapability("nativeChannels", "pick_tree_and_persist_permission_round_trip")

            releasePersistedPermission(persisted.uri, persisted.isReadPermission, persisted.isWritePermission)
            assertTrue("测试新增的持久目录授权没有释放", persistedTreeUris() == initialPersistedTreeUris)
        }
    }

    @Test
    fun settingsCanReleaseAndReselectFixtureTree() {
        runReported("android_settings_tree_release") {
            // 在隔离应用中只授权本次夹具，设置页出现的唯一释放按钮属于该目录。
            assertTrue("撤权测试需要没有持久授权的测试应用", initialPersistedTreeUris.isEmpty())
            val first = selectFixtureTree()
            recordCapability("filePicker", "settings_tree_first_grant")
            releaseFixtureTreeThroughSettings(first.uri)

            val second = selectFixtureTree()
            assertEquals("重选没有返回同一夹具目录", first.uri, second.uri)
            recordCapability("filePicker", "settings_tree_reselected")
            releaseFixtureTreeThroughSettings(second.uri)
        }
    }

    @Test
    fun settingsReleaseWaitsForCursorToCloseWhilePermissionStillExists() {
        runReported("android_saf_revoke_after_cursor_cleanup") {
            val persisted = selectFixtureTree()
            waitForAppMessage(
                "共 1 条任务|共 1 條任務|\\b1 tasks\\.|\\b1 タスク|\\b1 작업|\\b1 задач",
                "首次扫描未完成",
                TIMEOUT_MS,
            )
            assertEquals(EMPTY_ACTIVITY_RESOURCES, waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES))
            val release = By.res(RELEASE_TREE)
            val enabledRelease = By.res(RELEASE_TREE).enabled(true)
            // 首次显示授权，之后重进设置时列表刷新会排在在途的 Binder 读取之后。
            openSafSettingsSection()
            waitForEnabledObject(enabledRelease, "设置页没有读到已授权目录")

            configureLargeDirectory()
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_REVOKE_WINDOW)
            try {
                assertEquals(persisted.uri, selectFixtureTree().uri)
                awaitSlowDocumentIoState("reading_window")
                waitForObject(By.res(NAV_SETTINGS), "UI Automator 无法返回设置").click()
                waitForObject(enabledRelease, "刷新列表期间已显示的授权无法请求释放").click()
                waitForAppMessage(
                    "正在停止相关任务并释放授权|正在停止相關工作並釋放授權|Stopping related tasks and releasing access",
                    "撤权请求没有进入等待状态",
                    5_000,
                )
                assertEquals("等待释放时游标不应提前退出", "reading_window", slowDocumentIoState())
                assertEquals(initialPersistedTreeUris + persisted.uri.toString(), persistedTreeUris())
            } finally {
                slowDocumentIoState("released")
            }

            // 由拥有 URI 的 provider 在游标关闭时核对系统授权，再等待设置实际撤销它。
            awaitSlowDocumentIoState("closed_with_grant")
            val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
            var grants = persistedTreeUris()
            while (grants != initialPersistedTreeUris && android.os.SystemClock.elapsedRealtime() < deadline) {
                Thread.sleep(50)
                grants = persistedTreeUris()
            }
            val removedRow = device.wait(Until.gone(release), 2_000)
            if (grants != initialPersistedTreeUris || !removedRow) {
                val visible = device.findObjects(By.pkg(appPackage))
                    .mapNotNull { it.contentDescription ?: it.text ?: it.resourceName }.take(25)
                throw AssertionError(
                    "撤权未收尾，grantStillPresent=${persisted.uri.toString() in grants}, " +
                        "expectedGrants=${initialPersistedTreeUris.size}, actualGrants=${grants.size}, " +
                        "settingsRowRemoved=$removedRow, visible=$visible",
                )
            }
            recordCapability("nativeChannels", "settings_released_permission_after_provider_cursor_closed")
        }
    }

    private fun selectFixtureTree(): android.content.UriPermission {
        val pickTree = By.res(PICK_TREE)
        val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            device.findObject(pickTree)?.let { pickAction ->
                assertTrue("Android 目录选择动作处于禁用状态", pickAction.isEnabled)
                pickAction.click()
                return confirmFixtureTreeInDocumentsUi()
            }
            val icon = device.findObject(By.res(NAV_LOCAL_MATCH))
            if (icon != null) {
                // 语义 ID 在图标上，真正处理点击的是导航项父节点。首帧切换后再确认目标动作可见。
                val tab = generateSequence(icon) { it.parent }.firstOrNull { it.isClickable }
                (tab ?: icon).click()
            }
            device.wait(Until.hasObject(pickTree), 1_000)
        }
        throw AssertionError(
            "Flutter 未暴露 Android 目录选择动作，package=${device.currentPackageName}, " +
                "resources=${device.findObjects(By.pkg(appPackage)).mapNotNull { it.resourceName }.distinct().take(24)}",
        )
    }

    private fun confirmFixtureTreeInDocumentsUi(): android.content.UriPermission {
        waitForDocumentsUi()
        openFixtureRunDirectoryInDocumentsUi()
        val select = waitForDocumentsUiResource(
            listOf("action_menu_select", "button1"),
            "DocumentsUI 没有暴露目录确认动作",
        )
        assertTrue("当前 DocumentsUI 目录不可授权", select.isEnabled)
        select.click()
        completeTreeSelectionConfirmation()
        val persisted = waitForNewPersistedTreePermission()
        assertTrue("持久目录授权没有读权限", persisted.isReadPermission)
        return persisted
    }

    private fun releaseFixtureTreeThroughSettings(uri: Uri) {
        assertEquals(
            "选择目录后资源未清理", EMPTY_ACTIVITY_RESOURCES,
            waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES),
        )
        assertEquals("只有这次夹具目录应当获得授权", setOf(uri.toString()), persistedTreeUris())
        openSafSettingsSection()
        val release = By.res(RELEASE_TREE)
        waitForEnabledObject(release, "设置页没有暴露目录释放动作").click()
        assertTrue("设置页未移除已释放的目录", device.wait(Until.gone(release), TIMEOUT_MS))
        assertTrue("设置页操作未清理系统授权", persistedTreeUris().isEmpty())
        recordCapability("nativeChannels", "settings_released_persisted_tree")
    }

    private fun openSafSettingsSection() {
        waitForObject(By.res(NAV_SETTINGS), "UI Automator 无法发现设置导航").click()
        // 窄屏设置页先显示目录，宽屏使用分区导航；两者都从“保存”入口定位目录授权。
        val title = Regex("(?s)^(?:保存|儲存|Save|구하다|Сохранять)(?:\\n.*)?$").toPattern()
        val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            if (device.hasObject(By.res(RELEASE_TREE))) return
            val save = device.findObject(By.pkg(appPackage).desc(title).clickable(true))
                ?: device.findObject(By.pkg(appPackage).text(title).clickable(true))
            if (save != null) {
                save.click()
                return
            }
            Thread.sleep(50)
        }
        throw AssertionError("设置页未找到保存分区")
    }

    @Test
    fun localMatchScansTwentyThousandDirectoryRows() {
        runReported("android_saf_large_directory") {
            configureLargeDirectory()
            val baselineRss = residentMemoryKiB()
            val persisted = selectFixtureTree()
            var peakRss = baselineRss
            // 队列标题可见时，队列行在短视口下仍可能被裁剪。只应导入末尾的 MP3。
            val oneTask = Regex(
                "(?s).*(?:共 1 条任务|共 1 條任務|\\b1 tasks\\.|\\b1 タスク|\\b1 작업|\\b1 задач).*",
            ).toPattern()
            val queuedAudio = By.text(oneTask)
            val queuedAudioDescription = By.desc(oneTask)
            val page = waitForObject(By.pkg(appPackage).scrollable(true), "找不到本地匹配滚动页")
            // 横屏下队列在规则区之后，先滚到队列，再等扫描结果出现。
            for (step in 0 until 6) {
                if (device.hasObject(queuedAudio) || device.hasObject(queuedAudioDescription)) break
                peakRss = maxOf(peakRss, residentMemoryKiB())
                if (!page.scroll(Direction.DOWN, 0.8f)) break
            }
            val deadline = System.currentTimeMillis() + 30_000
            while (!device.hasObject(queuedAudio) && !device.hasObject(queuedAudioDescription)
                && System.currentTimeMillis() < deadline) {
                peakRss = maxOf(peakRss, residentMemoryKiB())
                Thread.sleep(100)
            }
            if (!device.hasObject(queuedAudio) && !device.hasObject(queuedAudioDescription)) {
                val visible = device.findObjects(By.pkg(appPackage))
                    .mapNotNull { it.text ?: it.contentDescription }.take(24)
                throw AssertionError(
                    "队列未导入目录末尾 MP3，resources=${activityResourceSnapshot()}, visible=$visible",
                )
            }
            assertEquals(
                "大目录扫描结束后资源未清理", EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES),
            )
            val finalRss = residentMemoryKiB()
            val rowCount = PlatformFixtureStore.LARGE_DIRECTORY_ROWS + 1
            assertEquals("提供方没有返回完整的大目录", "rows:$rowCount", scanFixtureState())
            recordCapability(
                "filePicker",
                "local_match_scanned_large_directory",
                mapOf(
                    "directoryRows" to rowCount,
                    "queuedAudio" to 1,
                    "baselineRssKiB" to baselineRss,
                    "sampledPeakRssKiB" to maxOf(peakRss, finalRss),
                    "settledRssKiB" to finalRss,
                ),
            )
            releasePersistedPermission(persisted.uri, persisted.isReadPermission, persisted.isWritePermission)
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun localMatchIndexesMultipleNestedCueDirectoriesOnce() {
        runReported("android_saf_multiple_nested_cue_directories") {
            val discA = "Album/Disc A"
            val discB = "Album/Disc B"
            val flacBytes = InstrumentationRegistry.getInstrumentation().context.assets
                .open("audio_sample.flac").use { it.readBytes() }
            seedFixtureFile(
                "Track A.flac",
                flacBytes,
                "$discA/Track A.flac",
            )
            seedFixtureFile(
                "Track A.cue",
                "FILE \"Track A.flac\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"External Cue A\"\n    PERFORMER \"Fixture Singer\"\n    INDEX 01 00:00:00\n".toByteArray(),
                "$discA/Track A.cue",
            )
            seedFixtureFile(
                "Track B.flac",
                flacBytes,
                "$discB/Track B.flac",
            )
            seedFixtureFile(
                "Track B.cue",
                "FILE \"Track B.flac\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"External Cue B\"\n    PERFORMER \"Fixture Singer\"\n    INDEX 01 00:00:00\n".toByteArray(),
                "$discB/Track B.cue",
            )

            val baselineRss = residentMemoryKiB()
            val persisted = selectFixtureTree()
            val threeTasks = Regex(
                "(?s).*(?:共 3 条任务|共 3 條任務|\\b3 tasks\\.|\\b3 タスク|\\b3 작업|\\b3 задач).*",
            ).toPattern()
            val selectedCount = By.text(threeTasks)
            val selectedCountDescription = By.desc(threeTasks)
            var peakRss = baselineRss
            val deadline = System.currentTimeMillis() + 30_000
            while (!device.hasObject(selectedCount) && !device.hasObject(selectedCountDescription)
                && System.currentTimeMillis() < deadline) {
                peakRss = maxOf(peakRss, residentMemoryKiB())
                Thread.sleep(100)
            }
            assertTrue(
                "两份外置 CUE 与原有歌曲没有组成三条任务",
                device.hasObject(selectedCount) || device.hasObject(selectedCountDescription),
            )
            val discAQueries = readFixtureChildQueryCount(discA)
            val discBQueries = readFixtureChildQueryCount(discB)
            assertEquals(
                "Disc A 被重复枚举",
                1,
                discAQueries,
            )
            assertEquals(
                "Disc B 被重复枚举",
                1,
                discBQueries,
            )
            assertEquals(
                "多 CUE 扫描结束后原生资源未清理",
                EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES),
            )
            val settledRss = residentMemoryKiB()
            recordCapability(
                "filePicker",
                "local_match_indexed_multiple_nested_cues_once",
                mapOf(
                    "cueDirectories" to 2,
                    "queueItems" to 3,
                    "discAChildQueries" to discAQueries,
                    "discBChildQueries" to discBQueries,
                    "baselineRssKiB" to baselineRss,
                    "sampledPeakRssKiB" to maxOf(peakRss, settledRss),
                    "settledRssKiB" to settledRss,
                ),
            )
            releasePersistedPermission(
                persisted.uri,
                persisted.isReadPermission,
                persisted.isWritePermission,
            )
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun localMatchResolvesManyCueFallbacksWithoutRequeryingTree() {
        runReported("android_saf_cue_fallback_reuses_scan_index") {
            val discA = "Album/Disc A"
            val discB = "Album/Disc B"
            val cues = "Cue sheets"
            val flac = InstrumentationRegistry.getInstrumentation().context.assets
                .open("audio_sample.flac").use { it.readBytes() }
            seedFixtureFile("Track A.flac", flac, "$discA/Track A.flac")
            seedFixtureFile("Track B.flac", flac, "$discB/Track B.flac")
            val cueCount = 20
            repeat(cueCount) { index ->
                val filename = "Cue $index.cue"
                // CUE 位于另一个分支，引用目录不存在。各一半需要回退到文件名和主名。
                val audio = if (index % 2 == 0) "missing/Track A.flac" else "missing/Track B.wav"
                val body = "FILE \"$audio\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"Fallback $index\"\n    INDEX 01 00:00:00\n"
                seedFixtureFile(filename, body.toByteArray(), "$cues/$filename")
            }

            configureLargeDirectory()
            val grant = selectFixtureTree()
            // 两个被 CUE 引用的音频不会再生成独立条目，根目录原有 MP3 保留。
            val taskCount = cueCount + 1
            waitForAppMessage(
                "共 $taskCount 条任务|共 $taskCount 條任務|\\b$taskCount tasks\\.|\\b$taskCount タスク|\\b$taskCount 작업|\\b$taskCount задач",
                "未完整导入需要回退查找的 CUE 歌曲",
                TIMEOUT_MS,
            )
            assertEquals("rows:${PlatformFixtureStore.LARGE_DIRECTORY_ROWS + 3}", scanFixtureState())
            assertEquals("根目录被重复查询", 1, readFixtureChildQueryCount())
            val directories = listOf("Album", discA, discB, cues)
            directories.forEach { directory ->
                assertEquals("$directory 被重复查询", 1, readFixtureChildQueryCount(directory))
            }
            recordCapability(
                "filePicker", "local_match_cue_fallback_reused_single_directory_index",
                mapOf("cueFiles" to cueCount, "queueItems" to taskCount, "directories" to directories.size + 1),
            )
            releasePersistedPermission(grant.uri, grant.isReadPermission, grant.isWritePermission)
        }
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun localMatchRepeatedScansReleaseTemporaryIndex() {
        runReported("android_saf_repeated_scan_index_cleanup") {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val audio = InstrumentationRegistry.getInstrumentation().context.assets
                .open("audio_sample.flac").use { it.readBytes() }
            val audioCount = 512
            repeat(audioCount) { index ->
                val name = "Track $index.flac"
                val disc = "Album/Disc ${index % 2}"
                seedFixtureFile(name, audio, "$disc/$name")
                if (index < 2) {
                    val cue = "FILE \"$name\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"Fixture $index\"\n    INDEX 01 00:00:00\n"
                    seedFixtureFile("Track $index.cue", cue.toByteArray(), "$disc/Track $index.cue")
                }
            }

            // Android FlutterLoader 把 codeCacheDir 传给 Dart VM 作为 Directory.systemTemp。
            val tempRoot = context.codeCacheDir
            fun temporaryIndexes(): Set<String> = checkNotNull(tempRoot.list())
                .filter { it.startsWith("lddc-saf-index-") }.toSet()

            val initialIndexes = temporaryIndexes()
            val taskCount = audioCount + 1 // 两个 FLAC 由 CUE 替换，另有根目录原始 MP3。
            val queueLabel = "共 $taskCount 条任务|共 $taskCount 條任務|\\b$taskCount tasks\\.|\\b$taskCount タスク|\\b$taskCount 작업|\\b$taskCount задач"
            var grant: android.content.UriPermission? = null
            try {
                repeat(3) { cycle ->
                    configureLargeDirectory(holdQuery = true)
                    val baselineRss = residentMemoryKiB()
                    var peakRss = baselineRss
                    val indexFile: File
                    try {
                        grant = selectFixtureTree()
                        val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
                        while (scanFixtureState() != "querying" && android.os.SystemClock.elapsedRealtime() < deadline) {
                            Thread.sleep(50)
                        }
                        assertEquals("第 ${cycle + 1} 轮未进入提供方查询", "querying", scanFixtureState())
                        val activeIndexes = temporaryIndexes() - initialIndexes
                        assertEquals("每轮扫描仅应创建一份临时索引", 1, activeIndexes.size)
                        indexFile = File(File(tempRoot, activeIndexes.single()), "scan.sqlite3")
                        assertTrue("数据库没有实际落盘", indexFile.length() > 0)
                    } finally {
                        callFixtureSeedProvider(PlatformFixtureSeedProvider.METHOD_UNBLOCK_SCAN, scanFixtureArgs())
                    }

                    var peakIndexBytes = indexFile.length()
                    waitForAppMessage(queueLabel, "第 ${cycle + 1} 轮没有扫描完全部音频及 CUE", 25_000) {
                        peakRss = maxOf(peakRss, residentMemoryKiB())
                        peakIndexBytes = maxOf(peakIndexBytes, indexFile.length())
                    }
                    assertEquals("扫描后遗留索引目录", initialIndexes, temporaryIndexes())
                    assertEquals("扫描后仍登记原生资源", EMPTY_ACTIVITY_RESOURCES, activityResourceSnapshot())
                    val finalRss = residentMemoryKiB()
                    recordCapability(
                        "resourceCleanup", "local_match_scan_index_removed",
                        mapOf(
                            "cycle" to cycle + 1,
                            "queueItems" to taskCount,
                            "audioFiles" to audioCount + 1,
                            "baselineRssKiB" to baselineRss,
                            "sampledPeakRssKiB" to maxOf(peakRss, finalRss),
                            "settledRssKiB" to finalRss,
                            "sampledPeakIndexBytes" to peakIndexBytes,
                        ),
                    )
                }
            } finally {
                grant?.let { releasePersistedPermission(it.uri, it.isReadPermission, it.isWritePermission) }
            }
        }
    }

    @Test
    fun localMatchCancelsWhileProviderQueryIsInFlight() {
        runReported("android_saf_cancel_blocked_query") {
            configureLargeDirectory(holdQuery = true)
            val persisted = selectFixtureTree()
            try {
                val deadline = System.currentTimeMillis() + TIMEOUT_MS
                while (scanFixtureState() != "querying" && System.currentTimeMillis() < deadline) {
                    Thread.sleep(50)
                }
                assertEquals("测试提供方未进入阻塞查询", "querying", scanFixtureState())
                waitForEnabledObject(By.res(LOCAL_MATCH_START), "扫描期间取消按钮不可用").click()
                // 取消反馈必须在 provider 仍然阻塞时出现，验证 UI 线程可继续响应。
                waitForAppMessage(
                    "正在取消当前任务|正在取消當前任務|Cancelling current task",
                    "慢查询期间未显示取消反馈",
                    5_000,
                )
                assertEquals("点击取消前后提供方仍应在查询中", "querying", scanFixtureState())
            } finally {
                callFixtureSeedProvider(PlatformFixtureSeedProvider.METHOD_UNBLOCK_SCAN, scanFixtureArgs())
            }
            waitForAppMessage(
                "扫描已取消|掃描已取消|Scan cancelled", "查询返回后没有进入扫描取消终态", TIMEOUT_MS,
            )
            assertEquals(
                "取消后仍持有目录游标或文件描述符", EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES),
            )
            recordCapability("filePicker", "local_match_cancelled_while_query_blocked")
            releasePersistedPermission(persisted.uri, persisted.isReadPermission, persisted.isWritePermission)
        }
    }

    @Test
    fun localMatchCancelsWhileNextCursorWindowIsInFlight() {
        runReported("android_saf_cancel_blocked_cursor_window") {
            configureLargeDirectory()
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_NEXT_WINDOW)
            val persisted = try {
                selectFixtureTree().also {
                    awaitSlowDocumentIoState("reading_window")
                    assertEquals(1, activityResourceSnapshot()["directorySessionCount"])
                    waitForEnabledObject(By.res(LOCAL_MATCH_START), "分块读取期间取消按钮不可用").click()
                    waitForAppMessage(
                        "正在取消当前任务|正在取消當前任務|Cancelling current task",
                        "游标读取阻塞期间未显示取消反馈",
                        5_000,
                    )
                    assertEquals("确认取消时后续窗口应仍在途", "reading_window", slowDocumentIoState())
                }
            } finally {
                slowDocumentIoState("released")
            }
            awaitSlowDocumentIoState("closed")
            waitForAppMessage(
                "扫描已取消|掃描已取消|Scan cancelled", "关闭游标后没有进入扫描取消终态", TIMEOUT_MS,
            )
            recordCapability("filePicker", "local_match_cancelled_during_cursor_window_refill")
            releasePersistedPermission(persisted.uri, persisted.isReadPermission, persisted.isWritePermission)
        }
    }

    @Test
    fun localMatchClosesCursorAfterActivityRecreationDuringWindowRefill() {
        runReported("android_saf_recreate_during_cursor_window") {
            val activity = AtomicReference<MainActivity>()
            val currentScenario = requireNotNull(scenario)
            currentScenario.onActivity(activity::set)
            val oldActivity = requireNotNull(activity.get())
            configureLargeDirectory()
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_NEXT_WINDOW)
            val persisted = try {
                selectFixtureTree().also {
                    awaitSlowDocumentIoState("reading_window")

                    // 完成重建时仍有一个旧游标在途，由后台读取收尾后释放。
                    currentScenario.recreate()
                    assertTrue("旧 Activity 没有销毁", oldActivity.isDestroyed)
                    assertEquals("重建完成时窗口应仍在途", "reading_window", slowDocumentIoState())
                    assertEquals(1, oldActivity.resourceSnapshot()["directorySessionCount"])
                }
            } finally {
                slowDocumentIoState("released")
            }
            awaitSlowDocumentIoState("closed")
            assertEquals(
                "旧 Activity 的游标会话仍未清理",
                EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES, oldActivity::resourceSnapshot),
            )
            recordCapability("lifecycle", "cursor_closed_after_recreation_during_window_refill")
            releasePersistedPermission(persisted.uri, persisted.isReadPermission, persisted.isWritePermission)
        }
    }

    @Test
    fun localMatchRecreatesWhileIdleCursorCloseIsBlocked() {
        runReported("android_saf_recreate_during_idle_cursor_close") {
            val grant = selectFixtureTree()
            waitForAppMessage(
                "共 1 条任务|共 1 條任務|\\b1 tasks\\.|\\b1 タスク|\\b1 작업|\\b1 задач",
                "首次扫描没有结束",
                TIMEOUT_MS,
            )
            val currentScenario = requireNotNull(scenario)
            val reference = AtomicReference<MainActivity>()
            currentScenario.onActivity(reference::set)
            val oldActivity = requireNotNull(reference.get())
            val openResult = RecordingNativeResult()
            // 通过实际查询入口打开游标，保持它空闲，避免与 Dart 拉取下一块争时序。
            oldActivity.openDirectory(MethodCall("openDirectory", mapOf("uri" to grant.uri.toString())), openResult)
            assertNotNull("未打开测试游标: ${openResult.errorCode}", openResult.successValue)
            assertEquals(1, oldActivity.resourceSnapshot()["directorySessionCount"])

            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_CURSOR_CLOSE)
            val recreated = CountDownLatch(1)
            val recreationError = AtomicReference<Throwable?>()
            val worker = thread {
                try {
                    currentScenario.recreate()
                } catch (error: Throwable) {
                    recreationError.set(error)
                } finally {
                    recreated.countDown()
                }
            }
            try {
                awaitSlowDocumentIoState("closing_cursor")
                assertTrue("提供方关闭空闲游标时阻塞了 Activity 重建", recreated.await(3, TimeUnit.SECONDS))
                recreationError.get()?.let { throw it }
                assertTrue("旧 Activity 未销毁", oldActivity.isDestroyed)
                assertEquals("重建完成时关闭仍应在途", "closing_cursor", slowDocumentIoState())
                assertEquals(1, oldActivity.resourceSnapshot()["directorySessionCount"])
            } finally {
                slowDocumentIoState("released")
                worker.join(TIMEOUT_MS)
            }
            awaitSlowDocumentIoState("closed")
            assertEquals(
                EMPTY_ACTIVITY_RESOURCES,
                waitForActivityResourcesToReturnToBaseline(EMPTY_ACTIVITY_RESOURCES, oldActivity::resourceSnapshot),
            )
            recordCapability("lifecycle", "idle_cursor_close_did_not_block_activity_recreation")
            releasePersistedPermission(grant.uri, grant.isReadPermission, grant.isWritePermission)
        }
    }

    @Test
    fun localMatchUsesOneCursorWhenProviderContentsAndOrderChange() {
        runReported("android_saf_directory_changes_during_scan") {
            configureLargeDirectory()
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_NEXT_WINDOW)
            val grant = try {
                selectFixtureTree().also {
                    awaitSlowDocumentIoState("reading_window")
                    assertEquals("打开后续窗口前已重新查询目录", 1, readFixtureChildQueryCount())
                    val audio = InstrumentationRegistry.getInstrumentation().context.assets
                        .open("audio_sample.mp3").use { it.readBytes() }
                    // 修改的是后续查询看到的目录，已经打开的游标仍应完整消费原结果。
                    seedFixtureFile("new-after-scan.mp3", audio)
                }
            } finally {
                slowDocumentIoState("released")
            }
            waitForAppMessage(
                "共 1 条任务|共 1 條任務|\\b1 tasks\\.|\\b1 タスク|\\b1 작업|\\b1 задач",
                "当前扫描没有完成原游标中的唯一歌曲",
                TIMEOUT_MS,
            )
            awaitSlowDocumentIoState("closed")
            assertEquals("当前扫描重新查询了变动目录", 1, readFixtureChildQueryCount())
            assertEquals("rows:${PlatformFixtureStore.LARGE_DIRECTORY_ROWS + 1}", scanFixtureState())

            assertEquals(grant.uri, selectFixtureTree().uri)
            waitForAppMessage(
                "共 2 条任务|共 2 條任務|\\b2 tasks\\.|\\b2 タスク|\\b2 작업|\\b2 задач",
                "重新扫描没有发现新增歌曲",
                TIMEOUT_MS,
            )
            assertEquals("每次扫描只应查询该目录一次", 2, readFixtureChildQueryCount())
            assertEquals("rows:${PlatformFixtureStore.LARGE_DIRECTORY_ROWS + 2}", scanFixtureState())
            recordCapability("filePicker", "local_match_observed_directory_change_on_next_scan")
            releasePersistedPermission(grant.uri, grant.isReadPermission, grant.isWritePermission)
        }
    }

    private fun waitForAppMessage(
        alternatives: String,
        message: String,
        timeoutMillis: Long,
        onSample: (() -> Unit)? = null,
    ) {
        val label = Regex("(?s).*(?:$alternatives).*").toPattern()
        val text = By.pkg(appPackage).text(label)
        val description = By.pkg(appPackage).desc(label)
        val deadline = System.currentTimeMillis() + timeoutMillis
        while (System.currentTimeMillis() < deadline) {
            onSample?.invoke()
            if (device.hasObject(text) || device.hasObject(description)) return
            Thread.sleep(50)
        }
        val visible = device.findObjects(By.pkg(appPackage))
            .mapNotNull { it.text ?: it.contentDescription }.take(24)
        throw AssertionError("$message，visible=$visible")
    }

    private fun scanFixtureArgs() =
        Bundle().apply { putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId) }

    private fun configureLargeDirectory(holdQuery: Boolean = false) {
        callFixtureSeedProvider(
            PlatformFixtureSeedProvider.METHOD_ENABLE_LARGE_DIRECTORY,
            scanFixtureArgs().apply { putBoolean(PlatformFixtureSeedProvider.EXTRA_HOLD_SCAN, holdQuery) },
        )
    }

    private fun scanFixtureState(): String? =
        callFixtureSeedProvider(PlatformFixtureSeedProvider.METHOD_READ_SCAN_STATE, scanFixtureArgs())
            .getString(PlatformFixtureSeedProvider.EXTRA_SCAN_STATE)

    private fun residentMemoryKiB(): Long =
        File("/proc/self/status").useLines { lines ->
            lines.first { it.startsWith("VmRSS:") }.split(Regex("\\s+"))[1].toLong()
        }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun slowAudioOpenClosesFileDescriptorAfterActivityRecreation() {
        runReported("android_saf_late_audio_open") {
            val activity = AtomicReference<MainActivity>()
            val currentScenario = requireNotNull(scenario)
            currentScenario.onActivity(activity::set)
            val oldActivity = requireNotNull(activity.get())
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_OPEN)
            try {
                openSongPicker()
                findSeededAudioInDocumentsUi(seededAudioName).click()
                awaitSlowDocumentIoState("opening")

                // 目录提供方仍在阻塞，主线程应能完整重建 Activity。
                currentScenario.recreate()
                assertTrue("旧 Activity 没有销毁", oldActivity.isDestroyed)
                assertEquals("Activity 销毁前 provider 已退出阻塞", "opening", slowDocumentIoState())
            } finally {
                slowDocumentIoState("released")
            }

            awaitSlowDocumentIoState("closed")
            assertEquals("旧 Activity 仍登记资源", EMPTY_ACTIVITY_RESOURCES, oldActivity.resourceSnapshot())
            recordCapability("lifecycle", "late_saf_audio_fd_closed_after_activity_destroyed")
        }
    }

    private fun awaitSlowDocumentIoState(expected: String) {
        val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
        var state = slowDocumentIoState()
        while (state != expected && android.os.SystemClock.elapsedRealtime() < deadline) {
            Thread.sleep(50)
            state = slowDocumentIoState()
        }
        assertEquals("测试提供方未进入预期状态", expected, state)
    }

    @Test
    @SdkSuppress(minSdkVersion = 26)
    fun slowLyricsWriteClosesOutputAfterActivityRecreation() {
        runReported("android_saf_inflight_lyrics_write") {
            val activity = AtomicReference<MainActivity>()
            val currentScenario = requireNotNull(scenario)
            currentScenario.onActivity(activity::set)
            val oldActivity = requireNotNull(activity.get())
            val outputName = PlatformFixtureDocumentsProvider.SLOW_EXPORT + UUID.randomUUID() + ".lrc"
            slowDocumentIoState(PlatformFixtureSeedProvider.HOLD_WRITE)
            try {
                saveFixtureLyrics(outputName)
                awaitSlowDocumentIoState("writing")

                // 写入已经交给提供方，重建后等待它完成当前写入并释放输出流。
                currentScenario.recreate()
                assertTrue("旧 Activity 没有销毁", oldActivity.isDestroyed)
                assertEquals("Activity 销毁前提供方已退出阻塞", "writing", slowDocumentIoState())
            } finally {
                slowDocumentIoState("released")
            }

            awaitSlowDocumentIoState("closed")
            val (_, body) = waitForSavedDocumentFromStore(outputName)
            assertTrue("重建后缺少写入的歌词正文", body.toString(Charsets.UTF_8).contains(EMBEDDED_LYRICS))
            assertEquals("旧 Activity 仍登记资源", EMPTY_ACTIVITY_RESOURCES, oldActivity.resourceSnapshot())
            recordArtifact(outputName, body)
            recordCapability("lifecycle", "inflight_saf_lyrics_output_closed_after_activity_destroyed")
        }
    }

    private fun slowDocumentIoState(state: String? = null): String? =
        callFixtureSeedProvider(
            PlatformFixtureSeedProvider.METHOD_SLOW_DOCUMENT_IO_STATE,
            scanFixtureArgs().apply {
                if (state != null) putString(PlatformFixtureSeedProvider.EXTRA_DOCUMENT_IO_STATE, state)
            },
        ).getString(PlatformFixtureSeedProvider.EXTRA_DOCUMENT_IO_STATE)

    @Test
    fun pendingPickerIsReleasedWhenActivityIsDestroyed() {
        runReported("android_documentsui_lifecycle") {
            val activity = AtomicReference<MainActivity>()
            scenario?.onActivity(activity::set)
            val oldActivity = requireNotNull(activity.get())
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            openSongPicker()
            lifecycleStatus("picker visible")
            var pendingBeforeDestroy: Int? = null
            instrumentation.runOnMainSync {
                pendingBeforeDestroy = oldActivity.resourceSnapshot()["pendingPickerCount"]
            }
            assertTrue("DocumentsUI 打开后生产 Activity 没有登记 pending picker", pendingBeforeDestroy == 1)

            // Picker 在前台时直接请求结束底下的 Activity。ActivityScenario.close 会等
            // Activity 回到前台才驱动生命周期，无法覆盖 Picker 尚在等待返回的情况。
            instrumentation.runOnMainSync { oldActivity.finish() }
            lifecycleStatus("finish requested")
            val deadline = System.currentTimeMillis() + TIMEOUT_MS
            var destroyed = false
            var pendingAfterDestroy: Int? = null
            while (!destroyed && System.currentTimeMillis() < deadline) {
                instrumentation.runOnMainSync {
                    destroyed = oldActivity.isDestroyed
                    if (destroyed) pendingAfterDestroy = oldActivity.resourceSnapshot()["pendingPickerCount"]
                }
                if (!destroyed) Thread.sleep(100)
            }
            assertTrue("系统选择器在前台时旧 Activity 没有结束", destroyed)
            assertEquals("旧 Activity 销毁后仍持有选择器请求", 0, pendingAfterDestroy)
            lifecycleStatus("old Activity destroyed")
            recordCapability(
                "lifecycle",
                "pending_picker_activity_destroyed",
                mapOf("pendingPickerCountBeforeDestroy" to pendingBeforeDestroy),
            )

            // AndroidX 按 Intent 匹配 Activity。同类 Activity 使用不同 category，避免关闭
            // 旧场景时误把重开的新实例也关闭。
            val oldScenario = requireNotNull(scenario)
            val relaunch = Intent(Intent.ACTION_MAIN)
                .setClass(instrumentation.targetContext, MainActivity::class.java)
                .addCategory("com.cmzj.lddc.test.REOPEN_PICKER")
            lifecycleStatus("relaunching")
            scenario = ActivityScenario.launch(relaunch)
            oldScenario.close()
            assertTrue(
                "Activity 销毁后无法重新启动 LDDC",
                waitForLddcForeground(),
            )
            assertTrue(
                "新 Activity 继承了旧实例的 pending picker",
                activityResourceSnapshot()["pendingPickerCount"] == 0,
            )

            openSongPicker()
            lifecycleStatus("picker reopened")
            device.pressBack()
            assertTrue(
                "重启后取消 DocumentsUI 没有返回 LDDC",
                waitForLddcForeground(),
            )
            assertTrue(
                "重启后的取消流程没有清空 pending picker",
                activityResourceSnapshot()["pendingPickerCount"] == 0,
            )
            recordCapability("filePicker", "documentsui_cancel_after_activity_restart")
            recordCapability("nativeChannels", "pending_picker_destroyed_and_reopened")
        }
    }

    private fun lifecycleStatus(stage: String) {
        InstrumentationRegistry.getInstrumentation().sendStatus(
            2,
            Bundle().apply { putString("lddcPickerLifecycle", stage) },
        )
    }

    private fun openSongPicker() {
        val openSong = By.res(OPEN_SONG_FILE)
        val preview = By.res(OPEN_LYRICS_PREVIEW)
        // 页面恢复滚动位置时，预览和打开歌曲按钮可能只显示其中一个。
        if (!device.hasObject(openSong) && !device.hasObject(preview)) {
            waitForObject(By.res(NAV_OPEN_LYRICS), "UI Automator 无法发现 Flutter 主导航").click()
        }
        val deadline = android.os.SystemClock.elapsedRealtime() + TIMEOUT_MS
        while (!device.hasObject(openSong) && !device.hasObject(preview)) {
            if (android.os.SystemClock.elapsedRealtime() >= deadline) {
                throw AssertionError("Flutter 未切换到打开歌词页")
            }
            Thread.sleep(50)
        }
        waitForObjectWithBoundedScroll(openSong, "UI Automator 无法发现打开歌曲按钮").click()
        waitForDocumentsUi()
    }

    private fun verifySafFileDescriptorErrorMappings() {
        val selectedUri = seededAudioUri ?: throw AssertionError("seed 音频 URI 已丢失")
        assertSafFdError(selectedUri, "permission_denied", "未授权的真实 DocumentsProvider URI")

        val grantResult =
            callFixtureSeedProvider(
                PlatformFixtureSeedProvider.METHOD_GRANT_MISSING_AUDIO,
                Bundle().apply { putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId) },
            )
        val missingUri =
            Uri.parse(
                requireNotNull(grantResult.getString(PlatformFixtureSeedProvider.EXTRA_URI)) {
                    "fixture seed provider 没有返回已授权的缺失文档 URI"
                },
            )
        try {
            // test provider 自己授予 URI 后，ContentResolver 会真实进入 provider 的
            // FileNotFoundException，区分“无权限”和“已授权但不存在”两个错误路径。
            assertSafFdError(missingUri, "file_not_found", "不存在的已授权文档")
        } finally {
            callFixtureSeedProvider(
                PlatformFixtureSeedProvider.METHOD_REVOKE_URI,
                Bundle().apply { putString(PlatformFixtureSeedProvider.EXTRA_URI, missingUri.toString()) },
            )
        }
        recordCapability("nativeChannels", "saf_fd_permission_denied")
        recordCapability("nativeChannels", "saf_fd_file_not_found")
    }

    private fun assertSafFdError(
        uri: Uri,
        expectedCode: String,
        description: String,
    ) {
        scenario?.onActivity { activity ->
            val handler =
                SafFileDescriptorChannelHandler(
                    AndroidSafFileDescriptorGateway(activity.contentResolver) { value -> value.lastPathSegment },
                )
            val result = RecordingNativeResult()
            handler.openReadOnly(uri.toString(), result)
            assertEquals("$description 没有映射为 $expectedCode", expectedCode, result.errorCode)
            assertEquals("$description 失败后错误登记了 raw fd", 0, handler.count())
        } ?: throw AssertionError("ActivityScenario 已关闭")
    }

    private fun callFixtureSeedProvider(method: String, extras: Bundle): Bundle {
        val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
        val uri = Uri.parse("content://${PlatformFixtureSeedProvider.AUTHORITY}")
        return resolver.call(uri, method, null, extras)
            ?: throw AssertionError("fixture seed provider 调用没有返回结果: $method")
    }

    private fun seedFixtureFile(
        displayName: String,
        bytes: ByteArray,
        relativePath: String? = null,
    ): Uri {
        val result = callFixtureSeedProvider(
            PlatformFixtureSeedProvider.METHOD_SEED_FILE,
            Bundle().apply {
                putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId)
                putString(PlatformFixtureSeedProvider.EXTRA_DISPLAY_NAME, displayName)
                if (relativePath != null) {
                    putString(PlatformFixtureSeedProvider.EXTRA_RELATIVE_PATH, relativePath)
                }
                putByteArray(PlatformFixtureSeedProvider.EXTRA_BYTES, bytes)
            },
        )
        return Uri.parse(requireNotNull(result.getString(PlatformFixtureSeedProvider.EXTRA_URI)) {
            "fixture seed provider 没有返回文档 URI"
        })
    }

    private fun readFixtureChildQueryCount(relativePath: String? = null): Int =
        callFixtureSeedProvider(
            PlatformFixtureSeedProvider.METHOD_READ_CHILD_QUERY_COUNT,
            Bundle().apply {
                putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId)
                putString(PlatformFixtureSeedProvider.EXTRA_RELATIVE_PATH, relativePath)
            },
        ).getInt("queryCount")

    private fun selectSeededAudio(displayName: String = seededAudioName) {
        openSongPicker()
        findSeededAudioInDocumentsUi(displayName).click()
        assertTrue("选择文件后没有返回 LDDC", waitForLddcForeground())
        // 从操作区调起文件选择器后，短视口会保留列表的滚动位置。回到预览再检查歌词。
        // 生产控制器只有在读到非空内嵌歌词后才提交文件名。正文由导出用例回读验证。
        val loadedSong = By.textContains(displayName)
        val loadedSongDescription = By.descContains(displayName)
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            if (device.hasObject(loadedSong) || device.hasObject(loadedSongDescription)) {
                return
            }
            device.waitForIdle(100)
        }
        throw AssertionError("SAF 音频未成功加载: $displayName")
    }

    private fun findSeededAudioInDocumentsUi(displayName: String): UiObject2 {
        device.findObject(By.text(displayName))?.let { return it }

        openFixtureRunDirectoryInDocumentsUi()
        return device.wait(
            Until.findObject(By.text(displayName).clazz("android.widget.TextView")),
            TIMEOUT_MS,
        ) ?: throw DocumentsUiFailureException("DocumentsUI 进入测试 provider 后没有返回音频: $displayName")
    }

    private fun waitForLddcForeground(): Boolean {
        // Android 15 的无障碍窗口会在系统装饰节点下暴露应用语义树，应用包节点
        // 不再保证位于 depth(0)。固定根深度会把已经 RESUMED、完成首帧的 LDDC
        // 误判为未启动；包名仍由系统提供且不会匹配 DocumentsUI，因此只移除错误
        // 的层级假设，不降低“必须真实返回应用窗口”的前台证据。
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        var handledSystemAnr = false
        val systemAnrWaitSelector = By.res("android", "aerr_wait")
        while (System.currentTimeMillis() < deadline) {
            val waitButton = device.findObject(systemAnrWaitSelector)
            if (waitButton != null) {
                // Hosted emulator 偶发在冷启动时弹出 Quickstep ANR，系统模态层会
                // 挡住 ActivityScenario 请求启动的 LDDC。必须先处理模态层再判断
                // 应用节点；否则 LDDC 节点即使位于对话框后方也会被误判为可操作。
                // 只允许在 LDDC 节点尚不存在时按系统资源 ID 点一次“等待”。节点
                // 已存在或 ANR 再次出现都可能是 LDDC 自身无响应，必须失败而不能
                // 被测试基础设施吞掉。
                if (handledSystemAnr || device.hasObject(By.pkg(appPackage))) {
                    Log.e(EVIDENCE_LOG_TAG, "system ANR remained after LDDC launch request")
                    return false
                }
                waitButton.click()
                handledSystemAnr = true
                device.wait(Until.gone(systemAnrWaitSelector), 2_000)
                device.waitForIdle(100)
                Log.w(EVIDENCE_LOG_TAG, "dismissed pre-launch system ANR with android:id/aerr_wait")
                continue
            }
            if (
                device.currentPackageName == appPackage &&
                    device.hasObject(By.pkg(appPackage))
            ) {
                return true
            }
            Thread.sleep(250)
        }
        return false
    }

    private fun openFixtureRunDirectoryInDocumentsUi() {
        // ACTION_OPEN_DOCUMENT 与 ACTION_OPEN_DOCUMENT_TREE 都会记住上次目录；已经
        // 位于本次 runId 目录时直接返回，避免无意义地重开 roots 抽屉。
        if (device.findObject(By.text(seededAudioName)) != null) {
            return
        }
        if (device.findObject(By.text(FIXTURE_DIRECTORY)) != null) {
            clickFreshDocumentsUiObject(
                By.clickable(true)
                    .enabled(true)
                    .hasDescendant(By.text(FIXTURE_DIRECTORY)),
            ) {
                "DocumentsUI 没有暴露可进入的运行隔离目录；当前界面=${documentsUiStateSummary()}"
            }
            return
        }

        // DocumentsUI 会记住上一次访问的 Downloads 等位置，test-only provider
        // 因而不一定出现在当前内容区。导航按钮没有 resource-id，content-desc 又会
        // 随系统语言变化；通过稳定 toolbar 资源和按钮控件类型打开 roots 抽屉，
        // 可以避免把坐标或本地化系统文案写进平台门禁。
        if (device.findObject(By.text(FIXTURE_PROVIDER_TITLE)) == null) {
            val toolbar =
                waitForDocumentsUiResource(
                    listOf("toolbar"),
                    "DocumentsUI 没有暴露稳定的 toolbar 资源",
                )
            val rootsButton =
                toolbar.findObject(By.clazz("android.widget.ImageButton").clickable(true))
                    ?: throw DocumentsUiFailureException("DocumentsUI toolbar 没有可点击的 roots 导航按钮")
            rootsButton.click()
            device.waitForIdle(500)
        }

        // 横屏时根目录抽屉只显示前几项，滚动抽屉本身以查找测试根。
        if (!device.hasObject(By.text(FIXTURE_PROVIDER_TITLE))) {
            findDocumentsUiResource(listOf("roots_list"))
                ?.scrollUntil(Direction.DOWN, Until.findObject(By.text(FIXTURE_PROVIDER_TITLE)))
        }

        // 标题由测试 provider 自己控制，不是系统本地化文案。不同 DocumentsUI
        // 版本的标题可能多包一层布局。抽屉动画会让已缓存的 UiObject2 失效，
        // 因此用 UI Automator 原生 hasDescendant 一次查询可点击容器，避免逐层读取
        // parent 触发 StaleObjectException。最终文件仍按随机完整名称选择。
        clickFreshDocumentsUiObject(
            By.clickable(true)
                .enabled(true)
                .hasDescendant(By.text(FIXTURE_PROVIDER_TITLE)),
        ) {
            "DocumentsUI 没有发现可点击的测试文档 provider；当前界面=${documentsUiStateSummary()}"
        }
        clickFreshDocumentsUiObject(
            By.clickable(true)
                .enabled(true)
                .hasDescendant(By.text(FIXTURE_DIRECTORY)),
        ) {
            "DocumentsUI 进入测试 provider 后没有发现运行隔离目录；当前界面=${documentsUiStateSummary()}"
        }
    }

    private fun clickFreshDocumentsUiObject(
        selector: androidx.test.uiautomator.BySelector,
        message: () -> String,
    ) {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        var lastStaleObject: StaleObjectException? = null
        while (System.currentTimeMillis() < deadline) {
            val candidate = device.findObject(selector)
            if (candidate != null) {
                try {
                    candidate.click()
                    return
                } catch (error: StaleObjectException) {
                    // DocumentsUI 抽屉动画会替换 accessibility node。旧对象失效后
                    // 必须重新执行 selector，不能缓存对象、改用坐标或重跑整个测试。
                    lastStaleObject = error
                }
            }
            device.waitForIdle(100)
        }
        val failure = DocumentsUiFailureException(message())
        lastStaleObject?.let(failure::initCause)
        throw failure
    }

    private fun waitForDocumentsUi() {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        var recoveredSystemAnr = false
        while (System.currentTimeMillis() < deadline) {
            if (detectHostedSystemAnr()) {
                if (recoveredSystemAnr) {
                    // 已按“等待”恢复过一次仍然复发，说明系统模态层无法用恢复动作消除，
                    // 继续点击只会无限延长门禁时间。此时必须按系统 ANR 分类失败，
                    // 交给 runner 在零业务动作时做有界重启，不能假装恢复成功。
                    throw HostedSystemAnrException("DocumentsUI 等待期间系统 ANR 反复出现")
                }
                dismissSystemAnrModal()
                recoveredSystemAnr = true
                continue
            }
            if (device.currentPackageName in DOCUMENTS_UI_PACKAGES) {
                return
            }
            device.waitForIdle(100)
        }
        throw DocumentsUiFailureException("真实 DocumentsUI 没有打开，禁止回退坐标点击")
    }

    private fun documentsUiStateSummary(): String {
        val packageName = device.currentPackageName ?: "unknown"
        val resourceIds =
            device.findObjects(By.pkg(packageName))
                .mapNotNull { node ->
                    // 诊断只用资源 ID，避免把系统选择器中的个人文件名和账户写到报告。
                    try {
                        node.resourceName
                    } catch (_: StaleObjectException) {
                        null
                    }
                }
                .distinct()
                .take(24)
        return "package=$packageName resources=$resourceIds"
    }

    private fun returnFromDocumentsUiForResourceSnapshot() {
        val deadline = System.currentTimeMillis() + 5_000
        // hosted emulator 的 Quickstep ANR 属于 DocumentsUI 之上的系统模态层。
        // 该模态层只能按 android:id/aerr_wait 关闭：它在窗口层级里顶替了前台窗口，
        // device.currentPackageName 会返回 android 而不是 DocumentsUI，按返回键也
        // 不会消除对话框。旧实现只按返回键并在包名循环里判断是否退出，导致模态层
        // 一直挡住 Picker 的取消回调，pendingPickerCount 永远停在 1，于是真实原因
        // 被误分类为 resource_cleanup_failure，runner 的零动作重启分支无法触发。
        // 这里不改变原始失败分类，ANR 事实仍由 writeEvidence 单独记录。
        dismissSystemAnrModal()
        while (System.currentTimeMillis() < deadline && device.currentPackageName in DOCUMENTS_UI_PACKAGES) {
            // 失败可能发生在 provider 根、Recent 或搜索页。Back 是系统导航语义，
            // 逐层返回会触发生产 Picker 的取消回调并清空 pending request。
            device.pressBack()
            device.waitForIdle(200)
        }
        // 关闭系统模态层后 Picker 才可能真正退出；窗口切换与取消回调是异步的，
        // 这里只留出固定的短暂观察窗口，不做无界等待。
        repeat(10) {
            if (device.currentPackageName !in DOCUMENTS_UI_PACKAGES) {
                return
            }
            device.waitForIdle(200)
        }
    }

    private fun findDocumentsUiResource(resourceNames: List<String>): UiObject2? {
        for (resourceName in resourceNames) {
            for (packageName in DOCUMENTS_UI_PACKAGES + "android") {
                device.findObject(By.res(packageName, resourceName))?.let { return it }
            }
        }
        return null
    }

    private fun waitForDocumentsUiResource(resourceNames: List<String>, message: String): UiObject2 {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        var recoveredSystemAnr = false
        while (System.currentTimeMillis() < deadline) {
            if (detectHostedSystemAnr()) {
                if (recoveredSystemAnr) {
                    // 与 waitForDocumentsUi 同一契约：恢复只允许一次，复发即按系统 ANR
                    // 失败，避免用反复“等待”掩盖真实的系统无响应。
                    throw HostedSystemAnrException("等待 DocumentsUI 资源时系统 ANR 反复出现")
                }
                dismissSystemAnrModal()
                recoveredSystemAnr = true
                continue
            }
            findDocumentsUiResource(resourceNames)?.let { return it }
            device.waitForIdle(100)
        }
        throw DocumentsUiFailureException(message)
    }

    private fun detectHostedSystemAnr(): Boolean {
        val waitButton = device.findObject(By.res("android", "aerr_wait"))
        val closeButton = device.findObject(By.text("Close app"))
        val waitText = device.findObject(By.text("Wait"))
        val quickstepMessage = device.findObject(By.textContains("Quickstep isn't responding"))
        val detected = waitButton != null || closeButton != null || waitText != null || quickstepMessage != null
        if (detected) {
            hostedSystemAnrDetected = true
            Log.e(EVIDENCE_LOG_TAG, "hosted system ANR detected during system UI interaction")
        }
        return detected
    }

    /**
     * 关闭已经出现的宿主系统 ANR 模态层，返回是否真的执行了恢复动作。
     *
     * 系统 ANR 对话框属于 `android` 包，会替换前台窗口并拦截输入。只要它在场，
     * DocumentsUI 的点击与返回键都不会生效。这里只在检测到系统对话框资源
     * `android:id/aerr_wait` 时动作，并且要求 `aerr_close` 不存在：真实 ANR
     * 对话框会同时提供“关闭应用”和“等待”，出现 `aerr_close` 说明无法确定是
     * 哪个进程无响应，保守地不做恢复，让上层按失败处理，避免吞掉被测应用
     * 自身的无响应缺陷。恢复最多由调用方各执行一次，避免把持续无响应伪装成通过。
     */
    private fun dismissSystemAnrModal(): Boolean {
        val waitButton = device.findObject(By.res("android", "aerr_wait")) ?: return false
        if (device.findObject(By.res("android", "aerr_close")) != null) {
            // Android 同时提供“关闭应用/等待”时无法区分宿主应用与系统进程，
            // 保守地不做恢复，让上层按失败处理。
            Log.e(EVIDENCE_LOG_TAG, "system ANR close action present; refusing automated recovery")
            return false
        }
        try {
            waitButton.click()
        } catch (_: StaleObjectException) {
            // 对话框正好在点击瞬间被系统移除属于正常恢复路径，不需要额外重试。
            // 本轮恢复额度已经消耗，上层会用 detectHostedSystemAnr() 重新判定。
        }
        device.wait(Until.gone(By.res("android", "aerr_wait")), 2_000)
        device.waitForIdle(100)
        Log.w(EVIDENCE_LOG_TAG, "dismissed hosted system ANR with android:id/aerr_wait")
        return true
    }

    private fun waitForDocumentsUiFileNameInput(): UiObject2 {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            // AOSP/API 35 的输入框与文件列表项都使用 android:id/title，不能只按
            // resource-id 查询，否则会对普通 TextView 执行 ACTION_SET_TEXT 后继续
            // 保存错误名称。部分厂商版本改用 file_name，两者都必须同时限制为
            // EditText，确保命中的确是可编辑文件名控件。
            for (resourceName in listOf("title", "file_name")) {
                for (packageName in DOCUMENTS_UI_PACKAGES + "android") {
                    device.findObject(
                        By.res(packageName, resourceName)
                            .clazz("android.widget.EditText"),
                    )?.let { return it }
                }
            }
            device.waitForIdle(100)
        }
        throw DocumentsUiFailureException("DocumentsUI 没有暴露可编辑的文件名输入框")
    }

    private fun completeTreeSelectionConfirmation() {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            if (device.currentPackageName == appPackage) {
                return
            }
            // 部分 Android 版本会延迟显示第二层系统确认框；只按系统资源 ID
            // 处理，不依赖本地化按钮名称或屏幕坐标。
            findDocumentsUiResource(listOf("button1"))?.let { confirm ->
                if (confirm.isEnabled) {
                    confirm.click()
                }
            }
            device.waitForIdle(100)
        }
        throw AssertionError("目录授权后没有返回 LDDC")
    }

    private fun waitForObject(selector: androidx.test.uiautomator.BySelector, message: String): UiObject2 {
        return device.wait(Until.findObject(selector), TIMEOUT_MS) ?: throw AssertionError(message)
    }

    private fun waitForSaveTagOutcome() {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            device.findObject(By.res(SAVE_TAG_SUCCEEDED))?.let { return }
            device.findObject(By.res(SAVE_TAG_FAILED))?.let { failure ->
                val detail = failure.text?.takeIf(String::isNotBlank) ?: failure.contentDescription
                throw AssertionError("真实 SAF fd 写入歌词标签失败: ${detail ?: "未提供错误详情"}")
            }
            device.waitForIdle(100)
        }
        throw AssertionError("真实 SAF fd 写入歌词标签没有产生成功或失败结果")
    }

    private fun waitForEnabledObject(
        selector: androidx.test.uiautomator.BySelector,
        message: String,
    ): UiObject2 {
        // 紧凑窗口中的 OverflowBar 可能把后续动作放到当前视口之外；先执行
        // 有界滚动，再观察转换完成后的 enabled 状态，不能把不可见误判成禁用。
        waitForObjectWithBoundedScroll(selector, message)
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            device.findObject(selector)?.let { candidate ->
                if (candidate.isEnabled) {
                    return candidate
                }
            }
            device.findObject(By.res(CONVERT_FAILED))?.let { failure ->
                val detail = failure.text?.takeIf(String::isNotBlank) ?: failure.contentDescription
                throw AssertionError("歌词转换失败: ${detail ?: "未提供错误详情"}")
            }
            device.waitForIdle(100)
        }
        throw AssertionError(message)
    }

    private fun waitForObjectWithBoundedScroll(
        selector: androidx.test.uiautomator.BySelector,
        message: String,
        direction: Direction = Direction.DOWN,
    ): UiObject2 {
        device.findObject(selector)?.let { return it }
        val scrollable = waitForObject(By.scrollable(true), "Flutter 页面没有暴露可滚动语义容器")
        repeat(6) {
            scrollable.scroll(direction, 0.8f)
            device.waitForIdle(250)
            device.findObject(selector)?.let { return it }
        }
        throw AssertionError(message)
    }

    /**
     * 取回系统保存器刚写出的文件。
     *
     * 过去这里扫描界面上带 `content://` 的文本节点再逐个 `query`，把"界面必须显示原始
     * URI"当成了隐式契约：一旦界面改为展示可读文件名（用户要求），用例就取不到结果；
     * 而且它对屏幕上任何无授权 URI 都会抛 `SecurityException` 直接判失败。
     * 现在改为让 test APK 的 provider 按文件名在受控目录里读回正文，既不再依赖界面
     * 文本，也避免了 URI 授权差异。
     */
    private fun waitForSavedDocumentFromStore(
        displayName: String,
        relativePath: String? = null,
    ): Pair<Uri, ByteArray> {
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            val result = fixtureOutput(displayName, relativePath)
            val uriText = result.getString(PlatformFixtureSeedProvider.EXTRA_URI)
            val bytes = result.getByteArray(PlatformFixtureSeedProvider.EXTRA_BYTES)
            if (!uriText.isNullOrEmpty() && bytes != null) {
                return Uri.parse(uriText) to bytes
            }
            Thread.sleep(100)
        }
        throw AssertionError("受控目录里没有出现系统保存器写出的目标文件: $displayName")
    }

    private fun fixtureOutput(displayName: String, relativePath: String? = null): Bundle =
        callFixtureSeedProvider(
            PlatformFixtureSeedProvider.METHOD_RESOLVE_SAVED_DOCUMENT,
            Bundle().apply {
                putString(PlatformFixtureSeedProvider.EXTRA_DISPLAY_NAME, displayName)
                putString(PlatformFixtureSeedProvider.EXTRA_RUN_ID, runId)
                if (relativePath != null) {
                    putString(PlatformFixtureSeedProvider.EXTRA_RELATIVE_PATH, relativePath)
                }
            },
        )

    private fun deleteSavedDocument(uri: Uri): Boolean {
        val resolver =
            ApplicationProvider.getApplicationContext<android.content.Context>()
                .contentResolver
        return try {
            if (!DocumentsContract.deleteDocument(resolver, uri)) {
                false
            } else {
                // 删除成功后再查询同一授权 URI。provider 返回空游标或抛出文件不存在
                // 都表示资源已释放；仍能读到条目则必须让平台场景失败。
                val stillExists =
                    try {
                        resolver.query(
                            uri,
                            arrayOf(OpenableColumns.DISPLAY_NAME),
                            null,
                            null,
                            null,
                        )?.use { cursor -> cursor.moveToFirst() } == true
                    } catch (_: Exception) {
                        false
                    }
                !stillExists
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun persistedTreeUris(): Set<String> {
        return InstrumentationRegistry.getInstrumentation().targetContext
            .contentResolver
            .persistedUriPermissions
            .map { it.uri.toString() }
            .toSet()
    }

    private fun waitForNewPersistedTreePermission(): android.content.UriPermission {
        val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
        val deadline = System.currentTimeMillis() + TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            resolver.persistedUriPermissions.firstOrNull {
                it.uri.toString() !in initialPersistedTreeUris
            }?.let { return it }
            Thread.sleep(100)
        }
        throw AssertionError("应用没有取得新的持久目录授权")
    }

    private fun releasePersistedPermission(uri: Uri, readable: Boolean, writable: Boolean) {
        var flags = 0
        if (readable) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
        if (writable) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        if (flags != 0) {
            InstrumentationRegistry.getInstrumentation().targetContext
                .contentResolver
                .releasePersistableUriPermission(uri, flags)
        }
    }

    private fun releaseNewPersistedTreePermissions() {
        val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
        for (permission in resolver.persistedUriPermissions.toList()) {
            if (permission.uri.toString() !in initialPersistedTreeUris) {
                releasePersistedPermission(
                    permission.uri,
                    permission.isReadPermission,
                    permission.isWritePermission,
                )
            }
        }
    }

    private fun runReported(
        scenarioName: String,
        action: () -> Unit,
    ) {
        val baseline = activityResourceSnapshot()
        var failure: Throwable? = null
        try {
            action()
        } catch (error: Throwable) {
            failure = error
            returnFromDocumentsUiForResourceSnapshot()
        }
        val final =
            try {
                if (failure == null) {
                    waitForActivityResourcesToReturnToBaseline(baseline)
                } else {
                    activityResourceSnapshot()
                }
            } catch (error: Throwable) {
                failure = failure ?: error
                emptyMap()
            }
        if (final == baseline) {
            recordCapability(
                "resourceCleanup",
                "activity_resources_returned_to_baseline",
                mapOf("openFdCount" to final["openFdCount"], "pendingPickerCount" to final["pendingPickerCount"]),
            )
        } else if (failure == null) {
            failure = AssertionError("Android 资源未回到基线: baseline=$baseline final=$final")
        }
        writeEvidence(
            scenarioName = scenarioName,
            baseline = baseline,
            final = final,
            failure = failure,
        )
        failure?.let { throw it }
    }

    private class HostedSystemAnrException(message: String) : AssertionError(message)

    private class DocumentsUiFailureException(message: String) : AssertionError(message)

    private fun waitForActivityResourcesToReturnToBaseline(
        baseline: Map<String, Int>,
        snapshot: () -> Map<String, Int> = ::activityResourceSnapshot,
    ): Map<String, Int> {
        val deadline = System.currentTimeMillis() + RESOURCE_SETTLE_TIMEOUT_MS
        var latest = snapshot()
        var stableSamples = 0
        while (System.currentTimeMillis() < deadline) {
            latest = snapshot()
            stableSamples = if (latest == baseline) stableSamples + 1 else 0
            if (stableSamples >= RESOURCE_STABLE_SAMPLE_COUNT) {
                return latest
            }
            // DocumentsUI 返回后，生产 LocalMatch controller 会继续 await 真实
            // SAF 元数据扫描。等待连续样本稳定只消除“Future 尚未完成”的取样竞态；
            // 真正遗漏 closeFd 时计数不会回零，仍会在固定期限后按资源泄漏失败。
            Thread.sleep(RESOURCE_SAMPLE_INTERVAL_MS)
        }
        return latest
    }

    private fun activityResourceSnapshot(): Map<String, Int> {
        val snapshot = AtomicReference<Map<String, Int>>()
        scenario?.onActivity { activity -> snapshot.set(activity.resourceSnapshot()) }
            ?: throw AssertionError("ActivityScenario 已关闭")
        return snapshot.get() ?: throw AssertionError("无法读取 Android 资源快照")
    }

    private fun recordCapability(
        capability: String,
        action: String,
        details: Map<String, Any?> = emptyMap(),
    ) {
        val entry = linkedMapOf<String, Any?>("action" to action).apply { putAll(details) }
        capabilityEvidence.getOrPut(capability) { mutableListOf() }.add(entry)
    }

    private fun recordSelectedArtifact() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val uri = seededAudioUri ?: throw AssertionError("MediaStore fixture URI 已丢失")
        val bytes =
            context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                ?: throw AssertionError("无法回读写入后的 MediaStore fixture")
        recordArtifact(seededAudioName, bytes)
    }

    private fun recordArtifact(name: String, bytes: ByteArray) {
        val sha256 = MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString("") { byte -> "%02x".format(byte) }
        artifacts.add(
            mapOf(
                "name" to name,
                "size" to bytes.size,
                "sha256" to sha256,
            ),
        )
    }

    private fun writeEvidence(
        scenarioName: String,
        baseline: Map<String, Int>,
        final: Map<String, Int>,
        failure: Throwable?,
    ) {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val directory = File(context.cacheDir, "lddc_native_evidence/$runId").apply { mkdirs() }
        val target = File(directory, "$scenarioName.json")
        val temporary = File(directory, "$scenarioName.json.tmp")
        val nativeActionCount =
            capabilityEvidence
                // nativeChannels 中的 SAF 错误映射在打开系统 Picker 前执行，不能
                // 被当作系统 UI 动作。只统计已经形成真实平台能力证据的选择、
                // 媒体和生命周期动作；任一成功动作都会禁止系统 ANR 重试。
                .filterKeys { capability -> capability in setOf("filePicker", "media", "lifecycle") }
                .values
                .sumOf { actions -> actions.size }
        val hostedSystemAnrConfirmed = hostedSystemAnrDetected || failure is HostedSystemAnrException
        val failureCategory =
            when {
                failure == null -> null
                // 真实业务动作已经成功落地时，即使之后出现宿主系统 ANR 也不能重试，
                // 否则会用一次重跑替真实的产品行为作证。此时必须按普通失败分类。
                hostedSystemAnrConfirmed && nativeActionCount > 0 ->
                    if (final != baseline) "resource_cleanup_failure" else "application_failure"
                hostedSystemAnrConfirmed -> "hosted_system_anr"
                // 无系统 ANR 可归因时，资源未回基线仍是最高优先级的确定性失败。
                final != baseline -> "resource_cleanup_failure"
                failure is DocumentsUiFailureException -> "documents_ui_failure"
                else -> "application_failure"
            }
        val payload =
            mapOf(
                "runId" to runId,
                "scenario" to scenarioName,
                "profile" to "platform",
                "platform" to "android",
                "framework" to "uiautomator",
                "steps" to
                    listOf(
                        mapOf(
                            "step" to scenarioName,
                            "success" to (failure == null),
                            "error" to failure?.toString(),
                        ),
                    ),
                "capabilityEvidence" to capabilityEvidence,
                "resources" to
                    mapOf(
                        "baseline" to baseline,
                        "final" to final,
                        "thresholds" to mapOf("openFdCount" to 0, "pendingPickerCount" to 0),
                    ),
                "artifacts" to artifacts,
                "extra" to
                    mapOf(
                        "failureCategory" to
                            failureCategory,
                        "nativeActionCount" to nativeActionCount,
                        // runner 需要独立区分“ANR 挡住了 Picker 清理”与“真的泄漏”：
                        // 系统模态层在场时 Picker 拿不到取消回调，pendingPickerCount
                        // 必然停在 1，这不是产品缺陷，不能用它锁死零动作 ANR 恢复。
                        "resourcesReturnedToBaseline" to (final == baseline),
                    ),
            )
        val jsonObject = JSONObject(payload)
        temporary.writeText(jsonObject.toString(2), Charsets.UTF_8)
        if (target.exists() && !target.delete()) {
            throw AssertionError("无法替换旧 Android evidence")
        }
        if (!temporary.renameTo(target)) {
            throw AssertionError("无法原子写入 Android evidence")
        }

        // connectedDebugAndroidTest 会在 Gradle 任务结束前卸载测试包，应用 cache
        // 随之删除。把同一份 evidence 编码为有界 logcat 分块，runner 才能在卸载后
        // 恢复报告；分块不包含路径、凭据或 fixture 正文。
        val encoded =
            Base64.encodeToString(
                jsonObject.toString().toByteArray(Charsets.UTF_8),
                Base64.NO_WRAP,
            )
        val chunks = encoded.chunked(EVIDENCE_LOG_CHUNK_SIZE)
        chunks.forEachIndexed { index, chunk ->
            Log.i(
                EVIDENCE_LOG_TAG,
                "$EVIDENCE_LOG_PREFIX|$runId|$scenarioName|$index|${chunks.size}|$chunk",
            )
        }
    }
}

private class RecordingNativeResult : MethodChannel.Result {
    var successValue: Any? = null
        private set
    var errorCode: String? = null
        private set
    var errorMessage: String? = null
        private set

    override fun success(result: Any?) {
        successValue = result
    }

    override fun error(
        errorCode: String,
        errorMessage: String?,
        errorDetails: Any?,
    ) {
        this.errorCode = errorCode
        this.errorMessage = errorMessage
    }

    override fun notImplemented() = Unit
}
