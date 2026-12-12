import Darwin
import Foundation

@main struct WriterConcurrencySmoke {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count >= 3)
        let path = URL(fileURLWithPath: args[2])
        let store = try LedgerFileStore(fileURL: path)
        switch args[1] {
        case "init":
            try store.save(LedgerSnapshot())
        case "append":
            var model = try InvoiceWorkspace(store: store)
            let waiting = URL(fileURLWithPath: args[4])
            let start = URL(fileURLWithPath: args[5])
            try Data().write(to: waiting)
            let deadline = Date.now + 15
            while !FileManager.default.fileExists(atPath: start.path) {
                if Date.now >= deadline { throw CocoaError(.fileReadUnknown) }
                Thread.sleep(forTimeInterval: 0.01)
            }
            do {
                try model.recordExpense(amount: args[3], currency: "INR", date: .now)
                print("saved")
            } catch LedgerStorageError.writerBusy {
                print("busy")
            } catch LedgerStorageError.staleWorkspace {
                print("stale")
            }
        case "hold-lock":
            let fd = Darwin.open(path.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            defer { _ = Darwin.close(fd) }
            try Data().write(to: URL(fileURLWithPath: args[3]))
            Thread.sleep(forTimeInterval: 20)
        case "backup":
            try store.saveBackup(to: URL(fileURLWithPath: args[3]))
        case "amounts":
            print(try store.load().expenses.map { $0.money.decimalText }.sorted().joined(separator: ","))
        default:
            preconditionFailure("Unknown fixture mode")
        }
    }
}
