import Foundation
import Darwin

// Local controller only: Unix or an explicitly configured IPv4 loopback port.
// Never follows redirects or inherits proxy environment variables.
enum ProxyHTTP {
    static func request(_ path: String, secret: String? = nil) -> (Int, Data)? {
        var address = sockaddr_un()
        let loopbackPort = path.hasPrefix("loopback:") ? Int(path.dropFirst(9)) : nil
        if path.hasPrefix("loopback:") && !(loopbackPort.map { (1...65535).contains($0) } ?? false) { return nil }
        if loopbackPort == nil {
            let bytes = path.utf8
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path), !bytes.contains(0) else { return nil }
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        }
        let fd = socket(loopbackPort == nil ? AF_UNIX : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        let deadline = DispatchTime.now().uptimeNanoseconds + 200_000_000
        func ready(_ events: Int16) -> Bool {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            var item = pollfd(fd: fd, events: events, revents: 0)
            return poll(&item, 1, Int32(max(1, (deadline - now) / 1_000_000))) > 0
        }
        let connected: Int32
        if let port = loopbackPort {
            var ip = sockaddr_in()
            ip.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); ip.sin_family = sa_family_t(AF_INET)
            ip.sin_port = UInt16(port).bigEndian; ip.sin_addr.s_addr = inet_addr("127.0.0.1")
            connected = withUnsafePointer(to: &ip) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        } else {
            connected = withUnsafePointer(to: &address) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        }
        if connected != 0 {
            guard errno == EINPROGRESS, ready(Int16(POLLOUT)) else { return nil }
            var error: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { return nil }
        }
        var auth = ""
        if loopbackPort != nil, let secret = secret, !secret.isEmpty {
            guard secret.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
            auth = "Authorization: Bearer \(secret)\r\n"
        }
        let request = Data("GET /connections HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n\(auth)\r\n".utf8)
        var offset = 0
        while offset < request.count {
            let n = request.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), request.count - offset, 0) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) {
                guard ready(Int16(POLLOUT)) else { return nil }
                continue
            }
            guard n > 0 else { return nil }; offset += n
        }
        var response = Data()
        // Never zero or materialize a second 64 KiB array for each reply.
        // Drain readable bytes first; poll only when the socket would block.
        let complete = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16384) { buffer in
            while DispatchTime.now().uptimeNanoseconds < deadline {
                let n = recv(fd, buffer.baseAddress!, buffer.count, 0)
                if n == 0 { return true }
                if n < 0 {
                    if errno == EINTR { continue }
                    guard errno == EAGAIN, ready(Int16(POLLIN)) else { return false }
                    continue
                }
                guard response.count + n <= 8_000_000 else { return false }
                response.append(buffer.baseAddress!, count: n)
            }
            return false
        }
        guard complete else { return nil }
        guard let split = response.range(of: Data("\r\n\r\n".utf8)),
              let header = String(data: response[..<split.lowerBound], encoding: .utf8),
              let status = header.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
              !header.lowercased().contains("transfer-encoding: chunked") else { return nil }
        let payload = response[split.upperBound...]
        if let field = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
           let count = Int(field.dropFirst(15).trimmingCharacters(in: .whitespaces)), count != payload.count { return nil }
        return (status, payload)
    }
    static func connections(_ data: Data) -> [[String: Any]]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = json["connections"] else { return nil }
        if rows is NSNull { return [] } // mihomo encodes an empty list as null.
        return rows as? [[String: Any]]
    }
}

// Query only candidate processes; this does not subscribe to system-wide network events.
enum ProcessSockets {
    private static func runningPIDs() -> Set<Int>? {
        let count = proc_listallpids(nil, 0)
        guard count > 0, count < 100_000 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        guard found > 0, found < pids.count else { return nil }
        var result = Set<Int>(minimumCapacity: Int(found))
        for pid in pids.prefix(Int(found)) where pid > 0 { result.insert(Int(pid)) }
        return result
    }

