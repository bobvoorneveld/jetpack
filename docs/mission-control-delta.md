# Mission Control — reconciliation queue

Planning snapshot for issues #38–51. See GitHub for current decisions and progress. Hosted service only. Use synthetic data. Each code change requires full baseline, observed failing behavior before implementation, focused and full passes. Bench work requires physical evidence.

## Update existing cards, do not duplicate

- #10: reproduce lock/background recording on a real phone; retain pauses and test recovery. Priority: data loss.
- #13: remove SSD1306 from bench scope; preserve optional iOS simulation. Round screen and animated v0.2.0 confirmed by builder. Navigation still pending.
- #8: record First Light and First Orbit bench milestones; separate firmware releases from simulator results.
- #18: health endpoint tested locally. #19: A1 and P1 local tests passed; A4 PostgreSQL TLS identity lookup tested against ephemeral DB only; persistent pairing not done. #20 remains separate from identity storage.
- #7 / W1: staging demo has OSM Groningen, synthetic tracks, two layers and filters. W3 still needs real owner-scoped data and accurate segment intersections. W2: add passkeys to the same UUID after password login; recovery before disabling passwords. A2/A6 Apple optional, not a prerequisite.

## Additional independent tickets

- A7 (#19) Email login: closed enrollment, hashed passwords, throttling, generic errors, protected cookies, logout and session invalidation. Reconcile existing work before assigning.
- A8 (#19) Persistent credential adapter: migration, unique email lookup and transactional session issuance. Test expiry, restart and revocation. Depends on A4 and A7 interfaces.
- W4 (#7) Vue sign-in: authenticated session restore, sign-out, expired session and private state cleanup; never substitute demo data on failure. Integrate with A7/A8.
- P4 (#19) Pairing protocol: short code for lookup only, high-entropy device secret, expiry, attempt limits, authenticated approval, physical confirmation and proof of key possession before atomic enrollment. Specify expiry, cancel, replay and conflicting-owner cases for P2/P3.
- W5 (#7) Web pairing: replace local simulation with P4, show name/model, pending, timeout, cancel and verified result; never send an account credential to hardware.
- F2 (#8) First Fix: verify actual GPS carrier supply and UART, parse synthetic fixes and stale data; show satellite count, fix, speed, altitude and moving course. Confirm antenna and outdoor fix on bench.
- F3 (#8) Offline flash: verify actual capacity, dual OTA slots and data partitions before writing real tracks. Test power loss, full storage and retention until acknowledged sync.
- F4 (#8) Embedded JetGrid: match Swift edge, vertex, pause and nearest-boundary fixtures. Use GPS course only while moving; stationary heading requires a sensor or phone.
- F5 (#8) Provision Wi-Fi: authenticated BLE and temporary protected setup hotspot, timeout and retry. Never log credentials. Keep offline recording available.
- F6 (#8) Physical controls: test debounce, layer switch, Mission lifecycle and pairing approval without accidental recording changes.
- F7 (#8) OTA installer: consume O1, reject wrong target, interrupted download and bad signature. No updates during recording. Verify rollback and preservation of discoveries.
- H1 (#8) Compact enclosure and PCB: verify battery protection, GNSS antenna clearance, round display, controls and bike mount with a dimensioned fit test before fabrication.
- D1 (#6) VPS staging database: private persistent service, least privilege, migrations and restore rehearsal. Verify TLS and cross-account denial before exposing private endpoints.
- D2 (#6) DigitalOcean migration rehearsal: document extension compatibility, verified TLS, encrypted transfer, row-count checks, cutover and rollback. No paid resources without approval.
