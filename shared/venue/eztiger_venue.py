"""Venue branding shared by the EZTiger apps (Music Bingo, Quiz Night, EZTiger Pro).

A host keeps one folder per venue in Documents\\EZTiger Venues:

    EZTiger Venues\\
        active.json                    {"venue": "Hotel Costa Azul", "on": true}
        Hotel Costa Azul\\
            venue.json                 {"name", "tagline", "colour", "logo", "photos": [...]}
            logo.png
            photo-1.jpg  photo-2.jpg  photo-3.jpg

Choosing a venue in any app chooses it for all of them. While branding is on, the public screens, phone
pages and printouts show the venue's name, logo and photos, and EZTiger shrinks to a small
"Powered by EZTiger Entertainments" line.

The master copy lives in EZtiger\\shared\\venue; each app keeps a copy beside its server. Every app's HTTP
handler calls handle_get / handle_post first. Changing a venue is for the laptop only (127.0.0.1);
phones can read the active venue and its pictures.
"""
import json
import os
import re
import shutil
import threading
import time
import urllib.parse

VENUES_DIR = os.environ.get('EZ_VENUES') or os.path.join(os.path.expanduser('~'), 'Documents', 'EZTiger Venues')
IMAGE_EXT = {'.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp',
             '.gif': 'image/gif', '.svg': 'image/svg+xml'}
MAX_IMAGE = 15 * 1024 * 1024
MAX_PHOTOS = 3
POWERED_BY = 'Powered by EZTiger Entertainments'
_lock = threading.Lock()
_HERE = os.path.dirname(os.path.abspath(__file__))


def _clean(text, n=60):
    return ' '.join(str(text or '').split())[:n]


def folder_name(name):
    """A Windows-safe folder name for a venue."""
    s = re.sub(r'[<>:"/\\|?*\x00-\x1f]', '', _clean(name)).strip(' .')
    return s or 'Venue'


def _dir(vid):
    vid = folder_name(vid)
    return os.path.join(VENUES_DIR, vid)


def _read(path, default):
    try:
        with open(path, encoding='utf-8') as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def _write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as fh:
        json.dump(data, fh, indent=1, ensure_ascii=False)
    os.replace(tmp, path)


def _colour(c):
    c = str(c or '').strip()
    return c if re.fullmatch(r'#[0-9a-fA-F]{6}', c) else '#0c6f8a'


def read_venue(vid):
    d = _dir(vid)
    data = _read(os.path.join(d, 'venue.json'), None)
    if not isinstance(data, dict):
        return None
    files = set(os.listdir(d)) if os.path.isdir(d) else set()
    logo = data.get('logo') if data.get('logo') in files else ''
    photos = [p for p in (data.get('photos') or []) if p in files][:MAX_PHOTOS]
    return {'id': os.path.basename(d), 'name': _clean(data.get('name')) or os.path.basename(d),
            'tagline': _clean(data.get('tagline'), 90), 'colour': _colour(data.get('colour')),
            'logo': logo, 'photos': photos}


def list_venues():
    if not os.path.isdir(VENUES_DIR):
        return []
    out = []
    for e in sorted(os.scandir(VENUES_DIR), key=lambda e: e.name.lower()):
        if e.is_dir():
            v = read_venue(e.name)
            if v:
                out.append(v)
    return out


def active_setting():
    a = _read(os.path.join(VENUES_DIR, 'active.json'), {})
    return {'venue': a.get('venue') or '', 'on': bool(a.get('on'))}


def active():
    """The venue to show on public screens, or None when branding is off."""
    a = active_setting()
    if not a['on'] or not a['venue']:
        return None
    v = read_venue(a['venue'])
    if not v:
        return None
    base = '/venue/img/' + urllib.parse.quote(v['id']) + '/'
    return {**v, 'logoUrl': base + v['logo'] if v['logo'] else '',
            'photoUrls': [base + p for p in v['photos']], 'poweredBy': POWERED_BY}


def save_venue(data):
    """Create a venue, or update it (renaming moves its folder)."""
    name = _clean(data.get('name'))
    if not name:
        return {'ok': False, 'error': 'Give the venue a name.'}
    with _lock:
        old = folder_name(data.get('id')) if data.get('id') else None
        new = folder_name(name)
        os.makedirs(VENUES_DIR, exist_ok=True)
        if old and old != new and os.path.isdir(_dir(old)):
            if os.path.exists(_dir(new)):
                return {'ok': False, 'error': f'There is already a venue called {new}.'}
            os.rename(_dir(old), _dir(new))
            a = active_setting()
            if a['venue'] == old:
                _write(os.path.join(VENUES_DIR, 'active.json'), {**a, 'venue': new})
        cur = _read(os.path.join(_dir(new), 'venue.json'), {}) if os.path.isdir(_dir(new)) else {}
        cur.update(name=name, tagline=_clean(data.get('tagline'), 90), colour=_colour(data.get('colour')))
        cur.setdefault('logo', '')
        cur.setdefault('photos', [])
        _write(os.path.join(_dir(new), 'venue.json'), cur)
    return {'ok': True, 'venue': read_venue(new)}


