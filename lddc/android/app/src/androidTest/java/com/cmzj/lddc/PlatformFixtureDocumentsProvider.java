package com.cmzj.lddc;

import android.content.ContentResolver;
import android.database.Cursor;
import android.database.CursorWindow;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.ProxyFileDescriptorCallback;
import android.os.SystemClock;
import android.os.storage.StorageManager;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import android.provider.DocumentsContract.Root;
import android.provider.DocumentsProvider;
import android.system.ErrnoException;
import android.system.OsConstants;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;

/**
 * 仅供 instrumentation 的真实 DocumentsProvider。
 *
 * DocumentsUI、URI grant、ContentResolver 与 fd 都由 Android 系统实现；该类只把
 * 匿名小文件暴露给系统，避免把测试稳定性绑定到 MediaStore 空根缓存。
 */
public final class PlatformFixtureDocumentsProvider extends DocumentsProvider {
    static final String INTERRUPTED_EXPORT = "lddc-interrupted-export-";
    static final String FULL_EXPORT = "lddc-full-export-";
    static final String SLOW_EXPORT = "lddc-slow-export-";
    private static final String LRC_MIME_TYPE = "application/x-lrc";
    private static final String[] ROOT_COLUMNS = {
            Root.COLUMN_ROOT_ID,
            Root.COLUMN_FLAGS,
            Root.COLUMN_TITLE,
            Root.COLUMN_DOCUMENT_ID,
            Root.COLUMN_MIME_TYPES,
    };
    private static final String[] DOCUMENT_COLUMNS = {
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_LAST_MODIFIED,
            Document.COLUMN_FLAGS,
            Document.COLUMN_SIZE,
    };

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Cursor queryRoots(String[] projection) {
        String[] columns = projection == null ? ROOT_COLUMNS : projection;
        MatrixCursor cursor = new MatrixCursor(columns);
        addRow(cursor, columns, new Object[][] {
                {Root.COLUMN_ROOT_ID, PlatformFixtureStore.ROOT_ID},
                {Root.COLUMN_FLAGS, Root.FLAG_LOCAL_ONLY | Root.FLAG_SUPPORTS_RECENTS
                        | Root.FLAG_SUPPORTS_SEARCH | Root.FLAG_SUPPORTS_IS_CHILD
                        // 保存场景必须声明可创建：ACTION_CREATE_DOCUMENT 的选择器只列出
                        // 支持创建的 root，否则用例无法把导出文件放进受控目录，
                        // 也就无法在不依赖界面显示原始 URI 的前提下回读保存结果。
                        | Root.FLAG_SUPPORTS_CREATE},
                {Root.COLUMN_TITLE, "LDDC Platform Fixtures"},
                {Root.COLUMN_DOCUMENT_ID, PlatformFixtureStore.ROOT_DOCUMENT_ID},
                // 声明夹具实际支持的类型，供系统选择器筛选可读或可写的根目录。
                {Root.COLUMN_MIME_TYPES, "audio/mpeg\n" + LRC_MIME_TYPE},
        });
        return cursor;
    }

    @Override
    public Cursor queryDocument(String documentId, String[] projection) throws FileNotFoundException {
        String[] columns = projection == null ? DOCUMENT_COLUMNS : projection;
        MatrixCursor cursor = new MatrixCursor(columns);
        if (PlatformFixtureStore.ROOT_DOCUMENT_ID.equals(documentId)) {
            addRootDirectory(cursor, columns);
        } else if (PlatformFixtureStore.isDirectoryDocumentId(documentId)) {
            addDirectory(
                    cursor,
                    columns,
                    PlatformFixtureStore.requireDirectory(providerContext(), documentId),
                    PlatformFixtureStore.requireDirectory(providerContext(), documentId).getName());
        } else {
            addFile(cursor, columns, PlatformFixtureStore.requireFixture(providerContext(), documentId));
        }
        return cursor;
    }

