//! The push-notification channel: a WebSocket on which PSN tells us what happens in our
//! Remote Play session (the console joined, its messages, the session ended). It sends the request
//! headers, a ping every 5 s, and giving up when a ping goes unanswered for 5 s.
//!
//! TLS is rustls with the OS verifier, as for the HTTPS calls. The sign-in token goes into
//! the upgrade request and nowhere else; errors name what failed, never what was sent or
//! received. Not yet checked against PSN.

use crate::Error;
use crate::holepunch::{self, Notification};
use std::io::{self, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::time::{Duration, Instant};
use tungstenite::client::ClientRequestBuilder;
use tungstenite::protocol::WebSocketConfig;
use tungstenite::{HandshakeError, Message, WebSocket};

/// The largest message or frame accepted from the push server.
const MESSAGE_MAX: usize = 64 * 1024;

/// What the WebSocket runs over: TLS to PSN, or plain TCP to a test server.
pub(crate) trait Wire: Read + Write + Send {
    fn set_read_timeout(&mut self, timeout: Duration) -> io::Result<()>;
}

impl Wire for TcpStream {
    fn set_read_timeout(&mut self, timeout: Duration) -> io::Result<()> {
        TcpStream::set_read_timeout(self, Some(timeout))
    }
}

impl Wire for rustls::StreamOwned<rustls::ClientConnection, TcpStream> {
    fn set_read_timeout(&mut self, timeout: Duration) -> io::Result<()> {
        self.sock.set_read_timeout(Some(timeout))
    }
}

fn failed(what: &'static str) -> Error {
    Error::Http(format!("push channel: {what}"))
}

/// An open push channel. Call [`Push::next`] often: it also keeps the channel alive.
pub struct Push {
    ws: WebSocket<Box<dyn Wire>>,
    ping_every: Duration,
    last_ping: Instant,
    awaiting_pong: bool,
}

impl Push {
    /// Connects to `host` (from `Account::push_host`, already checked to be a PlayStation
    /// host name) over TLS and upgrades to a WebSocket.
    pub(crate) fn connect(host: &str, access: &str) -> Result<Push, Error> {
        let addrs = (host, 443).to_socket_addrs().map_err(|_| failed("host not found"))?;
        let tcp = addrs
            .into_iter()
            .find_map(|addr| TcpStream::connect_timeout(&addr, holepunch::HTTP_TIMEOUT).ok())
            .ok_or(failed("could not connect"))?;
        tcp.set_write_timeout(Some(holepunch::HTTP_TIMEOUT)).map_err(|_| failed("socket"))?;
        let config = crate::tls_config().map_err(|_| failed("TLS setup"))?;
        let name = rustls::pki_types::ServerName::try_from(host.to_owned()).map_err(|_| failed("bad host name"))?;
        let tls = rustls::ClientConnection::new(config, name).map_err(|_| failed("TLS setup"))?;
        Push::over(Box::new(rustls::StreamOwned::new(tls, tcp)), host, access)
    }

    /// The WebSocket upgrade on an established stream.
    pub(crate) fn over(mut stream: Box<dyn Wire>, host: &str, access: &str) -> Result<Push, Error> {
        stream.set_read_timeout(holepunch::HTTP_TIMEOUT).map_err(|_| failed("socket"))?;
        let uri = holepunch::ws_url(host).parse().map_err(|_| failed("bad host name"))?;
        let mut request = ClientRequestBuilder::new(uri).with_header("Authorization", format!("Bearer {access}"));
        for (name, value) in holepunch::WS_HEADERS {
            request = request.with_header(name, value);
        }
        // Notifications are a few hundred bytes of JSON; nothing PSN sends needs more.
        let limits = WebSocketConfig::default().max_message_size(Some(MESSAGE_MAX)).max_frame_size(Some(MESSAGE_MAX));
        let (ws, _) = tungstenite::client::client_with_config(request, stream, Some(limits)).map_err(|e| match e {
            // A refused token shows up here; the caller renews it and tries once more.
            HandshakeError::Failure(tungstenite::Error::Http(response)) => Error::Status(response.status().as_u16()),
            HandshakeError::Failure(tungstenite::Error::Io(_)) | HandshakeError::Interrupted(_) => failed("no answer"),
            HandshakeError::Failure(_) => failed("upgrade refused"),
        })?;
        Ok(Push { ws, ping_every: holepunch::WS_PING_INTERVAL, last_ping: Instant::now(), awaiting_pong: false })
    }

    /// The next notification, waiting up to `wait` for one. `Ok(None)` when none came.
    /// An error means the channel is gone.
    pub fn next(&mut self, wait: Duration) -> Result<Option<Notification>, Error> {
        let deadline = Instant::now() + wait;
        loop {
            let now = Instant::now();
            let since_ping = now.saturating_duration_since(self.last_ping);
            if since_ping >= self.ping_every {
                if self.awaiting_pong {
                    return Err(failed("PSN stopped answering"));
                }
                self.ws.send(Message::Ping(Vec::new().into())).map_err(|_| failed("send failed"))?;
                self.last_ping = now;
                self.awaiting_pong = true;
                continue;
            }
            let left = deadline.saturating_duration_since(now);
            if left.is_zero() {
                return Ok(None);
            }
            let timeout = left.min(self.ping_every - since_ping).max(Duration::from_millis(1));
            self.ws.get_mut().set_read_timeout(timeout).map_err(|_| failed("socket"))?;
            let text = match self.ws.read() {
                Ok(Message::Text(text)) => text.as_str().to_owned(),
                Ok(Message::Binary(bytes)) => String::from_utf8_lossy(&bytes).into_owned(),
                Ok(Message::Pong(_)) => {
                    self.awaiting_pong = false;
                    continue;
                }
                // tungstenite queued the pong; make sure it leaves now.
                Ok(Message::Ping(_)) => {
                    let _ = self.ws.flush();
                    continue;
                }
                Ok(Message::Frame(_)) => continue,
                Ok(Message::Close(_)) | Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed) => {
                    return Err(failed("closed by PSN"));
                }
                Err(tungstenite::Error::Io(e)) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => continue,
                Err(_) => return Err(failed("connection lost")),
            };
            if let Some(notification) = Notification::parse(&text) {
                return Ok(Some(notification));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::sync::mpsc;
    use std::thread;
    use tungstenite::handshake::server::{Request, Response};

    type Server = WebSocket<TcpStream>;
    type Headers = Vec<(String, String)>;

    /// A push server on loopback (plain TCP). `status` 101 upgrades, anything else refuses.
    /// Hands back the request headers it saw, then runs `script` on the open socket.
    // The callback's error type is tungstenite's choice.
    #[allow(clippy::result_large_err)]
    fn server(status: u16, script: impl FnOnce(&mut Server) + Send + 'static) -> (Box<dyn Wire>, mpsc::Receiver<Headers>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let on_request = |request: &Request, mut response: Response| {
                let headers = request.headers().iter().map(|(k, v)| (k.as_str().to_owned(), v.to_str().unwrap().to_owned()));
                tx.send(headers.chain([("path".to_owned(), request.uri().path().to_owned())]).collect()).unwrap();
                if status != 101 {
                    return Err(tungstenite::http::Response::builder().status(status).body(None).unwrap());
                }
                response.headers_mut().insert("Sec-WebSocket-Protocol", "np-pushpacket".parse().unwrap());
                Ok(response)
            };
            if let Ok(mut ws) = tungstenite::accept_hdr(stream, on_request) {
                script(&mut ws);
            }
        });
        (Box::new(TcpStream::connect(addr).unwrap()), rx)
    }

    const CREATED: &str = r#"{"dataType":"psn:sessionManager:sys:remotePlaySession:created","body":{"data":{}}}"#;

    #[test]
    fn the_upgrade_request_carries_the_reference_headers_and_the_token() {
        let (stream, seen) = server(101, |_| {});
        Push::over(stream, "push.playstation.net", "ACCESS").unwrap();
        let seen = seen.recv().unwrap();
        let header = |name: &str| seen.iter().find(|(k, _)| k == name).map(|(_, v)| v.as_str());
        assert_eq!(header("path"), Some("/np/pushNotification"));
        assert_eq!(header("host"), Some("push.playstation.net"));
        assert_eq!(header("authorization"), Some("Bearer ACCESS"));
        for (name, value) in holepunch::WS_HEADERS {
            assert_eq!(header(&name.to_ascii_lowercase()), Some(value), "{name}");
        }
    }

    #[test]
    fn a_refused_token_is_a_status_and_shows_nothing_else() {
        let (stream, _seen) = server(401, |_| {});
        let error = Push::over(stream, "push.playstation.net", "ACCESS").err().unwrap();
        assert!(matches!(error, Error::Status(401)));
        assert!(!format!("{error} {error:?}").contains("ACCESS"));
    }

    #[test]
    fn notifications_arrive_and_other_frames_are_skipped() {
        let (stream, _seen) = server(101, |ws| {
            ws.send(Message::Text("not a notification".into())).unwrap();
            ws.send(Message::Binary(CREATED.as_bytes().to_vec().into())).unwrap();
            ws.send(Message::Ping(vec![1].into())).unwrap();
            // The client's pong comes back.
            assert!(matches!(ws.read(), Ok(Message::Pong(_))));
            ws.send(Message::Text(CREATED.into())).unwrap();
            thread::sleep(Duration::from_millis(300));
        });
        let mut push = Push::over(stream, "push.playstation.net", "ACCESS").unwrap();
        assert_eq!(push.next(Duration::from_secs(5)).unwrap(), Some(Notification::SessionCreated));
        assert_eq!(push.next(Duration::from_secs(5)).unwrap(), Some(Notification::SessionCreated));
        assert_eq!(push.next(Duration::from_millis(50)).unwrap(), None, "nothing more within the wait");
    }

    #[test]
    fn the_channel_pings_and_gives_up_when_no_pong_comes() {
        // This server answers the first ping (tungstenite does that on read) and then stops
        // reading, so the second ping goes unanswered.
        let (tx, pinged) = mpsc::channel();
        let (stream, _seen) = server(101, move |ws| {
            tx.send(matches!(ws.read(), Ok(Message::Ping(_)))).unwrap();
            let _ = ws.flush();
            thread::sleep(Duration::from_secs(2));
        });
        let mut push = Push::over(stream, "push.playstation.net", "ACCESS").unwrap();
        push.ping_every = Duration::from_millis(100);
        let started = Instant::now();
        let error = loop {
            match push.next(Duration::from_millis(50)) {
                Ok(None) => assert!(started.elapsed() < Duration::from_secs(2), "should have given up"),
                Ok(Some(n)) => panic!("unexpected {n:?}"),
                Err(e) => break e,
            }
        };
        assert!(pinged.recv().unwrap(), "the server saw our ping");
        assert!(started.elapsed() >= Duration::from_millis(300), "one answered ping, one unanswered");
        assert!(format!("{error}").contains("stopped answering"));
    }

    #[test]
    fn an_oversized_message_ends_the_channel_instead_of_being_buffered() {
        let (stream, _seen) = server(101, |ws| {
            let _ = ws.send(Message::Text("x".repeat(MESSAGE_MAX + 1).into()));
            thread::sleep(Duration::from_millis(300));
        });
        let mut push = Push::over(stream, "push.playstation.net", "ACCESS").unwrap();
        assert!(push.next(Duration::from_secs(5)).is_err());
    }

    #[test]
    fn a_closed_channel_is_an_error() {
        let (stream, _seen) = server(101, |ws| {
            let _ = ws.close(None);
            let _ = ws.flush();
        });
        let mut push = Push::over(stream, "push.playstation.net", "ACCESS").unwrap();
        assert!(push.next(Duration::from_secs(5)).is_err());
    }
}
