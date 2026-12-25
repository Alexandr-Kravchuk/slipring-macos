/// One JSON line each way over a local socket, so the slipring command can reach the running programs.
import Foundation

struct Answer: Codable, Equatable {
    var ok: Bool
    var message = ""
    var status: Status?
}

enum Control {
    static let folder = URL.applicationSupportDirectory.appending(path: "Slipring")
    static let app = folder.appending(path: "control.sock").path
    static let companion = folder.appending(path: "companion.sock").path

    /// Sends a command. Nil if nobody is listening.
    static func send(_ command: String, to path: String) -> Answer? {
        guard let socket = connect(to: path) else { return nil }
        defer { close(socket) }
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        guard writeLine(Data(command.utf8), to: socket), let line = readLine(from: socket) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: line)
    }

    fileprivate static func connect(to path: String) -> Int32? {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        ignoreBrokenPipe(socket)
        let failed = withAddress(path) { Darwin.connect(socket, $0, $1) } != 0
        if failed { close(socket) }
        return failed ? nil : socket
    }

    fileprivate static func withAddress(_ path: String, _ use: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < room else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    fileprivate static func ignoreBrokenPipe(_ socket: Int32) {
        var yes: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    fileprivate static func writeLine(_ data: Data, to socket: Int32) -> Bool {
        let line = data + [10]
        return line.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) } == line.count
    }

    fileprivate static func readLine(from socket: Int32) -> Data? {
        var line = Data(), byte: UInt8 = 0
        while line.count < 65_536 {
            guard read(socket, &byte, 1) == 1 else { return nil }
            if byte == 10 { return line }
            line.append(byte)
        }
        return nil
    }
}

/// Answers commands, one at a time, on its own thread.
final class ControlServer {
    private let socket: Int32, path: String

    /// Nil if another program already answers there.
    init?(at path: String, answer: @escaping (String) -> Answer) {
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let other = Control.connect(to: path) {
            close(other)
            return nil
        }
        unlink(path)  // left behind by a killed Slipring
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0, Control.withAddress(path, { bind(socket, $0, $1) }) == 0, listen(socket, 8) == 0 else {
            close(socket)
            return nil
        }
        chmod(path, 0o600)
        self.socket = socket
        self.path = path
        Thread.detachNewThread {
            while true {
                let caller = accept(socket, nil, nil)
                if caller < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                var patience = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(caller, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
                Control.ignoreBrokenPipe(caller)
                if let line = Control.readLine(from: caller),
                   let reply = try? JSONEncoder().encode(answer(String(decoding: line, as: UTF8.self))) {
                    _ = Control.writeLine(reply, to: caller)
                }
                close(caller)
            }
        }
    }

    func stop() {
        unlink(path)
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }
}
