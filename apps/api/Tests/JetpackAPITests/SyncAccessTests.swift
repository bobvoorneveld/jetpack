import Foundation
import Testing
@testable import JetpackAPI

@Test func syncPolicyLimitsDeviceToOwnUploadsAndDiscoveries() {
    let device = UUID()
    #expect(SyncOperation.uploadMission(device: device).allows(sessionDevice: device))
    #expect(!SyncOperation.uploadMission(device: UUID()).allows(sessionDevice: device))
    #expect(!SyncOperation.uploadMission(device: device).allows(sessionDevice: nil))
    #expect(SyncOperation.syncDiscoveries.allows(sessionDevice: device))
    #expect(SyncOperation.syncDiscoveries.allows(sessionDevice: nil))
    for operation in [SyncOperation.readTracks, .deleteMission, .manageAccount] {
        #expect(!operation.allows(sessionDevice: device))
        #expect(operation.allows(sessionDevice: nil))
    }
}
