import NaturalLanguage
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A picture of the page with one block's lettering painted out, laid over the page where the
/// translation goes. `area` uses Vision's normalized coordinates; `png` is transparent outside
/// the erased lettering.
struct ReaderTranslationPatch: Equatable, Sendable {
    let area: CGRect
    let png: Data
}

struct ReaderTranslationPlacement: Equatable, Sendable {
    let bounds: CGRect
    let background: UInt32?
    var erase: CGRect? = nil
    /// The original lettering's color, used for the translation when it reads well on the paper.
    var ink: UInt32? = nil
    /// The original lettering painted out (comic text models): the translation is set straight on
    /// the page, without a backing box.
    var patches: [ReaderTranslationPatch] = []
    /// Lettering on the art rather than in a balloon: the translation gets an outline in the paper
    /// color so it reads on the drawing.
    var outlined = false
    /// The original characters' height as a share of the page's height: the translation is set no
    /// larger than it.
    var characterHeight: CGFloat? = nil

    func placed(in crop: CGRect) -> Self {
        func move(_ rect: CGRect) -> CGRect {
            CGRect(x: crop.minX + rect.minX * crop.width, y: 1 - crop.maxY + rect.minY * crop.height,
                   width: rect.width * crop.width, height: rect.height * crop.height)
        }
        return Self(bounds: move(bounds), background: background, erase: erase.map(move), ink: ink,
                    patches: patches.map { ReaderTranslationPatch(area: move($0.area), png: $0.png) },
                    outlined: outlined, characterHeight: characterHeight.map { $0 * crop.height })
    }

    @MainActor func colors(style: ReaderTranslationStyle) -> (fill: UIColor, text: UIColor) {
        guard let background else { return (style.fill, style.textColor) }
        func color(_ value: UInt32, alpha: CGFloat) -> UIColor {
            UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: alpha)
        }
        let paper = Self.luminance(background)
        // The original ink is kept when it stands out from the paper (red lettering, white on black).
        if let ink, abs(Self.luminance(ink) - paper) >= 0.4 {
            return (color(background, alpha: style.opacity), color(ink, alpha: 1))
        }
        return (color(background, alpha: style.opacity), paper >= 0.53 ? .black : .white)
    }

    static func luminance(_ color: UInt32) -> Double {
        let red = Double((color >> 16) & 255), green = Double((color >> 8) & 255), blue = Double(color & 255)
        return (red * 0.213 + green * 0.715 + blue * 0.072) / 255
    }
}

enum ImprovedReaderOCR {
    struct Recognition {
        let original: [ReaderTextRegion]
        let refined: [ReaderTextRegion]
    }

    /// Balloons whose columns the page-wide reading already read cleanly are not read again.
    static let maximumBalloonReads = 10

    /// `thorough` adds closer readings of balloons and doubtful areas to the page-wide one. A hot
    /// or low-power phone reads each page once.
    @available(iOS 18.0, *)
    static func recognize(_ image: CGImage, languages: [String]?,
                          loadDetail: (@MainActor () async throws -> UIImage)? = nil,
                          thorough: Bool = true) async throws -> Recognition {
        // Blank inserts don't need Vision, detail decoding, or a second recognition pass.
        if ReaderPagePixels(image, maxSide: 96)?.isUniform == true {
            return Recognition(original: [], refined: [])
        }
        let originalLines = try await ReaderTextRecognizer.recognize(image, languages: languages, includesConfidence: true)
        guard thorough else { return Recognition(original: originalLines, refined: originalLines) }
        var lines = originalLines
        let likelyJapanese = languages?.contains("ja-JP") ?? lines.contains { region in
            region.text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        }
        let interiors = likelyJapanese ? (ReaderPagePixels(image, maxSide: 840)?.balloonInteriors() ?? []) : []
        let areas = recoveryAreas(for: lines, width: image.width, height: image.height)
        guard !areas.isEmpty || !interiors.isEmpty else { return Recognition(original: originalLines, refined: lines) }
        var recognized: [ReaderTextRegion] = []
        var unread: [ReaderBalloonInterior] = []
        for interior in interiors {
            // Clean vertical columns from the page-wide reading give the same text a crop would.
            if let read = interior.readCleanly(in: originalLines), let text = interior.join(read) {
                let placement = ReaderTranslationPlacement(bounds: interior.label, background: interior.background, erase: interior.erase)
                recognized.append(ReaderTextRegion(text: text, bounds: interior.ink, placement: placement))
            } else if unread.count < maximumBalloonReads {
                unread.append(interior)
            }
        }
        let readsAreas = recognized.count < 2 || CGFloat(image.height) > CGFloat(image.width) * 2.15
        guard !unread.isEmpty || (readsAreas && !areas.isEmpty) else {
            return Recognition(original: originalLines, refined: removeCovered(lines, by: recognized) + recognized)
        }
        // The viewing image is decoded up to 3000 pixels; a full-resolution copy only helps when
        // the page was larger than that.
        let downscaled = max(image.width, image.height) >= 2900
        let detailed = downscaled ? try? await loadDetail?() : nil
        try Task.checkCancellation()
        let original = detailed?.cgImage ?? image
        for interior in unread {
            guard let input = interior.ocrImage(from: original) else { continue }
            let read = try? await ReaderTextRecognizer.recognize(input, languages: languages ?? ["ja-JP"], includesConfidence: true)
            try Task.checkCancellation()
            guard let read, let text = interior.join(read) else { continue }
            let placement = ReaderTranslationPlacement(bounds: interior.label, background: interior.background, erase: interior.erase)
            recognized.append(ReaderTextRegion(text: text, bounds: interior.ink, placement: placement))
        }
        if recognized.count < 2 || CGFloat(image.height) > CGFloat(image.width) * 2.15 {
            for area in areas {
                guard let crop = ReaderTranslationCrop.crop(original, to: area) else { continue }
                let rescanned = try? await ReaderTextRecognizer.recognize(crop, languages: languages, includesConfidence: true)
                try Task.checkCancellation()
                if let rescanned { lines = merge(lines, rescanned: ReaderTranslationCrop.place(rescanned, readIn: area)) }
            }
        }
        return Recognition(original: originalLines, refined: removeCovered(lines, by: recognized) + recognized)
    }

