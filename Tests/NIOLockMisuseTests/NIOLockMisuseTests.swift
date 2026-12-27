// Written by rule.codes: Apple's NIOLock checks for misuse in debug builds, and no test of Apple's reaches it.

import NIOConcurrencyHelpers
import Testing

@Suite
struct `NIOLock misuse` {
    #if DEBUG && (os(macOS) || os(Linux))
    @Test
    func `unlocking a lock that nobody holds traps in a debug build`() async {
        await #expect(processExitsWith: .failure) {
            NIOLock().unlock()
        }
    }

    @Test
    func `locking a lock twice from one thread traps in a debug build`() async {
        await #expect(processExitsWith: .failure) {
            let lock = NIOLock()
            lock.lock()
            lock.lock()
        }
    }
    #endif
}