    @Override
    public Cursor queryChildDocuments(String parentDocumentId, String[] projection, String sortOrder)
            throws FileNotFoundException {
        if (PlatformFixtureStore.ROOT_DOCUMENT_ID.equals(parentDocumentId)) {
            return directoriesCursor(projection, PlatformFixtureStore.allRunDirectories(providerContext()));
        }
        File directory = PlatformFixtureStore.requireDirectory(providerContext(), parentDocumentId);
        List<File> fixtures = PlatformFixtureStore.fixturesInDirectory(providerContext(), directory);
        String[] columns = projection == null ? DOCUMENT_COLUMNS : projection;
        String caller = getCallingPackage();
        String testPackage = providerContext().getPackageName();
        boolean scanCaller = caller != null && testPackage.equals(caller + ".test");
        int queryCount = 0;
        if (scanCaller) {
            try {
                // 系统选择器的目录预览不计入应用扫描查询次数。
                queryCount = PlatformFixtureStore.recordChildQuery(directory);
            } catch (IOException error) {
                throw new IllegalStateException("无法记录测试目录枚举次数", error);
            }
        }
        boolean large = scanCaller && startLargeScan(directory);
        MatrixCursor rows = large ? largeDirectoryCursor(columns, directory)
                : scanCaller ? directoryCursor(columns, directory) : new MatrixCursor(columns);
        if (large && queryCount == 1) {
            // 首次查询把真实音频放在大目录末尾，确认应用确实读到了后续窗口。
            addLargeDirectoryRows(rows, columns, parentDocumentId);
        }
        for (File fixture : fixtures) {
            if (fixture.isDirectory()) {
                addDirectory(rows, columns, fixture, fixture.getName());
            } else {
                addFile(rows, columns, fixture);
            }
        }
        if (large) {
            // 后续查询反转真实条目与填充行的先后，模拟排序不稳定的远程提供方。
            if (queryCount > 1) addLargeDirectoryRows(rows, columns, parentDocumentId);
            try {
                PlatformFixtureStore.writeScanState(directory, "rows:" + rows.getCount());
            } catch (IOException error) {
                rows.close();
                throw new IllegalStateException("无法记录测试目录条目数", error);
            }
        }
        return rows;
    }

    private static void addLargeDirectoryRows(MatrixCursor rows, String[] columns, String parentDocumentId) {
        for (int i = 0; i < PlatformFixtureStore.LARGE_DIRECTORY_ROWS; i++) {
            String displayName = "non-audio-" + i + ".txt";
            addRow(rows, columns, new Object[][] {
                    {Document.COLUMN_DOCUMENT_ID, parentDocumentId + "/" + displayName},
                    {Document.COLUMN_DISPLAY_NAME, displayName},
                    {Document.COLUMN_MIME_TYPE, "text/plain"},
                    {Document.COLUMN_SIZE, 0L},
            });
        }
    }

    private MatrixCursor directoryCursor(String[] columns, File directory) {
        return new MatrixCursor(columns) {
            @Override
            public void close() {
                boolean heldClose;
                try {
                    // 只阻塞 close 的 Binder 请求，打开游标和读取列信息正常完成。
                    heldClose = awaitDocumentIoRelease(
                            directory, PlatformFixtureSeedProvider.HOLD_CURSOR_CLOSE, "closing_cursor");
                } catch (IOException error) {
                    throw new IllegalStateException("测试未能放行游标关闭", error);
                } finally {
                    super.close();
                }
                if (heldClose) reportDocumentIoClosed(directory);
            }
        };
    }

    private MatrixCursor largeDirectoryCursor(String[] columns, File directory) throws FileNotFoundException {
        final boolean observePermission;
        try {
            observePermission = PlatformFixtureSeedProvider.HOLD_REVOKE_WINDOW.equals(
                    PlatformFixtureStore.slowDocumentIoState(directory));
        } catch (IOException error) {
            throw new IllegalStateException("无法读取游标测试状态", error);
        }
        final String holdState = observePermission ? PlatformFixtureSeedProvider.HOLD_REVOKE_WINDOW
                : PlatformFixtureSeedProvider.HOLD_NEXT_WINDOW;
        final Uri treeUri = observePermission ? DocumentsContract.buildTreeDocumentUri(
                PlatformFixtureStore.DOCUMENT_AUTHORITY,
                PlatformFixtureStore.directoryDocumentId(providerContext(), directory)) : null;
        final ContentResolver resolver = providerContext().getContentResolver();
        return new MatrixCursor(columns) {
            private boolean heldWindow;

            @Override
            public void fillWindow(int position, CursorWindow window) {
                if (position > 0) {
                    try {
                        // 首窗正常返回，只在系统通过 Binder 填充后续窗口时阻塞。
                        heldWindow |= awaitDocumentIoRelease(directory, holdState, "reading_window");
                    } catch (IOException error) {
                        throw new IllegalStateException("测试未能放行后续游标窗口", error);
                    }
                }
                super.fillWindow(position, window);
            }

            @Override
            public void close() {
                super.close();
                if (!heldWindow) return;
                if (!observePermission) {
                    reportDocumentIoClosed(directory);
                    return;
                }
                // 在实际关闭时读取系统的出站持久授权，避免两次跨进程轮询误判事件顺序。
                boolean stillGranted = resolver.getOutgoingPersistedUriPermissions()
                        .stream().anyMatch(permission -> permission.getUri().equals(treeUri));
                reportDocumentIoClosed(directory, stillGranted ? "closed_with_grant" : "closed_without_grant");
            }
        };
    }