    private static func removeCovered(_ lines: [ReaderTextRegion], by recognized: [ReaderTextRegion]) -> [ReaderTextRegion] {
        lines.filter { line in
            !recognized.contains { region in
                let overlap = (region.placement?.erase ?? region.bounds).intersection(line.bounds)
                return !overlap.isEmpty && overlap.width * overlap.height > line.bounds.width * line.bounds.height * 0.35
            }
        }
    }

    /// The first pass runs at viewing resolution. Only suspicious areas get another pass on the original.
    static func recoveryAreas(for lines: [ReaderTextRegion], width: Int, height: Int) -> [CGRect] {
        let aspect = CGFloat(height) / CGFloat(max(1, width))
        if lines.isEmpty || aspect > 2.15 {
            let count = aspect > 3.7 ? 4 : aspect > 2.15 ? 3 : 2
            return (0..<count).map { index in
                let top = max(0, CGFloat(index) / CGFloat(count) - 0.045)
                let bottom = min(1, CGFloat(index + 1) / CGFloat(count) + 0.045)
                return CGRect(x: 0, y: top, width: 1, height: bottom - top)
            }
        }
        var areas: [CGRect] = []
        let suspects = lines.filter {
            ($0.confidence.map { $0 < 0.57 } ?? false)
                || min($0.bounds.width * CGFloat(width), $0.bounds.height * CGFloat(height)) < 19
        }.sorted { ($0.confidence ?? 1) < ($1.confidence ?? 1) }
        for line in suspects {
            let box = line.bounds
            let area = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                .insetBy(dx: -max(0.06, box.width * 0.6), dy: -max(0.045, box.height * 0.4))
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !areas.contains(where: { $0.contains(area) || $0.insetBy(dx: -0.025, dy: -0.025).contains(area) }) else { continue }
            areas.append(area)
            if areas.count == 3 { break }
        }
        return areas
    }

    static func merge(_ original: [ReaderTextRegion], rescanned: [ReaderTextRegion]) -> [ReaderTextRegion] {
        var merged = original
        for line in rescanned {
            let matches = merged.indices.filter { index in
                let other = merged[index].bounds
                let overlap = line.bounds.intersection(other)
                guard !overlap.isEmpty else { return false }
                return overlap.width * overlap.height >= min(line.bounds.width * line.bounds.height, other.width * other.height) * 0.62
            }
            if matches.isEmpty {
                merged.append(line)
            } else {
                // Keep an intact line when a tile found only part of it or its confidence fell.
                let old = matches.map { merged[$0] }
                let oldScore = old.map { $0.confidence ?? 0.5 }.max() ?? 0
                let length = old.map { $0.text.count }.max() ?? 0
                let score = line.confidence ?? 0.5
                guard line.text.count * 3 >= length * 2,
                      (matches.count == 1 || score >= 0.75),
                      score >= oldScore + (line.text.count > length ? -0.06 : 0.03) else { continue }
                for index in matches.reversed() { merged.remove(at: index) }
                merged.append(line)
            }
        }
        return merged
    }

    static func reconcile(original: [ReaderTextRegion], refined: [ReaderTextRegion]) -> [ReaderTextRegion] {
        func overlap(_ first: CGRect, _ second: CGRect) -> CGFloat {
            let shared = first.intersection(second)
            return shared.isEmpty ? 0 : shared.width * shared.height
        }
        func area(_ rect: CGRect) -> CGFloat { rect.width * rect.height }
        func matches(_ first: CGRect, _ second: CGRect) -> Bool {
            let smaller = min(area(first), area(second))
            return smaller > 0 && overlap(first, second) >= smaller * 0.35
        }

        let original = original.filter { $0.text.contains(where: \.isLetter) }
        var replaced: Set<Int> = []
        var additions: [ReaderTextRegion] = []
        for candidate in refined where candidate.text.contains(where: \.isLetter) {
            let hits = original.indices.filter { matches(original[$0].bounds, candidate.bounds) }
            guard hits.allSatisfy({ !replaced.contains($0) }),
                  !additions.contains(where: { matches($0.bounds, candidate.bounds) }) else { continue }
            if !hits.isEmpty {
                // A crop that read only one column must leave the whole-page balloon intact.
                let ink = candidate.placement?.erase ?? candidate.bounds
                let letters = candidate.text.filter(\.isLetter)
                let originalLetters = hits.map { original[$0].text.filter(\.isLetter) }
                let sameReading = originalLetters == [letters]
                let coversOriginal = hits.allSatisfy { overlap(original[$0].bounds, ink) >= area(original[$0].bounds) * 0.78 }
                guard hits.count == 1 || candidate.placement?.erase != nil,
                      sameReading || coversOriginal && letters.count * 10 >= originalLetters.reduce(0, { $0 + $1.count }) * 9 else { continue }
                replaced.formUnion(hits)
            }
            additions.append(candidate)
        }
        return original.indices.filter { !replaced.contains($0) }.map { original[$0] } + additions
    }

