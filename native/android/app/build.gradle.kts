import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Developer builds never read a production keystore. Release signing is optional and explicit.
// android-release.yml signs and publishes; see README.md. The version name is in gradle.properties.
val signingFile = providers.gradleProperty("d1vSigningProperties").orNull?.let(::file)
val releaseKeys = signingFile?.let { Properties().apply { it.inputStream().use(::load) } }
val buildNumber = providers.gradleProperty("d1vVersionCode").orNull?.toInt() ?: 200
val displayVersion = providers.gradleProperty("d1vVersionName").get()

// Robolectric's Android systems. By itself it downloads them inside the tests, without a retry, and
// one failed download fails every test; Gradle retries and caches them. One configuration each:
// together, Gradle would keep only the newest version. These are what Robolectric 4.14.1 asks for.
val robolectricSystems = mapOf(
    "robolectricApi34" to "14-robolectric-10818077-i7", // the pictures of the screens
    "robolectricApi35" to "15-robolectric-12650502-i7", // targetSdk
).map { (name, version) ->
    configurations.create(name) { isTransitive = false }.also {
        dependencies.add(name, "org.robolectric:android-all-instrumented:$version")
    }
}
val robolectricOffline by tasks.registering(Sync::class) {
    from(robolectricSystems)
    into(layout.buildDirectory.dir("robolectric"))
}

android {
    namespace = "ai.d1v.android"
    compileSdk = 35
    defaultConfig {
        applicationId = "ai.d1v.d1vaiapp"
        minSdk = 26
        targetSdk = 35
        versionCode = buildNumber
        versionName = displayVersion
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    signingConfigs {
        if (releaseKeys != null && signingFile != null) {
            create("distribution") {
                val props = requireNotNull(releaseKeys)
                storeFile = requireNotNull(signingFile).parentFile.resolve(requireNotNull(props.getProperty("storeFile")))
                storePassword = requireNotNull(props.getProperty("storePassword"))
                keyAlias = requireNotNull(props.getProperty("keyAlias"))
                keyPassword = requireNotNull(props.getProperty("keyPassword"))
            }
        }
    }
    buildTypes {
        debug {
            // Several debug builds side by side on one emulator: -Pd1vIdSuffix=.chat
            providers.gradleProperty("d1vIdSuffix").orNull?.let { applicationIdSuffix = it }
        }
        release {
            signingConfig = signingConfigs.findByName("distribution")
            // The icon set is large; only the icons in use are shipped.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    testOptions.unitTests {
        isIncludeAndroidResources = true
        all {
            it.dependsOn(robolectricOffline)
            it.systemProperty("robolectric.offline", "true")
            it.systemProperty("robolectric.dependency.dir", layout.buildDirectory.dir("robolectric").get().asFile.path)
            it.systemProperty("robolectric.pixelCopyRenderMode", "hardware")
            it.systemProperty("roborazzi.test.record", "true")
            it.maxHeapSize = "2g"
            it.maxParallelForks = (Runtime.getRuntime().availableProcessors() / 2).coerceIn(1, 2)
        }
    }
    packaging.resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.activity:activity-compose:1.10.0")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("org.commonmark:commonmark:0.24.0")
    implementation("org.commonmark:commonmark-ext-gfm-tables:0.24.0")
    implementation("org.commonmark:commonmark-ext-gfm-strikethrough:0.24.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.signal.forks:noise-java:0.1.1")

    testImplementation("junit:junit:4.13.2")
    // Screens drawn on the JVM: no emulator, and several checkouts can run at once.
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("io.github.takahirom.roborazzi:roborazzi:1.40.1")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.40.1")
    testImplementation(platform("androidx.compose:compose-bom:2024.12.01"))
    testImplementation("androidx.compose.ui:ui-test-junit4")
    testImplementation("androidx.test.ext:junit:1.2.1")
    testImplementation("org.json:json:20240303")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
    androidTestImplementation(platform("androidx.compose:compose-bom:2024.12.01"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:core-ktx:1.6.1")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}

// Package the pinned, offline VT renderer for the native terminal screen.
apply(from = "terminal-assets.gradle")
