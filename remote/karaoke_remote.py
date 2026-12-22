#!/usr/bin/env python3
"""
Karaoke queue - a small web page guests open on their phones (same Wi-Fi)
to queue songs for the UltraStar ui-v2 build.

The game and this server talk through plain files in one folder
(default: ../game/remote next to this script):

  written by the game                 written by this server
  -------------------                 ----------------------
  songs.tsv     the song list         queue.txt   the queue, in order
  nowplaying.txt what's on now        url.txt     address for the TV
  claims/<id>   "I took this one"     qr.txt      QR code of that address
                                      pin.txt     host PIN (created once)

Only the standard library is used. Run:

  python3 karaoke_remote.py [--dir DIR] [--port 8080]
"""

import argparse
import hashlib
import http.cookies
import json
import mimetypes
import os
import secrets
import socket
import sys
import re
import threading
import time
from collections import deque
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import qr  # noqa: E402
import library  # noqa: E402

WEB_DIR = os.path.join(HERE, 'web')
FONT_DIR = os.path.normpath(os.path.join(HERE, '..', 'game', 'fonts', 'Helvetica'))


def atomic_write(path, text):
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


def clean(s):
    # tabs and line breaks would break the line-based files
    return ' '.join(str(s).replace('\t', ' ').split())


class Store:
    """Songs (from the game), the queue (ours) and now playing (from the game)."""

    def __init__(self, folder):
        self.dir = folder
        self.lock = threading.Lock()
        self.songs = []          # list of dicts, sorted by artist then title
        self.by_id = {}
        self.songs_mtime = None
        self.queue = []          # [{qid, id, key, title, artist, guest, added}]
        self.host_tokens = set()
        self.library = {}        # id -> scanned song (files), when --songs is used
        self.songs_dir = None
        self.pitch = deque(maxlen=3000)   # phone microphones: pitch frames
        self.pitch_seq = 0
        os.makedirs(os.path.join(folder, 'claims'), exist_ok=True)
        self.pin = self._load_pin()
        self._load_queue()

    # -- files --------------------------------------------------------------

    def path(self, name):
        return os.path.join(self.dir, name)

    def _load_pin(self):
        p = self.path('pin.txt')
        try:
            with open(p, encoding='utf-8') as f:
                pin = f.read().strip()
            if pin:
                return pin
        except OSError:
            pass
        pin = '%04d' % secrets.randbelow(10000)
        atomic_write(p, pin + '\n')
        return pin

    def _load_queue(self):
        # pick up a queue left over from a previous run
        try:
            with open(self.path('queue.txt'), encoding='utf-8') as f:
                for line in f:
                    parts = line.rstrip('\n').split('\t')
                    if len(parts) >= 4:
                        self.queue.append({'qid': parts[0], 'key': parts[1], 'title': parts[2],
                                           'artist': parts[3], 'guest': '', 'added': time.time(),
                                           'name': parts[4] if len(parts) >= 5 else '',
                                           'id': self._song_id(parts[1])})
        except OSError:
            pass

    def save_queue(self):
        # 5th column: the name of the person who asked for it (shown on the TV)
        lines = ['%s\t%s\t%s\t%s\t%s\n' % (q['qid'], q['key'], clean(q['title']), clean(q['artist']),
                                          clean(q.get('name', '')))
                 for q in self.queue]
        atomic_write(self.path('queue.txt'), ''.join(lines))

    @staticmethod
    def _song_id(key):
        return hashlib.sha1(key.encode('utf-8')).hexdigest()[:12]

    def scan_library(self, songs_dir):
        """Scan the songs folder ourselves (no game running) and publish songs.tsv."""
        self.songs_dir = songs_dir
        found = library.scan(songs_dir)
        atomic_write(self.path('songs.tsv'), ''.join(l + '\n' for l in library.tsv_lines(found)))
        with self.lock:
            self.library = {x['id']: x for x in found}
        return found

    def add_pitch(self, slot, frames):
        """frames: [[age_ms, midi (-1 = no pitch), volume 0..1], ...] from a phone."""
        now = int(time.time() * 1000)
        with self.lock:
            for fr in frames[:200]:
                try:
                    age, midi, vol = float(fr[0]), float(fr[1]), float(fr[2])
                except (TypeError, ValueError, IndexError):
                    continue
                self.pitch_seq += 1
                self.pitch.append({'seq': self.pitch_seq, 'slot': slot,
                                   't': now - int(age), 'midi': midi, 'vol': vol})

    def get_pitch(self, since):
        with self.lock:
            frames = [f for f in self.pitch if f['seq'] > since]
            return {'now': int(time.time() * 1000), 'seq': self.pitch_seq, 'frames': frames[-600:]}

    def claim(self, qid):
        """The player started this queued song: take it off the queue."""
        with self.lock:
            before = len(self.queue)
            self.queue = [q for q in self.queue if q['qid'] != qid]
            if len(self.queue) != before:
                self.save_queue()

    def set_now_playing(self, song_id, state, elapsed, duration):
        song = self.library.get(song_id) or self.by_id.get(song_id)
        if state != 'playing' or not song:
            atomic_write(self.path('nowplaying.txt'), 'state=idle\n')
            return
        atomic_write(self.path('nowplaying.txt'),
                     'state=playing\nkey=%s\ntitle=%s\nartist=%s\nelapsed=%d\nduration=%d\n' %
                     (clean(song['key']), clean(song['title']), clean(song['artist']),
                      int(elapsed), int(duration)))

    def refresh_songs(self):
        p = self.path('songs.tsv')
        try:
            mtime = os.path.getmtime(p)
        except OSError:
            return
        if mtime == self.songs_mtime:
            return
        songs = []
        with open(p, encoding='utf-8', errors='replace') as f:
            for line in f:
                parts = line.rstrip('\n').split('\t')
                if len(parts) < 6:
                    continue
                key, title, artist, year, duet, cover = parts[:6]
                songs.append({'id': self._song_id(key), 'key': key, 'title': title, 'artist': artist,
                              'year': year if year not in ('', '0') else '', 'duet': duet == '1',
                              'cover': cover})
        songs.sort(key=lambda s: (s['artist'].casefold(), s['title'].casefold()))
        with self.lock:
            self.songs = songs
            self.by_id = {s['id']: s for s in songs}
            self.songs_mtime = mtime

    def process_claims(self):
        """The game drops claims/<qid> when it starts a queued song."""
        cdir = self.path('claims')
        try:
            names = os.listdir(cdir)
        except OSError:
            return
        if not names:
            return
        with self.lock:
            before = len(self.queue)
            self.queue = [q for q in self.queue if q['qid'] not in names]
            if len(self.queue) != before:
                self.save_queue()
        for n in names:
            try:
                os.remove(os.path.join(cdir, n))
            except OSError:
                pass

    def now_playing(self):
        info = {}
        try:
            mtime = os.path.getmtime(self.path('nowplaying.txt'))
            with open(self.path('nowplaying.txt'), encoding='utf-8', errors='replace') as f:
                for line in f:
                    if '=' in line:
                        k, v = line.rstrip('\n').split('=', 1)
                        info[k] = v
        except OSError:
            return None
        if info.get('state') != 'playing':
            return None
        # the game writes how far in it was; the file time says when
        try:
            started = mtime - float(info.get('elapsed', '0'))
            duration = float(info.get('duration', '0'))
        except ValueError:
            started, duration = 0, 0
        song = self.by_id.get(self._song_id(info.get('key', '')))
        return {'title': info.get('title', ''), 'artist': info.get('artist', ''),
                'id': song['id'] if song else None,
                'elapsed': max(0, time.time() - started) if started else 0,
                'duration': duration}

    # -- queue operations ---------------------------------------------------

    def add(self, song_id, guest, name=''):
        with self.lock:
            song = self.by_id.get(song_id)
            if not song:
                return None, 'That song is not available'
            if any(q['key'] == song['key'] for q in self.queue):
                return None, 'Already in the queue'
            item = {'qid': secrets.token_hex(4), 'id': song['id'], 'key': song['key'],
                    'title': song['title'], 'artist': song['artist'], 'guest': guest,
                    'name': name, 'added': time.time()}
            self.queue.append(item)
            self.save_queue()
            return item, None

    def remove(self, qid, guest, host):
        with self.lock:
            for q in self.queue:
                if q['qid'] == qid:
                    if not host and q['guest'] != guest:
                        return 'Only the host can remove other songs'
                    self.queue.remove(q)
                    self.save_queue()
                    return None
        return 'Not in the queue any more'

    def move(self, qid, delta):
        with self.lock:
            for i, q in enumerate(self.queue):
                if q['qid'] == qid:
                    j = max(0, min(len(self.queue) - 1, i + delta))
                    self.queue.insert(j, self.queue.pop(i))
                    self.save_queue()
                    return None
        return 'Not in the queue any more'