def add_image(vid, kind, filename, data):
    """Store an uploaded logo or photo for a venue."""
    ext = os.path.splitext(str(filename or ''))[1].lower()
    if ext not in IMAGE_EXT:
        return {'ok': False, 'error': 'Use a PNG, JPG, WebP, GIF or SVG picture.'}
    if not data or len(data) > MAX_IMAGE:
        return {'ok': False, 'error': 'That picture is empty or over 15 MB.'}
    with _lock:
        d = _dir(vid)
        cur = _read(os.path.join(d, 'venue.json'), None)
        if not isinstance(cur, dict):
            return {'ok': False, 'error': 'Save the venue first.'}
        photos = [p for p in (cur.get('photos') or []) if os.path.exists(os.path.join(d, p))]
        if kind == 'logo':
            if cur.get('logo'):
                _remove(d, cur['logo'])
            name = 'logo' + ext
            cur['logo'] = name
        else:
            if len(photos) >= MAX_PHOTOS:
                return {'ok': False, 'error': f'A venue can have {MAX_PHOTOS} photos. Remove one first.'}
            n = 1
            while any(p.startswith(f'photo-{n}.') for p in photos):
                n += 1
            name = f'photo-{n}{ext}'
            photos.append(name)
        cur['photos'] = photos
        with open(os.path.join(d, name), 'wb') as fh:
            fh.write(data)
        _write(os.path.join(d, 'venue.json'), cur)
    return {'ok': True, 'venue': read_venue(vid)}


def _remove(d, f):
    try:
        os.remove(os.path.join(d, os.path.basename(f)))
    except OSError:
        pass


def remove_image(vid, filename):
    with _lock:
        d = _dir(vid)
        cur = _read(os.path.join(d, 'venue.json'), None)
        if not isinstance(cur, dict):
            return {'ok': False}
        filename = os.path.basename(str(filename or ''))
        if cur.get('logo') == filename:
            cur['logo'] = ''
        cur['photos'] = [p for p in (cur.get('photos') or []) if p != filename]
        _remove(d, filename)
        _write(os.path.join(d, 'venue.json'), cur)
    return {'ok': True, 'venue': read_venue(vid)}


def move_photo(vid, filename, step):
    with _lock:
        d = _dir(vid)
        cur = _read(os.path.join(d, 'venue.json'), None)
        if not isinstance(cur, dict) or filename not in (cur.get('photos') or []):
            return {'ok': False}
        p = cur['photos']
        i = p.index(filename)
        j = max(0, min(len(p) - 1, i + (1 if step > 0 else -1)))
        p[i], p[j] = p[j], p[i]
        _write(os.path.join(d, 'venue.json'), cur)
    return {'ok': True, 'venue': read_venue(vid)}


def delete_venue(vid):
    with _lock:
        d = _dir(vid)
        if os.path.isdir(d) and os.path.dirname(os.path.abspath(d)) == os.path.abspath(VENUES_DIR):
            shutil.rmtree(d, ignore_errors=True)
        a = active_setting()
        if a['venue'] == folder_name(vid):
            _write(os.path.join(VENUES_DIR, 'active.json'), {'venue': '', 'on': False})
    return {'ok': True}


def set_active(vid, on):
    vid = folder_name(vid) if vid else ''
    if vid and not read_venue(vid):
        return {'ok': False, 'error': 'That venue no longer exists.'}
    _write(os.path.join(VENUES_DIR, 'active.json'), {'venue': vid, 'on': bool(on and vid)})
    return {'ok': True, **active_setting()}


def state():
    return {'venues': list_venues(), 'active': active_setting(), 'folder': VENUES_DIR, 'apps': apps()}


# ---------------------------------------------------------------- the apps
# Each EZTiger app works on its own. When several are on one PC they share the venues, and each says it is
# there in EZTiger Venues\apps.json when it opens, so every venue panel can list the others.

APP_NAMES = {'karaoke': 'EZTiger Pro Karaoke', 'bingo': 'EZTiger Music Bingo', 'quiz': 'EZTiger Games'}