    // Read process identity and executable path only. No environment or arguments.
    private static func process(_ pid: Int, previous: TrafficProcess? = nil) -> TrafficProcess? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(Int32(pid), PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.stride)) == MemoryLayout<proc_bsdinfo>.stride else { return nil }
        let birth = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        // A process can exec another image without changing PID or birth time.
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { path in
            guard let base = path.baseAddress, proc_pidpath(Int32(pid), base, UInt32(path.count)) > 0 else { return nil }
            if let previous, previous.birthMicros == birth, previous.parent == Int(info.pbi_ppid),
               previous.path.withCString({ strcmp($0, base) == 0 }) { return previous }
            return TrafficProcess(pid: pid, parent: Int(info.pbi_ppid), identity: "\(pid):\(birth)", path: String(cString: base), birthMicros: birth)
        }
    }

    static func processTable(previous: [Int: TrafficProcess]) -> [Int: TrafficProcess]? {
        guard let live = runningPIDs() else { return nil }
        var result: [Int: TrafficProcess] = [:]
        result.reserveCapacity(live.count)
        for pid in live where pid > 0 { result[pid] = process(pid, previous: previous[pid]) }
        guard result[Int(getpid())] != nil else { return nil }
        return result
    }

    static func discoverChildren(all: inout [Int: TrafficProcess], selected: inout [Int: TrafficProcess]) {
        guard let live = runningPIDs() else { return }
        // Avoid rebuilding both process tables every time a socket appears.
        for pid in all.keys.filter({ !live.contains($0) }) { all.removeValue(forKey: pid) }
        for pid in selected.keys.filter({ !live.contains($0) }) { selected.removeValue(forKey: pid) }
        var added: [TrafficProcess] = []
        for pid in live where all[pid] == nil {
            guard let process = process(pid) else { continue }
            all[pid] = process; added.append(process)
        }
        var changed = true
        while changed {
            changed = false
            for process in added where selected[process.pid] == nil && selected[process.parent] != nil {
                // A helper started by Codex must stay excluded during the
                // interval before the next full process-table refresh.
                guard process.pid != Int(getpid()), !process.path.contains("/Codex额度条.app/") else { continue }
                selected[process.pid] = process; changed = true
            }
        }
    }

    static func read(_ processes: [Int: TrafficProcess], selected: Set<Int>) -> [FlowReading] {
        var result: [FlowReading] = []
        var fds: [proc_fdinfo] = []
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        for process in processes.values {
            let needed = proc_pidinfo(Int32(process.pid), PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0, needed < 1_000_000 else { continue }
            if let expected = process.birthMicros {
                var info = proc_bsdinfo()
                guard proc_pidinfo(Int32(process.pid), PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.stride)) == MemoryLayout<proc_bsdinfo>.stride,
                      info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec == expected else { continue }
            }
            let required = Int(needed) / MemoryLayout<proc_fdinfo>.stride + 32
            if required > fds.count { fds = [proc_fdinfo](repeating: proc_fdinfo(), count: required) }
            let size = proc_pidinfo(Int32(process.pid), PROC_PIDLISTFDS, 0, &fds, Int32(required * MemoryLayout<proc_fdinfo>.stride))
            guard size > 0 else { continue }
            var group: String?
            for fd in fds.prefix(Int(size) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
                var info = socket_fdinfo()
                guard proc_pidfdinfo(Int32(process.pid), fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.stride)) == MemoryLayout<socket_fdinfo>.stride,
                      info.psi.soi_family == AF_INET || info.psi.soi_family == AF_INET6 else { continue }
                let tcp = info.psi.soi_kind == SOCKINFO_TCP
                guard tcp || info.psi.soi_kind == SOCKINFO_IN else { continue }
                var ip = tcp ? info.psi.soi_proto.pri_tcp.tcpsi_ini : info.psi.soi_proto.pri_in
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ip.insi_lport)))
                guard port != 0 else { continue }
                if ip.insi_vflag & UInt8(INI_IPV4) != 0 {
                    guard inet_ntop(AF_INET, &ip.insi_laddr.ina_46.i46a_addr4, &buffer, socklen_t(buffer.count)) != nil else { continue }
                } else {
                    guard inet_ntop(AF_INET6, &ip.insi_laddr.ina_6, &buffer, socklen_t(buffer.count)) != nil else { continue }
                }
                let ownerGroup = group ?? process.group
                group = ownerGroup
                let source = ProxySocketKey.make(network: tcp ? "tcp" : "udp", host: String(cString: buffer), port: port)
                result.append(FlowReading(key: "fd:\(process.identity):\(fd.proc_fd)", group: ownerGroup, bytes: ByteTotals(), eligible: false,
                    proxySource: source, ownerIdentity: process.identity, canAttributeProxy: selected.contains(process.pid)))
            }
        }
        return result
    }
}
