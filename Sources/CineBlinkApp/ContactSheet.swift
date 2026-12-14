import AppKit
import CineBlinkCore
import CoreGraphics
import ImageIO
import CoreText

/// A4 landscape, black background, 56 frames per page, laid out edge to edge like a strip of negatives.
enum ContactSheet {
    static let pageW: CGFloat = 841.89
    static let pageH: CGFloat = 595.28
    static let perPage = 56
    static let margin: CGFloat = 10
    static let rowGap: CGFloat = 8        // black space between the rows (strips)
    static let pairGap: CGFloat = 4       // only used with edits: separates one edit (before|after) from the next
    static let cols = 8                   // frames per row; 8 × 7 = 56 frames fill a page exactly
    static let rows = 7

    struct Layout {
        var cellW: CGFloat = 0, cellH: CGFloat = 0
        var x0: CGFloat = 0, yTop: CGFloat = 0
        var gap: CGFloat = 0
    }

    /// 8 frames per row, 7 rows, centred on the page. The column count is even, so with edits every
    /// before/after pair stays inside one row.
    /// `bottom`: free space kept below the grid (for the credits), at least the margin.
    static func layout(aspect: CGFloat, withEdits: Bool, bottom: CGFloat = margin) -> Layout {
        let gaps = withEdits ? cols / 2 - 1 : 0
        let gap = withEdits ? pairGap : 0
        let availW = pageW - 2 * margin - CGFloat(gaps) * gap
        let areaH = pageH - margin - bottom
        let availH = areaH - CGFloat(rows - 1) * rowGap
        let w = min(availW / CGFloat(cols), availH / CGFloat(rows) * aspect)
        let h = w / aspect
        let gridW = CGFloat(cols) * w + CGFloat(gaps) * gap
        let gridH = CGFloat(rows) * h + CGFloat(rows - 1) * rowGap
        return Layout(cellW: w, cellH: h, x0: (pageW - gridW) / 2, yTop: pageH - margin - (areaH - gridH) / 2, gap: gap)
    }

    struct Montage { var cellW: CGFloat = 0, cellH: CGFloat = 0, pad: CGFloat = 0, cardW: CGFloat = 0, cardH: CGFloat = 0
                     var gap: CGFloat = 0, rowGap: CGFloat = 0, x0: CGFloat = 0, yTop: CGFloat = 0 }

    /// Montage: 4 cards per row (before | after, with a caption line), 7 rows, centred.
    static func montageLayout(aspect: CGFloat, bottom: CGFloat) -> Montage {
        let pad: CGFloat = 3.5, labelH: CGFloat = 9, gap: CGFloat = 7, rowGap: CGFloat = 7
        let perRow = cols / 2
        let availW = pageW - 2 * margin
        let areaH = pageH - margin - bottom
        let wByWidth = (availW - CGFloat(perRow - 1) * gap) / CGFloat(perRow) / 2 - pad
        let hByHeight = (areaH - CGFloat(rows - 1) * rowGap) / CGFloat(rows) - 2 * pad - labelH
        let w = min(wByWidth, hByHeight * aspect), h = w / aspect
        let cardW = 2 * w + 2 * pad, cardH = h + 2 * pad + labelH
        let gridW = CGFloat(perRow) * cardW + CGFloat(perRow - 1) * gap
        let gridH = CGFloat(rows) * cardH + CGFloat(rows - 1) * rowGap
        return Montage(cellW: w, cellH: h, pad: pad, cardW: cardW, cardH: cardH, gap: gap, rowGap: rowGap,
                       x0: (pageW - gridW) / 2, yTop: pageH - margin - (areaH - gridH) / 2)
    }

