import Foundation
import SwiftData

/// ModelContext chooses its queue when constructed. Creating @ModelActor on the
/// main thread binds storage work there even when its methods are actor-isolated.
enum BackgroundModelActor {
    private final class Box<T: Sendable>: @unchecked Sendable { var value: T? }
    static func make<T: Sendable>(container: ModelContainer, create: @escaping @Sendable (ModelContainer) -> T) -> T {
        let box = Box<T>(), ready = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = create(container)
            ready.signal()
        }
        ready.wait()
        return box.value!
    }
}

/// The default executor does not guarantee that jobs leave the main thread.
/// Pin both context construction and actor jobs to an owned background queue.
final class BackgroundSerialModelExecutor: SerialModelExecutor, @unchecked Sendable {
    let modelContext: ModelContext
    private let queue = DispatchQueue(label: "com.ryekee.RuaKey.modelExecutor", qos: .userInitiated)
    private final class ContextBox: @unchecked Sendable { var value: ModelContext? }

    init(container: ModelContainer) {
        let box = ContextBox(), ready = DispatchSemaphore(value: 0)
        queue.async {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            box.value = context
            ready.signal()
        }
        ready.wait()
        modelContext = box.value!
    }

    func enqueue(_ job: UnownedJob) {
        let executor = asUnownedSerialExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}