    /// Short vertical columns can look horizontal to OCR. Join aligned parts of the same
    /// utterance before panel ordering, including when a crop gave one part its own placement.
    static func joinAlignedColumns(_ balloons: [ReaderTextRegion], separated: (CGRect, CGRect) -> Bool) -> [ReaderTextRegion] {
        func canJoin(_ right: ReaderTextRegion, _ left: ReaderTextRegion) -> Bool {
            let a = right.bounds, b = left.bounds
            let width = min(a.width, b.width)
            let gap = a.minX - b.maxX
            let sharedHeight = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            return width > 0
                && max(a.width, b.width) <= width * 1.8
                && (right.vertical || left.vertical || a.height >= a.width * 1.6 || b.height >= b.width * 1.6)
                && a.height >= a.width * 0.85 && b.height >= b.width * 0.85
                && gap >= -width * 0.35 && gap <= width * 0.95
                && sharedHeight >= min(a.height, b.height) * 0.7
                && abs(a.maxY - b.maxY) <= width * 0.8
                && !separated(b, a)
        }
        var groups: [[ReaderTextRegion]] = []
        for balloon in balloons.sorted(by: { $0.bounds.midX > $1.bounds.midX }) {
            if let index = groups.firstIndex(where: { $0.last.map { canJoin($0, balloon) } ?? false }) {
                groups[index].append(balloon)
            } else {
                groups.append([balloon])
            }
        }
        return groups.compactMap { group in
            guard let first = group.first else { return nil }
            guard group.count > 1 else { return first }
            let bounds = group.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
            return ReaderTextRegion(text: group.map(\.text).joined(), bounds: bounds,
                                    lines: group.reduce(0) { $0 + $1.lines }, vertical: true)
        }
    }

    /// `grouped`: the lines are already whole blocks of lettering (the comic text models read them
    /// so), and are only ordered and placed.
    static func balloons(_ lines: [ReaderTextRegion], original originalLines: [ReaderTextRegion] = [],
                         language: String?, sourceHint: String? = nil, rightToLeft: Bool, image: CGImage,
                         grouped: Bool = false) -> [ReaderTextRegion] {
        let pixels = ReaderPagePixels(image)
        // The full-page read can preserve lettering an isolated crop splits or misses.
        let wholePage = ReaderBalloonGrouping.balloons(originalLines.map { line in
            var result = line
            result.recognizedVertical = nil
            return result
        }, language: sourceHint)
        let fitted = lines.filter { $0.placement != nil }
        let loose = lines.filter { $0.placement == nil }
        let refined = fitted + (grouped ? loose : ReaderBalloonGrouping.balloons(loose, language: language, tight: true))
        let reconciled = grouped ? refined : reconcile(original: wholePage, refined: refined)
        guard !reconciled.isEmpty else { return [] }

        let balloons = !grouped && ["ja", "zh"].contains(language ?? "") ? joinAlignedColumns(reconciled) { left, right in
            pixels?.hasColumnDivider(left, right) ?? false
        } : reconciled
        let panels = pixels?.panels() ?? [CGRect(x: 0, y: 0, width: 1, height: 1)]
        let grouped = Dictionary(grouping: balloons) { line in
            panels.firstIndex { $0.contains(CGPoint(x: line.bounds.midX, y: line.bounds.midY)) } ?? panels.count
        }
        let order = panels.indices.sorted { first, second in
            let a = panels[first], b = panels[second]
            if a.midY != b.midY { return a.midY > b.midY }
            return rightToLeft ? a.midX > b.midX : a.midX < b.midX
        } + [panels.count]
        return order.flatMap { index -> [ReaderTextRegion] in
            guard let members = grouped[index] else { return [] }
            let panel = index < panels.count ? panels[index] : CGRect(x: 0, y: 0, width: 1, height: 1)
            var waiting = members.sorted { $0.bounds.midY > $1.bounds.midY }
            var ordered: [ReaderTextRegion] = []
            while let first = waiting.first {
                // Wide manga panels often stagger speech vertically while reading across.
                let widePanel = rightToLeft && panel.width * CGFloat(image.width) > panel.height * CGFloat(image.height) * 1.25
                let boundary = widePanel ? first.bounds.minY - panel.height * 0.34
                    : first.bounds.midY - min(first.bounds.height * 0.33, 0.035)
                let count = waiting.prefix { widePanel ? $0.bounds.maxY >= boundary : $0.bounds.midY >= boundary }.count
                ordered += waiting.prefix(count).sorted {
                    rightToLeft ? $0.bounds.midX > $1.bounds.midX : $0.bounds.midX < $1.bounds.midX
                }
                waiting.removeFirst(count)
            }
            return ordered.enumerated().map { index, original in
                guard original.placement == nil else { return original }
                var region = original
                let neighbors = ordered.indices.filter { $0 != index }.map { ordered[$0].bounds }
                region.placement = pixels?.placement(for: region.bounds, in: panel, avoiding: neighbors)
                    ?? ReaderTranslationPlacement(bounds: region.bounds, background: nil)
                return region
            }
        }
    }

