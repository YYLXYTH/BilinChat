allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    // Several pub packages still hardcode an old compileSdk (34/35) while
    // their own dependencies (e.g. flutter_plugin_android_lifecycle) require
    // compiling against API 36. Align every plugin library module with the
    // app's compileSdk so AAR metadata checks pass.
    afterEvaluate {
        val androidLibrary = extensions.findByType(
            com.android.build.api.dsl.LibraryExtension::class.java
        )
        if (androidLibrary != null) {
            androidLibrary.compileSdk = 36
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
