//! Networks between an app and a voice node on localhost: a TCP relay for
//! the media WebSocket, which can be slow, cut, frozen or refused, and a
//! UDP relay, which can block either way or close its port.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use opencord_common::voice::MEDIA_PATH;
use tokio::io::{AsyncReadExt, AsyncWriteExt, ReadHalf, WriteHalf};
use tokio::net::{TcpListener, TcpSocket, TcpStream, UdpSocket};
use tokio::sync::{Notify, mpsc, watch};
use tokio::task::JoinHandle;
use tokio::time::Instant;

/// The most a relay reads at once: a shaped link moves about a packet at
/// a time.
const CHUNK: usize = 1500;
/// The relay's socket buffers on a media connection (Linux doubles them).
/// What waits for a slow link waits at the node, in its queue, not here.
const SHAPED_BUFFER: u32 = 4096;

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// How a media connection is carried, both ways: at most this rate, each
/// byte this long after it was read. `None`: as fast as it comes.
#[derive(Clone, Copy, Debug, Default)]
struct Shaping {
    rate: Option<u64>,
    delay: Duration,
}

/// One media connection's switches.
struct Control {
    cut: watch::Sender<bool>,
    frozen: watch::Sender<bool>,
}

#[derive(Default)]
struct TcpState {
    refuse: bool,
    media: Vec<Control>,
    /// Media connections seen, refused ones too.
    seen: usize,
}

/// A TCP relay in front of the voice gateway's host. It tells the media
/// WebSocket from other connections by the request path in its first
/// bytes; only media connections are shaped, cut, frozen or refused.
pub struct TcpRelay {
    address: SocketAddr,
    shaping: watch::Sender<Shaping>,
    state: Arc<Mutex<TcpState>>,
    task: JoinHandle<()>,
}

impl Drop for TcpRelay {
    fn drop(&mut self) {
        self.task.abort();
        self.cut_media();
    }
}

impl TcpRelay {
    pub async fn start(to: SocketAddr) -> Self {
        let socket = TcpSocket::new_v4().unwrap();
        // Accepted connections inherit it.
        socket.set_recv_buffer_size(SHAPED_BUFFER).unwrap();
        socket.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let listener = socket.listen(64).unwrap();
        let address = listener.local_addr().unwrap();
        let (shaping, _) = watch::channel(Shaping::default());
        let state = Arc::new(Mutex::new(TcpState::default()));
        let task = tokio::spawn(accept_tcp(
            listener,
            to,
            shaping.clone(),
            Arc::clone(&state),
        ));
        Self {
            address,
            shaping,
            state,
            task,
        }
    }

    /// Where the app connects instead of the node.
    pub fn address(&self) -> SocketAddr {
        self.address
    }

    /// Media connections, open and future, carry at most
    /// `bits_per_second` each way, `delay` late each way (a round trip of
    /// twice `delay`).
    pub fn slow_media(&self, bits_per_second: u64, delay: Duration) {
        self.shaping.send_replace(Shaping {
            rate: Some(bits_per_second),
            delay,
        });
    }

    /// Open media connections break at once, both ways, with an RST:
    /// nothing queued in the relay is delivered after it.
    pub fn cut_media(&self) {
        for control in lock(&self.state).media.drain(..) {
            control.cut.send_replace(true);
        }
    }

    /// Open media connections stay open and carry nothing more, either
    /// way, as a route that died without a word. Later ones carry on.
    pub fn freeze_media(&self) {
        for control in &lock(&self.state).media {
            control.frozen.send_replace(true);
        }
    }

    /// New media connections are closed as soon as they are seen.
    pub fn refuse_media(&self, refuse: bool) {
        lock(&self.state).refuse = refuse;
    }

    /// Media connections the app opened through the relay so far.
    pub fn media_connections(&self) -> usize {
        lock(&self.state).seen
    }
}

async fn accept_tcp(
    listener: TcpListener,
    to: SocketAddr,
    shaping: watch::Sender<Shaping>,
    state: Arc<Mutex<TcpState>>,
) {
    loop {
        let Ok((app, _)) = listener.accept().await else {
            return;
        };
        tokio::spawn(relay_tcp(app, to, shaping.subscribe(), Arc::clone(&state)));
    }
}

