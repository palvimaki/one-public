import Foundation
@main struct Test {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let library = try Library(root: root.appendingPathComponent("apple"), sync: root.appendingPathComponent("sync"))
        let id = UUID(uuidString: "BBAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
        try library.syncNow()
        if CommandLine.arguments[2] == "start" {
            let item = try library.save(id: id, text: "Garden\u{0}\n 🌱 äö", base: nil)
            try library.syncNow()
            _ = try library.save(id: id, text: "From Swift", base: item.revision)
        } else {
            let results = try library.search("")
            let original = try library.note(id)!
            let fork = results.first(where: { $0.id != id })!
            let history = try library.history(fork.id)
            guard original.text == "From Swift", fork.text == "From portable\n\u{0} Å🌱", history.count == 2, fork.id == fork.revision else { throw CocoaError(.fileReadCorruptFile) }
            print("Swift read both branches, with matching main and fork identities.")
        }
    }
}
