import AppKit

/// The standard macOS "About CineBlink" panel with the credits text.
enum AboutPanel {
    static func show() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 10

        let regular = NSFont.systemFont(ofSize: 12)
        let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]

        let text = NSMutableAttributedString()
        text.append(NSAttributedString(
            string: "Here we are, trapped in the amber of the moment. There is no why.\n",
            attributes: attrs.merging([.font: italic]) { _, new in new }))
        text.append(NSAttributedString(
            string: "www.2zu1film.com\n",
            attributes: attrs.merging([.link: URL(string: "https://www.2zu1film.com")!]) { _, new in new }))
        text.append(NSAttributedString(string: "© Jan Gassmann, 2026\n", attributes: attrs))
        text.append(NSAttributedString(
            string: "Freeware, buy me a coffee\n",
            attributes: attrs.merging([.link: URL(string: "https://buymeacoffee.com/cineblink")!]) { _, new in new }))
        text.append(NSAttributedString(string: "Find updates on ", attributes: attrs))
        text.append(NSAttributedString(
            string: "GitHub",
            attributes: attrs.merging([.link: URL(string: "https://github.com/cineblink37/CineBlink")!]) { _, new in new }))

        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "CineBlink",
            .applicationVersion: UpdateCheck.current,
            .version: "",
            .credits: text,
        ])
        NSApp.activate(ignoringOtherApps: true)
    }
}
