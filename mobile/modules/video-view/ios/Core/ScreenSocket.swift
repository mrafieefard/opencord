import Foundation

// The Unix socket between the broadcast extension and the app (phone P7,
// Task 13), in the App Group's shared container: the app listens, the
// extension connects. Blocking POSIX calls on threads of their own; shared
// by both (the config plugin compiles this file into the extension too).

enum ScreenSocketError: Error, Equatable {
  /// sun_path holds 104 bytes on Darwin: the container's path is too long.
  case pathTooLong(Int)
  case failed(String, Int32)
}

final class ScreenSocket {
  /// The socket's file in the shared container: short, as sun_path is.
  static let fileName = "oc.sock"

  /// sun_path's size on Darwin, its last byte the NUL.
  static let maxPath = 104

  private let lock = NSLock()
  private var descriptor: Int32

  private init(_ descriptor: Int32) {
    self.descriptor = descriptor
    // A write to a socket the other side closed must fail, not kill the
    // process with SIGPIPE (the extension and the app both).
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  }

  deinit { close() }

  /// The socket's path in [container], or why it can't be used.
  static func path(in container: URL) throws -> String {
    let path = container.appendingPathComponent(fileName).path
    let length = path.utf8.count
    guard length < maxPath else { throw ScreenSocketError.pathTooLong(length) }
    return path
  }

  /// The app's end: listens at [path], replacing a file a previous run left.
  static func listen(at path: String) throws -> ScreenSocket {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ScreenSocketError.failed("socket", errno) }
    unlink(path)
    var address = try unixAddress(path)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0 else {
      let error = errno
      Darwin.close(fd)
      throw ScreenSocketError.failed("bind", error)
    }
    guard Darwin.listen(fd, 2) == 0 else {
      let error = errno
      Darwin.close(fd)
      throw ScreenSocketError.failed("listen", error)
    }
    return ScreenSocket(fd)
  }

  /// The extension's end.
  static func connect(to path: String) throws -> ScreenSocket {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ScreenSocketError.failed("socket", errno) }
    var address = try unixAddress(path)
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
      let error = errno
      Darwin.close(fd)
      throw ScreenSocketError.failed("connect", error)
    }
    return ScreenSocket(fd)
  }

  /// Two connected ends, for the tests.
  static func pair() throws -> (ScreenSocket, ScreenSocket) {
    var fds: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw ScreenSocketError.failed("socketpair", errno) }
    return (ScreenSocket(fds[0]), ScreenSocket(fds[1]))
  }

  /// The next connection; nil once closed. A call the system broke off
  /// (EINTR) or a peer that went before it was taken (ECONNABORTED) is
  /// waited past, not taken for the end.
  func accept() -> ScreenSocket? {
    while true {
      let listening = current()
      guard listening >= 0 else { return nil }
      let fd = Darwin.accept(listening, nil, nil)
      if fd >= 0 { return ScreenSocket(fd) }
      if !ScreenSocket.acceptGoesOn(errno) { return nil }
    }
  }

  /// Whether accept() failing with [error] leaves the socket listening.
  static func acceptGoesOn(_ error: Int32) -> Bool {
    error == EINTR || error == ECONNABORTED
  }

  /// Writes all of [data]; false when the other side is gone.
  @discardableResult
  func send(_ data: Data) -> Bool {
    let fd = current()
    guard fd >= 0 else { return false }
    return data.withUnsafeBytes { bytes -> Bool in
      guard let base = bytes.baseAddress else { return true }
      var sent = 0
      while sent < bytes.count {
        let wrote = write(fd, base + sent, bytes.count - sent)
        if wrote < 0 {
          if errno == EINTR { continue }
          return false
        }
        sent += wrote
      }
      return true
    }
  }

  /// Up to [max] bytes as they come; nil at the end or on an error.
  func receive(max: Int = 64 << 10) -> Data? {
    let fd = current()
    guard fd >= 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: max)
    while true {
      let count = read(fd, &buffer, max)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { return nil }
      return Data(buffer[0..<count])
    }
  }

  /// Ends both ways at once: a thread blocked reading or accepting returns.
  func close() {
    lock.lock()
    let fd = descriptor
    descriptor = -1
    lock.unlock()
    guard fd >= 0 else { return }
    shutdown(fd, SHUT_RDWR)
    Darwin.close(fd)
  }

  private func current() -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    return descriptor
  }

  private static func unixAddress(_ path: String) throws -> sockaddr_un {
    let bytes = Array(path.utf8)
    guard bytes.count < maxPath else { throw ScreenSocketError.pathTooLong(bytes.count) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (index, byte) in bytes.enumerated() { raw[index] = byte }
      raw[bytes.count] = 0
    }
    return address
  }
}

/// One side of a connection: messages read on a thread of its own and
/// handed to [received]; [closed] once when the other side is gone.
/// Sending is serialized, from any thread.
final class ScreenConnection {
  private let socket: ScreenSocket
  private let sendLock = NSLock()
  private let stateLock = NSLock()
  private var finished = false

  init(_ socket: ScreenSocket) {
    self.socket = socket
  }

  /// Starts reading; [received] and [closed] are called on the reading thread.
  func start(received: @escaping (ScreenMessage) -> Void, closed: @escaping () -> Void) {
    let thread = Thread { [socket] in
      var reader = ScreenFrameReader()
      while let bytes = socket.receive() {
        guard let messages = try? reader.append(bytes) else { break }
        messages.forEach(received)
      }
      self.close()
      closed()
    }
    thread.name = "opencord-screen-socket"
    thread.start()
  }

  /// False when the other side is gone.
  @discardableResult
  func send(_ message: ScreenMessage) -> Bool {
    let frame = ScreenWire.frame(message)
    sendLock.lock()
    defer { sendLock.unlock() }
    return socket.send(frame)
  }

  func close() {
    stateLock.lock()
    let was = finished
    finished = true
    stateLock.unlock()
    if !was { socket.close() }
  }
}

/// The app's listening socket and its accepting thread: each connection
/// goes to [connected]; [ended] once, when the socket stops listening (then
/// the app may listen again).
final class ScreenListener {
  private let socket: ScreenSocket

  private init(_ socket: ScreenSocket) {
    self.socket = socket
  }

  static func start(
    at path: String, connected: @escaping (ScreenSocket) -> Void, ended: @escaping () -> Void
  ) throws -> ScreenListener {
    let listener = ScreenListener(try ScreenSocket.listen(at: path))
    let thread = Thread { [socket = listener.socket] in
      while let client = socket.accept() { connected(client) }
      ended()
    }
    thread.name = "opencord-screen-listen"
    thread.start()
    return listener
  }

  func close() { socket.close() }
}