# interfaces that aren't the home network (VPNs, containers, VMs)
_SKIP_IF = ('lo', 'tun', 'tap', 'wg', 'nordlynx', 'nordtun', 'docker', 'br-', 'veth',
            'virbr', 'vbox', 'vmnet', 'tailscale', 'zt', 'proton', 'ipsec')


def lan_address():
    """The PC's address on the home network (not a VPN's)."""
    candidates = []
    try:
        import subprocess
        out = subprocess.run(['ip', '-4', '-o', 'addr', 'show'], capture_output=True,
                             text=True, timeout=3).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) < 4 or parts[2] != 'inet':
                continue
            name, addr = parts[1], parts[3].split('/')[0]
            if name.startswith(_SKIP_IF):
                continue
            candidates.append(addr)
    except Exception:
        pass
    # home routers almost always hand out 192.168.x.x, then 172.16-31, then 10.x
    for prefix in ('192.168.', '172.', '10.'):
        for a in candidates:
            if a.startswith(prefix):
                return a
    if candidates:
        return candidates[0]
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(('10.255.255.255', 1))   # no packet is sent
        return s.getsockname()[0]
    except OSError:
        return '127.0.0.1'
    finally:
        s.close()


def publish_address(store, port):
    """url.txt and qr.txt for the TV; refreshed in case the IP changes.

    A friendlier address (e.g. a DNS name set up on the router) can be put
    in public-url.txt in the same folder; it is then shown instead.
    """
    url = ''
    try:
        with open(store.path('public-url.txt'), encoding='utf-8') as f:
            url = f.read().strip()
    except OSError:
        pass
    if url and '://' not in url:
        url = 'http://' + url
    if not url:
        url = 'http://%s' % lan_address() if port == 80 else 'http://%s:%d' % (lan_address(), port)
    try:
        with open(store.path('url.txt'), encoding='utf-8') as f:
            if f.read().strip() == url:
                return url
    except OSError:
        pass
    matrix = qr.encode(url)
    atomic_write(store.path('qr.txt'), ''.join(''.join(map(str, row)) + '\n' for row in matrix))
    atomic_write(store.path('url.txt'), url + '\n')
    return url


