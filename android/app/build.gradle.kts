plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.compose.compiler)
}

android {
    namespace = "dev.meain.dashy"
    compileSdk = 34

    defaultConfig {
        applicationId = "dev.meain.dashy"
        minSdk = 31
        targetSdk = 34
        versionCode = 2
        versionName = "0.2.0"
        ndk { abiFilters += "arm64-v8a" }
    }
    buildTypes {
        release { isMinifyEnabled = false }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    // dashy-iroh ships as libdashy_iroh.so and is executed from the native library directory, so it must be extracted.
    packaging {
        resources { excludes += "/META-INF/{AL2.0,LGPL2.1}" }
        jniLibs { useLegacyPackaging = true }
    }
    testOptions { unitTests.isReturnDefaultValues = true }
}

// mermaid.js (5 MB) is not committed: it is copied from the Mac's own install (`make mermaid` in the repo root,
// or DASHY_MERMAID_JS) into generated assets. Without it the app shows mermaid blocks as code under "Diagram".
val mermaidAssets = layout.buildDirectory.dir("generated/mermaid-assets")
val mermaidJs = File(
    System.getenv("DASHY_MERMAID_JS") ?: "${System.getProperty("user.home")}/Library/Application Support/dashy/mermaid/mermaid.min.js",
)
val copyMermaid by tasks.registering(Copy::class) {
    onlyIf { mermaidJs.isFile }
    from(mermaidJs)
    into(mermaidAssets.map { it.dir("mermaid") })
}
android.sourceSets["main"].assets.srcDir(mermaidAssets)
tasks.named("preBuild") { dependsOn(copyMermaid) }

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons)
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.okhttp)
    implementation(libs.code.scanner)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.fragment)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.mockwebserver)
}