/// Reads the first bytes, then relays the connection: a media connection
/// through its switches, anything else as it is.
async fn relay_tcp(
    mut app: TcpStream,
    to: SocketAddr,
    shaping: watch::Receiver<Shaping>,
    state: Arc<Mutex<TcpState>>,
) {
    app.set_nodelay(true).unwrap();
    let mut first = vec![0; 4096];
    let Ok(Ok(size)) = tokio::time::timeout(Duration::from_secs(10), app.read(&mut first)).await
    else {
        return;
    };
    first.truncate(size);
    let request = format!("GET /voice{MEDIA_PATH}");
    let media = first.starts_with(request.as_bytes());
    if media {
        let mut state = lock(&state);
        state.seen += 1;
        if state.refuse {
            return;
        }
    }
    let socket = TcpSocket::new_v4().unwrap();
    if media {
        // Small buffers both ways on both sockets: what waits, waits at
        // the ends, not in the relay's kernel buffers.
        socket.set_recv_buffer_size(SHAPED_BUFFER).unwrap();
        socket.set_send_buffer_size(SHAPED_BUFFER).unwrap();
        // Set on the accepted socket itself, both ways: not every system
        // carries the listener's sizes over, or stops growing them.
        let app_socket = socket2::SockRef::from(&app);
        app_socket
            .set_send_buffer_size(SHAPED_BUFFER as usize)
            .unwrap();
        app_socket
            .set_recv_buffer_size(SHAPED_BUFFER as usize)
            .unwrap();
    }
    let Ok(mut node) = socket.connect(to).await else {
        return;
    };
    node.set_nodelay(true).unwrap();
    if !media {
        if node.write_all(&first).await.is_err() {
            return;
        }
        // Either side closing ends it; how is of no interest here.
        let _ = tokio::io::copy_bidirectional(&mut app, &mut node).await;
        return;
    }
    let (cut, mut cut_seen) = watch::channel(false);
    let (frozen, frozen_seen) = watch::channel(false);
    lock(&state).media.push(Control { cut, frozen });
    if node.write_all(&first).await.is_err() {
        return;
    }
    // Second handles on both sockets: a cut closes them with an RST
    // (SO_LINGER 0), once the pumps holding them are gone.
    let app_socket = second_handle(&app);
    let node_socket = second_handle(&node);
    // `tokio::io::split` halves don't shut the socket down when dropped,
    // so nothing but the RST goes out after a cut.
    let (app_read, app_write) = tokio::io::split(app);
    let (node_read, node_write) = tokio::io::split(node);
    let mut up = tokio::spawn(pump(
        app_read,
        node_write,
        shaping.clone(),
        frozen_seen.clone(),
    ));
    let mut down = tokio::spawn(pump(node_read, app_write, shaping, frozen_seen));
    // Either way ending, or a cut, ends both.
    let (was_cut, up_done, down_done) = tokio::select! {
        _ = cut_seen.wait_for(|cut| *cut) => (true, false, false),
        _ = &mut up => (false, true, false),
        _ = &mut down => (false, false, true),
    };
    if was_cut {
        for socket in [&app_socket, &node_socket] {
            socket.set_linger(Some(Duration::ZERO)).unwrap();
        }
    }
    // Cancelled or done, either way the halves are dropped after this. A
    // pump that ended is not waited for again: tokio panics on that.
    for (pump, done) in [(up, up_done), (down, down_done)] {
        if !done {
            pump.abort();
            let _ = pump.await;
        }
    }
}

#[cfg(unix)]
fn second_handle(stream: &TcpStream) -> socket2::Socket {
    use std::os::fd::AsFd;
    socket2::Socket::from(stream.as_fd().try_clone_to_owned().unwrap())
}

#[cfg(windows)]
fn second_handle(stream: &TcpStream) -> socket2::Socket {
    use std::os::windows::io::AsSocket;
    socket2::Socket::from(stream.as_socket().try_clone_to_owned().unwrap())
}

/// Bytes read but not yet written, shared by one direction's reader and
/// writer.
#[derive(Default)]
struct Backlog {
    bytes: AtomicUsize,
    drained: Notify,
}

