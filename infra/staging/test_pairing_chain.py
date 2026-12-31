"""Exercise pairing preflight without Git history, Docker or a built API."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class PairingPreflight(unittest.TestCase):
    def test_manifest_without_history(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            shutil.copy(Path(__file__).with_name('pairing_chain.py'), root)
            for name in ('pairing_chain.mjs', 'gateway.conf.in', 'api/.build/debug/JetpackAPI',
                         'api/infra/p4_smoke.py', 'web/dist/index.html', 'web/package-lock.json',
                         'web/node_modules/@sparticuz/chromium/bin/chromium.br'):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('# synthetic input\n')
            # Stop at the first external dependency after the real manifest is printed.
            (root / 'api/infra/smoke.py').write_text(
                'def docker(*args):\n    print("reached Docker preflight")\n    raise SystemExit(0)\n')
            result = subprocess.run([sys.executable, '-IB', 'pairing_chain.py', 'api', 'web',
                                     'gateway.conf.in'], cwd=root, capture_output=True, text=True,
                                    env={'GIT_CEILING_DIRECTORIES': str(root.parent)})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('SHA256 JetpackAPI ', result.stdout)
            self.assertNotIn('synthetic universe', result.stdout)
            self.assertIn('reached Docker preflight', result.stdout)


if __name__ == '__main__':
    unittest.main()