    /// Sound effects stay as drawn and never reach the model: any lettering of one to three letters,
    /// in a balloon or not, since hand-drawn effects are nearly always misread and a short reaction
    /// says little; and known effects outside balloons. Longer lettering inside a balloon, found or
    /// enclosed by paper, is dialogue. Lettering the comic text models set on the art (outlined, no
    /// balloon around it) counts as outside one.
    static func effectsToLeaveOriginal(_ regions: [ReaderTextRegion], in image: CGImage) async -> Set<Int> {
        let short = Set(regions.indices.filter { isShortLettering(regions[$0]) })
        let familiar = regions.indices.filter { index in
            let placement = regions[index].placement
            return !short.contains(index) && (placement?.erase == nil || placement?.outlined == true) && familiarEffect(regions[index])
        }
        guard !familiar.isEmpty, let pixels = ReaderPagePixels(image) else { return short }
        return short.union(familiar.filter { !pixels.hasEnclosedPaper(regions[$0].bounds) })
    }

    /// Readings close enough to touch are one balloon: their text is translated as one line and
    /// drawn under one label, so two labels never overlap. The regions are in reading order.
    static func mergingNearby(_ regions: [ReaderTextRegion]) -> [ReaderTextRegion] {
        func box(_ region: ReaderTextRegion) -> CGRect { region.placement?.bounds ?? region.bounds }
        func typeset(_ region: ReaderTextRegion) -> Bool { !(region.placement?.patches.isEmpty ?? true) }
        func touches(_ first: ReaderTextRegion, _ second: ReaderTextRegion) -> Bool {
            let a = box(first), b = box(second)
            if typeset(first), typeset(second) {
                // The comic text models read each block of lettering whole and set its label inside its
                // own balloon: two labels are one balloon only when they share much of their area. Two
                // balloons that touch, or are drawn into one shape, keep a label each where their
                // lettering was.
                let shared = a.intersection(b)
                return !shared.isNull && shared.width * shared.height >= 0.3 * min(a.width * a.height, b.width * b.height)
            }
            // A gap of about a third of the smaller box's short side, never more than 2% of the page.
            let gap = min(0.02, 0.35 * min(min(a.width, a.height), min(b.width, b.height)))
            return a.insetBy(dx: -gap, dy: -gap).intersects(b)
        }
        var groups: [[ReaderTextRegion]] = []
        for region in regions {
            let joined = groups.indices.filter { index in groups[index].contains { touches($0, region) } }
            guard let first = joined.first else { groups.append([region]); continue }
            for index in joined.dropFirst().reversed() { groups[first] += groups.remove(at: index) }
            groups[first].append(region)
        }
        return groups.map { members in
            guard members.count > 1 else { return members[0] }
            let cjk = members.allSatisfy { ["ja", "zh"].contains(ReaderBalloonGrouping.language(of: $0.text) ?? "") }
            let bounds = members.dropFirst().reduce(members[0].bounds) { $0.union($1.bounds) }
            let label = members.dropFirst().reduce(box(members[0])) { $0.union(box($1)) }
            let erases = members.compactMap { $0.placement?.erase }
            let background = members.lazy.compactMap { $0.placement?.background }.first
            let placements = members.compactMap(\.placement)
            let placement = ReaderTranslationPlacement(bounds: label, background: background,
                                                       erase: erases.isEmpty ? nil : erases.dropFirst().reduce(erases[0]) { $0.union($1) },
                                                       ink: placements.lazy.compactMap(\.ink).first,
                                                       patches: placements.flatMap(\.patches),
                                                       outlined: !placements.isEmpty && placements.allSatisfy(\.outlined),
                                                       characterHeight: placements.compactMap(\.characterHeight).max())
            return ReaderTextRegion(text: members.map(\.text).joined(separator: cjk ? "" : " "), bounds: bounds,
                                    lines: members.reduce(0) { $0 + $1.lines }, vertical: members.contains { $0.vertical },
                                    placement: placement)
        }
    }

    private static let effects: Set<String> = [
        "すり", "すりっ", "するっ", "するする", "ぎゅ", "ぎゅっ", "きゅっ", "ぎゅう",
        "ぽ", "ぽん", "ぽんっ", "とん", "とんっ", "どき", "どきっ", "どきどき",
        "ずばっ", "ずどっ", "ずっどっ", "すりん", "ぎゅっく", "煮っぽ",
        "ばた", "ばたっ", "ばたばた", "どん", "どんっ", "ばっ", "ぱっ", "ざっ",
        "しゅる", "しゅるる", "しゅるるっ", "ぺたっ", "ぱたっ",
        "bang", "thud", "wham", "click", "clack", "swoosh", "whoosh", "rustle",
        "쓱", "슥", "꾹", "쿵", "쾅", "탁", "철컥", "두근", "두근두근",
    ]

    static func isShortLettering(_ region: ReaderTextRegion) -> Bool {
        (1...3).contains(region.text.filter(\.isLetter).count)
    }

    private static func familiarEffect(_ region: ReaderTextRegion) -> Bool {
        let letters = region.text.precomposedStringWithCompatibilityMapping.lowercased().filter(\.isLetter)
        let hiragana = String(String.UnicodeScalarView(letters.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? UnicodeScalar(scalar.value - 0x60)! : scalar
        })).replacingOccurrences(of: "ー", with: "")
        if effects.contains(hiragana)
            || (hiragana.last == "ろ" || hiragana.last == "口") && effects.contains(String(hiragana.dropLast())) { return true }
        // Sound strokes can be misread as digits mixed with a kana, e.g. a trailing り.
        return region.bounds.height > region.bounds.width && (1...2).contains(hiragana.count)
            && hiragana.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) }
            && region.text.filter(\.isNumber).count >= 2
    }

}