/// How much a direction holds before its reader stops: what the link
/// carries in its delay, plus a few chunks. A slow reader at the far end
/// then backs up into the near end's socket, as on a real route.
fn backlog_limit(shaping: Shaping) -> usize {
    let in_flight = shaping.rate.map_or(0, |rate| {
        (rate as f64 / 8.0 * shaping.delay.as_secs_f64()) as usize
    });
    in_flight + 4 * CHUNK
}

/// Carries one way: reads no faster than the link's rate, and no further
/// ahead of the writer than [`backlog_limit`] (so a slow link or a slow
/// reader backs up into the sender's socket, as a real one does), and
/// writes each chunk `delay` after it was read.
async fn pump(
    mut from: ReadHalf<TcpStream>,
    to: WriteHalf<TcpStream>,
    shaping: watch::Receiver<Shaping>,
    frozen: watch::Receiver<bool>,
) {
    let backlog = Backlog::default();
    let (line, delayed) = mpsc::unbounded_channel::<(Instant, Vec<u8>)>();
    let reading = async {
        let mut free_at = Instant::now();
        let mut buffer = vec![0; CHUNK];
        loop {
            let mut watching = frozen.clone();
            if watching.wait_for(|frozen| !*frozen).await.is_err() {
                break;
            }
            // Register before looking, so a drain in between isn't missed.
            let drained = backlog.drained.notified();
            if backlog.bytes.load(Ordering::Acquire) > backlog_limit(*shaping.borrow()) {
                drained.await;
                continue;
            }
            let read = tokio::select! {
                read = from.read(&mut buffer) => read,
                // Frozen while waiting: read nothing more.
                _ = watching.wait_for(|frozen| *frozen) => continue,
            };
            let size = match read {
                Ok(0) | Err(_) => break,
                Ok(size) => size,
            };
            if *frozen.borrow() {
                // Read just as it froze: it goes nowhere, as on a dead route.
                continue;
            }
            let Shaping { rate, delay } = *shaping.borrow();
            let now = Instant::now();
            let sent_at = match rate {
                Some(rate) => {
                    let start = free_at.max(now);
                    let time = Duration::from_secs_f64(size as f64 * 8.0 / rate as f64);
                    free_at = start + time;
                    free_at
                }
                None => now,
            };
            backlog.bytes.fetch_add(size, Ordering::AcqRel);
            if line
                .send((sent_at + delay, buffer[..size].to_vec()))
                .is_err()
            {
                break;
            }
            // The next read waits for the link to be free.
            tokio::time::sleep_until(free_at).await;
        }
        drop(line);
    };
    // The writer ends once the line is empty, or its side broke.
    tokio::join!(
        reading,
        write_delayed(to, delayed, &backlog, frozen.clone())
    );
}

async fn write_delayed(
    mut to: WriteHalf<TcpStream>,
    mut delayed: mpsc::UnboundedReceiver<(Instant, Vec<u8>)>,
    backlog: &Backlog,
    frozen: watch::Receiver<bool>,
) {
    while let Some((at, data)) = delayed.recv().await {
        tokio::time::sleep_until(at).await;
        let written = *frozen.borrow() || to.write_all(&data).await.is_ok();
        backlog.bytes.fetch_sub(data.len(), Ordering::AcqRel);
        backlog.drained.notify_one();
        if !written {
            return;
        }
    }
    // Over: the far end sees the close.
    let _ = to.shutdown().await;
}

/// What a [`UdpRelay`] stops.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Direction {
    Both,
    ToNode,
    ToApp,
    /// Everything but STUN, both ways: a firewall that lets connectivity
    /// checks through but not media.
    AllButStun,
}

impl Direction {
    fn stops(self, towards_node: bool, datagram: &[u8]) -> bool {
        match self {
            Self::Both => true,
            Self::ToNode => towards_node,
            Self::ToApp => !towards_node,
            Self::AllButStun => !is_stun(datagram),
        }
    }
}

/// A STUN message: two zero bits, then the magic cookie at bytes 4–8.
fn is_stun(datagram: &[u8]) -> bool {
    datagram.len() >= 20 && datagram[0] >> 6 == 0 && datagram[4..8] == [0x21, 0x12, 0xa4, 0x42]
}

#[derive(Default)]
struct UdpState {
    block: Option<Direction>,
    /// The relay's socket towards the node for each app address, and the
    /// task reading it.
    towards_node: HashMap<SocketAddr, (Arc<UdpSocket>, JoinHandle<()>)>,
}