    private boolean startLargeScan(File directory) {
        try {
            String state = PlatformFixtureStore.scanState(directory);
            if ("hold".equals(state)) {
                // 跨进程用夹具目录内的状态文件同步，等测试实际点击取消后再返回。
                PlatformFixtureStore.writeScanState(directory, "querying");
                long deadline = android.os.SystemClock.elapsedRealtime() + 15_000;
                while (!"released".equals(PlatformFixtureStore.scanState(directory))) {
                    if (android.os.SystemClock.elapsedRealtime() >= deadline) {
                        throw new IllegalStateException("测试未在期限内解除目录查询阻塞");
                    }
                    android.os.SystemClock.sleep(50);
                }
            }
            return !state.isEmpty();
        } catch (IOException error) {
            throw new IllegalStateException("无法读取目录查询夹具", error);
        }
    }

    @Override
    public Cursor queryRecentDocuments(String rootId, String[] projection) throws FileNotFoundException {
        requireRoot(rootId);
        return filesCursor(projection, PlatformFixtureStore.allFixtures(providerContext()));
    }

    @Override
    public Cursor querySearchDocuments(String rootId, String query, String[] projection)
            throws FileNotFoundException {
        requireRoot(rootId);
        List<File> matches = new ArrayList<>();
        String normalized = query == null ? "" : query.toLowerCase(java.util.Locale.ROOT);
        for (File file : PlatformFixtureStore.allFixtures(providerContext())) {
            if (file.getName().toLowerCase(java.util.Locale.ROOT).contains(normalized)) {
                matches.add(file);
            }
        }
        return filesCursor(projection, matches);
    }

    @Override
    public ParcelFileDescriptor openDocument(
            String documentId,
            String mode,
            CancellationSignal signal) throws FileNotFoundException {
        File fixture = PlatformFixtureStore.requireFixture(providerContext(), documentId);
        if ("r".equals(mode) && fixture.getName().startsWith("lddc-platform-")
                && providerContext().getPackageName().equals(getCallingPackage() + ".test")) {
            ParcelFileDescriptor delayed = openBlockedAudio(fixture);
            if (delayed != null) return delayed;
        }
        // 系统保存器先创建文档，应用随后打开写流。只拒绝本次故障用例的写入。
        if (mode.contains("w")) {
            String name = fixture.getName();
            if (name.startsWith(SLOW_EXPORT)) {
                return openBlockedOutput(fixture);
            }
            if (name.startsWith("lddc-denied-export-")) {
                throw new SecurityException("fixture_write_denied");
            }
            if (name.startsWith(INTERRUPTED_EXPORT)) {
                return openFailingWrite(fixture, OsConstants.EIO);
            }
            if (name.startsWith(FULL_EXPORT)) {
                return openFailingWrite(fixture, OsConstants.ENOSPC);
            }
        }
        return ParcelFileDescriptor.open(fixture, ParcelFileDescriptor.parseMode(mode));
    }

