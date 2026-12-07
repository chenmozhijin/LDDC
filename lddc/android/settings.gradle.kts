pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // Flutter 3.50 的默认 Android 工具链；AGP 9 提供应用已启用的内置 Kotlin。
    // 保留旧 AGP 8 会在版本校验阶段失败，不能通过跳过校验来掩盖不兼容。
    id("com.android.application") version "9.3.1" apply false
}

include(":app")
