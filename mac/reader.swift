// kobodraw-reader reads the handwriting in notes with the text reader of
// macOS 15 and later (Vision), offline. The hub (server/internal/hub/words.go) starts it
// with a list of notes. It writes what it read beside each and quits. It
// never changes a note, and stops early when the Mac saves power or is hot:
// the hub asks again later for what is missing.
//
//   swiftc -O reader.swift -o kobodraw-reader
//   kobodraw-reader list.json
//
// macOS 27 also has a reader for ink (PencilKit's PKStrokeRecognizer). It
// answers only the app in front of all others, so it is no use here. And its
// Vision fails or hangs on some Macs in the older VNRecognizeTextRequest, and
// on every virtual Mac, so do not try this on one.

import Foundation
import Vision

// Job is one note to read: its .excalidraw file, the fingerprint of its
// drawing, and the file the words go to.
struct Job: Decodable {
    var note, drawing, out: String
}

struct Words: Encodable {
    var drawing, text: String
}

struct Stroke {
    var points: [CGPoint]
    var box: CGRect

    init?(_ element: [String: Any]) {
        guard element["type"] as? String == "freedraw", element["isDeleted"] as? Bool != true,
              let raw = element["points"] as? [[NSNumber]] else { return nil }
        let x = (element["x"] as? NSNumber)?.doubleValue ?? 0, y = (element["y"] as? NSNumber)?.doubleValue ?? 0
        points = raw.filter { $0.count >= 2 }.map { CGPoint(x: x + $0[0].doubleValue, y: y + $0[1].doubleValue) }
        guard let first = points.first else { return nil }
        box = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

// The pen strokes of a note file.
func strokes(of path: String) throws -> [Stroke] {
    try autoreleasepool {
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any]
        return (file?["elements"] as? [[String: Any]] ?? []).compactMap(Stroke.init)
    }
}

// How high the middle stroke of a note is, in the note's units: about the
// size of its small letters.
func letter(_ ink: [Stroke]) -> Double {
    let heights = ink.map(\.box.height).filter { $0 > 0 }.sorted()
    return heights.isEmpty ? 1 : heights[heights.count / 2]
}

// Splits a canvas, which has no end, into blocks of strokes that lie within
// four letters of each other, as the lines of a paragraph do, from top to
// bottom.
func blocks(_ ink: [Stroke], letter: Double) -> [[Stroke]] {
    var blocks: [(box: CGRect, ink: [Stroke])] = []
    for stroke in ink {
        var box = stroke.box.insetBy(dx: -2 * letter, dy: -2 * letter), all = [stroke]
        // A block grown by another may touch one it did not touch before.
        while let i = blocks.firstIndex(where: { $0.box.intersects(box) }) {
            box = box.union(blocks[i].box)
            all = blocks.remove(at: i).ink + all
        }
        blocks.append((box, all))
    }
    return blocks.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }.map(\.ink)
}

// Vision reads best with small letters about this many pixels high.
let letterPixels = 40.0

// Draws strokes in black on white.
func picture(_ ink: [Stroke], letter: Double) -> CGImage? {
    let box = ink.map(\.box).reduce(ink[0].box) { $0.union($1) }.insetBy(dx: -letter, dy: -letter)
    let scale = min(letterPixels / letter, 8000 / max(box.width, box.height))
    let size = CGRect(x: 0, y: 0, width: (box.width * scale).rounded(.up), height: (box.height * scale).rounded(.up))
    guard let page = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    page.setFillColor(gray: 1, alpha: 1)
    page.fill(size)
    page.setLineWidth(0.12 * letter * scale)
    page.setLineCap(.round)
    page.setLineJoin(.round)
    for stroke in ink {
        let points = stroke.points.map { CGPoint(x: ($0.x - box.minX) * scale, y: (box.maxY - $0.y) * scale) }
        page.addLines(between: points.count > 1 ? points : points + points)
        page.strokePath()
    }
    return page.makeImage()
}

func text(_ ink: [Stroke]) async throws -> String {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    var lines: [String] = []
    let letter = letter(ink)
    for block in blocks(ink, letter: letter) {
        guard let page = picture(block, letter: letter) else { continue }
        lines += try await request.perform(on: page).compactMap { $0.topCandidates(1).first?.string }
    }
    return lines.joined(separator: "\n")
}

setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG)
let list = URL(fileURLWithPath: CommandLine.arguments[1])
for job in try JSONDecoder().decode([Job].self, from: Data(contentsOf: list)) {
    let mac = ProcessInfo.processInfo
    if mac.isLowPowerModeEnabled || mac.thermalState == .serious || mac.thermalState == .critical { break }
    alarm(600) // ends the program when a note takes longer: Vision can hang
    do {
        let words = Words(drawing: job.drawing, text: try await text(strokes(of: job.note)))
        try JSONEncoder().encode(words).write(to: URL(fileURLWithPath: job.out), options: .atomic)
    } catch {
        print("\(job.note): \(error)")
    }
}
