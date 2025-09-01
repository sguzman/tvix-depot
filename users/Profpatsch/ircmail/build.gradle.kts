plugins {
    kotlin("jvm") version "2.1.20"
    application
}

group = "de.profpatsch"
version = "1.0-SNAPSHOT"

repositories {
    mavenCentral()
    maven { setUrl("https://jitpack.io") }
}

dependencies {
    testImplementation(kotlin("test"))

    // Jakarta Mail API & impl
    implementation("jakarta.mail:jakarta.mail-api:2.1.3")
    implementation("org.eclipse.angus:angus-mail:2.0.4")
    
    // IRC client
    implementation("com.github.pircbotx:pircbotx:2.3.1")
    
    // SQLite database
    implementation("org.xerial:sqlite-jdbc:3.44.1.0")
    
    // Coroutines for async operations
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.7.3")
    
    // Configuration management
    implementation("com.typesafe:config:1.4.3")
    
    // Logging
    implementation("ch.qos.logback:logback-classic:1.5.13")
}

tasks.test {
    useJUnitPlatform()
}
kotlin {
    jvmToolchain(21)
}

application {
    mainClass.set("de.ircmail.ApplicationKt")
}