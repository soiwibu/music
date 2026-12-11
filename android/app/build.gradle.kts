plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// versionCode comes from CI (run number) so every build installs over the last one
val vCode = (System.getenv("MHD_VERSION_CODE") ?: "1").toInt()

android {
    namespace = "io.github.soiwibu.mayhat"
    compileSdk = 35

    defaultConfig {
        applicationId = "io.github.soiwibu.mayhat"
        minSdk = 26
        targetSdk = 34
        versionCode = vCode
        versionName = "1.0.$vCode"
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = null // signed afterwards with the app's own key (kept privately, not in the repo)
        }
    }
    buildFeatures { buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    packaging { resources.excludes += setOf("META-INF/*.version", "META-INF/**/*.kotlin_builtins", "kotlin/**", "DebugProbesKt.bin") }
    dependenciesInfo { includeInApk = false; includeInBundle = false }
}

dependencies {
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("com.google.android.gms:play-services-auth:21.2.0")
    testImplementation("junit:junit:4.13.2")
}
