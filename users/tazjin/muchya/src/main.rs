use std::process::Command;
use std::path::PathBuf;

#[derive(Debug)]
#[allow(dead_code)] // not actually
struct UniversalError(Box<dyn std::error::Error>);

impl <E: std::error::Error + 'static> From<E> for UniversalError {
    fn from(err: E) -> Self {
        Self(Box::new(err))
    }
}

type Result<T> = std::result::Result<T, UniversalError>;

struct Config {
    /// Hostname at which the Yandex IMAP server is reachable.
    imap_host: String,

    /// IMAP username.
    username: String,

    /// Shell command to run for retrieving the IMAP password.
    password_command: String,

    notmuch_db: PathBuf,
}

impl Config {
    fn parse_from_env() -> Self {
        use std::env::var;
        Config {
            imap_host: var("IMAP_HOST").unwrap_or("TODO".to_string()),
            username: var("IMAP_USERNAME").expect("IMAP_USERNAME must be set"),
            password_command: var("IMAP_PASSWORD_COMMAND").expect("IMAP_PASSWORD_COMMAND must be set"),
            notmuch_db: var("NOTMUCH_DB").expect("NOTMUCH_DB must be set").into(),
        }
    }
}

fn get_token(config: &Config) -> Result<String> {
    let output = Command::new("/bin/sh")
        .args(["-c", &config.password_command])
        .output()
        .expect("failed to fetch token");

    if !output.status.success() {
        panic!("fetch token failed ({})", String::from_utf8_lossy(&output.stderr));
    }

    Ok(String::from_utf8(output.stdout).expect("invalid token encoding"))
}

fn main() -> Result<()> {
    let config = Config::parse_from_env();

    let db = notmuch::Database::open_with_config(
        Some(&config.notmuch_db),
        notmuch::DatabaseMode::ReadOnly,
        None::<String>,
        None,
    )?;

    let token = get_token(&config).expect("failed to get token");
    let tls = native_tls::TlsConnector::builder().build().unwrap();
    let client = imap::connect((config.imap_host.as_str(), 993), &config.imap_host, &tls).expect("failed to open IMAP connection");
    let mut session = client.login(&config.username, &token).expect("failed to authenticate IMAP session");

    session.select("INBOX")?;

    let mut needs_archive = vec![];
    for start in (1..).step_by(100) {
        let range_str = format!("{}:{}", start, start + 99);
        let messages = session.fetch(&range_str, "(UID ENVELOPE)")?;
        println!("fetched messages {}", range_str);
        let mut processed = 0;

        for message in &messages {
            processed += 1;
            let msg_id = match message.envelope().and_then(|e| e.message_id) {
                Some(id) => id,
                None => {
                    println!("no message ID");
                    continue;
                },
            };

            let id_str = String::from_utf8_lossy(msg_id);
            let id_inner = id_str.trim_start_matches('<').trim_end_matches('>');

            let in_db = match db.find_message(&id_inner).expect("notmuch query failed") {
                Some(in_db) => in_db,
                None => continue,
            };

            let is_archived = in_db.tags().any(|tag| tag == "archive");
            if is_archived {
                if let Some(uid) = message.uid {
                    println!("found to-be archived {} (UID: {})", id_inner, uid);
                    needs_archive.push(uid);
                }
            }
        }

        if processed < 100 {
            break;
        }
    }

    for chunk in needs_archive.chunks(10) {
        let sequence = chunk.iter().map(|&num| num.to_string()).collect::<Vec<_>>().join(",");
        session.uid_mv(&sequence, "Archive")?;
        println!("archived {}", sequence);
    }

    Ok(())
}
