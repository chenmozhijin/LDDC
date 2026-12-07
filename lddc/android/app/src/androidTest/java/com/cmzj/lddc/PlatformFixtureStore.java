package com.cmzj.lddc;

import android.content.Context;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.util.Base64;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.regex.Pattern;

/** test APK 两个 provider 共用的有界文件存储，不依赖 Kotlin runtime。 */
final class PlatformFixtureStore {
    static final String DOCUMENT_AUTHORITY = "com.cmzj.lddc.test.platform.documents";
    static final String ROOT_ID = "lddc_platform_fixtures";
    static final String ROOT_DOCUMENT_ID = "root";
    static final int LARGE_DIRECTORY_ROWS = 20_000;
    private static final String LARGE_DIRECTORY_MARKER = ".large-directory";
    private static final String SLOW_DOCUMENT_IO_MARKER = ".slow-document-io";
    private static final String CHILD_QUERY_COUNTER = ".child-query-count";

    private static final String FILE_DOCUMENT_PREFIX = "fixture:";
    private static final String DIRECTORY_DOCUMENT_PREFIX = "directory:";
    private static final String FIXTURE_DIRECTORY = "platform_documents";
    private static final Pattern SAFE_SEGMENT = Pattern.compile("[A-Za-z0-9._ -]+");

    private PlatformFixtureStore() {}

    static Uri seedFile(
            Context context,
            String runId,
            String displayName,
            byte[] bytes) throws IOException {
        if (bytes.length == 0 || bytes.length > 64 * 1024) {
            throw new IllegalArgumentException("fixture 大小必须在 1 到 64 KiB 之间");
        }
        File runDirectory = new File(root(context), safeSegment(runId));
        if (!runDirectory.mkdirs() && !runDirectory.isDirectory()) {
            throw new IOException("无法创建 Android platform fixture 目录");
        }
        File fixture = new File(runDirectory, safeSegment(displayName));
        Files.write(fixture.toPath(), bytes);
        Uri documentUri = DocumentsContract.buildDocumentUri(
                DOCUMENT_AUTHORITY,
                documentIdFor(relativePath(context, fixture)));
        // connectedAndroidTest 刚安装 test APK 时，DocumentsUI 可能仍缓存安装前的
        // roots。按 DocumentsProvider 契约通知根和文档变化，让下次启动重新查询。
        context.getContentResolver().notifyChange(
                DocumentsContract.buildRootsUri(DOCUMENT_AUTHORITY), null, false);
        context.getContentResolver().notifyChange(documentUri, null, false);
        return documentUri;
    }

    static Uri seedFileAtRelativePath(
            Context context,
            String runId,
            String relativePath,
            byte[] bytes) throws IOException {
        if (bytes.length == 0 || bytes.length > 64 * 1024) {
            throw new IllegalArgumentException("fixture 大小必须在 1 到 64 KiB 之间");
        }
        String[] segments = safeRelativeSegments(relativePath);
        File runDirectory = new File(root(context), safeSegment(runId));
        if (!runDirectory.mkdirs() && !runDirectory.isDirectory()) {
            throw new IOException("无法创建 Android platform fixture 目录");
        }
        File parent = runDirectory;
        for (int index = 0; index < segments.length - 1; index++) {
            parent = new File(parent, segments[index]);
            if (!parent.mkdir() && !parent.isDirectory()) {
                throw new IOException("无法创建嵌套 fixture 目录");
            }
        }
        File fixture = new File(parent, segments[segments.length - 1]).getCanonicalFile();
        ensureInsideRoot(root(context).getCanonicalFile(), fixture);
        Files.write(fixture.toPath(), bytes);
        Uri documentUri = DocumentsContract.buildDocumentUri(
                DOCUMENT_AUTHORITY, documentIdFor(relativePath(context, fixture)));
        context.getContentResolver().notifyChange(documentUri, null, false);
        return documentUri;
    }

    static String relativePathFromRun(Context context, String runId, File fixture) throws IOException {
        File root = runDirectory(context, runId).getCanonicalFile();
        File child = fixture.getCanonicalFile();
        ensureInsideDirectory(root, child);
        return root.toPath().relativize(child.toPath())
                .toString().replace(File.separatorChar, '/');
    }

    static File findFixtureByRunRelativePath(Context context, String runId, String relativePath)
            throws IOException {
        String[] segments = safeRelativeSegments(relativePath);
        File runRoot = runDirectory(context, runId).getCanonicalFile();
        File fixture = runRoot;
        for (String segment : segments) fixture = new File(fixture, segment);
        fixture = fixture.getCanonicalFile();
        ensureInsideDirectory(runRoot, fixture);
        return fixture.isFile() ? fixture : null;
    }

    static Uri missingFixtureUri(String runId) {
        String relativePath = safeSegment(runId) + "/missing-fixture.mp3";
        return DocumentsContract.buildDocumentUri(
                DOCUMENT_AUTHORITY,
                documentIdFor(relativePath));
    }

