"""Check the Arduino-ESP32 4.x S3 debug ELF, not a host mock or a stripped binary."""
import struct
import subprocess
import sys

elf, nm = sys.argv[1:]
symbols = {}
for line in subprocess.check_output([nm, elf], text=True).splitlines():
    fields = line.split()
    if len(fields) == 3:
        symbols[fields[2]] = int(fields[0], 16)

# Arduino reclaims BLE memory in initArduino unless this hook ran before main.
# Look in the actual constructor table; a symbol alone need not be scheduled.
start, end = symbols['__init_array_start'], symbols['__init_array_end']
with open(elf, 'rb') as binary:
    header = binary.read(52)
    assert header[:6] == b'\x7fELF\x01\x01', 'Expected little-endian ELF32'
    offset, = struct.unpack_from('<I', header, 32)
    stride, count = struct.unpack_from('<HH', header, 46)
    for i in range(count):
        binary.seek(offset + stride * i + 12)
        addr, pos, size = struct.unpack('<III', binary.read(12))
        if addr <= start < end <= addr + size:
            binary.seek(pos + start - addr)
            hooks = {p for p, in struct.iter_unpack('<I', binary.read(end - start))}
            break
    else:
        sys.exit('Missing constructor table')
if not any('debugBLE' in name for name in symbols):
    sys.exit('Expected a BLE debug build')
if not any('_setBleLibraryInUse' in name and p in hooks for name, p in symbols.items()):
    sys.exit('FAIL: BLE reservation not scheduled before Arduino startup')
print('PASS: BLE reservation scheduled before Arduino startup')
