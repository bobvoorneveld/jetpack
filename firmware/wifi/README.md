# Jetpack Wi-Fi bench test (F5)

Standalone sketch for the first ESP32-S3 prototype only. Not an OTA update. Replaces the running sketch. No account pairing, GPS recording, API calls or hotspot. Do not flash a merged image or erase flash. Use a separate Arduino CLI environment pinned to esp32:esp32@3.3.7, Adafruit GC9A01A 1.2.0, GFX 2.0.1 and BusIO 1.17.4. Keep debug logging off. Do not downgrade the normal IDE. The 4.0.0 S3 build lacks Security 1. Recheck board, partition layout, serial port and backup before flashing. No binary is included. Compile the sketch locally:

    arduino-cli compile -b esp32:esp32:esp32s3 JetpackWiFi

Use ESP BLE Provisioning on iPhone, choose manual BLE setup and the displayed PROV_JP device. Enter the 12-character proof from the device, then select a 2.4 GHz test network. Do not share the screen during setup. Credentials persist in the ESP Wi-Fi store, not protected against physical flash access. Connected indicates local Wi-Fi only. Verify reconnection on restart. Bluetooth setup expires after five minutes. To intentionally replace saved network settings press and hold BOOT only after the splash appears until setup starts; never during reset. This resets saved Wi-Fi configuration. No real board test has been performed.
