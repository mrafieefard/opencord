//! Low-delay sockets (voice over TCP, Task 4): every connection of the main
//! port and of an external voice node's port has `TCP_NODELAY`, and only a
//! connection whose request asks for it holds little unsent data.
//!
//! The server's own sockets can't be read from outside, so these accept
//! through the real acceptors and read the options of what they return.

mod common;

use std::convert::Infallible;
use std::future::{Ready, poll_fn, ready};
use std::sync::Arc;
use std::task::{Context, Poll};

use axum::http::Request;
use axum_server::accept::Accept;
use axum_server::tls_rustls::{RustlsAcceptor, RustlsConfig};
use common::*;
use opencord_common::address::Fingerprint;
use opencord_server::config::TlsSection;
use opencord_server::handshakes::{Refusals, WatchedAcceptor};
use opencord_server::network::low_delay_stream::{LowDelay, LowDelayStream};
use opencord_server::network::main_port::{MainAcceptor, MainStream};
use opencord_server::{tls, voice_node};
use rustls::pki_types::ServerName;
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::TlsConnector;
use tokio_rustls::server::TlsStream;

/// The app's side of a connection.
trait Io: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Io for T {}

/// A connection's service: answers each request with the [`LowDelay`] its
/// extensions carry.
#[derive(Clone)]
struct TakeLowDelay;

impl tower_service::Service<Request<()>> for TakeLowDelay {
    type Response = Option<LowDelay>;
    type Error = Infallible;
    type Future = Ready<Result<Self::Response, Infallible>>;

    fn poll_ready(&mut self, _: &mut Context<'_>) -> Poll<Result<(), Infallible>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, request: Request<()>) -> Self::Future {
        ready(Ok(request.extensions().get::<LowDelay>().cloned()))
    }
}

/// The [`LowDelay`] a request on this connection gets.
async fn low_delay_of<S>(mut service: S) -> LowDelay
where
    S: tower_service::Service<Request<()>, Response = Option<LowDelay>, Error = Infallible>,
{
    poll_fn(|cx| service.poll_ready(cx)).await.unwrap();
    let Ok(low_delay) = service.call(Request::new(())).await;
    low_delay.expect("the request carries its connection's LowDelay")
}

/// A listener, a certificate, and the real acceptors around them.
struct Port {
    listener: TcpListener,
    rustls: RustlsConfig,
    fingerprint: Fingerprint,
    _dir: tempfile::TempDir,
}

impl Port {
    async fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let material = tls::load_or_generate(
            &TlsSection::default(),
            dir.path(),
            &["localhost".to_owned()],
        )
        .unwrap();
        let config = tls::server_config(&material).unwrap();
        Self {
            listener: TcpListener::bind("127.0.0.1:0").await.unwrap(),
            rustls: RustlsConfig::from_config(Arc::new(config)),
            fingerprint: material.fingerprint,
            _dir: dir,
        }
    }

    fn main_acceptor(&self, server: &TestServer) -> MainAcceptor {
        MainAcceptor::new(
            WatchedAcceptor::new(
                RustlsAcceptor::new(self.rustls.clone()),
                Arc::new(Refusals::default()),
            ),
            Arc::clone(server.state()),
        )
    }

    /// A connection from the app's side, and the server's side of it.
    async fn connect(&self) -> (TcpStream, TcpStream) {
        let client = TcpStream::connect(self.listener.local_addr().unwrap())
            .await
            .unwrap();
        let (accepted, _) = self.listener.accept().await.unwrap();
        (client, accepted)
    }

    async fn tls_client(&self, client: TcpStream) -> Box<dyn Io> {
        let config = tls::client_config(Some(self.fingerprint)).unwrap();
        let tls = TlsConnector::from(Arc::new(config))
            .connect(ServerName::try_from("localhost").unwrap(), client)
            .await
            .unwrap();
        Box::new(tls)
    }

    /// A TLS connection accepted by the main port.
    async fn main_tls(&self, server: &TestServer) -> (MainStream, LowDelay, Box<dyn Io>) {
        let acceptor = self.main_acceptor(server);
        let (client, accepted) = self.connect().await;
        let (accepted, client) = tokio::join!(
            acceptor.accept(accepted, TakeLowDelay),
            self.tls_client(client)
        );
        let (stream, service) = accepted.unwrap();
        assert!(matches!(stream, MainStream::Tls(_)));
        (stream, low_delay_of(service).await, client)
    }

    /// Plain HTTP from this machine, accepted by the main port.
    async fn main_plain(&self, server: &TestServer) -> (MainStream, LowDelay, Box<dyn Io>) {
        let (mut client, accepted) = self.connect().await;
        client.write_all(b"GET ").await.unwrap();
        let (stream, service) = self
            .main_acceptor(server)
            .accept(accepted, TakeLowDelay)
            .await
            .unwrap();
        assert!(matches!(stream, MainStream::Plain(_)));
        (stream, low_delay_of(service).await, Box::new(client))
    }

    /// A connection accepted by an external voice node.
    async fn node(&self) -> (TlsStream<LowDelayStream<TcpStream>>, LowDelay, Box<dyn Io>) {
        let acceptor = voice_node::acceptor(self.rustls.clone());
        let (client, accepted) = self.connect().await;
        let (accepted, client) = tokio::join!(
            acceptor.accept(accepted, TakeLowDelay),
            self.tls_client(client)
        );
        let (stream, service) = accepted.unwrap();
        (stream, low_delay_of(service).await, client)
    }
}