    @android.annotation.TargetApi(26)
    private ParcelFileDescriptor openBlockedOutput(File fixture) throws FileNotFoundException {
        File directory = fixture.getParentFile();
        try {
            // 写入回调在 provider 进程等待，控制接口仍可接收放行命令。
            return providerContext().getSystemService(StorageManager.class).openProxyFileDescriptor(
                    ParcelFileDescriptor.MODE_READ_WRITE,
                    new ProxyFileDescriptorCallback() {
                        @Override
                        public long onGetSize() {
                            return fixture.length();
                        }

                        @Override
                        public int onWrite(long offset, int size, byte[] data) throws ErrnoException {
                            try {
                                awaitDocumentIoRelease(directory, PlatformFixtureSeedProvider.HOLD_WRITE, "writing");
                                try (RandomAccessFile output = new RandomAccessFile(fixture, "rw")) {
                                    output.seek(offset);
                                    output.write(data, 0, size);
                                }
                                return size;
                            } catch (IOException error) {
                                throw new ErrnoException("fixture slow write", OsConstants.EIO, error);
                            }
                        }

                        @Override
                        public void onRelease() {
                            reportDocumentIoClosed(directory);
                        }
                    },
                    new Handler(Looper.getMainLooper()));
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException(error.getMessage());
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    private ParcelFileDescriptor openBlockedAudio(File fixture) throws FileNotFoundException {
        File directory = fixture.getParentFile();
        try {
            // 先让真实 Binder 调用进入阻塞，再由用例销毁 Activity 并放行。
            if (!awaitDocumentIoRelease(directory, PlatformFixtureSeedProvider.HOLD_OPEN, "opening")) return null;
            return providerContext().getSystemService(StorageManager.class).openProxyFileDescriptor(
                    ParcelFileDescriptor.MODE_READ_ONLY,
                    new ProxyFileDescriptorCallback() {
                        @Override
                        public long onGetSize() {
                            return fixture.length();
                        }

                        @Override
                        public void onRelease() {
                            reportDocumentIoClosed(directory);
                        }
                    },
                    new Handler(Looper.getMainLooper()));
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException(error.getMessage());
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    private boolean awaitDocumentIoRelease(File directory, String holdState, String phase)
            throws IOException {
        // 各阶段使用不同等待条件。准备慢写用例时仍需正常读取源文件。
        if (!holdState.equals(PlatformFixtureStore.slowDocumentIoState(directory))) return false;
        PlatformFixtureStore.writeSlowDocumentIoState(directory, phase);
        long deadline = SystemClock.elapsedRealtime() + 25_000;
        while (!"released".equals(PlatformFixtureStore.slowDocumentIoState(directory))) {
            if (SystemClock.elapsedRealtime() >= deadline) {
                throw new IOException("测试未在期限内放行文档操作");
            }
            SystemClock.sleep(50);
        }
        return true;
    }

    private void reportDocumentIoClosed(File directory) {
        reportDocumentIoClosed(directory, "closed");
    }

    private void reportDocumentIoClosed(File directory, String state) {
        // 只从提供方的关闭回调记录资源已释放。
        try {
            PlatformFixtureStore.writeSlowDocumentIoState(directory, state);
        } catch (IOException error) {
            android.util.Log.e("LDDC_FIXTURE", "无法记录文档资源已关闭", error);
        }
    }

    @android.annotation.TargetApi(26)
    private ParcelFileDescriptor openFailingWrite(File fixture, int errno) throws FileNotFoundException {
        try {
            // 真实描述符打开成功，Android 在应用发起写入时收到 errno。空间不足仅由
            // 夹具返回，不消耗设备空间。EIO 用例先留下一个字节，模拟已有部分内容落盘。
            return providerContext().getSystemService(StorageManager.class).openProxyFileDescriptor(
                    ParcelFileDescriptor.MODE_READ_WRITE,
                    new ProxyFileDescriptorCallback() {
                        @Override
                        public long onGetSize() {
                            return fixture.length();
                        }

                        @Override
                        public int onWrite(long offset, int size, byte[] data) throws ErrnoException {
                            if (errno == OsConstants.EIO) {
                                try {
                                    Files.write(fixture.toPath(), new byte[] {data[0]});
                                } catch (IOException error) {
                                    throw new ErrnoException("fixture partial write", OsConstants.EACCES, error);
                                }
                            }
                            throw new ErrnoException("fixture write", errno);
                        }

                        @Override
                        public void onRelease() {}
                    },
                    new Handler(Looper.getMainLooper()));
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException("无法打开故障写入夹具");
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    @Override
    public void deleteDocument(String documentId) throws FileNotFoundException {
        File fixture = PlatformFixtureStore.requireFixture(providerContext(), documentId);
        if (!fixture.delete()) throw new FileNotFoundException("无法删除 platform fixture");
    }

    @Override
    public String createDocument(String parentDocumentId, String mimeType, String displayName)
            throws FileNotFoundException {
        try {
            if (Document.MIME_TYPE_DIR.equals(mimeType)) {
                File directory = PlatformFixtureStore.createDirectory(
                        providerContext(), parentDocumentId, displayName);
                return PlatformFixtureStore.directoryDocumentId(providerContext(), directory);
            }
            File fixture = PlatformFixtureStore.createFixture(
                    providerContext(), parentDocumentId, displayName);
            return PlatformFixtureStore.documentId(providerContext(), fixture);
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException("无法创建 platform fixture");
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    @Override
    public boolean isChildDocument(String parentDocumentId, String documentId) {
        try {
            File parent = PlatformFixtureStore.ROOT_DOCUMENT_ID.equals(parentDocumentId)
                    ? new File(providerContext().getFilesDir(), "platform_documents")
                    : PlatformFixtureStore.requireDirectory(providerContext(), parentDocumentId);
            File child = PlatformFixtureStore.isDirectoryDocumentId(documentId)
                    ? PlatformFixtureStore.requireDirectory(providerContext(), documentId)
                    : PlatformFixtureStore.requireFixture(providerContext(), documentId);
            File canonicalParent = parent.getCanonicalFile();
            File canonicalChild = child.getCanonicalFile();
            // SAF 校验树 URI 时会询问任意深度的后代，不能只接受直接子项。
            return !canonicalChild.equals(canonicalParent)
                    && canonicalChild.toPath().startsWith(canonicalParent.toPath());
        } catch (FileNotFoundException ignored) {
            return false;
        } catch (IOException ignored) {
            return false;
        }
    }

    private Cursor directoriesCursor(String[] projection, List<File> directories)
            throws FileNotFoundException {
        String[] columns = projection == null ? DOCUMENT_COLUMNS : projection;
        MatrixCursor cursor = new MatrixCursor(columns);
        for (File directory : directories) {
            addDirectory(cursor, columns, directory, "LDDCPlatformTest");
        }
        return cursor;
    }

    private MatrixCursor filesCursor(String[] projection, List<File> files) throws FileNotFoundException {
        String[] columns = projection == null ? DOCUMENT_COLUMNS : projection;
        MatrixCursor cursor = new MatrixCursor(columns);
        for (File file : files) addFile(cursor, columns, file);
        return cursor;
    }

    private void addRootDirectory(MatrixCursor cursor, String[] columns) {
        addRow(cursor, columns, new Object[][] {
                {Document.COLUMN_DOCUMENT_ID, PlatformFixtureStore.ROOT_DOCUMENT_ID},
                {Document.COLUMN_DISPLAY_NAME, "LDDC Platform Fixtures"},
                {Document.COLUMN_MIME_TYPE, Document.MIME_TYPE_DIR},
                {Document.COLUMN_FLAGS, Document.FLAG_DIR_PREFERS_LAST_MODIFIED},
                {Document.COLUMN_SIZE, 0L},
        });
    }

    private void addDirectory(
            MatrixCursor cursor,
            String[] columns,
            File directory,
            String displayName)
            throws FileNotFoundException {
        addRow(cursor, columns, new Object[][] {
                {Document.COLUMN_DOCUMENT_ID,
                        PlatformFixtureStore.directoryDocumentId(providerContext(), directory)},
                {Document.COLUMN_DISPLAY_NAME, displayName},
                {Document.COLUMN_MIME_TYPE, Document.MIME_TYPE_DIR},
                {Document.COLUMN_LAST_MODIFIED, directory.lastModified()},
                {Document.COLUMN_FLAGS, Document.FLAG_DIR_SUPPORTS_CREATE
                        | Document.FLAG_DIR_PREFERS_LAST_MODIFIED},
                {Document.COLUMN_SIZE, 0L},
        });
    }

    private void addFile(MatrixCursor cursor, String[] columns, File file) throws FileNotFoundException {
        String mimeType = file.getName().toLowerCase(java.util.Locale.ROOT).endsWith(".lrc")
                ? LRC_MIME_TYPE
                : "audio/mpeg";
        addRow(cursor, columns, new Object[][] {
                {Document.COLUMN_DOCUMENT_ID, PlatformFixtureStore.documentId(providerContext(), file)},
                {Document.COLUMN_DISPLAY_NAME, file.getName()},
                {Document.COLUMN_MIME_TYPE, mimeType},
                {Document.COLUMN_LAST_MODIFIED, file.lastModified()},
                {Document.COLUMN_FLAGS, Document.FLAG_SUPPORTS_WRITE | Document.FLAG_SUPPORTS_DELETE},
                {Document.COLUMN_SIZE, file.length()},
        });
    }

    private void requireRoot(String rootId) throws FileNotFoundException {
        if (!PlatformFixtureStore.ROOT_ID.equals(rootId)) {
            throw new FileNotFoundException("未知 fixture rootId");
        }
    }

    private android.content.Context providerContext() throws FileNotFoundException {
        android.content.Context context = getContext();
        if (context == null) throw new FileNotFoundException("provider context 不可用");
        return context;
    }

    private static void addRow(MatrixCursor cursor, String[] columns, Object[][] values) {
        MatrixCursor.RowBuilder row = cursor.newRow();
        for (String column : columns) {
            Object value = null;
            for (Object[] entry : values) {
                if (column.equals(entry[0])) {
                    value = entry[1];
                    break;
                }
            }
            row.add(value);
        }
    }
}
