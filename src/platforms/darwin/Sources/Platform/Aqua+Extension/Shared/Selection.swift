import Foundation

struct Selection: Sendable {
    enum Column: Int, CaseIterable, Sendable {
        case all = 0
        case directories = 1
        case files = 2
        case archives = 3
        case containers = 4
        case streams = 5
    }

    private let columns: [[URL]]

    init(urls: [URL], probe: Probe = .live) {
        var table = Array(repeating: [URL](), count: Column.allCases.count)

        for url in urls {
            table[Column.all.rawValue].append(url)

            switch probe.read(url) {
            case .directory:
                table[Column.directories.rawValue].append(url)

            case .plain:
                table[Column.files.rawValue].append(url)

            case .container:
                table[Column.files.rawValue].append(url)
                table[Column.archives.rawValue].append(url)
                table[Column.containers.rawValue].append(url)

            case .stream:
                table[Column.files.rawValue].append(url)
                table[Column.archives.rawValue].append(url)
                table[Column.streams.rawValue].append(url)
            }
        }

        columns = table
    }

    subscript(_ column: Column) -> [URL] {
        columns[column.rawValue]
    }
}
