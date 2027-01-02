import http.server
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import threading
import time

if os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted' or os.environ.get('GITHUB_ACTIONS') != 'true':
    sys.exit("This test runs only on a disposable GitHub-hosted runner.")
repo = pathlib.Path(os.environ.get('TEST_SOURCE', pathlib.Path(__file__).resolve().parents[2]))
version = (repo / 'VERSION').read_text().strip()
temp = pathlib.Path(os.environ['RUNNER_TEMP']) / 'mac27' / version
suite = sys.argv[1]
work = temp / suite
out = work / 'evidence'
chrome = pathlib.Path('/Applications/Google Chrome.app')
children = []
started = time.monotonic()


def stage(message):
    print(f'::notice title=Chrome check::+{time.monotonic()-started:.1f}s {message}', flush=True)


def capture(name):
    subprocess.run(['/usr/sbin/screencapture', '-x', '-m', '-t', 'png', str(out / f'{name}.png')],
                   timeout=8, check=False)


def build():
    temp.mkdir(exist_ok=True)
    sources = [str(s) for s in sorted((repo / 'Sources/Eligo').glob('*.swift')) if s.name != 'main.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-target', 'arm64-apple-macosx15.0',
                    '-module-name', 'Eligo', '-whole-module-optimization', '-Onone', '-DDEBUG',
                    *sources, str(pathlib.Path(__file__).with_name('main.swift')), '-o', temp / 'Eligo'], check=True)


def bundle(name):
    dest = work / f'{name}.app'
    mac = dest / 'Contents/MacOS'
    mac.mkdir(parents=True)
    if name == 'Eligo':
        info = plistlib.loads((repo / 'Resources/Info.plist').read_bytes())
        info['CFBundleShortVersionString'] = version
    else:
        info = dict(CFBundleName='Link Source', CFBundleExecutable='Eligo',
                    CFBundleIdentifier='test.eligo.mac27.source', NSPrincipalClass='NSApplication',
                    CFBundlePackageType='APPL', CFBundleShortVersionString='1.0', CFBundleVersion='1',
                    NSHighResolutionCapable=True)
    (mac.parent / 'Info.plist').write_bytes(plistlib.dumps(info))
    shutil.copy2(temp / 'Eligo', mac / 'Eligo')
    subprocess.run(['codesign', '--force', '--sign', '-', str(dest)], check=True)
    return str(mac / 'Eligo')


def start(path):
    children.append(subprocess.Popen([path], cwd=work))
    print('running', path, 'pid', children[-1].pid, flush=True)


def wait_for(name, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if (out / 'failed').exists():
            raise RuntimeError((out / 'failed').read_text())
        if (out / 'no-fullscreen').exists():
            return 'no-fullscreen'
        if (out / name).exists():
            return name
        for process in children:
            if process.poll() is not None:
                raise RuntimeError(f'{process.args[0]} exited with {process.returncode}')
        time.sleep(.1)
    raise RuntimeError('timeout waiting for ' + name)


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in ('/normal', '/private'):
            stage(f'Page requested: {self.path}')
            normal = self.path == '/normal'
            label = 'Regular window' if normal else 'Recalled link'
            code = """
                localStorage.setItem('eligo', 'regular');
                document.cookie = 'eligo=regular;path=/;SameSite=Strict';
            """ if normal else ''
            expected = 'regular' if normal else 'isolated'
            receipt = 'normal-ready' if normal else 'private-focused'
            body = f"""<!doctype html><meta charset="utf-8"><title>{label}</title>
            <style>body{{font:24px system-ui;background:#e0f5ef;color:#153948;padding:12vh 8vw}}</style>
            <h1>{label}</h1><p id="result">Checking browser storage...</p>
            <script>
            {code}
            const token=localStorage.getItem('eligo'), hasCookie=document.cookie.includes('eligo=regular');
            const state=token==='regular' && hasCookie ? 'regular' : token===null && !hasCookie ? 'isolated' : 'mismatch';
            const timer=setInterval(() => {{
              const focused=document.visibilityState==='visible' && document.hasFocus();
              document.querySelector('#result').textContent='Same-origin storage: '+state+' / Focus: '+focused;
              if(state==='{expected}' && focused) {{
                clearInterval(timer);
                fetch('/{receipt}', {{cache:'no-store'}});
              }}
            }}, 80);
            </script>"""
            data = body.encode()
        elif self.path in ('/normal-ready', '/private-focused'):
            regular = 'eligo=regular' in self.headers.get('Cookie', '')
            if regular != (self.path == '/normal-ready') or 'Chrome/' not in self.headers['User-Agent']:
                self.send_error(400)
                return
            stage(f'Page focused: {self.path} regularCookie={regular}')
            (out / self.path[1:]).write_text(f'Chrome=true normalCookie={regular} focused=true')
            data = b'ok'
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def warm_chrome():
    version = plistlib.loads((chrome / 'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{server.server_port}'
    (out / 'link').write_text(url + '/private')
    # Exercise Launch Services before measuring recall. Running the binary directly
    # can defer a first-open dialog until Eligo makes the private request.
    stage(f'Starting Chrome {version} via Launch Services, before recall')
    with (out / 'chrome-start.log').open('wb') as log:
        subprocess.run(['/usr/bin/open', '-n', '-a', str(chrome), '--args', '--no-first-run',
                        '--no-default-browser-check', '--new-window', url + '/normal'],
                       stdin=subprocess.DEVNULL, stdout=log, stderr=log, timeout=40, check=True)
    stage('Launch Services returned; waiting for the focused regular page')
    wait_for('normal-ready', 60)
    capture('01-regular')
    stage('Regular page ready; starting Eligo')


def run():
    out.mkdir(parents=True)
    print('case:', suite, 'OS:', subprocess.check_output(['sw_vers', '-productVersion'], text=True).strip(), flush=True)
    host, source = bundle('Eligo'), bundle('Source')
    if suite == 'chrome':
        warm_chrome()
    start(host)
    wait_for('ready', 35)
    if suite == 'chrome':
        stage('Settings open; starting Link Source')
    start(source)
    end = wait_for('complete', 55)
    if end == 'no-fullscreen':
        print('::warning title=fullscreen NOT TESTED::' + (out / end).read_text(), flush=True)
        sys.exit(78)
    shots = ('00-source', '01-before-cancel', '02-after-cancel') if suite == 'fullscreen' else (
        '01-regular', '01-background', '02-recalled-chooser', '03-chrome')
    for name in shots:
        if not (out / (name + '.png')).stat().st_size:
            raise RuntimeError('No screenshot for ' + name)
    print(f'::notice title={suite} PASS::' + (out / end).read_text(), flush=True)


if suite == 'build':
    build()
else:
    try:
        run()
    except Exception as error:
        print(f'::error title={suite} incomplete::{error}', flush=True)
        capture('failure')
        raise
    finally:
        for process in reversed(children):
            if process.poll() is None:
                process.terminate()
        for process in children:
            process.wait(timeout=5)