    static File runDirectory(Context context, String runId) throws FileNotFoundException {
        return requireDirectory(
                context, documentIdFor(DIRECTORY_DOCUMENT_PREFIX, safeSegment(runId)));
    }

    static Uri runTreeUri(String runId) {
        return DocumentsContract.buildTreeDocumentUri(
                DOCUMENT_AUTHORITY, documentIdFor(DIRECTORY_DOCUMENT_PREFIX, safeSegment(runId)));
    }

    static void writeScanState(File directory, String state) throws IOException {
        Files.write(new File(directory, LARGE_DIRECTORY_MARKER).toPath(),
                state.getBytes(StandardCharsets.UTF_8));
    }

    static String scanState(File directory) throws IOException {
        return readMarker(directory, LARGE_DIRECTORY_MARKER);
    }

    static void writeSlowDocumentIoState(File directory, String state) throws IOException {
        Files.write(new File(directory, SLOW_DOCUMENT_IO_MARKER).toPath(),
                state.getBytes(StandardCharsets.UTF_8));
    }

    static String slowDocumentIoState(File directory) throws IOException {
        return readMarker(directory, SLOW_DOCUMENT_IO_MARKER);
    }

    private static String readMarker(File directory, String name) throws IOException {
        File marker = new File(directory, name);
        return marker.isFile()
                ? new String(Files.readAllBytes(marker.toPath()), StandardCharsets.UTF_8) : "";
    }

    static int recordChildQuery(File directory) throws IOException {
        File counter = new File(directory, CHILD_QUERY_COUNTER);
        int count = counter.isFile()
                ? Integer.parseInt(new String(Files.readAllBytes(counter.toPath()), StandardCharsets.UTF_8))
                : 0;
        int next = count + 1;
        Files.write(counter.toPath(), Integer.toString(next).getBytes(StandardCharsets.UTF_8));
        return next;
    }

    static int childQueryCount(Context context, String runId, String relativePath) throws IOException {
        File directory = runDirectory(context, runId);
        if (relativePath != null) {
            for (String segment : safeRelativeSegments(relativePath)) {
                directory = new File(directory, segment);
            }
        }
        File counter = new File(directory.getCanonicalFile(), CHILD_QUERY_COUNTER);
        return counter.isFile()
                ? Integer.parseInt(new String(Files.readAllBytes(counter.toPath()), StandardCharsets.UTF_8))
                : 0;
    }

    static void cleanupRun(Context context, String runId) throws IOException {
        File root = root(context).getCanonicalFile();
        File runDirectory = new File(root, safeSegment(runId)).getCanonicalFile();
        ensureInsideRoot(root, runDirectory);
        deleteRecursively(runDirectory);
    }

    static List<File> allFixtures(Context context) {
        List<File> files = new ArrayList<>();
        collectFiles(root(context), files);
        files.sort(Comparator.comparingLong(File::lastModified).reversed());
        return files;
    }

    /**
     * 按显示名在受控根目录内查找系统保存器（`ACTION_CREATE_DOCUMENT`）产出的文件。
     *
     * 文档 URI 的读取权限由系统只授予发起保存的应用进程，测试进程直接 `query` 会撞
     * `SecurityException`；而 test APK 与 provider 同 uid，可以直接读自己存的文件，
     * 因此这里取代了过去"扫描界面上的 content:// 文本"的取回方式。
     */
    static File findFixtureByDisplayName(Context context, String displayName) {
        for (File file : allFixtures(context)) {
            if (file.getName().equals(displayName)) return file;
        }
        return null;
    }

    static Uri documentUri(Context context, File fixture) throws FileNotFoundException {
        return DocumentsContract.buildDocumentUri(DOCUMENT_AUTHORITY, documentId(context, fixture));
    }

    static List<File> allRunDirectories(Context context) {
        List<File> directories = new ArrayList<>();
        File[] children = root(context).listFiles();
        if (children != null) {
            for (File child : children) {
                if (child.isDirectory()) directories.add(child);
            }
        }
        directories.sort(Comparator.comparingLong(File::lastModified).reversed());
        return directories;
    }

    static List<File> fixturesInDirectory(Context context, File directory) throws FileNotFoundException {
        File required = requireDirectory(context, directoryDocumentId(context, directory));
        List<File> files = new ArrayList<>();
        File[] children = required.listFiles();
        if (children != null) {
            for (File child : children) {
                if (!isControlFile(child)) {
                    files.add(child);
                }
            }
        }
        files.sort(Comparator.comparingLong(File::lastModified).reversed());
        return files;
    }

    static File requireFixture(Context context, String documentId) throws FileNotFoundException {
        File fixture = resolveDocument(context, documentId, FILE_DOCUMENT_PREFIX);
        if (!fixture.isFile()) throw new FileNotFoundException("fixture 文件不存在");
        return fixture;
    }

    static File requireDirectory(Context context, String documentId) throws FileNotFoundException {
        File directory = resolveDocument(context, documentId, DIRECTORY_DOCUMENT_PREFIX);
        if (!directory.isDirectory()) throw new FileNotFoundException("fixture 目录不存在");
        return directory;
    }