class Handler(BaseHTTPRequestHandler):
    store = None
    server_version = 'KaraokeQueue/1.0'
    # a phone that drops off the Wi-Fi or locks mid-request must not hold a
    # connection (and a thread) open forever - over a long party those pile
    # up until no new connection can be accepted
    timeout = 15

    def log_message(self, fmt, *args):   # keep the terminal quiet
        pass

    # -- helpers ------------------------------------------------------------

    def cookies(self):
        c = http.cookies.SimpleCookie()
        try:
            c.load(self.headers.get('Cookie', ''))
        except http.cookies.CookieError:
            pass
        return {k: v.value for k, v in c.items()}

    def identity(self):
        c = self.cookies()
        guest = c.get('kq_guest', '')
        new_guest = None
        if len(guest) != 16:
            guest = new_guest = secrets.token_hex(8)
        host = c.get('kq_host', '') in self.store.host_tokens
        return guest, new_guest, host

    def send_json(self, obj, status=200, set_cookies=()):
        body = json.dumps(obj).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        for ck in set_cookies:
            self.send_header('Set-Cookie', ck)
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, cache=True):
        try:
            with open(path, 'rb') as f:
                data = f.read()
        except OSError:
            self.send_error(404)
            return
        ctype = mimetypes.guess_type(path)[0] or 'application/octet-stream'
        self.send_response(200)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'max-age=86400' if cache else 'no-cache')
        self.end_headers()
        self.wfile.write(data)

    def send_media(self, path):
        """Serve a (possibly large) media file with HTTP Range support, which
        AVPlayer needs for seeking and streaming."""
        try:
            size = os.path.getsize(path)
            f = open(path, 'rb')
        except OSError:
            self.send_error(404)
            return
        with f:
            start, end, status = 0, size - 1, 200
            rng = self.headers.get('Range', '')
            m = re.match(r'bytes=(\d*)-(\d*)$', rng.strip())
            if m and (m.group(1) or m.group(2)):
                if m.group(1):
                    start = int(m.group(1))
                    end = int(m.group(2)) if m.group(2) else size - 1
                else:                           # suffix range: last N bytes
                    start = max(0, size - int(m.group(2)))
                if start >= size or start > end:
                    self.send_response(416)
                    self.send_header('Content-Range', 'bytes */%d' % size)
                    self.end_headers()
                    return
                end = min(end, size - 1)
                status = 206
            ctype = mimetypes.guess_type(path)[0] or 'application/octet-stream'
            if path.lower().endswith('.m4a'):
                ctype = 'audio/mp4'
            self.send_response(status)
            self.send_header('Content-Type', ctype)
            self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Content-Length', str(end - start + 1))
            if status == 206:
                self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, end, size))
            self.end_headers()
            f.seek(start)
            left = end - start + 1
            try:
                while left > 0:
                    chunk = f.read(min(65536, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def read_body(self):
        try:
            n = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            n = 0
        if n <= 0 or n > 10000:
            return {}
        try:
            return json.loads(self.rfile.read(n).decode('utf-8'))
        except (ValueError, UnicodeDecodeError):
            return {}

    def guest_cookie(self, new_guest):
        if not new_guest:
            return ()
        return ('kq_guest=%s; Path=/; Max-Age=31536000; SameSite=Lax' % new_guest,)

    # -- routes -------------------------------------------------------------

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        p = url.path
        st = self.store
        if p in ('/', '/index.html'):
            self.send_file(os.path.join(WEB_DIR, 'index.html'), cache=False)
        elif p in ('/favicon.png', '/apple-touch-icon.png', '/favicon.ico'):
            name = 'favicon.png' if p != '/apple-touch-icon.png' else 'apple-touch-icon.png'
            self.send_file(os.path.join(WEB_DIR, name))
        elif p.startswith('/fonts/'):
            name = os.path.basename(p)
            if name in ('Helvetica.ttf', 'Helvetica-Bold.ttf'):
                self.send_file(os.path.join(FONT_DIR, name))
            else:
                self.send_error(404)
        elif p == '/api/songs':
            st.refresh_songs()
            with st.lock:
                songs = [{'id': s['id'], 'title': s['title'], 'artist': s['artist'], 'year': s['year'],
                          'duet': s['duet'], 'cover': bool(s['cover'])} for s in st.songs]
            self.send_json({'songs': songs})
        elif p.startswith('/api/cover/'):
            song = st.by_id.get(p.rsplit('/', 1)[-1])
            # only cover files the game listed are ever served
            if song and song['cover'] and os.path.isfile(song['cover']):
                self.send_file(song['cover'])
            else:
                self.send_error(404)
        elif p == '/api/library':
            self.send_json(library.stats(list(st.library.values())))
        elif p.startswith('/api/song/'):
            song = st.library.get(p.rsplit('/', 1)[-1])
            if not song:
                self.send_error(404)
            else:
                def mk(kind, key):
                    return '/api/media/%s/%s' % (song['id'], kind) if song[key] else None
                ext = lambda path: os.path.splitext(path or '')[1].lower()
                self.send_json({
                    'id': song['id'], 'title': song['title'], 'artist': song['artist'],
                    'year': song['year'], 'duet': song['duet'], 'bpm': song['bpm'],
                    'gap': song['gap'], 'videoGap': song['videogap'],
                    'start': song['start'], 'end': song['end'],
                    'txt': mk('txt', 'txt'), 'audio': mk('audio', 'audio'),
                    'video': mk('video', 'video'), 'cover': mk('cover', 'cover'),
                    'instrumental': mk('instrumental', 'instrumental'),
                    'audioPlayable': ext(song['audio']) in library.AUDIO_OK,
                    'videoPlayable': ext(song['video']) in library.VIDEO_OK,
                })
        elif p.startswith('/api/media/'):
            parts = p.split('/')           # '', 'api', 'media', id, kind
            song = st.library.get(parts[3]) if len(parts) == 5 else None
            path = song.get(parts[4]) if song and parts[4] in (
                'txt', 'audio', 'video', 'cover', 'instrumental') else None
            if path:
                self.send_media(path)
            else:
                self.send_error(404)
        elif p == '/api/pitch':
            q = urllib.parse.parse_qs(url.query)
            try:
                since = int(q.get('since', ['0'])[0])
            except ValueError:
                since = 0
            self.send_json(st.get_pitch(since))
        elif p == '/api/state':
            guest, new_guest, host = self.identity()
            st.refresh_songs()
            with st.lock:
                queue = [{'qid': q['qid'], 'id': q['id'], 'title': q['title'], 'artist': q['artist'],
                          'by': q.get('name', ''), 'mine': q['guest'] == guest} for q in st.queue]
            self.send_json({'now': st.now_playing(), 'queue': queue, 'host': host,
                            'songs': len(st.songs)},
                           set_cookies=self.guest_cookie(new_guest))
        else:
            self.send_error(404)

    def do_HEAD(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.end_headers()

    def do_POST(self):
        p = urllib.parse.urlparse(self.path).path
        st = self.store
        guest, new_guest, host = self.identity()
        body = self.read_body()
        cookies = self.guest_cookie(new_guest)

        if p == '/api/queue':
            st.refresh_songs()
            name = clean(body.get('name', ''))[:24]
            item, err = st.add(str(body.get('id', '')), guest, name)
            if err:
                self.send_json({'error': err}, 400, cookies)
            else:
                self.send_json({'ok': True, 'position': len(st.queue)}, 200, cookies)
        elif p == '/api/claim':
            st.claim(str(body.get('qid', '')))
            self.send_json({'ok': True}, 200, cookies)
        elif p == '/api/nowplaying':
            try:
                st.set_now_playing(str(body.get('id', '')), str(body.get('state', 'idle')),
                                   float(body.get('elapsed', 0)), float(body.get('duration', 0)))
            except (TypeError, ValueError):
                pass
            self.send_json({'ok': True}, 200, cookies)
        elif p == '/api/pitch':
            try:
                slot = int(body.get('slot', 1))
            except (TypeError, ValueError):
                slot = 1
            frames = body.get('frames', [])
            if isinstance(frames, list) and 1 <= slot <= 4:
                st.add_pitch(slot, frames)
            self.send_json({'ok': True}, 200, cookies)
        elif p == '/api/remove':
            err = st.remove(str(body.get('qid', '')), guest, host)
            self.send_json({'error': err} if err else {'ok': True}, 400 if err else 200, cookies)
        elif p == '/api/move':
            if not host:
                self.send_json({'error': 'Host only'}, 403, cookies)
                return
            try:
                delta = int(body.get('delta', 0))
            except (TypeError, ValueError):
                delta = 0
            err = st.move(str(body.get('qid', '')), delta)
            self.send_json({'error': err} if err else {'ok': True}, 400 if err else 200, cookies)
        elif p == '/api/host':
            if str(body.get('pin', '')).strip() == st.pin:
                token = secrets.token_hex(16)
                st.host_tokens.add(token)
                self.send_json({'ok': True}, 200,
                               cookies + ('kq_host=%s; Path=/; Max-Age=86400; SameSite=Lax' % token,))
            else:
                time.sleep(1)   # slow down guessing
                self.send_json({'error': 'Wrong PIN'}, 403, cookies)
        else:
            self.send_error(404)


def background(store, port):
    tick = 0
    while True:
        try:
            store.process_claims()
            if store.songs_dir and tick % 1200 == 1199:      # about every 10 minutes
                store.scan_library(store.songs_dir)
            if tick % 60 == 0:
                publish_address(store, port)
        except Exception as e:  # keep serving whatever happens
            print(time.strftime('%H:%M:%S'), 'background:', e, file=sys.stderr, flush=True)
        tick += 1
        time.sleep(0.5)


class QueueServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def handle_error(self, request, client_address):
        # one bad request (phone gone mid-answer etc.) is logged briefly, not fatal
        etype, value = sys.exc_info()[:2]
        if etype in (BrokenPipeError, ConnectionResetError, TimeoutError, socket.timeout):
            return
        print('%s request error from %s: %s: %s' % (time.strftime('%H:%M:%S'), client_address[0],
                                                      etype.__name__ if etype else '?', value),
              file=sys.stderr, flush=True)


def main():
    ap = argparse.ArgumentParser(description='Karaoke song queue for phones on the same network')
    ap.add_argument('--dir', default=os.path.normpath(os.path.join(HERE, '..', 'game', 'remote')),
                    help='folder shared with the game (default: ../game/remote)')
    ap.add_argument('--port', type=int, default=int(os.environ.get('KARAOKE_PORT', '0')),
                    help='port to listen on (default: 80 if allowed, otherwise 8080)')
    ap.add_argument('--songs', default=os.environ.get('KARAOKE_SONGS', ''),
                    help='scan this songs folder ourselves (when no game is running)')
    args = ap.parse_args()

    os.makedirs(args.dir, exist_ok=True)
    store = Store(args.dir)
    Handler.store = store
    if args.songs:
        found = store.scan_library(args.songs)
        print('%s Scanned %s: %s' % (time.strftime('%Y-%m-%d %H:%M:%S'), args.songs,
                                     library.stats(found)), flush=True)

    # port 80 means guests don't have to type a port; it needs
    # net.ipv4.ip_unprivileged_port_start=80 (see README), else use 8080
    httpd = None
    for port in ([args.port] if args.port else [80, 8080]):
        try:
            httpd = QueueServer(('0.0.0.0', port), Handler)
            break
        except PermissionError:
            continue
    if httpd is None:
        sys.exit('Could not open a port for the karaoke queue')
    port = httpd.server_address[1]

    url = publish_address(store, port)
    threading.Thread(target=background, args=(store, port), daemon=True).start()
    print('%s Karaoke queue on %s  (host PIN %s, in %s)' % (time.strftime('%Y-%m-%d %H:%M:%S'),
          url, store.pin, store.path('pin.txt')), flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
