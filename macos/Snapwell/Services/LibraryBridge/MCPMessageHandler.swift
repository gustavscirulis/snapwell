import Foundation

/// The subset of the Model Context Protocol that a tools-only stdio server needs.
/// Uses the `initialize` handshake; newer clients probe `server/discover`, get "method not
/// found" and fall back to it.
struct MCPMessageHandler: Sendable {
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    let version: String
    /// Called with the name the client gives when it connects.
    var onConnect: @Sendable (String) -> Void = { _ in }
    let callTool: @Sendable (LibraryBridgeRequest) -> LibraryBridgeResponse

    /// Returns nil for notifications, which must not be answered.
    func response(to line: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) else {
            return Self.error(id: NSNull(), code: -32700, message: "Parse error")
        }
        guard let message = object as? [String: Any] else {
            return Self.error(id: NSNull(), code: -32600, message: "Invalid request")
        }
        guard let method = message["method"] as? String, let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            if let name = (params["clientInfo"] as? [String: Any])?["name"] as? String { onConnect(name) }
            let requested = params["protocolVersion"] as? String ?? ""
            return Self.result(id: id, [
                "protocolVersion": Self.supportedVersions.contains(requested)
                    ? requested : Self.supportedVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "snapwell", "title": "Snapwell", "version": version],
                "instructions": """
                Snapwell is the user's personal library of saved design references, screenshots, \
                images and videos. search_references returns a numbered sheet of thumbnails, \
                including a still for each video. Compare those first, because descriptions can match \
                loosely, then use view_reference for a larger image of only the items you need. \
                Items can be in several spaces, which are the user's collections. Add media or \
                change spaces only when the user asks. If you need a file to show the user an image, \
                save it in the current project folder, because images in temporary folders may not open.
                """
            ])
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String,
                  let tool = LibraryBridgeRequest.Tool(rawValue: name) else {
                return Self.error(id: id, code: -32602, message: "Unknown tool")
            }
            guard let data = try? JSONSerialization.data(withJSONObject: params["arguments"] as? [String: Any] ?? [:]),
                  let arguments = try? JSONDecoder().decode(LibraryBridgeRequest.Arguments.self, from: data) else {
                return Self.toolResult(id: id, .failure("The arguments don't match this tool's input schema."))
            }
            return Self.toolResult(id: id, callTool(LibraryBridgeRequest(tool: tool, arguments: arguments)))
        default:
            return Self.error(id: id, code: -32601, message: "Method not found")
        }
    }

    private static func toolResult(id: Any, _ response: LibraryBridgeResponse) -> Data? {
        var content: [[String: Any]] = [["type": "text", "text": response.text]]
        if let jpeg = response.jpeg {
            content.append(["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"])
        }
        return result(id: id, ["content": content, "isError": response.isError])
    }

    private static func result(id: Any, _ result: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func error(id: Any, code: Int, message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static var tools: [[String: Any]] {
        let space = property("string", "Only include items in this space. Accepts a name or ID from list_spaces.")
        let id = property("string", "An item ID from search_references.")
        return [
            tool(.search, "Search references",
                 "Search the user's Snapwell library by what is in each image or video: subject, style, "
                 + "UI pattern, colour or mood. Returns descriptions, IDs and a sheet of thumbnails for the "
                 + "first 12 results, where each number is an item's thumbnail_number. Best matches first. "
                 + "Leave query empty to list the newest items.",
                 [
                    "query": property("string", "A few descriptive words, such as \"dark onboarding screen\"."),
                    "space": space,
                    "unsorted": property("boolean", "Only include items that aren't in any space."),
                    "type": ["type": "string", "enum": ["image", "video"], "description": "Only include this kind of media."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "Maximum items to return. Defaults to 12."],
                    "offset": ["type": "integer", "minimum": 0, "description": "Skip this many results, to see the next page."],
                    "thumbnails": ["type": "boolean", "description": "Defaults to true. Use false when "
                        + "text is enough, such as finding an item by name, counting items or getting links."]
                 ]),
            tool(.view, "View reference",
                 "Look at one item more closely. Returns a larger image, or a still frame for a video.",
                 ["id": id], required: ["id"]),
            tool(.get, "Get reference details",
                 "Get one item's full description, patterns, spaces, dimensions and source link, without the image.",
                 ["id": id], required: ["id"]),
            tool(.listSpaces, "List spaces", "List the user's spaces, which are collections of items.", [:]),
            tool(.add, "Add media",
                 "Save an image, GIF or video to the user's Snapwell library, from a public web link, a file on the "
                 + "user's Mac or an image attached to this chat. Use it only when the user asks. Snapwell describes "
                 + "the item shortly after it is added. For a file or an attached image, call this without a url to "
                 + "get Snapwell's queue folder, then copy (don't move) the original file there. If the "
                 + "conversation gives an attached image's file path, copy it right away, because temporary files "
                 + "disappear. If you have no path on the user's Mac, never recreate the image. Ask the user to drag "
                 + "it into Snapwell, or for its path or a link.",
                 [
                    "url": property("string", "An https:// link to the media file itself, or to an X post that contains media. "
                        + "Not a link to another kind of web page."),
                    "space": property("string", "Also put it in this existing space. Accepts a name or ID from list_spaces.")
                 ], effect: .addsFromWeb),
            tool(.updateSpaces, "Organise into spaces",
                 "Put existing items in a space, take them out of one, or both to move them. Items stay in their "
                 + "other spaces. Nothing is deleted, and the user can undo it in Snapwell. Use it only when the user asks.",
                 [
                    "ids": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 50,
                            "description": "Item IDs from search_references."],
                    "add_to": property("string", "The space to put the items in. Accepts a name or ID from list_spaces."),
                    "remove_from": property("string", "The space to take the items out of. Accepts a name or ID.")
                 ], required: ["ids"], effect: .changes),
            tool(.createSpace, "Create space",
                 "Create an empty space. Use it only when the user asks for a new one. If the name is taken, "
                 + "returns the existing space.",
                 ["name": property("string", "The new space's name.")], required: ["name"], effect: .adds),
            tool(.deleteSpace, "Delete space",
                 "Delete one space. Its items stay in the library and in their other spaces. Use it only when the "
                 + "user asks to delete that space, never as part of other organising. Deleting a space with "
                 + "hidden_from_all_media makes its items show in All Media, so tell the user before you do that. "
                 + "The user can undo it in Snapwell while its library window stays open. Items themselves can't be deleted here.",
                 ["space": property("string", "The space to delete. Accepts a name or ID from list_spaces.")],
                 required: ["space"], effect: .changes)
        ]
    }

    private static func property(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    private enum Effect { case reads, adds, addsFromWeb, changes }

    private static func tool(
        _ tool: LibraryBridgeRequest.Tool, _ title: String, _ description: String,
        _ properties: [String: Any], required: [String] = [], effect: Effect = .reads
    ) -> [String: Any] {
        [
            "name": tool.rawValue,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
            "annotations": [
                "title": title, "readOnlyHint": effect == .reads, "destructiveHint": effect == .changes,
                "idempotentHint": true, "openWorldHint": effect == .addsFromWeb
            ]
        ]
    }
}
