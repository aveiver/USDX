"""Song library scanner: finds UltraStar songs on disk without the game.

A song is a folder with a .txt file ("#TITLE:..." header, then notes). Used
when the Apple TV app (or anything else without the game) needs the song list.
Python 3 standard library only.
"""
import hashlib
import os

AUDIO_OK = {'.mp3', '.m4a', '.aac', '.wav', '.flac', '.aif', '.aiff', '.caf'}
VIDEO_OK = {'.mp4', '.m4v', '.mov'}
IMAGE_EXT = {'.jpg', '.jpeg', '.png'}


def song_id(key):
    return hashlib.sha1(key.encode('utf-8')).hexdigest()[:12]


def _read_header(path):
    """The '#KEY:value' lines at the top of a song .txt, as a dict (keys upper-case)."""
    raw = open(path, 'rb').read(65536)
    for enc in ('utf-8-sig', 'cp1252', 'latin-1'):
        try:
            text = raw.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    head = {}
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith('#'):
            if line:          # first note/body line: header is over
                break
            continue
        if ':' not in line:
            continue
        k, v = line[1:].split(':', 1)
        head[k.strip().upper()] = v.strip()
    return head, text


def _find(folder, names, name):
    """Case-insensitive file lookup in a song folder ('' -> None)."""
    if not name:
        return None
    name = os.path.basename(name.replace('\\', '/'))
    p = os.path.join(folder, name)
    if os.path.isfile(p):
        return p
    low = name.casefold()
    for n in names:
        if n.casefold() == low:
            return os.path.join(folder, n)
    return None


def _num(s, default=0.0):
    try:
        return float(str(s).replace(',', '.'))
    except ValueError:
        return default


def scan(root):
    """All songs under root. Each: dict with key, id, title, artist, year, duet,
    bpm, gap, videogap, start, end and file paths audio/video/cover/instrumental/txt
    (None when missing)."""
    songs = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=True):
        dirnames.sort()
        txts = [f for f in filenames if f.lower().endswith('.txt') and not f.startswith('.')]
        for t in sorted(txts):
            path = os.path.join(dirpath, t)
            try:
                head, text = _read_header(path)
            except OSError:
                continue
            bpm = _num(head.get('BPM'))
            audio_name = head.get('AUDIO') or head.get('MP3')
            if not head.get('TITLE') or bpm <= 0 or not audio_name:
                continue          # not a song file (readme etc.)
            files = filenames
            audio = _find(dirpath, files, audio_name)
            if not audio:
                continue
            video = _find(dirpath, files, head.get('VIDEO'))
            cover = _find(dirpath, files, head.get('COVER'))
            songs.append({
                'key': path, 'id': song_id(path),
                'title': head.get('TITLE', ''), 'artist': head.get('ARTIST', ''),
                'year': head.get('YEAR', '') if head.get('YEAR', '').isdigit() else '',
                'duet': 'DUETSINGERP1' in head or '\nP2' in text,
                'bpm': bpm, 'gap': _num(head.get('GAP')),
                'videogap': _num(head.get('VIDEOGAP')),
                'start': _num(head.get('START')), 'end': _num(head.get('END')),
                'txt': path, 'audio': audio, 'video': video, 'cover': cover,
                'instrumental': _find(dirpath, files, head.get('INSTRUMENTAL')),
            })
    songs.sort(key=lambda s: (s['artist'].casefold(), s['title'].casefold()))
    return songs


def stats(songs):
    """Counts by media type, so you can see what the player can/can't use."""
    out = {'songs': len(songs), 'audio': {}, 'video': {}, 'no_video': 0}
    for s in songs:
        e = os.path.splitext(s['audio'])[1].lower()
        out['audio'][e] = out['audio'].get(e, 0) + 1
        if s['video']:
            e = os.path.splitext(s['video'])[1].lower()
            out['video'][e] = out['video'].get(e, 0) + 1
        else:
            out['no_video'] += 1
    return out


def tsv_lines(songs):
    """Same format the game writes to songs.tsv (so the phone page keeps working)."""
    def clean(s):
        return str(s).replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
    return [clean(s['key']) + '\t' + clean(s['title']) + '\t' + clean(s['artist']) + '\t' +
            (s['year'] or '0') + '\t' + ('1' if s['duet'] else '0') + '\t' + clean(s['cover'] or '')
            for s in songs]
