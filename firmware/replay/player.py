"""Local GPX playback. No network, route files or raw diagnostic output."""
import datetime
import fcntl
import glob
import math as m
import os
import select
import struct
import subprocess
import sys
import termios
import time
import tty
import xml.etree.ElementTree as ET
import zlib

H = m.sqrt(.75)
N = 121976
R = 6371008.8
NORMALS = [(m.cos(i*m.pi/3), m.sin(i*m.pi/3)) for i in range(6)]


def touch(a, b):
    """Clip against six closed half-planes, including edge and vertex ties."""
    x, y = a
    u, v = b
    hits = {}
    for r in range(m.floor(min(y,v)/H)-1, m.ceil(max(y,v)/H)+2):
        for q in range(m.floor(min(x,u)-r/2)-1, m.ceil(max(x,u)-r/2)+2):
            lo, hi = 0., 1.
            for nx, ny in NORMALS:
                gap = .5+1e-10-(x-q-r/2)*nx-(y-r*H)*ny
                slope = (u-x)*nx+(v-y)*ny
                if abs(slope)<1e-12:
                    if gap<0:
                        break
                elif slope>0:
                    hi = min(hi, gap/slope)
                else:
                    lo = max(lo, gap/slope)
                if lo>hi:
                    break
            else:
                hits[q,r] = lo
    return hits


def clip(path):
    points, cells = [], [{}, {}]
    distance = 0.
    for seg in ET.parse(path).iterfind('.//{*}trkseg'):
        for i, p in enumerate(seg.findall('{*}trkpt')):
            lat, lon = float(p.attrib['lat']), float(p.attrib['lon'])
            if not (-85<=lat<=85 and -180<=lon<=180):
                raise ValueError('Invalid coordinates')
            stamp = datetime.datetime.fromisoformat(p.findtext('{*}time','').replace('Z','+00:00'))
            phi = m.radians(lat)
            x = (lon-6.56821468)*N/360
            y = (m.asinh(m.tan(m.radians(53.21938073)))-m.asinh(m.tan(phi)))*N/m.tau
            if not points:
                start = stamp
                # Translate by whole Sector lattice vectors to preserve both grids.
                oy = round(y/(8*H))*8
                ox = round((x-oy/2)/8)*8+oy/2
            x, y = x-ox, y-oy*H
            ms = round((stamp-start).total_seconds()*1000)
            if len(points)>=2200 or ms>86400000 or max(abs(x),abs(y))>500:
                raise ValueError('Replay exceeds bench limits')
            gap = i==0 or ms-points[-1][0]>5000
            if points and ms<=points[-1][0]:
                raise ValueError('Expected increasing timestamps')
            if not gap:
                t, a, b = points[-1][:3]
                h = m.sin((phi-prev)/2)**2+m.cos(phi)*m.cos(prev)*m.sin(m.radians(lon-last)/2)**2
                step = 2*R*m.asin(m.sqrt(min(1,h)))
                if abs(x-a)>2 or abs(y-b)>2:
                    raise ValueError('Discontinuous segment')
                if distance+step>=10000:
                    f = (10000-distance)/step
                    ms = t+max(1,round(f*(ms-t)))
                    x, y = a+f*(x-a), b+f*(y-b)
                    distance = 10000
                else:
                    distance += step
            else:
                t, a, b = ms, x, y
            for scale, layer in zip((1,8), cells):
                for key, f in touch((a/scale,b/scale),(x/scale,y/scale)).items():
                    layer.setdefault(key,t+round((ms-t)*f))
            points.append((ms,x,y,distance,m.tau*R*m.cos(phi)/N,gap))
            prev, last = phi, lon
            if distance==10000:
                if sum(map(len,cells))>512:
                    raise ValueError('Too many cells')
                return points, cells
    raise ValueError('Need 10 km of timestamped track')


def encode(points, cells):
    data = bytearray()
    for ms,x,y,d,scale,gap in points:
        data.extend(struct.pack('<IffIf',ms,x,y,round(d*1000)|(int(gap)<<31),scale))
    for layer in cells:
        for (q,r),ms in sorted(layer.items(),key=lambda item:item[1]):
            data.extend(struct.pack('<Iii',ms,q,r))
    return bytes(data)


def commands(points,cells):
    data = encode(points,cells)
    yield f'load {len(points)} {len(cells[0])} {len(cells[1])} {zlib.crc32(data):08x}'
    for i in range(0,len(data),96):
        yield ':'+data[i:i+96].hex()
    yield 'finish'
    yield 'ride'


def exchange(fd, command, expected=b'JP OK'):
    line = (command+'\n').encode('ascii')
    if os.write(fd,line)!=len(line):
        raise OSError('Incomplete write')
    until = time.monotonic()+3
    buf = b''
    while time.monotonic()<until:
        if not select.select([fd],[],[],.2)[0]:
            continue
        block = os.read(fd,512)
        if not block:
            raise OSError('Disconnected')
        *lines, buf = (buf+block).split(b'\n')
        for reply in lines:
            if reply.strip()==expected:
                return
            if reply.startswith((b'JP ERROR',b'RESET FAILED')):
                raise ValueError('Device rejected command')
        buf = buf[-512:]
    raise TimeoutError('No Jetpack response')


def main():
    path = subprocess.check_output(['osascript','-e','POSIX path of (choose file with prompt "Select GPX for local Jetpack replay")'],text=True).rstrip('\n')
    pts, cells = clip(path)
    ports = sorted(glob.glob('/dev/cu.usbmodem*')+glob.glob('/dev/cu.usbserial*'))
    if not ports:
        sys.exit('Connect Jetpack via USB.')
    print('10 km ready. Close Serial Monitor. Select your trusted Jetpack only:')
    for i, port in enumerate(ports,1):
        print(i,port)
    choice = int(input('Port number to send to: '))
    if not 1<=choice<=len(ports):
        return
    fd = os.open(ports[choice-1],os.O_RDWR|os.O_NOCTTY|os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd,termios.TIOCEXCL)
        tty.setraw(fd)
        cfg = termios.tcgetattr(fd)
        cfg[4] = cfg[5] = termios.B115200
        termios.tcsetattr(fd,termios.TCSANOW,cfg)
        time.sleep(2)
        termios.tcflush(fd,termios.TCIFLUSH)
        exchange(fd,'hello',b'JP READY')
        print('Sending to RAM...')
        for command in commands(pts,cells):
            exchange(fd,command)
        print('Playing. Commands: pause, resume, stop, reset, ride, gps, quit')
        while True:
            ready = select.select([fd,sys.stdin],[],[])[0]
            if fd in ready:
                chunk = os.read(fd,1024)
                if not chunk:
                    break
                if b'ERROR' in chunk:
                    print('Device error')
            if sys.stdin in ready:
                line = input().strip()
                if line=='quit':
                    break
                if line in ('pause','resume','stop','reset','ride','gps'):
                    exchange(fd,line,b'RESET SIM hexes=0' if line=='reset' else b'JP OK')
                    print('OK',line)
    finally:
        os.close(fd)


if __name__=='__main__':
    try:
        main()
    except (EOFError,KeyboardInterrupt,subprocess.CalledProcessError):
        pass
    except (OSError,ValueError,TypeError,KeyError,ET.ParseError,termios.error):
        sys.exit('Check timestamped GPX, bench limits, USB port and firmware. Close Serial Monitor.')
