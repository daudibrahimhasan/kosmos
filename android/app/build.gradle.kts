plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.mikro.mikro"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.mikro.mikro"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        // The bundled ONNX Runtime ships every ABI; keep only 64-bit ARM so local builds match CI.
        ndk { abiFilters += listOf("arm64-v8a") }
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Release key comes from the environment (CI secrets). Without it the build falls back to the
    // debug key, which differs per machine: those APKs cannot be installed over each other.
    val releaseKeystore = System.getenv("MIKRO_KEYSTORE")
    if (releaseKeystore != null) {
        signingConfigs.create("release") {
            storeFile = file(releaseKeystore)
            storePassword = System.getenv("MIKRO_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("MIKRO_KEY_ALIAS")
            keyPassword = System.getenv("MIKRO_KEY_PASSWORD")
        }
    } else {
        logger.warn("MIKRO_KEYSTORE not set: release APK is signed with the debug key.")
    }

    packaging {
        jniLibs.excludes += setOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
    }

    buildTypes {
        release {
            proguardFiles("onnx-rules.pro")
            signingConfig = signingConfigs.getByName(
                if (releaseKeystore != null) "release" else "debug",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
