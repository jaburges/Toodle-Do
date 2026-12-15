import Foundation

struct AgentProposal: Identifiable, Hashable {
    struct Operation: Hashable {
        let action: String
        let collection: String
        let json: String

        init(_ object: [String: Any]) throws {
            guard let action = object["action"] as? String, ["create", "patch", "delete"].contains(action),
                  let collection = object["collection"] as? String, ["tasks", "lists", "fields"].contains(collection)
            else { throw StoreError("Unknown proposal operation.") }
            self.action = action
            self.collection = collection
            // Keep omissions distinct from explicit nulls and retain every nested field.
            let data = try JSONSerialization.data(withJSONObject: object,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            json = String(decoding: data, as: UTF8.self)
        }
    }

    let id: String
    let agentName: String
    let agentID: String?
    let summary: String
    let operations: [Operation]

    static func decode(_ data: Data) throws -> [Self] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw StoreError("Invalid proposal list.")
        }
        var ids = Set<String>()
        return try rows.map { row in
            guard let id = row["id"] as? String, Wire.validID(id), ids.insert(id).inserted,
                  let name = row["agentName"] as? String, let summary = row["summary"] as? String,
                  let changes = row["changes"] as? [String: Any],
                  let items = changes["operations"] as? [[String: Any]], (1...50).contains(items.count)
            else { throw StoreError("Couldn’t read all operations. Refresh before reviewing proposals.") }
            return Self(id: id, agentName: name, agentID: row["agentId"] as? String,
                        summary: summary, operations: try items.map(Operation.init))
        }
    }
}
