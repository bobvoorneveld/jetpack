import unittest
import tempfile
from pathlib import Path
import datetime as dt
import math


class Replay(unittest.TestCase):
    def test_build(self):
        self.assertTrue(Path(__file__).with_name('player.py').exists(), 'Missing USB replay sender')
        import player
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp)/'synthetic.gpx'
            def point(i):
                stamp = dt.datetime(2000,1,1) + dt.timedelta(seconds=i+(6 if i>=100 else 0))
                lon = 6.56821468 + i * .00012
                return f'<trkpt lat="53.21938073" lon="{lon}"><time>{stamp.isoformat()}Z</time></trkpt>'
            src.write_text('<gpx><trk><trkseg>'+''.join(map(point,range(1500)))+'</trkseg></trk></gpx>')
            pts, cells = player.clip(src)
            self.assertEqual(pts[-1][3],10000)
            self.assertTrue(1200<len(pts)<1300)
            self.assertTrue(pts[100][-1])
            self.assertEqual(pts[100][3],pts[99][3])
            self.assertEqual(pts[100][0]-pts[99][0],7000)
            self.assertGreater(len(cells[0]),40)
            self.assertGreater(len(cells[1]),5)
            self.assertEqual(len(player.touch((0,0),(0.5,math.sqrt(3)/6))),3)
            self.assertEqual(len(player.touch((.5,0),(.5,.2))),2)
            data=player.encode(pts,cells)
            self.assertEqual(len(data),20*len(pts)+12*sum(map(len,cells)))
            self.assertNotIn(b'2000-',data)
            self.assertNotIn(b'53.21938073',data)
            import os, subprocess
            if 'JETPACK_HOST' in os.environ:
                subprocess.run([os.environ['JETPACK_HOST'],'integration'],check=True,text=True,
                               input='\n'.join(player.commands(pts,cells))+'\n')


if __name__=='__main__':
    unittest.main()
