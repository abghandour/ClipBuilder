import Darwin
import Foundation

/// The main thread's call stack, read from another thread in microseconds.
/// `sample` needs about half a second to start, by when a short stall is
/// over and its report shows an idle app.
nonisolated final class MainThreadStack {
    private static let capacity = 1024
    private let addresses = UnsafeMutablePointer<UInt>.allocate(capacity: MainThreadStack.capacity)
    private let pair = UnsafeMutablePointer<UInt>.allocate(capacity: 2)
    private var isWarm = false

    deinit {
        addresses.deallocate()
        pair.deallocate()
    }

    /// Return addresses, innermost first; empty when they cannot be read.
    func capture(_ thread: thread_t) -> [UInt] {
        if !isWarm {
            // Anything the runtime sets up on first use happens now: the
            // suspended thread could hold the lock that would need.
            isWarm = true
            _ = walk(mach_thread_self())
        }
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        // Between here and the resume: no allocation, no lock.
        let count = walk(thread)
        thread_resume(thread)
        return Array(UnsafeBufferPointer(start: addresses, count: count))
    }

    private func walk(_ thread: thread_t) -> Int {
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let words = Int(size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: words) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        // Signed return addresses carry their signature in the top bits.
        let mask: UInt = 0x0000_007F_FFFF_FFFF
        addresses[0] = UInt(state.__pc) & mask
        var count = 1
        var frame = UInt(state.__fp)
        while count < Self.capacity, frame != 0, frame & 7 == 0 {
            var read: vm_size_t = 0
            guard vm_read_overwrite(mach_task_self_, vm_address_t(frame), 16, vm_address_t(UInt(bitPattern: pair)), &read) == KERN_SUCCESS,
                  read == 16 else { break }
            let next = pair[0], address = pair[1] & mask
            guard address != 0 else { break }
            addresses[count] = address
            count += 1
            // The stack grows down: a caller's frame is always higher.
            guard next > frame else { break }
            frame = next
        }
        return count
        #else
        return 0
        #endif
    }

    /// One line per frame: image, symbol and offset, or the image offset
    /// (for `atos`) where the build has no symbol.
    static func describe(_ stack: [UInt]) -> String {
        stack.enumerated().map { index, address in
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0, let base = info.dli_fbase else {
                return "\(index)  0x\(String(address, radix: 16))"
            }
            let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "?"
            let place = "\(image) + 0x\(String(address - UInt(bitPattern: base), radix: 16))"
            guard let name = info.dli_sname, let start = info.dli_saddr else { return "\(index)  \(place)" }
            return "\(index)  \(place)  \(String(cString: name)) + \(address - UInt(bitPattern: start))"
        }.joined(separator: "\n")
    }
}
