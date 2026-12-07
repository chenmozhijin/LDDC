package com.cmzj.lddc;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;

/** 只负责当前 runId 的 seed/cleanup，不提供 query 或 openFile。 */
public final class PlatformFixtureSeedProvider extends ContentProvider {
    public static final String AUTHORITY = "com.cmzj.lddc.test.platform.seed";
    public static final String METHOD_SEED_FILE = "seedFile";
    public static final String METHOD_READ_CHILD_QUERY_COUNT = "readChildQueryCount";
    public static final String METHOD_CLEANUP_RUN = "cleanupRun";
    public static final String METHOD_ENABLE_LARGE_DIRECTORY = "enableLargeDirectory";
    public static final String METHOD_READ_SCAN_STATE = "readScanState";
    public static final String METHOD_UNBLOCK_SCAN = "unblockScan";
    public static final String EXTRA_SCAN_STATE = "scanState";
    public static final String EXTRA_HOLD_SCAN = "holdScan";
    public static final String METHOD_SLOW_DOCUMENT_IO_STATE = "slowDocumentIoState";
    public static final String EXTRA_DOCUMENT_IO_STATE = "documentIoState";
    public static final String HOLD_OPEN = "hold_open";
    public static final String HOLD_WRITE = "hold_write";
    public static final String HOLD_NEXT_WINDOW = "hold_next_window";
    public static final String HOLD_REVOKE_WINDOW = "hold_revoke_window";
    public static final String HOLD_CURSOR_CLOSE = "hold_cursor_close";
    public static final String METHOD_GRANT_MISSING_AUDIO = "grantMissingAudio";
    public static final String METHOD_REVOKE_URI = "revokeUri";
    public static final String METHOD_RESOLVE_SAVED_DOCUMENT = "resolveSavedDocument";
    public static final String EXTRA_RUN_ID = "runId";
    public static final String EXTRA_DISPLAY_NAME = "displayName";
    public static final String EXTRA_BYTES = "bytes";
    public static final String EXTRA_URI = "uri";
    public static final String EXTRA_RELATIVE_PATH = "relativePath";

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Bundle call(String method, String arg, Bundle extras) {
        if (getContext() == null) throw new IllegalStateException("seed provider context 不可用");
        try {
            if (METHOD_SEED_FILE.equals(method)) {
                if (extras == null) throw new IllegalArgumentException("seedFile 缺少参数");
                String runId = requireText(extras.getString(EXTRA_RUN_ID), EXTRA_RUN_ID);
                String displayName = requireText(extras.getString(EXTRA_DISPLAY_NAME), EXTRA_DISPLAY_NAME);
                byte[] bytes = extras.getByteArray(EXTRA_BYTES);
                if (bytes == null) throw new IllegalArgumentException("seedAudio 缺少 bytes");
                String relativePath = extras.getString(EXTRA_RELATIVE_PATH);
                Uri uri = relativePath == null
                        ? PlatformFixtureStore.seedFile(getContext(), runId, displayName, bytes)
                        : PlatformFixtureStore.seedFileAtRelativePath(
                                getContext(), runId, relativePath, bytes);
                Bundle result = new Bundle();
                result.putString(EXTRA_URI, uri.toString());
                result.putString(
                        EXTRA_RELATIVE_PATH,
                        relativePath == null ? displayName : relativePath);
                return result;
            }
            if (METHOD_READ_CHILD_QUERY_COUNT.equals(method)) {
                String runId = requireText(
                        extras == null ? null : extras.getString(EXTRA_RUN_ID), EXTRA_RUN_ID);
                String relativePath = extras.getString(EXTRA_RELATIVE_PATH);
                Bundle result = new Bundle();
                result.putInt(
                        "queryCount",
                        PlatformFixtureStore.childQueryCount(getContext(), runId, relativePath));
                return result;
            }
            if (METHOD_ENABLE_LARGE_DIRECTORY.equals(method)
                    || METHOD_READ_SCAN_STATE.equals(method)
                    || METHOD_UNBLOCK_SCAN.equals(method)) {
                String runId = requireText(
                        extras == null ? null : extras.getString(EXTRA_RUN_ID),
                        EXTRA_RUN_ID);
                File runDirectory = PlatformFixtureStore.runDirectory(getContext(), runId);
                Bundle result = new Bundle();
                if (METHOD_READ_SCAN_STATE.equals(method)) {
                    result.putString(EXTRA_SCAN_STATE, PlatformFixtureStore.scanState(runDirectory));
                } else {
                    String state = METHOD_UNBLOCK_SCAN.equals(method)
                            ? "released" : extras.getBoolean(EXTRA_HOLD_SCAN) ? "hold" : "ready";
                    PlatformFixtureStore.writeScanState(runDirectory, state);
                }
                return result;
            }
            if (METHOD_CLEANUP_RUN.equals(method)) {
                String runId = requireText(
                        extras == null ? null : extras.getString(EXTRA_RUN_ID),
                        EXTRA_RUN_ID);
                // 异常终止时测试进程可能未跑到 tearDown。只清除这次夹具留下的树授权。
                getContext().revokeUriPermission(
                        PlatformFixtureStore.runTreeUri(runId),
                        Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                PlatformFixtureStore.cleanupRun(getContext(), runId);
                return new Bundle();
            }
            if (METHOD_SLOW_DOCUMENT_IO_STATE.equals(method)) {
                String runId = requireText(
                        extras == null ? null : extras.getString(EXTRA_RUN_ID), EXTRA_RUN_ID);
                File directory = PlatformFixtureStore.runDirectory(getContext(), runId);
                String state = extras.getString(EXTRA_DOCUMENT_IO_STATE);
                if (state != null) {
                    if (!HOLD_OPEN.equals(state) && !HOLD_WRITE.equals(state)
                            && !HOLD_NEXT_WINDOW.equals(state) && !HOLD_REVOKE_WINDOW.equals(state)
                            && !HOLD_CURSOR_CLOSE.equals(state)
                            && !"released".equals(state)) {
                        throw new IllegalArgumentException("无效的测试文档操作状态");
                    }
                    PlatformFixtureStore.writeSlowDocumentIoState(directory, state);
                }
                Bundle result = new Bundle();
                result.putString(EXTRA_DOCUMENT_IO_STATE, PlatformFixtureStore.slowDocumentIoState(directory));
                return result;
            }
            if (METHOD_GRANT_MISSING_AUDIO.equals(method)) {
                String runId = requireText(
                        extras == null ? null : extras.getString(EXTRA_RUN_ID),
                        EXTRA_RUN_ID);
                Uri uri = PlatformFixtureStore.missingFixtureUri(runId);
                // grant 必须由拥有 DocumentsProvider 的测试包发出。AGP 默认给目标包名
                // 追加 .test 生成测试包名，因此真机隔离构建也能授权给对应目标。
                String testPackage = getContext().getPackageName();
                if (!testPackage.endsWith(".test")) {
                    throw new IllegalStateException("无法从测试包名解析目标应用: " + testPackage);
                }
                getContext().grantUriPermission(
                        testPackage.substring(0, testPackage.length() - ".test".length()),
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION);
                Bundle result = new Bundle();
                result.putString(EXTRA_URI, uri.toString());
                return result;
            }
            if (METHOD_RESOLVE_SAVED_DOCUMENT.equals(method)) {
                // 通过 provider 自己的 uid 读取系统保存器写出的文件：文档 URI 的读取权限
                // 只授予发起保存的应用进程，测试进程直接 query 会抛 SecurityException，
                // 因此不能再靠"扫描界面上显示的原始 URI"来取回保存结果。
                String displayName = requireText(
                        extras == null ? null : extras.getString(EXTRA_DISPLAY_NAME),
                        EXTRA_DISPLAY_NAME);
                String runId = extras == null ? null : extras.getString(EXTRA_RUN_ID);
                String relativePath = extras == null ? null : extras.getString(EXTRA_RELATIVE_PATH);
                File fixture = relativePath != null && runId != null
                        ? PlatformFixtureStore.findFixtureByRunRelativePath(
                                getContext(), runId, relativePath)
                        : PlatformFixtureStore.findFixtureByDisplayName(getContext(), displayName);
                if (fixture == null) return new Bundle();
                Bundle result = new Bundle();
                result.putString(
                        EXTRA_URI,
                        PlatformFixtureStore.documentUri(getContext(), fixture).toString());
                result.putString(
                        EXTRA_RELATIVE_PATH,
                        runId == null
                                ? PlatformFixtureStore.relativePath(getContext(), fixture)
                                : PlatformFixtureStore.relativePathFromRun(
                                        getContext(), runId, fixture));
                result.putByteArray(EXTRA_BYTES, Files.readAllBytes(fixture.toPath()));
                return result;
            }
            if (METHOD_REVOKE_URI.equals(method)) {
                String uriText = requireText(
                        extras == null ? null : extras.getString(EXTRA_URI),
                        EXTRA_URI);
                getContext().revokeUriPermission(
                        Uri.parse(uriText),
                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                                | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                return new Bundle();
            }
            return super.call(method, arg, extras);
        } catch (IOException error) {
            throw new IllegalStateException("fixture 存储操作失败", error);
        }
    }

    private static String requireText(String value, String name) {
        if (value == null || value.isEmpty()) throw new IllegalArgumentException("缺少 " + name);
        return value;
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        throw new UnsupportedOperationException("seed provider 不支持 query");
    }

    @Override
    public String getType(Uri uri) {
        return null;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException("seed provider 不支持 insert");
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("seed provider 不支持 delete");
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("seed provider 不支持 update");
    }
}