/// A small color map is enough to find straight panel gutters and flat balloon backgrounds.
/// Its coordinates match Vision's normalized bottom-left origin.
private struct ReaderPagePixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    var isUniform: Bool {
        stride(from: 4, to: bytes.count, by: 4).allSatisfy { index in
            bytes[index] == bytes[0] && bytes[index + 1] == bytes[1] && bytes[index + 2] == bytes[2]
        }
    }

    init?(_ image: CGImage, maxSide: Double = 480) {
        let scale = min(1, maxSide / Double(max(image.width, image.height)))
        width = max(1, Int(Double(image.width) * scale))
        height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    private func color(x: Double, y: Double) -> UInt32 {
        let column = min(width - 1, max(0, Int(x * Double(width))))
        let row = min(height - 1, max(0, Int((1 - y) * Double(height))))
        let offset = (row * width + column) * 4
        return UInt32(bytes[offset]) << 16 | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2])
    }

    func hasEnclosedPaper(_ text: CGRect) -> Bool {
        let x = Int(text.minX * Double(width)), y = Int((1 - text.maxY) * Double(height))
        let right = Int(ceil(text.maxX * Double(width))), bottom = Int(ceil((1 - text.minY) * Double(height)))
        let dx = max(right - x, width / 7), dy = max(bottom - y, width / 7)
        let left = max(0, x - dx), top = max(0, y - dy)
        let w = min(width, right + dx) - left, h = min(height, bottom + dy) - top
        guard w > 0, h > 0 else { return false }
        var paper = (0..<(w * h)).map { pixel in
            let offset = ((top + pixel / w) * width + left + pixel % w) * 4
            return min(bytes[offset], bytes[offset + 1], bytes[offset + 2]) >= 187
        }
        let ink = CGRect(x: x - left, y: y - top, width: right - x, height: bottom - y)
        let points = [(Int(ink.minX) - 2, Int(ink.midY)), (Int(ink.maxX) + 2, Int(ink.midY)),
                      (Int(ink.midX), Int(ink.minY) - 2), (Int(ink.midX), Int(ink.maxY) + 2)]
        for (sx, sy) in points where (0..<w).contains(sx) && (0..<h).contains(sy) && paper[sy * w + sx] {
            let component = Self.flood(&paper, from: sy * w + sx, width: w, height: h)
            let box = component.bounds
            guard (left == 0 || box.minX > 0), (top == 0 || box.minY > 0),
                  (left + w == width || box.maxX < CGFloat(w)), (top + h == height || box.maxY < CGFloat(h)) else { continue }
            if box.contains(ink), CGFloat(component.indices.count) > box.width * box.height * 0.49,
               abs(box.midX - ink.midX) <= box.width * 0.23, abs(box.midY - ink.midY) <= box.height * 0.23 { return true }
        }
        return false
    }

    func hasColumnDivider(_ left: CGRect, _ right: CGRect) -> Bool {
        let gap = right.minX - left.maxX
        guard gap > 0 else { return false }
        let bottom = max(left.minY, right.minY)
        let height = min(left.maxY, right.maxY) - bottom
        return (1...5).contains { column in
            let x = left.maxX + gap * Double(column) / 6
            return (1...16).filter { row in
                ReaderTranslationPlacement.luminance(color(x: x, y: bottom + height * Double(row) / 17)) < 0.35
            }.count >= 11
        }
    }

    /// Finds pale, enclosed balloon paper and ink islands inside it. Re-reading only that ink
    /// keeps neighboring columns from being OCR'd as horizontal words.
    func balloonInteriors() -> [ReaderBalloonInterior] {
        var paper = [Bool](repeating: false, count: width * height)
        for index in paper.indices {
            let offset = index * 4
            paper[index] = min(bytes[offset], bytes[offset + 1], bytes[offset + 2]) > 232
        }
        var result: [ReaderBalloonInterior] = []
        for start in paper.indices where paper[start] {
            let component = Self.flood(&paper, from: start, width: width, height: height)
            let frame = component.bounds
            guard frame.width >= 18, frame.height >= 25, frame.width <= CGFloat(width) * 0.35,
                  frame.height <= CGFloat(height) * 0.28, component.indices.count >= 550,
                  component.indices.count <= width * height * 8 / 100,
                  CGFloat(component.indices.count) >= frame.width * frame.height * 0.48,
                  frame.width >= frame.height * 0.19, frame.width <= frame.height * 3 else { continue }
            let left = Int(frame.minX), top = Int(frame.minY), w = Int(frame.width), h = Int(frame.height)
            var outside = [Bool](repeating: true, count: w * h)
            var starts = [Int](repeating: w, count: h), ends = [Int](repeating: 0, count: h)
            for pixel in component.indices {
                let x = pixel % width - left, y = pixel / width - top
                outside[y * w + x] = false
                starts[y] = min(starts[y], x)
                ends[y] = max(ends[y], x + 1)
            }
            var ink = CGRect.null
            var strokes = 0
            for holeStart in outside.indices where outside[holeStart] {
                let hole = Self.flood(&outside, from: holeStart, width: w, height: h)
                let bounds = hole.bounds
                guard bounds.minX > 0, bounds.minY > 0, bounds.maxX < frame.width, bounds.maxY < frame.height,
                      hole.indices.count >= 3, hole.indices.count < component.indices.count * 18 / 100 else { continue }
                ink = ink.union(bounds)
                strokes += 1
            }
            let widthRatio = ink.width / frame.width, heightRatio = ink.height / frame.height
            let horizontalOffset = abs(ink.midX / frame.width - 0.5), verticalOffset = abs(ink.midY / frame.height - 0.5)
            // A large centered kana and its punctuation may form only one or two ink islands.
            let shortDialogue = strokes > 0 && (0.22...0.60).contains(widthRatio) && (0.23...0.65).contains(heightRatio)
                && horizontalOffset <= 0.10 && verticalOffset <= 0.095
                && CGFloat(component.indices.count) >= frame.width * frame.height * 0.56
            guard (strokes >= 4 || shortDialogue), horizontalOffset <= 0.16, verticalOffset <= 0.11,
                  (0.03...0.75).contains(widthRatio), (0.22...0.86).contains(heightRatio) else { continue }

            var label = ink
            func fitScore(_ rect: CGRect) -> CGFloat { rect.width * sqrt(rect.height) }
            for inset in [0.14, 0.20, 0.26, 0.32, 0.37] {
                let low = Int(Double(h) * inset), high = h - low
                let x = (starts[low..<high].max() ?? 0) + 3
                let right = (ends[low..<high].min() ?? w) - 3
                let candidate = CGRect(x: x, y: low, width: right - x, height: high - low)
                if right > x, fitScore(candidate) > fitScore(label) { label = candidate }
            }
            func normalized(_ rect: CGRect) -> CGRect {
                CGRect(x: (CGFloat(left) + rect.minX) / CGFloat(width), y: 1 - (CGFloat(top) + rect.maxY) / CGFloat(height),
                       width: rect.width / CGFloat(width), height: rect.height / CGFloat(height))
            }
            let erase = ink.insetBy(dx: -1.5, dy: -1.5)
            let colors = (0..<33).map { step -> UInt32 in
                let pixel = component.indices[step * component.indices.count / 33]
                let offset = pixel * 4
                return UInt32(bytes[offset]) << 16 | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2])
            }
            let background = medianColor(colors)
            result.append(ReaderBalloonInterior(ink: normalized(ink), label: normalized(label),
                                                erase: normalized(erase), background: background))
        }
        return Array(result.sorted { $0.ink.height * $0.ink.width > $1.ink.height * $1.ink.width }.prefix(20))
    }

    private static func flood(_ runs: inout [Bool], from start: Int, width: Int, height: Int) -> (indices: [Int], bounds: CGRect) {
        runs[start] = false
        var pixels = [start]
        var cursor = 0
        var left = width, right = 0, top = height, bottom = 0
        while cursor < pixels.count {
            let index = pixels[cursor]
            cursor += 1
            let x = index % width, y = index / width
            left = min(left, x); right = max(right, x + 1)
            top = min(top, y); bottom = max(bottom, y + 1)
            if x > 0, runs[index - 1] { runs[index - 1] = false; pixels.append(index - 1) }
            if x + 1 < width, runs[index + 1] { runs[index + 1] = false; pixels.append(index + 1) }
            if y > 0, runs[index - width] { runs[index - width] = false; pixels.append(index - width) }
            if y + 1 < height, runs[index + width] { runs[index + width] = false; pixels.append(index + width) }
        }
        return (pixels, CGRect(x: left, y: top, width: right - left, height: bottom - top))
    }

    private func difference(_ a: UInt32, _ b: UInt32) -> Int {
        max(abs(Int(a >> 16) - Int(b >> 16)),
            abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)),
            abs(Int(a & 255) - Int(b & 255)))
    }

    private func gutters(from start: Double, to end: Double, samples: Int, accepts: (Double) -> Bool) -> [Double] {
        let minimum = max(2, Int(Double(samples) * 0.014))
        var result: [Double] = []
        var run = 0
        for index in 0...samples {
            let fraction = Double(index) / Double(samples)
            if index < samples, accepts(start + (end - start) * fraction) {
                run += 1
            } else {
                if run >= minimum, run <= samples / 5, index > run, index < samples {
                    result.append(start + (end - start) * (Double(index) - Double(run) / 2) / Double(samples))
                }
                run = 0
            }
        }
        return result
    }

    func panels() -> [CGRect] {
        let horizontal = gutters(from: 0.08, to: 0.92, samples: min(height, 260)) { y in
            let first = color(x: 0.08, y: y)
            guard difference(first, 0xFFFFFF) < 23 || difference(first, 0) < 23 else { return false }
            return (1...28).allSatisfy { difference(first, color(x: 0.08 + Double($0) * 0.84 / 28, y: y)) < 25 }
        }
        let rows = [0.0] + horizontal + [1.0]
        return zip(rows, rows.dropFirst()).flatMap { bottom, top in
            let band = top - bottom
            let vertical = gutters(from: 0.12, to: 0.88, samples: min(width, 200)) { x in
                let first = color(x: x, y: bottom + band * 0.03)
                guard difference(first, 0xFFFFFF) < 12 || difference(first, 0) < 12 else { return false }
                return (1...32).allSatisfy { difference(first, color(x: x, y: bottom + band * (0.03 + Double($0) * 0.94 / 32))) < 13 }
            }
            let columns = [0.0] + vertical + [1.0]
            return zip(columns, columns.dropFirst()).map { left, right in
                CGRect(x: left, y: bottom, width: right - left, height: band)
            }
        }
    }

    private func medianColor(_ samples: [UInt32]) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            samples.map { ($0 >> shift) & 255 }.sorted()[samples.count / 2]
        }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }

    func placement(for text: CGRect, in panel: CGRect, avoiding neighbors: [CGRect]) -> ReaderTranslationPlacement {
        // Panel cuts are estimated from whitespace and can bisect captions on flat pages.
        let area = panel.contains(text) ? panel : CGRect(x: 0, y: 0, width: 1, height: 1)
        let initial = text.insetBy(dx: -0.004, dy: -0.004).intersection(area)
        guard !initial.isEmpty else { return .init(bounds: text, background: nil) }
        func edge(_ box: CGRect) -> [UInt32] {
            (0...8).flatMap { index -> [UInt32] in
                let f = Double(index) / 8
                let x = box.minX + box.width * f
                let y = box.minY + box.height * f
                return [color(x: x, y: box.minY), color(x: x, y: box.maxY),
                        color(x: box.minX, y: y), color(x: box.maxX, y: y)]
            }
        }
        let marginX = min(0.014, max(0.004, text.width * 0.12))
        let marginY = min(0.012, max(0.004, text.height * 0.10))
        let rings = [2.0, 1.0].compactMap { scale -> [UInt32]? in
            let ring = text.insetBy(dx: -marginX * scale, dy: -marginY * scale)
            guard area.contains(ring), !neighbors.contains(where: { ring.intersects($0) }) else { return nil }
            return edge(ring)
        }
        let samples = rings + [edge(initial)]
        func support(_ background: UInt32, in colors: [UInt32]) -> Int {
            colors.filter { difference($0, background) <= 26 }.count
        }
        let background = samples.lazy.compactMap { colors -> UInt32? in
            guard let seed = colors.max(by: { support($0, in: colors) < support($1, in: colors) }) else { return nil }
            let paper = colors.filter { difference($0, seed) <= 26 }
            guard paper.count >= 30 else { return nil }
            let candidate = medianColor(paper)
            let light = ReaderTranslationPlacement.luminance(candidate)
            if light < 0.53 {
                // Ink and balloon outlines can fill a tight OCR edge. A dark background must
                // continue outside the text on both rings and have visibly lighter ink inside.
                guard rings.count == 2, rings.allSatisfy({ support(candidate, in: $0) >= 30 }) else { return nil }
                let lighter = (1...7).reduce(0) { count, row in
                    count + (1...7).filter { column in
                        let ink = color(x: text.minX + text.width * Double(column) / 8,
                                        y: text.minY + text.height * Double(row) / 8)
                        return ReaderTranslationPlacement.luminance(ink) >= light + 0.28
                    }.count
                }
                guard lighter >= 4 else { return nil }
            }
            return candidate
        }.first
        guard let background else { return .init(bounds: initial, background: nil) }
        func flat(_ box: CGRect) -> Bool { support(background, in: edge(box)) >= 34 }

        var bounds = initial
        for _ in 0..<6 {
            for (left, bottom, right, top) in [(0.006, 0.0, 0.0, 0.0), (0.0, 0.0, 0.006, 0.0),
                                              (0.0, 0.004, 0.0, 0.0), (0.0, 0.0, 0.0, 0.004)] {
                let expanded = CGRect(x: bounds.minX - left, y: bounds.minY - bottom,
                                      width: bounds.width + left + right, height: bounds.height + bottom + top)
                if area.contains(expanded), !neighbors.contains(where: { expanded.intersects($0.insetBy(dx: -0.003, dy: -0.003)) }),
                   flat(expanded) { bounds = expanded }
            }
        }
        return .init(bounds: bounds, background: background)
    }
}