    static boolean isDirectoryDocumentId(String documentId) {
        return documentId != null && documentId.startsWith(DIRECTORY_DOCUMENT_PREFIX);
    }

    static String documentId(Context context, File fixture) throws FileNotFoundException {
        try {
            return documentIdFor(relativePath(context, fixture));
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException("无法解析 fixture 路径");
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    static String directoryDocumentId(Context context, File directory) throws FileNotFoundException {
        try {
            return documentIdFor(DIRECTORY_DOCUMENT_PREFIX, relativePath(context, directory));
        } catch (IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException("无法解析 fixture 目录");
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    static File createFixture(
            Context context,
            String parentDocumentId,
            String displayName) throws IOException {
        File directory = requireDirectory(context, parentDocumentId);
        File fixture = new File(directory, safeSegment(displayName)).getCanonicalFile();
        ensureInsideRoot(root(context).getCanonicalFile(), fixture);
        if (!fixture.createNewFile()) throw new IOException("fixture 文件已存在");
        return fixture;
    }

    static File createDirectory(
            Context context,
            String parentDocumentId,
            String displayName) throws IOException {
        File parent = requireDirectory(context, parentDocumentId);
        File directory = new File(parent, safeSegment(displayName)).getCanonicalFile();
        ensureInsideRoot(root(context).getCanonicalFile(), directory);
        if (!directory.mkdir()) throw new IOException("fixture 目录已存在或无法创建");
        return directory;
    }

    private static File root(Context context) {
        return new File(context.getFilesDir(), FIXTURE_DIRECTORY);
    }

    private static String safeSegment(String value) {
        if (value == null || !SAFE_SEGMENT.matcher(value).matches() ||
                value.trim().isEmpty() || ".".equals(value) || "..".equals(value)) {
            throw new IllegalArgumentException("fixture 路径片段非法");
        }
        return value;
    }

    private static String[] safeRelativeSegments(String relativePath) {
        if (relativePath == null || relativePath.isEmpty()) {
            throw new IllegalArgumentException("fixture 相对路径为空");
        }
        String[] segments = relativePath.split("/", -1);
        for (String segment : segments) safeSegment(segment);
        return segments;
    }

    static String relativePath(Context context, File file) throws IOException {
        File root = root(context).getCanonicalFile();
        File canonical = file.getCanonicalFile();
        ensureInsideRoot(root, canonical);
        return root.toPath().relativize(canonical.toPath()).toString().replace(File.separatorChar, '/');
    }

    private static String documentIdFor(String relativePath) {
        return documentIdFor(FILE_DOCUMENT_PREFIX, relativePath);
    }

    private static String documentIdFor(String prefix, String relativePath) {
        String encoded = Base64.encodeToString(
                relativePath.getBytes(StandardCharsets.UTF_8),
                Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
        return prefix + encoded;
    }

    private static File resolveDocument(
            Context context,
            String documentId,
            String prefix) throws FileNotFoundException {
        if (!documentId.startsWith(prefix)) throw new FileNotFoundException("未知 fixture documentId");
        try {
            String encoded = documentId.substring(prefix.length());
            String relativePath = new String(
                    Base64.decode(encoded, Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING),
                    StandardCharsets.UTF_8);
            File root = root(context).getCanonicalFile();
            File resolved = new File(root, relativePath).getCanonicalFile();
            ensureInsideRoot(root, resolved);
            return resolved;
        } catch (IllegalArgumentException | IOException error) {
            FileNotFoundException wrapped = new FileNotFoundException("fixture documentId 非法");
            wrapped.initCause(error);
            throw wrapped;
        }
    }

    private static void ensureInsideRoot(File root, File child) throws IOException {
        if (!child.getPath().startsWith(root.getPath() + File.separator)) {
            throw new IOException("fixture 路径越出受控根目录");
        }
    }

    private static void ensureInsideDirectory(File root, File child) throws IOException {
        if (!child.getPath().startsWith(root.getPath() + File.separator)) {
            throw new IOException("fixture 路径越出测试目录");
        }
    }

    private static void collectFiles(File directory, List<File> output) {
        File[] children = directory.listFiles();
        if (children == null) return;
        for (File child : children) {
            if (child.isDirectory()) {
                collectFiles(child, output);
            } else if (child.isFile() && !isControlFile(child)) {
                output.add(child);
            }
        }
    }

    private static boolean isControlFile(File file) {
        String name = file.getName();
        return LARGE_DIRECTORY_MARKER.equals(name) || SLOW_DOCUMENT_IO_MARKER.equals(name)
                || CHILD_QUERY_COUNTER.equals(name);
    }

    private static void deleteRecursively(File file) throws IOException {
        if (!file.exists()) return;
        if (file.isDirectory()) {
            File[] children = file.listFiles();
            if (children != null) {
                for (File child : children) deleteRecursively(child);
            }
        }
        if (!file.delete()) throw new IOException("无法清理 platform fixture");
    }
}
