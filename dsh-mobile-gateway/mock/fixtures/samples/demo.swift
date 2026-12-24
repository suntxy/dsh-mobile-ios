import Foundation

// A small Swift sample used by the dsh mobile syntax-highlighting preview.
/* Block comment:
   spans multiple lines to exercise stateful tokenization. */
struct TaskItem: Codable, Identifiable {
    let id: UUID
    var title: String
    var done: Bool
    var priority: Int

    static func sample() -> TaskItem {
        let title = "Ship dsh mobile 0.4.3"
        return TaskItem(id: UUID(), title: title, done: false, priority: 1)
    }
}

@MainActor
final class TaskStore: ObservableObject {
    @Published private(set) var items: [TaskItem] = []
    private let limit = 128

    func add(_ item: TaskItem) throws {
        guard items.count < limit else {
            throw NSError(domain: "dsh.mobile", code: 413, userInfo: nil)
        }
        items.append(item)
        print("added \(item.title), total = \(items.count)")
    }

    func toggle(at index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].done.toggle()
    }
}

let store = TaskStore()
try? store.add(.sample())
if store.items.count > 0 {
    print("ready: \(store.items.count) item(s)")
}
