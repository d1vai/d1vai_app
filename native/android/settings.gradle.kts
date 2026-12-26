pluginManagement {
    repositories {
        // Android's plugin is in Google's repository. Kotlin plugin markers are on
        // Maven Central/Plugin Portal; don't make offline-first builds wait on a Google 404.
        google {
            content {
                includeGroupByRegex("com[.]android([.].*)?")
                includeGroupByRegex("androidx([.].*)?")
                includeGroupByRegex("com[.]google([.].*)?")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { google(); mavenCentral() }
}
rootProject.name = "D1VAndroid"
include(":app")