private struct ReaderBalloonInterior {
    let ink: CGRect
    let label: CGRect
    let erase: CGRect
    let background: UInt32

    func ocrImage(from original: CGImage) -> CGImage? {
        let area = CGRect(x: ink.minX, y: 1 - ink.maxY, width: ink.width, height: ink.height)
        guard let crop = ReaderTranslationCrop.crop(original, to: area) else { return nil }
        let scale = min(2.0, 950.0 / Double(max(crop.width, crop.height)))
        let padding = 24.0
        let w = Int(Double(crop.width) * scale + padding * 2), h = Int(Double(crop.height) * scale + padding * 2)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: padding, y: padding, width: Double(w) - padding * 2, height: Double(h) - padding * 2))
        return context.makeImage()
    }

    /// The page-wide lines inside this balloon when they are confident vertical columns that stay
    /// inside it and cover its ink; nil when the balloon needs a reading of its own.
    func readCleanly(in lines: [ReaderTextRegion]) -> [ReaderTextRegion]? {
        let area = ink.width * ink.height
        guard area > 0 else { return nil }
        var inside: [ReaderTextRegion] = []
        for line in lines {
            let shared = line.bounds.intersection(ink)
            guard !shared.isNull, !shared.isEmpty else { continue }
            let lineArea = line.bounds.width * line.bounds.height
            // A line reaching well outside the balloon ran across neighboring columns.
            guard shared.width * shared.height >= lineArea * 0.8 else { return nil }
            guard line.recognizedVertical == true, (line.confidence ?? 0) >= 0.8 else { return nil }
            inside.append(line)
        }
        guard !inside.isEmpty else { return nil }
        let covered = inside.dropFirst().reduce(inside[0].bounds) { $0.union($1.bounds) }.intersection(ink)
        return covered.width * covered.height >= area * 0.7 ? inside : nil
    }

    func join(_ source: [ReaderTextRegion]) -> String? {
        let vertical = source.filter { $0.recognizedVertical == true || $0.bounds.height > $0.bounds.width * 1.25 }
        let useColumns = !vertical.isEmpty && (vertical.count * 2 >= source.count || ink.height >= ink.width)
        // A lone kana, such as an interjection, may be labeled horizontal by Vision. Keep it
        // when it sits in its own column instead of crossing the confidently read columns.
        let extras = source.filter { line in
            let marks = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !vertical.contains(line) && !marks.isEmpty && !marks.contains(where: \.isNumber)
                && marks.filter(\.isLetter).count <= 2
                && !vertical.contains { $0.bounds.intersection(line.bounds).width > line.bounds.width * 0.2 }
        }
        let sorted = useColumns ? (vertical + extras).sorted { $0.bounds.midX > $1.bounds.midX }
            : source.sorted { $0.bounds.midY > $1.bounds.midY }
        let text = sorted.map(\.text).joined()
            .replacingOccurrences(of: "[・•⋯…\\.]{2,}", with: "……", options: .regularExpression)
        return text.contains(where: \.isLetter) ? text : nil
    }
}

