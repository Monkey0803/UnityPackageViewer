import Foundation

struct Node: Identifiable, Sendable {
    let id: String
    let name: String
    let children: [Node]?
    let item: Resource?

    static func tree(_ items: [Resource], prefix: String = "") -> [Node] {
        let groups = Dictionary(grouping: items) { item in
            String(item.path.dropFirst(prefix.count).prefix { $0 != "/" })
        }
        return groups.map { name, group in
            let path = prefix + name
            let direct = group.first { $0.path == path }
            let nested = group.filter { $0.path != path }
            return Node(id: path, name: name,
                        children: direct?.asset == nil ? tree(nested, prefix: path + "/") : nil,
                        item: direct)
        }.sorted {
            if ($0.children == nil) != ($1.children == nil) { return $0.children != nil }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
