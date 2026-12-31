import Foundation
import HummingbirdTesting
import Testing
@testable import JetpackAPI

@Test func discoveryWire() throws {
    let snapshot = DiscoverySnapshot(generation: 0x0102030405060708,
        sparks: [.init(q: 2, r: 5), .init(q: -9, r: 9), .init(q: 0, r: -20), .init(q: -9, r: 8)],
        sectors: [.init(q: 1, r: -1), .init(q: -1, r: 4)])
    // Independently packed with Python struct and hashlib.
    let expected = Data(base64Encoded:
        "SlBEMQgHBgUEAwIBBAAAAAIAAAD3////CAAAAPf///8JAAAAAAAAAOz///8CAAAABQAAAP//" +
        "//8EAAAAAQAAAP////9YWutlocGr9qG25Bx5DlfHHClbgJ1CPkl07KwJCZQ0wg==")!
    #expect(try snapshot.encoded() == expected)
}

@Test func discoveryCapacity() throws {
    let full = Set((0..<4096).map { Cell(q: $0, r: 0) })
    let map = DiscoverySnapshot(sparks: full, sectors: full)
    #expect(try map.encoded().count == 20 + 8192 * 8 + 32)
    for count in [4097, 65536] {
        let excess = Set((0..<count).map { Cell(q: 0, r: $0) })
        #expect(throws: DiscoverySnapshot.Overflow.self) { try DiscoverySnapshot(sparks: excess).encoded() }
        #expect(throws: DiscoverySnapshot.Overflow.self) { try DiscoverySnapshot(sectors: excess).encoded() }
    }
}

@Test func discoveryReplay() throws {
    func fix(_ q: Int, segment: Int = 0) -> Mission.Fix {
        let lon = 6.56821468 + Double(q) * Grid(factor: 8).width * 360
        return .init(segment: segment, sequence: 1, index: 0, elapsed: 0,
                     latitudeE7: 532193807, longitudeE7: Int((lon * 1e7).rounded()),
                     uncertaintyMM: nil, hdopHundredths: nil, satellites: nil, flags: 1)
    }
    var snapshot = DiscoverySnapshot()
    for _ in 0..<2 {
        try snapshot.replay([fix(0), fix(2), fix(24, segment: 1)])
    }
    try snapshot.replay([fix(-16)])
    try snapshot.replay([])
    #expect(snapshot.generation == 5)
    #expect(snapshot.sparks == Set([-16, 0, 1, 2, 24].map { Cell(q: $0, r: 0) }))
    #expect(snapshot.sectors == Set([-2, 0, 3].map { Cell(q: $0, r: 0) }))
}

@Test(arguments: [1, 8]) func discoveryCorners(factor: Int) throws {
    let grid = Grid(factor: factor)
    let a = Grid.origin
    let b = CGPoint(x: a.x + grid.width / 2, y: a.y + grid.width / sqrt(12))
    var snapshot = DiscoverySnapshot()
    try snapshot.include(a, b)
    let layer = factor == 8 ? snapshot.sparks : snapshot.sectors
    #expect(layer.count == 3)
    #expect(layer == grid.touched(a, b))
}

@Test func discoveryLongDiagonal() throws {
    var snapshot = DiscoverySnapshot()
    #expect(throws: DiscoverySnapshot.Overflow.self) {
        try snapshot.include(Grid.project(-85, -180), Grid.project(85, 180))
    }
}

@Test func discoveryAdmission() async throws {
    try await makeApplication().test(.router) { client in
        let path = "/v1/device/discoveries"
        let bearer = "Bearer " + String(repeating: "A", count: 43)
        try await client.execute(uri: path, method: .get) { response in
            #expect(response.status == .unauthorized)
            #expect(response.headers[.cacheControl] == "no-store")
        }
        try await client.execute(uri: path, method: .get, headers: [.authorization: bearer, .cookie: ""]) { response in
            #expect(response.status == .unauthorized)
        }
        try await client.execute(uri: path, method: .get, headers: [.authorization: bearer]) { response in
            #expect(response.status == .serviceUnavailable)
        }
        try await client.execute(uri: path + "?x", method: .get, headers: [.authorization: bearer]) { response in
            #expect(response.status == .notFound)
        }
    }
}

@Test func discoveryReplayBudget() throws {
    var snapshot = DiscoverySnapshot(deadline: .now - .seconds(1))
    #expect(throws: CancellationError.self) { try snapshot.include(Grid.origin, Grid.origin) }
}