struct ReaderTranslationTerm: Hashable, Sendable {
    let source: String
    let translation: String
}

struct ReaderImprovedTranslation: Sendable {
    let entries: [(id: Int, text: String)]
    let terms: [ReaderTranslationTerm]

    func accepted(for sources: [String], target: String) -> [Int: String] {
        let byID = Dictionary(grouping: entries, by: \.id)
        let targetCode = Locale.Language(identifier: target).languageCode?.identifier ?? target
        var result: [Int: String] = [:]
        for index in sources.indices {
            guard let entries = byID[index + 1], entries.count == 1,
                  let text = entries.first.flatMap({ Self.cleaned($0.text, source: sources[index]) }) else { continue }
            if text.isEmpty {
                result[index] = ""
                continue
            }
            let letters = text.filter(\.isLetter)
            let original = sources[index].filter(\.isLetter)
            guard original.isEmpty || (!letters.isEmpty && letters != original) else { continue }
            if targetCode == "ko", !original.isEmpty {
                let hasHangul = letters.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
                let hasKana = letters.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
                let untranslatedHan = text.range(of: "[一-龯]{2,}", options: .regularExpression).map { text[$0] }
                if !hasHangul || hasKana || untranslatedHan.map({ sources[index].contains($0) }) == true { continue }
            }
            if letters.count >= 8 {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(text)
                if let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.9,
                   Locale.Language(identifier: best.key.rawValue).languageCode?.identifier != targetCode { continue }
            }
            result[index] = text
        }
        return result
    }

