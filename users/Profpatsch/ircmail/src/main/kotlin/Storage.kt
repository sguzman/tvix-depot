package de.ircmail

import org.slf4j.LoggerFactory
import java.sql.Connection
import java.sql.DriverManager

data class EmailRecord(
    val messageId: String,
    val subject: String,
    val threadId: String?
)

class ContactStorage(private val databasePath: String) {
    private val logger = LoggerFactory.getLogger(ContactStorage::class.java)

    init {
        initializeDatabase()
    }

    private fun initializeDatabase() {
        getConnection().use { conn ->
            conn.createStatement().use { stmt ->
                stmt.execute(
                    """
                    CREATE TABLE IF NOT EXISTS contacts (
                        email_address TEXT PRIMARY KEY,
                        channel_name TEXT UNIQUE NOT NULL,
                        display_name TEXT NOT NULL,
                        latest_message_id TEXT,
                        created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                    )
                """
                )

                stmt.execute(
                    """
                    CREATE TABLE IF NOT EXISTS emails (
                        message_id TEXT PRIMARY KEY,
                        contact_email TEXT NOT NULL,
                        subject TEXT NOT NULL,
                        thread_id TEXT,
                        received_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
                        FOREIGN KEY (contact_email) REFERENCES contacts(email_address)
                    )
                """
                )
            }
        }
        logger.info("Database initialized at: $databasePath")
    }

    private fun getConnection(): Connection {
        return DriverManager.getConnection("jdbc:sqlite:$databasePath")
    }

    fun saveContact(contact: Contact) {
        getConnection().use { conn ->
            val stmt = conn.prepareStatement(
                """
                INSERT OR REPLACE INTO contacts 
                (email_address, channel_name, display_name, latest_message_id) 
                VALUES (?, ?, ?, ?)
            """
            )
            stmt.setString(1, contact.emailAddress)
            stmt.setString(2, contact.channelName)
            stmt.setString(3, contact.displayName)
            stmt.setString(4, contact.latestMessageId)
            stmt.executeUpdate()
        }
    }

    fun getContactByChannelIdentifier(channelIdentifier: String): Contact? {
        val channelName = "#contact-$channelIdentifier"
        return getConnection().use { conn ->
            val stmt = conn.prepareStatement(
                """
                SELECT email_address, channel_name, display_name, latest_message_id 
                FROM contacts WHERE channel_name = ?
            """
            )
            stmt.setString(1, channelName)
            val rs = stmt.executeQuery()

            if (rs.next()) {
                Contact(
                    emailAddress = rs.getString("email_address"),
                    channelName = rs.getString("channel_name"),
                    displayName = rs.getString("display_name"),
                    latestMessageId = rs.getString("latest_message_id")
                )
            } else null
        }
    }

    fun getLatestEmailForContact(emailAddress: String): EmailRecord? {
        return getConnection().use { conn ->
            val stmt = conn.prepareStatement(
                """
                SELECT message_id, subject, thread_id 
                FROM emails 
                WHERE contact_email = ? 
                ORDER BY received_at DESC 
                LIMIT 1
            """
            )
            stmt.setString(1, emailAddress)
            val rs = stmt.executeQuery()

            if (rs.next()) {
                EmailRecord(
                    messageId = rs.getString("message_id"),
                    subject = rs.getString("subject"),
                    threadId = rs.getString("thread_id")
                )
            } else null
        }
    }

    fun saveEmail(contactEmail: String, messageId: String, subject: String, threadId: String?) {
        getConnection().use { conn ->
            val stmt = conn.prepareStatement(
                """
                INSERT OR REPLACE INTO emails 
                (message_id, contact_email, subject, thread_id) 
                VALUES (?, ?, ?, ?)
            """
            )
            stmt.setString(1, messageId)
            stmt.setString(2, contactEmail)
            stmt.setString(3, subject)
            stmt.setString(4, threadId)
            stmt.executeUpdate()

            val updateStmt = conn.prepareStatement(
                """
                UPDATE contacts SET latest_message_id = ? WHERE email_address = ?
            """
            )
            updateStmt.setString(1, messageId)
            updateStmt.setString(2, contactEmail)
            updateStmt.executeUpdate()
        }
    }
}