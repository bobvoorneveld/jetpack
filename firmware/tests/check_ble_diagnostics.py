from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "Jetpack/DebugBLE.h").read_text()
proof = (Path(__file__).resolve().parents[1] / "Jetpack/BleProof.h").read_text()
qr = (Path(__file__).resolve().parents[1] / "Jetpack/PairQR.h").read_text()

for text in (
    '"MODE_SAVED"', '"MODE_PROVISIONING"', '"BLE_CONNECTED"',
    '"BLE_DISCONNECTED"', '"SECURITY_OK"', '"SECURITY_INVALID"',
    '"SECURITY_MISMATCH"', '"FIRST_STATUS"', '"EXPIRED"',
    '"SETUP_ERROR"', 'PROTOCOMM_TRANSPORT_BLE_EVENT',
    'PROTOCOMM_SECURITY_SESSION_EVENT', 'NETWORK_PROV_SECURITY_2',
):
    assert text in source, text

assert "generateBleProof(code)" in source
assert "esp_srp_gen_salt_verifier(\"wifiprov\",8,code,bleProofLength" in source
assert "constexpr std::size_t bleProofLength=8" in proof
assert "sampleSpace-(sampleSpace%26)" in proof
assert '"JP:%.4s:%.8s"' in qr
assert "pairQrPayloadLength=16" in qr
assert "screenTFT.print(display)" in source

critical_sections = source.split("portENTER_CRITICAL(&mux)")[1:]
for section in critical_sections:
    body = section.split("portEXIT_CRITICAL(&mux)", 1)[0]
    assert "Serial." not in body, "serial output inside critical section"

for forbidden in ("PROV_JP", "wifiprov", "payload", "gpsPort", "latitude", "longitude"):
    assert forbidden not in source[source.index('inline void flushDiagnostic'):source.index('inline void protocommBleEvent')]

print("PASS: fixed privacy-safe BLE diagnostics and lifecycle hooks")
