import Foundation
import GTCore
import Testing

/// What the origin file of every tool's own export says, whichever tool it is: who made it, how the asset came to be, and its exact content.
func checkOrigin(_ note: JSONValue?, of asset: Asset, by tool: ModuleDescriptor, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(note?["format"] == "gametools.origin" && note?["schemaVersion"] == 1, sourceLocation: sourceLocation)
    #expect(note?["tool"] == ["id": .string(tool.id), "name": .string(tool.name), "version": .string(tool.toolVersion), "license": .string(tool.license),
                              "notes": .array(tool.licenseNotes.map(JSONValue.string))], sourceLocation: sourceLocation)
    #expect(note?["state"] == "current" && note?["commercialUse"]?.stringValue != nil && note?["licenses"]?.arrayValue != nil, sourceLocation: sourceLocation)
    #expect(note?["madeBy"]?["command"]?.stringValue == asset.origin?.command && asset.origin != nil, sourceLocation: sourceLocation)
    let source = note?["sources"]?.arrayValue?.first
    #expect(source?["asset"]?.stringValue == asset.id && source?["name"]?.stringValue == asset.name && source?["kind"]?.stringValue == asset.kind
            && source?["sha256"]?.stringValue == asset.sha256, sourceLocation: sourceLocation)
}
