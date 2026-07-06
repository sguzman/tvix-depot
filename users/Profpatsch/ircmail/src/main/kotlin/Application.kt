package de.ircmail

import com.typesafe.config.ConfigFactory
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.slf4j.LoggerFactory
import kotlin.time.Duration.Companion.seconds

// Configuration loader
object ConfigLoader {
    fun load(): BotConfig {
        val config = ConfigFactory.load()
        val ircmailConfig = config.getConfig("ircmail")

        val ircConfig = ircmailConfig.getConfig("irc")
        val imapConfig = ircmailConfig.getConfig("imap")
        val smtpConfig = ircmailConfig.getConfig("smtp")

        return BotConfig(
            irc = IrcConfig(
                server = ircConfig.getString("server"),
                port = ircConfig.getInt("port"),
                ssl = ircConfig.getBoolean("ssl"),
                nickname = ircConfig.getString("nickname"),
                username = ircConfig.getString("username"),
                realname = ircConfig.getString("realname"),
                password = if (ircConfig.hasPath("password")) ircConfig.getString("password") else null,
                channels = ircConfig.getStringList("channels")
            ),
            imap = ImapConfig(
                host = imapConfig.getString("host"),
                port = imapConfig.getInt("port"),
                ssl = imapConfig.getBoolean("ssl"),
                username = imapConfig.getString("username"),
                password = imapConfig.getString("password"),
                folder = imapConfig.getString("folder")
            ),
            smtp = SmtpConfig(
                host = smtpConfig.getString("host"),
                port = smtpConfig.getInt("port"),
                ssl = smtpConfig.getBoolean("ssl"),
                username = smtpConfig.getString("username"),
                password = smtpConfig.getString("password")
            ),
            database = ircmailConfig.getString("database"),
            channelPrefix = ircmailConfig.getString("channelPrefix")
        )
    }
}

// Main application
class IrcMailApp {
    private val logger = LoggerFactory.getLogger(IrcMailApp::class.java)

    fun start() = runBlocking {
        logger.info("Starting IRC Email Bot...")

        val config = ConfigLoader.load()
        logger.info("Configuration loaded for IRC server: ${config.irc.server}")

        val contactStorage = ContactStorage(config.database)
        val contactManager = ContactManager(config.channelPrefix)
        val smtpClient = SmtpClient(config.smtp)
        val emailReplyHandler = EmailReplyHandler(config, smtpClient, contactStorage)
        val ircBot = EmailIrcBot(config, emailReplyHandler)
        val emailProcessor = EmailProcessor(contactManager, ircBot)

        Thread {
            try {
                ircBot.start()
            } catch (e: Exception) {
                logger.error("IRC bot failed", e)
            }
        }.start()

        val imapClient = ImapClient(config.imap) { message ->
            emailProcessor.processNewEmail(message)

            val contact = contactManager.extractContactFromEmail(message)
            contact?.let {
                contactStorage.saveContact(it)
                contactStorage.saveEmail(
                    contactEmail = it.emailAddress,
                    messageId = it.latestMessageId ?: "",
                    subject = message.subject ?: "",
                    threadId = message.getHeader("References")?.joinToString(" ")
                )
            }
        }

        try {
            imapClient.start()
            logger.info("IRC Email Bot is running...")
            while (true) {
                delay(5.seconds)
            }

        } catch (e: Exception) {
            logger.error("Application failed", e)
        } finally {
            imapClient.stop()
            ircBot.stop()
        }
    }
}

fun main(args: Array<String>) {
    IrcMailApp().start()
}