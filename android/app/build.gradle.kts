plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.fielddocviewer.field_doc_viewer"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.fielddocviewer.field_doc_viewer"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 시험판: FDV_TEST_BUILD=1 이면 다른 앱 ID·이름으로 만들어 원래 앱 옆에 따로 설치된다
        val testBuild = System.getenv("FDV_TEST_BUILD") == "1"
        if (testBuild) {
            applicationIdSuffix = ".test"
            versionNameSuffix = "-test"
        }
        manifestPlaceholders["appLabel"] = if (testBuild) "ecoviewer 시험판" else "ecoviewer"
        externalNativeBuild {
            cmake {
                arguments += listOf("-DCMAKE_BUILD_TYPE=Release")
            }
        }
        // 갤럭시탭·요즘 폰은 모두 arm64. 도면 읽기 부품을 한 번만 빌드해 빌드 시간·메모리를 줄인다
        // (에뮬레이터 점검은 --android-project-arg=dwgAbis=x86_64)
        ndk {
            val abis = (project.findProperty("dwgAbis") as String?)?.split(",") ?: listOf("arm64-v8a")
            abiFilters += abis
        }
    }

    // 고정 서명 키: GitHub Actions가 비밀값(ANDROID_KEYSTORE_BASE64)으로 upload.jks를 만들어 둔다.
    // 키가 있으면 매번 같은 서명이라 새 버전을 지우지 않고 덮어 설치할 수 있다.
    val uploadKeystore = file("upload.jks")
    val keystorePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
    val hasUploadKey = uploadKeystore.exists() && !keystorePassword.isNullOrEmpty()

    signingConfigs {
        if (hasUploadKey) {
            create("upload") {
                storeFile = uploadKeystore
                storePassword = keystorePassword
                keyAlias = "upload"
                keyPassword = keystorePassword
            }
        }
    }

    // 도면 읽기 부품 (native/: dwgview.c + LibreDWG 하위 모듈)
    externalNativeBuild {
        cmake {
            path = file("../../native/CMakeLists.txt")
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasUploadKey) signingConfigs.getByName("upload") else signingConfigs.getByName("debug")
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
