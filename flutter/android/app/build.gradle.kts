import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigning = Properties()
val releaseSigningFile = rootProject.file("key.properties")
if (releaseSigningFile.isFile) {
    releaseSigningFile.inputStream().use { releaseSigning.load(it) }
}
val hasReleaseSigning = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    .all { !releaseSigning.getProperty(it).isNullOrBlank() }
if (!hasReleaseSigning && gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }) {
    throw GradleException("Release signing is required. Configure android/key.properties; debug keys are never used for release.")
}

android {
    namespace = "work.nextline.tegnal"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "work.nextline.tegnal"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = 37
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseSigning.getProperty("storeFile"))
                storePassword = releaseSigning.getProperty("storePassword")
                keyAlias = releaseSigning.getProperty("keyAlias")
                keyPassword = releaseSigning.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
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

dependencies {
    // The in-app proxy for web pages (ProxyController); the web view plugin already brings this library.
    implementation("androidx.webkit:webkit:1.15.0")
    // On-device image translation (ML Kit). Text recognition models arrive through Google Play
    // services; translation models download once per language pair. No app server is involved.
    implementation("com.google.android.gms:play-services-mlkit-text-recognition:19.0.1")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.1")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-korean:16.0.1")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-chinese:16.0.1")
    implementation("com.google.android.gms:play-services-mlkit-language-id:17.0.0")
    // Google Play's own rating prompt (`StoreReview` in Dart), shown at a quiet moment.
    implementation("com.google.android.play:review:2.0.2")
    // Device proof for AI translation pages: Play Integrity's verdict that this is the app from Google Play on a real device.
    implementation("com.google.android.play:integrity:1.6.0")
    implementation("com.google.mlkit:translate:17.0.3")
    // Image Mode's censor: downloaded detection models (ONNX) run on the device with Microsoft's own runtime.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")
    // Gemini Nano through Android AICore, on the devices that have it: a whole page translated on
    // the device with the lines before it as context. Older devices keep ML Kit Translate.
    implementation("com.google.mlkit:genai-prompt:1.0.0-beta5")
    // `WindowCompat.enableEdgeToEdge`, so older Android versions draw edge to edge like Android 15.
    implementation("androidx.core:core:1.17.0")
    // JVM unit tests of the page-text geometry (`PageText`); never part of the app.
    testImplementation("junit:junit:4.13.2")
    // The same runtime for the desktop, so a JVM test runs the comic text models on sample pages (`ComicTextReaderTest`).
    testImplementation("com.microsoft.onnxruntime:onnxruntime:1.32.0")
}
