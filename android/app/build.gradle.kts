plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.teploservice_flutter"
    compileSdk = flutter.compileSdkVersion

    // NDK: по умолчанию тот, что просит Flutter. Версию можно задать
    // снаружи: `-PndkVersion=…` или `ORG_GRADLE_PROJECT_ndkVersion`.
    //
    // ЗАЧЕМ ПЕРЕОПРЕДЕЛЕНИЕ. Сборка релиза на GitHub Actions зависит от
    // загрузки NDK: на v4.2.7 архив приехал битым, и сборка упала ещё
    // на конфигурации Gradle. Основное лечение — повтор с чисткой
    // кэша в workflow; этот параметр оставлен как ручной обход, если
    // загрузка ломается подряд, а в образе есть рабочий NDK.
    //
    // Подставлять предустановленную версию АВТОМАТИЧЕСКИ нельзя: она
    // бывает старее требуемой, и тогда падение лишь меняет причину.
    // Пустое значение игнорируется, локальные сборки не затронуты.
    ndkVersion = (findProperty("ndkVersion") as String?)?.takeIf {
        it.isNotBlank()
    } ?: flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.teploservice_flutter"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