/// A UDP relay in front of the voice node. Each app address gets its own
/// socket towards the node: with a shared one, a returning UDP path would
/// reach the node from an address the node has already dropped, and ICE
/// ignores those.
pub struct UdpRelay {
    address: SocketAddr,
    state: Arc<Mutex<UdpState>>,
    from_app: Arc<AtomicU64>,
    task: JoinHandle<()>,
}

impl Drop for UdpRelay {
    fn drop(&mut self) {
        self.refuse();
    }
}

impl UdpRelay {
    /// On the loopback address of `to`'s family.
    pub async fn start(to: SocketAddr) -> Self {
        let socket = Arc::new(UdpSocket::bind(loopback(to)).await.unwrap());
        let address = socket.local_addr().unwrap();
        let state = Arc::new(Mutex::new(UdpState::default()));
        let from_app = Arc::new(AtomicU64::new(0));
        let task = tokio::spawn(relay_udp(
            socket,
            to,
            Arc::clone(&state),
            Arc::clone(&from_app),
        ));
        Self {
            address,
            state,
            from_app,
            task,
        }
    }

    /// Where the app sends instead of the node.
    pub fn address(&self) -> SocketAddr {
        self.address
    }

    pub fn block(&self, direction: Direction) {
        lock(&self.state).block = Some(direction);
    }

    pub fn unblock(&self) {
        lock(&self.state).block = None;
    }

    /// Closes the relay's port: the app's sends to it fail.
    pub fn refuse(&self) {
        self.task.abort();
        for (_, (_, task)) in lock(&self.state).towards_node.drain() {
            task.abort();
        }
    }

    /// Datagrams the app sent the relay, blocked ones too.
    pub fn packets_from_app(&self) -> u64 {
        self.from_app.load(Ordering::Relaxed)
    }
}

/// Port 0 on the loopback address of `to`'s family.
fn loopback(to: SocketAddr) -> SocketAddr {
    if to.is_ipv4() {
        "127.0.0.1:0".parse().unwrap()
    } else {
        "[::1]:0".parse().unwrap()
    }
}

async fn relay_udp(
    socket: Arc<UdpSocket>,
    to: SocketAddr,
    state: Arc<Mutex<UdpState>>,
    from_app: Arc<AtomicU64>,
) {
    let mut buffer = vec![0; 2048];
    loop {
        let Ok((size, app)) = socket.recv_from(&mut buffer).await else {
            // A refused send of ours shows up here on some systems: carry on.
            continue;
        };
        from_app.fetch_add(1, Ordering::Relaxed);
        let datagram = &buffer[..size];
        let towards = {
            let mut guard = lock(&state);
            if guard.block.is_some_and(|block| block.stops(true, datagram)) {
                continue;
            }
            match guard.towards_node.get(&app) {
                Some((towards, _)) => Arc::clone(towards),
                None => {
                    let plain = std::net::UdpSocket::bind(loopback(to)).unwrap();
                    plain.set_nonblocking(true).unwrap();
                    plain.connect(to).unwrap();
                    let towards = Arc::new(UdpSocket::from_std(plain).unwrap());
                    let task = tokio::spawn(back_to_app(
                        Arc::clone(&towards),
                        Arc::clone(&socket),
                        app,
                        Arc::clone(&state),
                    ));
                    guard.towards_node.insert(app, (Arc::clone(&towards), task));
                    towards
                }
            }
        };
        // A closed node drops it, as a network would.
        let _ = towards.send(datagram).await;
    }
}

/// What the node sends to one app address's socket goes back to the app.
async fn back_to_app(
    towards: Arc<UdpSocket>,
    socket: Arc<UdpSocket>,
    app: SocketAddr,
    state: Arc<Mutex<UdpState>>,
) {
    let mut buffer = vec![0; 2048];
    loop {
        let Ok(size) = towards.recv(&mut buffer).await else {
            continue;
        };
        let datagram = &buffer[..size];
        let blocked = lock(&state)
            .block
            .is_some_and(|block| block.stops(false, datagram));
        // A closed app drops it, as a network would.
        if !blocked {
            let _ = socket.send_to(datagram, app).await;
        }
    }
}
