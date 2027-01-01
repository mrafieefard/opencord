//! Accepted connections that a request can turn low-delay.
//!
//! Every connection of the main port and of an external voice node's port
//! gets `TCP_NODELAY` at accept. The media socket's request also asks the
//! kernel to hold little unsent data (`opencord_common::low_delay`), so the
//! voice node's send queue, not the kernel, decides what waits. That limit
//! would slow a download, so only the connection whose request turns it on
//! gets it. The request reaches the connection through [`LowDelay`], an
//! extension added to each connection's service.

use std::io;
use std::pin::Pin;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::task::{Context, Poll};

use axum::Extension;
use axum::middleware::AddExtension;
use axum_server::accept::Accept;
use opencord_common::low_delay::{SEND_BUFFER, limit_unsent};
use socket2::SockRef;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::TcpStream;
use tower_layer::Layer;

/// A request's handle on its connection: [`LowDelay::turn_on`] limits the
/// connection's unsent data from its next write on.
#[derive(Clone, Debug, Default)]
pub struct LowDelay {
    asked: Arc<AtomicBool>,
}

impl LowDelay {
    pub fn turn_on(&self) {
        self.asked.store(true, Ordering::Release);
    }
}

/// A connection that limits its unsent data once its [`LowDelay`] is
/// turned on. It sits directly around the socket, under TLS.
#[derive(Debug)]
pub struct LowDelayStream<S> {
    inner: S,
    low_delay: LowDelay,
    /// Whether the limit was tried, so it is set once.
    limited: bool,
}

impl LowDelayStream<TcpStream> {
    /// Takes an accepted connection: sets `TCP_NODELAY`, and returns the
    /// handle its requests get.
    pub fn accepted(stream: TcpStream) -> (Self, LowDelay) {
        // Without it the connection still works, only slower to send small
        // writes; dropping it for that would be worse.
        if let Err(error) = stream.set_nodelay(true) {
            tracing::debug!(%error, "could not set TCP_NODELAY on a connection");
        }
        let low_delay = LowDelay::default();
        let stream = Self {
            inner: stream,
            low_delay: low_delay.clone(),
            limited: false,
        };
        (stream, low_delay)
    }
}

impl<S> LowDelayStream<S> {
    pub fn get_ref(&self) -> &S {
        &self.inner
    }
}

impl<S> LowDelayStream<S>
where
    for<'a> &'a S: Into<SockRef<'a>>,
{
    /// Sets the limit on the first write after `turn_on`, once.
    fn limit_if_asked(&mut self) {
        if self.limited || !self.low_delay.asked.load(Ordering::Acquire) {
            return;
        }
        self.limited = true;
        // The connection carries on without the limit, with more delay
        // under load; media still flows.
        if let Err(error) = limit_unsent((&self.inner).into(), SEND_BUFFER.server) {
            tracing::debug!(%error, "could not limit a low-delay connection's unsent data");
        }
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for LowDelayStream<S> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_read(cx, buf)
    }
}

impl<S> AsyncWrite for LowDelayStream<S>
where
    S: AsyncWrite + Unpin,
    for<'a> &'a S: Into<SockRef<'a>>,
{
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        this.limit_if_asked();
        Pin::new(&mut this.inner).poll_write(cx, buf)
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        this.limit_if_asked();
        Pin::new(&mut this.inner).poll_write_vectored(cx, bufs)
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
}

/// The external voice node's acceptor, under its TLS: each connection is a
/// [`LowDelayStream`] and its requests carry its [`LowDelay`].
#[derive(Clone, Copy, Debug, Default)]
pub struct LowDelayAcceptor;

type Accepted<S> = io::Result<(LowDelayStream<TcpStream>, AddExtension<S, LowDelay>)>;

impl<S: Send + 'static> Accept<TcpStream, S> for LowDelayAcceptor {
    type Stream = LowDelayStream<TcpStream>;
    type Service = AddExtension<S, LowDelay>;
    type Future = std::future::Ready<Accepted<S>>;

    fn accept(&self, stream: TcpStream, service: S) -> Self::Future {
        let (stream, low_delay) = LowDelayStream::accepted(stream);
        std::future::ready(Ok((stream, Extension(low_delay).layer(service))))
    }
}

#[cfg(test)]
mod tests {
    use tokio::net::TcpListener;

    use super::*;

    /// A connected pair: the accepted side wrapped, and the client.
    async fn pair() -> (LowDelayStream<TcpStream>, LowDelay, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let client = TcpStream::connect(listener.local_addr().unwrap())
            .await
            .unwrap();
        let (accepted, _) = listener.accept().await.unwrap();
        let (stream, low_delay) = LowDelayStream::accepted(accepted);
        (stream, low_delay, client)
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    fn unsent_limit(stream: &LowDelayStream<TcpStream>) -> u32 {
        SockRef::from(stream.get_ref()).tcp_notsent_lowat().unwrap()
    }

    #[tokio::test]
    async fn an_accepted_connection_has_nodelay() {
        let (stream, _, _client) = pair().await;

        assert!(stream.get_ref().nodelay().unwrap());
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    #[tokio::test]
    async fn the_limit_comes_with_the_next_write_after_turn_on_and_once() {
        use opencord_common::low_delay::UNSENT_LIMIT;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let (mut stream, low_delay, mut client) = pair().await;
        let before = unsent_limit(&stream);
        stream.write_all(b"before").await.unwrap();
        assert_eq!(unsent_limit(&stream), before, "limited without asking");

        low_delay.turn_on();
        assert_eq!(unsent_limit(&stream), before, "limited before a write");
        stream.write_all(b"after").await.unwrap();
        assert_eq!(unsent_limit(&stream), UNSENT_LIMIT);

        // Set once: a later write leaves the option as it finds it.
        SockRef::from(stream.get_ref())
            .set_tcp_notsent_lowat(before)
            .unwrap();
        stream.write_all(b"again").await.unwrap();
        assert_eq!(unsent_limit(&stream), before, "the limit was set again");

        let mut read = [0u8; 16];
        client.read_exact(&mut read).await.unwrap();
        assert_eq!(&read, b"beforeafteragain");
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    #[tokio::test]
    async fn vectored_writes_are_limited_too() {
        use opencord_common::low_delay::UNSENT_LIMIT;
        use tokio::io::AsyncWriteExt;

        let (mut stream, low_delay, _client) = pair().await;
        low_delay.turn_on();
        let bufs = [io::IoSlice::new(b"a"), io::IoSlice::new(b"b")];
        let written = stream.write_vectored(&bufs).await.unwrap();
        assert!(written > 0);

        assert_eq!(unsent_limit(&stream), UNSENT_LIMIT);
    }
}