    /// `items`: one entry per cell in reading order; `nil` leaves a cell black.
    static func write(items: [URL?], aspect: CGFloat, withEdits: Bool, caption: FilmCredits? = nil, barcode: [RGB8]? = nil, labels: [String]? = nil,
                      poster: CGImage? = nil, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "CineBlink", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot create PDF at \(url.path)"])
        }
        let capH = captionHeight(caption)
        let bottom = capH > 0 ? capH + margin + 6 : margin
        let L = layout(aspect: aspect, withEdits: withEdits, bottom: bottom)
        let M = montageLayout(aspect: aspect, bottom: bottom)
        if let poster {                                   // the title page: poster, credits and the palette of the film
            ctx.beginPDFPage(nil)
            drawTitlePage(poster: poster, credits: caption, barcode: barcode, in: ctx)
            ctx.endPDFPage()
        }
        var index = 0
        while index < items.count {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(box)
            if withEdits {
                // Montage, like the film strip: every cut on a card, before | after, with its number and timecode underneath
                for slot in stride(from: 0, to: perPage, by: 2) where index + slot < items.count {
                    let row = slot / cols, card = (slot % cols) / 2
                    let cx = M.x0 + CGFloat(card) * (M.cardW + M.gap)
                    let top = M.yTop - CGFloat(row) * (M.cardH + M.rowGap)
                    ctx.setFillColor(CGColor(gray: 0.17, alpha: 1))
                    ctx.addPath(CGPath(roundedRect: CGRect(x: cx, y: top - M.cardH, width: M.cardW, height: M.cardH), cornerWidth: 4, cornerHeight: 4, transform: nil))
                    ctx.fillPath()
                    for k in 0..<2 where index + slot + k < items.count {
                        guard let file = items[index + slot + k], let img = loadImage(file) else { continue }
                        let r = CGRect(x: cx + M.pad + CGFloat(k) * M.cellW, y: top - M.pad - M.cellH, width: M.cellW, height: M.cellH)
                        ctx.draw(img, in: r.insetBy(dx: -0.2, dy: 0))
                    }
                    let n = (index + slot) / 2
                    if let labels, n < labels.count {
                        ctx.textMatrix = .identity
                        let l = ctLine(labels[n], font: "Courier", size: 5.5, gray: 0.62)
                        ctx.textPosition = CGPoint(x: cx + M.pad, y: top - M.cardH + M.pad + 1); CTLineDraw(l.0, ctx)
                    }
                }
            } else {
                for slot in 0..<perPage where index + slot < items.count {
                    guard let file = items[index + slot], let img = loadImage(file) else { continue }
                    let row = slot / cols, col = slot % cols
                    let x = L.x0 + CGFloat(col) * L.cellW
                    let y = L.yTop - CGFloat(row + 1) * L.cellH - CGFloat(row) * rowGap
                    // tiny horizontal overlap so no hairline seams show between neighbouring frames
                    ctx.draw(img, in: CGRect(x: x, y: y, width: L.cellW, height: L.cellH).insetBy(dx: -0.2, dy: 0))
                }
            }
            drawCaption(caption, in: ctx)
            ctx.endPDFPage()
            index += perPage
        }
        ctx.closePDF()
    }

    // MARK: Credits (bottom right): the same look as the title block in the app

    private struct CaptionRow { var label = ""; var value = ""; var isTitle = false }

    private static func rows(_ c: FilmCredits?) -> [CaptionRow] {
        guard let c else { return [] }
        func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        var out: [CaptionRow] = []
        if !t(c.title).isEmpty { out.append(CaptionRow(label: t(c.year), value: t(c.title), isTitle: true)) }
        else if !t(c.year).isEmpty { out.append(CaptionRow(label: t(c.year), value: "", isTitle: true)) }
        for (l, v) in [("DIRECTOR", c.director), ("DOP", c.dop), ("EDITOR", c.editor), ("COMPOSER", c.composer), ("LENSES", c.lenses)] where !t(v).isEmpty {
            out.append(CaptionRow(label: l, value: t(v)))
        }
        return out
    }

    private static func lineHeight(_ r: CaptionRow) -> CGFloat { r.isTitle ? 18 : 12 }

    private static func captionHeight(_ credits: FilmCredits?) -> CGFloat {
        rows(credits).reduce(0) { $0 + lineHeight($1) }
    }

    private static func ctLine(_ text: String, font: String, size: CGFloat, gray: CGFloat) -> (CTLine, CGFloat) {
        let attrs: [CFString: Any] = [kCTFontAttributeName: CTFontCreateWithName(font as CFString, size, nil),
                                      kCTForegroundColorAttributeName: CGColor(gray: gray, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary))
        return (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private static func drawCaption(_ credits: FilmCredits?, in ctx: CGContext, rightInset: CGFloat = 0) {
        let list = rows(credits)
        guard !list.isEmpty else { return }
        ctx.textMatrix = .identity
        var x = pageW - margin - rightInset
        var y = margin
        for r in list.reversed() {                                   // bottom-up, so the title ends up on top
            x = pageW - margin - rightInset
            if r.isTitle {
                // title bold, year light and grey, on one line, right-aligned
                let title = ctLine(r.value, font: "Helvetica-Bold", size: 14, gray: 1)
                let year = r.label.isEmpty ? nil : ctLine("  " + r.label, font: "Helvetica-Light", size: 14, gray: 0.62)
                var cursor = x - title.1 - (year?.1 ?? 0)
                ctx.textPosition = CGPoint(x: cursor, y: y); CTLineDraw(title.0, ctx)
                cursor += title.1
                if let year { ctx.textPosition = CGPoint(x: cursor, y: y); CTLineDraw(year.0, ctx) }
            } else {
                // small grey label, then the value
                let value = ctLine(r.value, font: "Helvetica", size: 8, gray: 0.85)
                let label = ctLine(r.label, font: "Helvetica", size: 5.5, gray: 0.5)
                let valueX = x - value.1
                ctx.textPosition = CGPoint(x: valueX, y: y); CTLineDraw(value.0, ctx)
                ctx.textPosition = CGPoint(x: valueX - 8 - label.1, y: y + 0.5); CTLineDraw(label.0, ctx)
            }
            y += lineHeight(r)
        }
    }

    /// A page of its own before the pictures: the poster on the left, the title, the credits and the palette on the right.
    private static func drawTitlePage(poster: CGImage, credits: FilmCredits?, barcode: [RGB8]?, in ctx: CGContext) {
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pageW, height: pageH))
        let m: CGFloat = 40
        let ph = pageH - 2 * m
        let pw = min(ph * CGFloat(poster.width) / CGFloat(max(poster.height, 1)), pageW * 0.5)
        ctx.draw(poster, in: CGRect(x: m, y: m, width: pw, height: ph))
        let tx = m + pw + 40
        var y = m
        ctx.textMatrix = .identity
        if let barcode, !barcode.isEmpty {
            let w = pageW - tx - m, cw = w / CGFloat(barcode.count)
            for (i, c) in barcode.enumerated() {
                ctx.setFillColor(CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1))
                ctx.fill(CGRect(x: tx + CGFloat(i) * cw, y: y, width: cw + 0.3, height: 14))
            }
            let label = ctLine("PALETTE", font: "Helvetica", size: 6, gray: 0.5)
            ctx.textPosition = CGPoint(x: tx, y: y + 18); CTLineDraw(label.0, ctx)
            y += 44
        }
        let list = rows(credits)
        for r in list.reversed() {
            if r.isTitle {
                y += 6
                let title = ctLine(r.value, font: "Helvetica-Bold", size: 34, gray: 1)
                ctx.textPosition = CGPoint(x: tx, y: y); CTLineDraw(title.0, ctx)
                if !r.label.isEmpty {
                    let year = ctLine("  " + r.label, font: "Helvetica-Light", size: 34, gray: 0.62)
                    ctx.textPosition = CGPoint(x: tx + title.1, y: y); CTLineDraw(year.0, ctx)
                }
                y += 40
            } else {
                let label = ctLine(r.label, font: "Helvetica", size: 7, gray: 0.5)
                let value = ctLine(r.value, font: "Helvetica", size: 13, gray: 0.88)
                ctx.textPosition = CGPoint(x: tx, y: y + 1.5); CTLineDraw(label.0, ctx)
                ctx.textPosition = CGPoint(x: tx + 78, y: y); CTLineDraw(value.0, ctx)
                y += 22
            }
        }
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}
