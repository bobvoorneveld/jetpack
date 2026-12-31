import Crypto
import Foundation

struct DiscoverySnapshot {
    struct Overflow: Error {}
    var deadline: ContinuousClock.Instant = .now + .seconds(7)
    var generation: UInt64 = 1
    var sparks = Set<Cell>()
    var sectors = Set<Cell>()

    mutating func replay(_ fixes: [Mission.Fix]) throws {
        try checkBudget()
        var previous: (segment: Int, point: CGPoint)?
        for fix in fixes {
            let end = Grid.project(Double(fix.latitudeE7) / 1e7, Double(fix.longitudeE7) / 1e7)
            if let previous, previous.segment == fix.segment {
                try include(previous.point, end)
            } else {
                try include(end, end)
            }
            previous = (fix.segment, end)
        }
        generation += 1
    }

    // Bound repeated work (e.g. backtracking over the same long segment) even
    // if the number of unique cells never exceeds the device capacity.
    private func checkBudget() throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw CancellationError() }
    }

    mutating func include(_ a: CGPoint, _ b: CGPoint) throws {
        try checkBudget()
        let small = Grid(factor: 8)
        // Grid scans the bounding rectangle. Split long lines so even a world-spanning
        // diagonal is evaluated in bounded pieces, stopping as soon as a layer fills.
        if max(abs(a.x - b.x), abs(a.y - b.y)) > 16 * small.width {
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            try include(a, mid)
            try include(mid, b)
            return
        }
        sparks.formUnion(small.touched(a, b))
        sectors.formUnion(Grid(factor: 1).touched(a, b))
        try checkCapacity()
    }

    private func checkCapacity() throws {
        guard sparks.count <= 4096, sectors.count <= 4096 else { throw Overflow() }
    }

    func encoded() throws -> Data {
        try checkCapacity()
        var data = Data("JPD1".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(generation)
        append(UInt32(sparks.count))
        append(UInt32(sectors.count))
        for cells in [sparks, sectors] {
            for cell in cells.sorted(by: { ($0.q, $0.r) < ($1.q, $1.r) }) {
                append(Int32(cell.q))
                append(Int32(cell.r))
            }
        }
        data.append(contentsOf: SHA256.hash(data: data))
        return data
    }
}
