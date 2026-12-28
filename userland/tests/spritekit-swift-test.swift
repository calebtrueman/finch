// SPDX-License-Identifier: MIT OR Apache-2.0
// SpriteKit's Swift overlay, to compare Apple's libraries and Finch's: colours, warps from arrays
// and quick looks.
import SpriteKit

func show(_ what: String, _ grid: SKWarpGeometryGrid) {
    print(what, grid.numberOfColumns, grid.numberOfRows, (0..<grid.vertexCount).map { index in
        let (a, b) = (grid.sourcePosition(at: index), grid.destPosition(at: index))
        return "\(a.x),\(a.y)>\(b.x),\(b.y)"
    }.joined(separator: " "))
}

func warps() {
    let points: [SIMD2<Float>] = [[0, 0], [1, 0], [0.25, 1], [0.75, 1]]
    let plain = SKWarpGeometryGrid(columns: 1, rows: 1)
    show("plain", SKWarpGeometryGrid(columns: 2, rows: 1))
    show("places", SKWarpGeometryGrid(columns: 1, rows: 1, destinationPositions: points))
    show("sources", SKWarpGeometryGrid(columns: 1, rows: 1, sourcePositions: points))
    show("both", SKWarpGeometryGrid(columns: 1, rows: 1, sourcePositions: points, destinationPositions: points.reversed()))
    show("sources replaced", plain.replacingBySourcePositions(positions: points))
    show("places replaced", plain.replacingByDestinationPositions(positions: points))
}

@available(*, deprecated)
@MainActor func quickLooks() {
    // (the picture has as many points as the screen would give it pixels)
    let scale = NSScreen.main?.backingScaleFactor ?? 1
    func look(_ what: String, _ value: Any, by scale: CGFloat = 1) {
        guard let q = (value as? _CustomPlaygroundQuickLookable)?.customPlaygroundQuickLook else { return print(what, "has none") }
        guard case .sprite(let any) = q, let image = any as? NSImage else { return print(what, "isn't a sprite") }
        print(what, image.size.width / scale, image.size.height / scale, image.representations.count)
    }
    let sprite = SKSpriteNode(color: .red, size: CGSize(width: 10, height: 20))
    let texture = SKTexture(data: Data(count: 96), size: CGSize(width: 6, height: 4))
    look("sprite", sprite, by: scale)
    look("empty", SKSpriteNode(color: .red, size: .zero))
    look("shape", SKShapeNode(rectOf: CGSize(width: 9, height: 4)), by: scale)
    look("texture", texture)
    look("part", SKTexture(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), in: texture))
    look("atlas", SKTextureAtlas(named: "none"))
    look("node", SKNode())
}

let color: SKColor = NSColor.red
print("a colour", color.redComponent)
warps()
MainActor.assumeIsolated { (quickLooks as @MainActor () -> Void)() }
