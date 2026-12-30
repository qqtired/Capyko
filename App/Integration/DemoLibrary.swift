import AppKit

/// Synthetic fixtures for the isolated --demo run and offline render checks.
enum DemoLibrary {
    @MainActor static func populateTour(_ library: ClipLibrary) async throws {
        // A real file reference lets the name and extension examples exercise
        // file search as well as image history, even on an empty first launch.
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Calculator.app")
        if let tiff = icon.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let path = library.databaseURL.deletingLastPathComponent()
                .appendingPathComponent(tr("Расчёты.png", "Estimates.png"))
            try png.write(to: path, options: .withoutOverwriting)
            try await library.add(ClipContent(kind: .files, paths: [path.path]), source: nil)
        }
        try await populate(library)
        if let image = try await library.cards(ClipQuery(kind: .image), offset: 0, limit: 1).first {
            try await library.rename(image.id, title: tr("Капибара.png", "Capybara.png"))
        }
    }

    @MainActor static func populate(_ library: ClipLibrary) async throws {
        let work = Board(name: tr("Проекты", "Projects"), color: "#24A5FF")
        let ideas = Board(name: tr("Идеи", "Ideas"), color: "#FFC343", emoji: "🍊")
        try await library.save(work)
        try await library.save(ideas)
        let safari = ClipSource(name: "Safari", bundleID: "com.apple.Safari")
        let edit = ClipSource(name: "TextEdit", bundleID: "com.apple.TextEdit")
        let code = ClipSource(name: "Xcode", bundleID: "com.apple.dt.Xcode")
        let messages = ClipSource(name: "Messages", bundleID: "com.apple.MobileSMS")
        let icon = NSImage(named: "Capybara") ?? NSApp.applicationIconImage
        let png = icon?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        try await library.add(ClipContent(kind: .text, text: tr("Утром — кофе и набережная. Возьми фотоаппарат.", "Coffee by the waterfront in the morning. Bring your camera.")), source: messages)
        try await library.add(ClipContent(kind: .files, paths: ["/System/Applications/Calculator.app", "/System/Applications/Preview.app"]), source: nil)
        try await library.add(ClipContent(kind: .text, text: tr("Заказать бумагу для цветопроб", "Order paper for the color proofs")), source: edit, board: work.id)
        try await library.add(ClipContent(kind: .code, text: "let spacing = 12\n\nfunc greet() {\n    print(\"Hello!\")\n}"), source: code, board: work.id)
        try await library.add(ClipContent(kind: .link, text: "https://developer.apple.com/design/"), source: safari, board: ideas.id)
        try await library.add(ClipContent(kind: .color, text: "#26B9B0"), source: safari)
        if let png { try await library.add(ClipContent(kind: .image, png: png), source: edit, board: ideas.id) }
        let first = try await library.add(ClipContent(kind: .text, text: tr("В субботу в 12:30.\nВстречаемся у входа в Ботанический сад.", "Saturday at 12:30.\nMeet at the entrance to the botanical garden.")), source: messages)
        try await library.favorite([first.id], in: nil, value: true)
    }
}