trait Tcp {
    /// The connection's socket.
    fn tcp(&self) -> &TcpStream;
}

impl Tcp for MainStream {
    fn tcp(&self) -> &TcpStream {
        match self {
            MainStream::Tls(stream) => stream.get_ref().0.get_ref(),
            MainStream::Plain(stream) => stream.get_ref(),
        }
    }
}

impl Tcp for TlsStream<LowDelayStream<TcpStream>> {
    fn tcp(&self) -> &TcpStream {
        self.get_ref().0.get_ref()
    }
}

#[tokio::test]
async fn every_connection_has_nodelay() {
    let server = TestServer::start().await;
    let port = Port::new().await;

    let (tls, _, _tls_client) = port.main_tls(&server).await;
    let (plain, _, _plain_client) = port.main_plain(&server).await;
    let (node, _, _node_client) = port.node().await;

    assert!(tls.tcp().nodelay().unwrap(), "main port, TLS");
    assert!(plain.tcp().nodelay().unwrap(), "main port, plain HTTP");
    assert!(node.tcp().nodelay().unwrap(), "external node");
}

#[cfg(target_os = "linux")]
mod linux {
    use opencord_common::low_delay::UNSENT_LIMIT;
    use socket2::SockRef;
    use tokio::io::AsyncReadExt;

    use super::*;

    fn unsent_limit(socket: &TcpStream) -> u32 {
        SockRef::from(socket).tcp_notsent_lowat().unwrap()
    }

    /// What a socket nobody changed reports. Read from a socket of its own,
    /// since the acceptors have written (the TLS handshake) by the time a
    /// connection is theirs.
    fn kernel_default() -> u32 {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let socket = std::net::TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let default = SockRef::from(&socket).tcp_notsent_lowat().unwrap();
        assert_ne!(default, UNSENT_LIMIT, "the default can't be told apart");
        default
    }

    /// Sends `bytes` on `stream` and reads them on `client`.
    async fn send(stream: &mut (impl AsyncWrite + Unpin), client: &mut dyn Io, bytes: &[u8]) {
        stream.write_all(bytes).await.unwrap();
        stream.flush().await.unwrap();
        let mut read = vec![0; bytes.len()];
        client.read_exact(&mut read).await.unwrap();
        assert_eq!(read, bytes);
    }

    #[tokio::test]
    async fn only_the_asked_connection_is_limited() {
        let server = TestServer::start().await;
        let port = Port::new().await;
        let (mut asked, asking, mut asked_client) = port.main_tls(&server).await;
        let (mut other, _, mut other_client) = port.main_tls(&server).await;
        let (mut plain, _, mut plain_client) = port.main_plain(&server).await;
        let (mut node_asked, node_asking, mut node_asked_client) = port.node().await;
        let (mut node_other, _, mut node_other_client) = port.node().await;
        let default = kernel_default();

        asking.turn_on();
        node_asking.turn_on();
        for (stream, client) in [
            (&mut asked, &mut asked_client),
            (&mut other, &mut other_client),
            (&mut plain, &mut plain_client),
        ] {
            send(stream, client.as_mut(), b"media").await;
        }
        for (stream, client) in [
            (&mut node_asked, &mut node_asked_client),
            (&mut node_other, &mut node_other_client),
        ] {
            send(stream, client.as_mut(), b"media").await;
        }

        assert_eq!(unsent_limit(asked.tcp()), UNSENT_LIMIT, "main port");
        assert_eq!(unsent_limit(other.tcp()), default, "main port, other");
        assert_eq!(unsent_limit(plain.tcp()), default, "plain HTTP");
        assert_eq!(unsent_limit(node_asked.tcp()), UNSENT_LIMIT, "node");
        assert_eq!(unsent_limit(node_other.tcp()), default, "node, other");
    }

    #[tokio::test]
    async fn a_download_on_the_same_port_is_not_slowed() {
        const DOWNLOAD: usize = 50 * 1024 * 1024;
        let server = TestServer::start().await;
        let port = Port::new().await;
        let (mut media, asking, mut media_client) = port.main_tls(&server).await;
        let (download, _, mut download_client) = port.main_tls(&server).await;
        let default = kernel_default();
        asking.turn_on();
        send(&mut media, media_client.as_mut(), b"media").await;

        let sending = tokio::spawn(async move {
            let mut download = download;
            let chunk = vec![7u8; 64 * 1024];
            for _ in 0..DOWNLOAD / chunk.len() {
                download.write_all(&chunk).await.unwrap();
            }
            download.shutdown().await.unwrap();
            download
        });
        let mut received = 0;
        let mut buffer = vec![0u8; 256 * 1024];
        loop {
            match download_client.read(&mut buffer).await {
                Ok(0) => break,
                Ok(read) => received += read,
                // rustls reports a peer that closed without close_notify so.
                Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => break,
                Err(error) => panic!("the download failed: {error}"),
            }
        }
        let download = sending.await.unwrap();

        assert_eq!(received, DOWNLOAD);
        assert_eq!(unsent_limit(download.tcp()), default);
        assert!(download.tcp().nodelay().unwrap());
        assert_eq!(unsent_limit(media.tcp()), UNSENT_LIMIT);
    }
}