def register_app(key, version='', path=None):
    """Say this app is on this PC (call when it opens). Never fails the app."""
    import sys
    from datetime import datetime, timezone
    if path is None and not getattr(sys, 'frozen', False):
        return                       # a test or a run from source, not the installed app
    try:
        path = path or sys.executable
        with _lock:
            cur = _read(os.path.join(VENUES_DIR, 'apps.json'), {})
            known = cur.get('apps') if isinstance(cur, dict) and isinstance(cur.get('apps'), dict) else {}
            known[key] = {'name': APP_NAMES.get(key, key), 'version': str(version or ''), 'path': path,
                          'seen': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')}
            _write(os.path.join(VENUES_DIR, 'apps.json'), {'apps': known})
    except Exception:
        pass


def installed_paths(env=None):
    """Where each app is usually installed, for those found there (Windows)."""
    env = os.environ if env is None else env
    home = env.get('USERPROFILE') or ''
    if not home:
        return {}
    start = os.path.join(env.get('APPDATA') or '', 'Microsoft', 'Windows', 'Start Menu', 'Programs')
    places = {
        'karaoke': [os.path.join(env.get('ProgramFiles') or r'C:\Program Files', 'EZtiger', 'eztiger.exe'),
                    os.path.join(env.get('ProgramFiles(x86)') or r'C:\Program Files (x86)', 'EZtiger', 'eztiger.exe')],
        'bingo': [os.path.join(home, 'Downloads', 'Music Bingo', 'Music Bingo.exe'),
                  os.path.join(start, 'Music Bingo.lnk'), os.path.join(home, 'Desktop', 'Music Bingo.lnk')],
        'quiz': [os.path.join(home, 'Downloads', 'EZTiger Games', 'EZTiger Games.exe'),
                 os.path.join(start, 'EZTiger Games.lnk'), os.path.join(home, 'Desktop', 'EZTiger Games.lnk'),
                 os.path.join(home, 'Downloads', 'EZTiger Quiz', 'EZTiger Quiz.exe'),  # before the rename to EZTiger Games
                 os.path.join(start, 'EZTiger Quiz.lnk'), os.path.join(home, 'Desktop', 'EZTiger Quiz.lnk')],
    }
    return {k: next(p for p in ps if os.path.exists(p)) for k, ps in places.items() if any(os.path.exists(p) for p in ps)}


def apps(env=None):
    """The EZTiger apps on this PC: those that have opened (apps.json), and those found in the usual places."""
    out = {}
    cur = _read(os.path.join(VENUES_DIR, 'apps.json'), {})
    for k, v in ((cur.get('apps') or {}) if isinstance(cur, dict) else {}).items():
        if not isinstance(v, dict) or (v.get('path') and not os.path.exists(v['path'])):
            continue          # uninstalled since
        out[k] = {'key': k, 'name': APP_NAMES.get(k) or v.get('name') or k, 'version': v.get('version') or '',
                  'path': v.get('path') or '', 'seen': v.get('seen') or ''}
    for k, p in installed_paths(env).items():
        out.setdefault(k, {'key': k, 'name': APP_NAMES[k], 'version': '', 'path': p, 'seen': ''})
    return [out[k] for k in APP_NAMES if k in out]


# ---------------------------------------------------------------- promos
# Food, drink and activity slides that the public screens show between acts (between karaoke singers,
# bingo games and quiz rounds). They belong to the chosen venue (EZTiger Venues\<venue>\promos.json, pictures
# in <venue>\promos\); with no venue chosen they live in EZTiger Venues\_promos. Every app shows the same set.

PROMO_THEMES = ('cocktails', 'food', 'activity', 'pints', 'tiger')
PROMO_MIX = ('turns', 'full')        # take turns with the app's own screen, or fill the screen


def promo_dir():
    """(folder, venue id) holding the promos in use: the chosen venue's, or the general set."""
    v = active_setting()['venue']
    if v and read_venue(v):
        return _dir(v), folder_name(v)
    return os.path.join(VENUES_DIR, '_promos'), ''


def _num(x, lo, hi, default):
    try:
        return max(lo, min(hi, int(x)))
    except (TypeError, ValueError):
        return default


def _clean_slide(s, files):
    if not isinstance(s, dict) or not re.fullmatch(r'[\w-]{1,40}', str(s.get('id') or '')):
        return None
    out = {'id': s['id'], 'on': s.get('on', True) is not False}
    if s.get('kind') == 'image':
        f = os.path.basename(str(s.get('file') or ''))
        if f not in files:
            return None
        out.update(kind='image', file=f)
    else:
        theme = s.get('theme') if s.get('theme') in PROMO_THEMES else 'cocktails'
        out.update(kind='text', top=_clean(s.get('top'), 40), main=_clean(s.get('main'), 48),
                   detail=_clean(s.get('detail'), 70), theme=theme)
        if not (out['top'] or out['main'] or out['detail']):
            return None
    return out


def read_promos():
    d, vid = promo_dir()
    data = _read(os.path.join(d, 'promos.json'), {})
    if not isinstance(data, dict):
        data = {}
    pdir = os.path.join(d, 'promos')
    files = set(os.listdir(pdir)) if os.path.isdir(pdir) else set()
    slides = [c for c in (_clean_slide(s, files) for s in (data.get('slides') or [])) if c]
    q = '?v=' + urllib.parse.quote(vid) if vid else ''
    for s in slides:
        if s['kind'] == 'image':
            s['url'] = '/venue/promo/' + urllib.parse.quote(s['file']) + q
    return {'on': data.get('on', True) is not False, 'seconds': _num(data.get('seconds'), 3, 60, 8),
            'gap': _num(data.get('gap'), 3, 120, 12), 'mix': data.get('mix') if data.get('mix') in PROMO_MIX else 'turns',
            'slides': slides, 'venue': vid, 'venueName': (read_venue(vid) or {}).get('name', '') if vid else '', 'folder': d}


def save_promos(data):
    """Save the settings and the slide list (order, text, shown or hidden). Pictures are added by add_promo_image."""
    with _lock:
        d, _ = promo_dir()
        pdir = os.path.join(d, 'promos')
        files = set(os.listdir(pdir)) if os.path.isdir(pdir) else set()
        slides = [c for c in (_clean_slide(s, files) for s in (data.get('slides') or [])) if c]
        cur = _read(os.path.join(d, 'promos.json'), {})
        cur = cur if isinstance(cur, dict) else {}
        cur.update(on=data.get('on', True) is not False, seconds=_num(data.get('seconds'), 3, 60, 8),
                   gap=_num(data.get('gap'), 3, 120, 12), mix=data.get('mix') if data.get('mix') in PROMO_MIX else 'turns', slides=slides)
        _write(os.path.join(d, 'promos.json'), cur)
    return {'ok': True, 'promos': read_promos()}


def add_promo_image(filename, data):
    ext = os.path.splitext(str(filename or ''))[1].lower()
    if ext not in IMAGE_EXT or ext == '.svg':
        return {'ok': False, 'error': 'Use a PNG, JPG, WebP or GIF picture.'}
    if not data or len(data) > MAX_IMAGE:
        return {'ok': False, 'error': 'That picture is empty or over 15 MB.'}
    with _lock:
        d, _ = promo_dir()
        pdir = os.path.join(d, 'promos')
        os.makedirs(pdir, exist_ok=True)
        n = 1
        while os.path.exists(os.path.join(pdir, f'promo-{n}{ext}')):
            n += 1
        name = f'promo-{n}{ext}'
        with open(os.path.join(pdir, name), 'wb') as fh:
            fh.write(data)
        cur = _read(os.path.join(d, 'promos.json'), {})
        cur = cur if isinstance(cur, dict) else {}
        cur.setdefault('slides', []).append({'id': f'img{n}-{os.urandom(3).hex()}', 'kind': 'image', 'file': name, 'on': True})
        _write(os.path.join(d, 'promos.json'), cur)
    return {'ok': True, 'promos': read_promos()}


def remove_promo(sid):
    with _lock:
        d, _ = promo_dir()
        cur = _read(os.path.join(d, 'promos.json'), {})
        cur = cur if isinstance(cur, dict) else {}
        keep = []
        for s in cur.get('slides') or []:
            if isinstance(s, dict) and s.get('id') == sid:
                if s.get('kind') == 'image':
                    _remove(os.path.join(d, 'promos'), s.get('file'))
            else:
                keep.append(s)
        cur['slides'] = keep
        _write(os.path.join(d, 'promos.json'), cur)
    return {'ok': True, 'promos': read_promos()}


# ---------------------------------------------------------------- ticker tape
# EZTiger Home / EZTiger Bar write ticker.json here (who changed what is logged there, with a PIN).
# Every app's big screen shows the same strip: GET /venue/ticker.json gives {speed, items} or null.

def read_ticker():
    d = _read(os.path.join(VENUES_DIR, 'ticker.json'), {})
    if not isinstance(d, dict) or not d.get('on'):
        return None
    now = time.time()
    items = [str(i.get('text') or '')[:120] for i in d.get('items') or []
             if isinstance(i, dict) and i.get('on', True) and i.get('text') and (not i.get('until') or i['until'] > now)]
    if not items:
        return None
    return {'speed': d.get('speed') if d.get('speed') in ('slow', 'normal', 'fast') else 'normal', 'items': items}


# ---------------------------------------------------------------- HTTP

def _send(handler, body, ctype, status=200):
    handler.send_response(status)
    handler.send_header('Content-Type', ctype)
    handler.send_header('Content-Length', str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)


def _json(handler, obj, status=200):
    _send(handler, json.dumps(obj).encode(), 'application/json', status)


def _local(handler):
    return handler.client_address[0] in ('127.0.0.1', '::1')


def handle_get(handler, path):
    """Serve /venue/… GET requests. Returns True if it handled the request."""
    if not path.startswith('/venue/'):
        return False
    if path == '/venue/active.json':
        _json(handler, {'venue': active()})
    elif path == '/venue/venue.js':
        # venue.js sits in the app's web folder (handler.directory), or beside this file
        for d in (getattr(handler, 'directory', None), _HERE):
            if d and os.path.isfile(os.path.join(d, 'venue.js')):
                with open(os.path.join(d, 'venue.js'), 'rb') as fh:
                    _send(handler, fh.read(), 'application/javascript')
                break
        else:
            handler.send_error(404)
    elif path == '/venue/apps.json':
        _json(handler, {'apps': [{k: a[k] for k in ('key', 'name', 'seen')} for a in apps()]})
    elif path == '/venue/state.json':
        if not _local(handler):
            handler.send_error(403)
        else:
            _json(handler, state())
    elif path == '/venue/ticker.json':
        _json(handler, {'ticker': read_ticker()})
    elif path == '/venue/promos.json':
        p = read_promos()
        p.pop('folder', None) if not _local(handler) else None
        _json(handler, p)
    elif path.startswith('/venue/promo/'):
        d, _ = promo_dir()
        full = os.path.join(d, 'promos', os.path.basename(urllib.parse.unquote(path[len('/venue/promo/'):])))
        ext = os.path.splitext(full)[1].lower()
        if ext not in IMAGE_EXT or not os.path.isfile(full):
            handler.send_error(404)
        else:
            with open(full, 'rb') as fh:
                _send(handler, fh.read(), IMAGE_EXT[ext])
    elif path.startswith('/venue/img/'):
        vid, _, f = path[len('/venue/img/'):].partition('/')
        vid, f = urllib.parse.unquote(vid), urllib.parse.unquote(f)        # venue names with spaces arrive as %20
        full = os.path.join(_dir(vid), os.path.basename(f))
        ext = os.path.splitext(full)[1].lower()
        if ext not in IMAGE_EXT or not os.path.isfile(full):
            handler.send_error(404)
        else:
            with open(full, 'rb') as fh:
                _send(handler, fh.read(), IMAGE_EXT[ext])
    else:
        handler.send_error(404)
    return True


def handle_post(handler, path, query):
    """Serve /venue/… POST requests from the laptop. Returns True if it handled the request."""
    if not path.startswith('/venue/'):
        return False
    if not _local(handler):
        handler.send_error(403)
        return True
    n = int(handler.headers.get('Content-Length') or 0)
    if n > MAX_IMAGE + 1024:
        _json(handler, {'ok': False, 'error': 'That picture is over 15 MB.'}, 413)
        return True
    raw = handler.rfile.read(n) if n else b''
    q = lambda k: (query.get(k) or [''])[0]
    if path == '/venue/upload':
        return _json(handler, add_image(q('id'), q('kind'), q('name'), raw)) or True
    if path == '/venue/promos/upload':
        return _json(handler, add_promo_image(q('name'), raw)) or True
    try:
        d = json.loads(raw or b'{}')
    except ValueError:
        d = {}
    if not isinstance(d, dict):
        d = {}
    if path == '/venue/save':
        res = save_venue(d)
    elif path == '/venue/remove-image':
        res = remove_image(d.get('id'), d.get('file'))
    elif path == '/venue/move-photo':
        res = move_photo(d.get('id'), d.get('file'), int(d.get('step') or 0))
    elif path == '/venue/delete':
        res = delete_venue(d.get('id'))
    elif path == '/venue/activate':
        res = set_active(d.get('id'), d.get('on'))
    elif path == '/venue/promos/save':
        res = save_promos(d)
    elif path == '/venue/promos/remove':
        res = remove_promo(str(d.get('id') or ''))
    else:
        return handler.send_error(404) or True
    _json(handler, res)
    return True
