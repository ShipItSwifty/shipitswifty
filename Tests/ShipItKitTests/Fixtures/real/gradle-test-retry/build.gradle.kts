plugins {
    java
    id("org.gradle.test-retry") version "1.6.6"
}

tasks.test {
    useJUnitPlatform()
    retry { maxRetries = 2 }
}