    private static let metadata = try! NSRegularExpression(pattern: #"(?i)(?:[/|／｜]\s*)?\bTERM\s*[:：]|[/|／｜]\s*[0-9０-９]+(?:[)）：:]|[.．](?=\s|$))"#)
    private static let nestedID = try! NSRegularExpression(pattern: #"^[0-9０-９]+(?:[)）：:]|[.．]\s)"#)
    private static let statusMarkers: Set<String> = ["[오류]", "[error]", "[エラー]", "[실패]"]

    /// A SKIP the model wrote beside a translation, such as "고마워요 [[SKIP]]". Brackets and other
    /// symbols are otherwise left as the model wrote them (user's rule, 2026-12-02): removing
    /// bracketed text deleted inner thoughts written in （…）.
    private static let skipToken = try! NSRegularExpression(pattern: #"[\[［(（*]*\s*\bSKIP\b\s*[\]］)）*]*"#)
    private static let skipWord = try! NSRegularExpression(pattern: #"^[\s\[\]［］()（）*「」"'.。:：-]*SKIP[\s\[\]［］()（）*「」"'.。:：-]*$"#, options: .caseInsensitive)

    /// The translation itself, or "" when the model skipped the line; nil when the reply is not a
    /// translation at all.
    static func cleaned(_ raw: String, source: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = metadata.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(marker.range, in: text) {
            text = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
        }
        if text.hasPrefix("**"), text.hasSuffix("**"), text.count >= 4 {
            text = String(text.dropFirst(2).dropLast(2))
        }
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
        if statusMarkers.contains(normalized) || nestedID.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return nil
        }
        if skipWord.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return "" }
        text = skipToken.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    func verifiedTerms(sources: [String], translations: [Int: String]) -> [ReaderTranslationTerm] {
        terms.filter { term in
            (2...40).contains(term.source.count) && (1...40).contains(term.translation.count)
                && sources.indices.contains { index in
                    sources[index].contains(term.source) && translations[index]?.contains(term.translation) == true
                }
        }
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
enum ReaderImprovedModelTranslator {
    static func translate(_ lines: [String], target: String,
                          terms: [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation {
        let locale = Locale(identifier: target)
        let language = Locale(identifier: "en").localizedString(forIdentifier: target) ?? target
        let korean = locale.language.languageCode?.identifier == "ko"
        let instructions = korean
            ? "만화 OCR의 대사·독백·자막은 이름과 말투를 살려 한국어로 번역하세요. 효과음, 의성어·의태어, 알아볼 수 없는 글자는 SKIP 한 단어만 쓰세요. 원문의 괄호와 기호는 그대로 두고 그 안의 글도 번역하세요. 입력 번호마다 ‘번호. 번역문’ 한 줄만 출력하세요."
            : "Translate comic dialogue, thoughts, and captions into natural \(language), keeping names and tone. For sound effects, onomatopoeia, or unreadable OCR noise write only SKIP. Keep the original's brackets and symbols, and translate the text inside them too. Output only one ‘number. text’ line per input ID."
        let glossary = terms.isEmpty ? nil : (
            (korean ? "이미 정한 이름과 호칭:" : "Established names and forms of address:") + "\n"
                + terms.map { "\($0.source) → \($0.translation)" }.joined(separator: "\n")
        )
        return try await ReaderModelTranslator.translatePage(lines, target: target, instructions: instructions, glossary: glossary)
    }
}
#endif
