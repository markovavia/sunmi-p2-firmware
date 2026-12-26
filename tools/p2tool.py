#!/usr/bin/env python3
"""Вспомогательные операции для прошивки Sunmi P2 (только стандартная библиотека Python).

  gpt-list   PGPT                       — разделы из первичной GPT (JSON)
  gpt-backup PGPT OUT                    — собрать резервную (вторичную) GPT из первичной
  boot-key   inject|strip BOOT OUT [KEY] — добавить/убрать /adb_keys в ramdisk ядра (Android boot v0/v1)
  boot-info  BOOT                       — проверить ядро: есть ли Magisk и /adb_keys
  boot-unroot BOOT OUT                   — ядро без root: убрать Magisk по его копии .backup, заводские ro.secure/ro.adb.secure
  scan       STRINGS_FILE FILE...        — искать личные строки в образах (код 3, если нашлось)
  serial     PROINFO                     — серийный номер из proinfo
  proinfo-template PROINFO OUT           — шаблон proinfo без серийника (13 байт в начале обнулены)
  proinfo-serial   PROINFO OUT SERIAL    — вписать серийник (с наклейки под батареей) в proinfo/шаблон
  pack       SRC_DIR OUT_DIR             — gzip каждого .bin/.img + manifest.json c SHA-256
  unpack     MANIFEST GZ_DIR OUT_DIR     — распаковать и проверить SHA-256
"""
import gzip, hashlib, json, os, re, struct, sys, zlib

SECTOR = 512


# ---------------- GPT ----------------
def _gpt_header(buf, lba):
    h = buf[lba * SECTOR: lba * SECTOR + 92]
    if h[:8] != b'EFI PART':
        raise SystemExit('нет подписи EFI PART: это не GPT')
    return h


def gpt_parse(path):
    d = open(path, 'rb').read()
    h = _gpt_header(d, 1)
    (cur, alt, first, last) = struct.unpack('<QQQQ', h[24:56])
    ent_lba, n, esz = struct.unpack('<QII', h[72:88])
    parts = []
    for i in range(n):
        o = ent_lba * SECTOR + i * esz
        e = d[o:o + esz]
        if len(e) < 128 or e[:16] == b'\0' * 16:
            continue
        s, en = struct.unpack('<QQ', e[32:48])
        name = e[56:128].decode('utf-16-le').rstrip('\0')
        parts.append({'name': name, 'start': s, 'sectors': en - s + 1,
                      'offset': s * SECTOR, 'bytes': (en - s + 1) * SECTOR})
    return {'alt_lba': alt, 'disk_bytes': (alt + 1) * SECTOR, 'entries_lba': ent_lba,
            'entries': n, 'entry_size': esz, 'partitions': parts}


def gpt_backup(pgpt, out):
    d = bytearray(open(pgpt, 'rb').read())
    h = bytearray(_gpt_header(d, 1))
    hsize = struct.unpack('<I', h[12:16])[0]
    cur, alt = struct.unpack('<QQ', h[24:40])
    ent_lba, n, esz = struct.unpack('<QII', h[72:88])
    ents = bytes(d[ent_lba * SECTOR: ent_lba * SECTOR + n * esz])
    ent_sectors = (n * esz + SECTOR - 1) // SECTOR
    if zlib.crc32(ents) & 0xffffffff != struct.unpack('<I', h[88:92])[0]:
        raise SystemExit('CRC записей GPT не совпадает: файл повреждён')
    # вторичная GPT: записи разделов, затем заголовок в последнем секторе диска
    struct.pack_into('<QQ', h, 24, alt, cur)
    struct.pack_into('<Q', h, 72, alt - ent_sectors)
    struct.pack_into('<I', h, 16, 0)
    struct.pack_into('<I', h, 16, zlib.crc32(bytes(h[:hsize])) & 0xffffffff)
    blob = ents.ljust(ent_sectors * SECTOR, b'\0') + bytes(h).ljust(SECTOR, b'\0')
    open(out, 'wb').write(blob)
    return {'offset': (alt - ent_sectors) * SECTOR, 'length': len(blob)}


# ---------------- boot.img ----------------
def _boot_split(d):
    if d[:8] != b'ANDROID!':
        raise SystemExit('это не Android boot image')
    _, ks, ka, rs, ra, ss, sa, tags, ps = struct.unpack('<8sIIIIIIII', d[:40])
    ko = ps
    ro = ko + (ks + ps - 1) // ps * ps
    so = ro + (rs + ps - 1) // ps * ps
    return ps, d[ko:ko + ks], d[ro:ro + rs], d[so:so + ss], ss


def _cpio_entries(raw):
    ents, p = [], 0
    while True:
        if raw[p:p + 6] != b'070701':
            raise SystemExit('ramdisk: не формат newc cpio')
        f = [int(raw[p + 6 + 8 * i: p + 14 + 8 * i], 16) for i in range(13)]
        nsz, fsz = f[11], f[6]
        name = raw[p + 110: p + 110 + nsz - 1]
        dend = ((p + 110 + nsz + 3) & ~3) + fsz
        end = (dend + 3) & ~3
        if name == b'TRAILER!!!':
            return ents
        ents.append((name, raw[p:end]))
        p = end


def _newc(name, data, mode, ino):
    hdr = '070701' + ''.join('%08X' % v for v in (ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name) + 1, 0))
    b = hdr.encode() + name + b'\0'
    b += b'\0' * ((4 - len(b) % 4) % 4) + data
    return b + b'\0' * ((4 - len(b) % 4) % 4)


def _boot_write(d, ents, out):
    """Собрать boot image заново с новым ramdisk (ядро и заголовок — от исходного)."""
    ps, kern, rd, second, ss = _boot_split(d)
    body = b''.join(e[1] for e in ents) + _newc(b'TRAILER!!!', b'', 0, 0)
    body += b'\0' * ((512 - len(body) % 512) % 512)
    nrd = gzip.compress(body, 9, mtime=0)
    pad = lambda b: b + b'\0' * ((ps - len(b) % ps) % ps)
    hdr = bytearray(d[:ps])
    struct.pack_into('<I', hdr, 16, len(nrd))
    sha = hashlib.sha1()
    for blob in (kern, nrd, second):
        sha.update(blob); sha.update(struct.pack('<I', len(blob)))
    hdr[576:608] = sha.digest().ljust(32, b'\0')
    img = bytes(hdr) + pad(kern) + pad(nrd) + (pad(second) if ss else b'')
    open(out, 'wb').write(img)


def _cpio_data(raw):
    nsz, fsz = int(raw[94:102], 16), int(raw[54:62], 16)
    o = (110 + nsz + 3) & ~3
    return raw[o:o + fsz], int(raw[14:22], 16)


def boot_key(mode, src, out, keyfile=None):
    d = open(src, 'rb').read()
    _, _, rd, _, _ = _boot_split(d)
    ents = [e for e in _cpio_entries(gzip.decompress(rd)) if e[0] != b'adb_keys']
    if mode == 'inject':
        key = open(keyfile, 'rb').read().strip() + b'\n'
        ents.append((b'adb_keys', _newc(b'adb_keys', key, 0o100644, 0x7fff0001)))
    _boot_write(d, ents, out)
    return boot_info(out)


# заводские значения из стоковых ядер P2 (оригинальный дамп аппарата и «ton»);
# ядро p2UNLOCK их ослабляет: adb работает от root без подтверждения
STOCK_PROPS = {b'ro.adb.secure': b'1', b'ro.secure': b'1', b'security.perf_harden': b'1',
               b'ro.allow.mock.location': b'0', b'ro.debuggable': b'0'}


def boot_unroot(src, out):
    """Убрать Magisk по его собственной копии (.backup) и вернуть заводские настройки безопасности.
    Ядро (kernel) не меняется — меняется только ramdisk."""
    import lzma
    d = open(src, 'rb').read()
    _, _, rd, _, _ = _boot_split(d)
    ents = _cpio_entries(gzip.decompress(rd))
    names = {e[0]: e[1] for e in ents}
    if b'.backup/.magisk' not in names:
        raise SystemExit('в ядре нет копии Magisk (.backup/.magisk): убрать root этим способом нельзя')
    rm = set(_cpio_data(names.get(b'.backup/.rmlist', b''))[0].split(b'\0')) if b'.backup/.rmlist' in names else set()
    rm.discard(b'')
    restore = {}
    for n, raw in ents:
        if n.startswith(b'.backup/') and n not in (b'.backup/.magisk', b'.backup/.rmlist'):
            data, mode = _cpio_data(raw)
            orig = n[len(b'.backup/'):]
            if orig.endswith(b'.xz'):
                data, orig = lzma.decompress(data), orig[:-3]
            restore[orig] = (data, mode)
    res, ino = [], 0x7ffe0000
    for n, raw in ents:
        if n == b'.backup' or n.startswith(b'.backup/') or n in rm:
            continue
        if n in restore:
            data, mode = restore.pop(n)
            ino += 1
            raw = _newc(n, data, mode, ino)
        elif n == b'default.prop':
            data, mode = _cpio_data(raw)
            lines = []
            for ln in data.split(b'\n'):
                k = ln.split(b'=', 1)[0]
                lines.append(k + b'=' + STOCK_PROPS[k] if k in STOCK_PROPS else ln)
            ino += 1
            raw = _newc(n, b'\n'.join(lines), mode, ino)
        res.append((n, raw))
    for n, (data, mode) in restore.items():   # файл был удалён Magisk — вернуть
        ino += 1
        res.append((n, _newc(n, data, mode, ino)))
    _boot_write(d, res, out)
    info = boot_info(out)
    if info['magisk'] or any(e[0].startswith(b'overlay.d') for e in res):
        raise SystemExit('после очистки в ramdisk остались файлы Magisk')
    return info


def boot_info(path):
    d = open(path, 'rb').read()
    _, kern, rd, _, _ = _boot_split(d)
    names = [e[0].decode('latin1') for e in _cpio_entries(gzip.decompress(rd))]
    return {'size': len(d), 'adb_keys': 'adb_keys' in names,
            'magisk': any('magisk' in n.lower() for n in names), 'ramdisk_entries': len(names)}


# ---------------- поиск личных данных ----------------
def _ramdisk_of(path):
    """Распакованный ramdisk, если файл — Android boot image; иначе None."""
    with open(path, 'rb') as fh:
        if fh.read(8) != b'ANDROID!':
            return None
    try:
        _, _, rd, _, _ = _boot_split(open(path, 'rb').read())
        return gzip.decompress(rd)
    except Exception:
        return None


def scan(strings_file, files):
    # utf-8-sig: файлы из PowerShell 5.1 и Блокнота начинаются с BOM
    pats = [l.strip() for l in open(strings_file, encoding='utf-8-sig') if l.strip() and not l.startswith('#')]
    needles = []
    for p in pats:
        b = p.encode('utf-8')
        needles += [b, p.encode('utf-16-le')]
    hits = []
    for f in files:
        rd = _ramdisk_of(f)                     # ramdisk ядра сжат — смотрим и внутрь
        if rd is not None:
            for n in needles:
                if n in rd:
                    hits.append((f + ' (ramdisk)', n))
        with open(f, 'rb') as fh:
            prev = b''
            while True:
                chunk = fh.read(16 << 20)
                if not chunk:
                    break
                buf = prev + chunk
                for n in needles:
                    if n in buf:
                        hits.append((f, n))
                prev = buf[-256:]
    for f, n in sorted(set(hits)):
        print('НАЙДЕНО', os.path.basename(f), repr(n[:40]))
    return 3 if hits else 0


def serial(path):
    d = open(path, 'rb').read()
    m = re.findall(rb'(?<![A-Z0-9])[PV]B[0-9A-Z]{11}(?![A-Z0-9])', d)
    return sorted(set(x.decode() for x in m))


# ---------------- proinfo: серийник ----------------
SERIAL_RE = re.compile(rb'^[PV]B[0-9A-Z]{11}$')
PROINFO_SIZE = 3 * 1024 * 1024


def _check_proinfo(d):
    if len(d) != PROINFO_SIZE or b'B1691_' not in d:
        raise SystemExit('это не proinfo Sunmi P2 (нужен файл раздела 3 МБ с меткой прошивки B1691_)')


def proinfo_template(src, out):
    d = bytearray(open(src, 'rb').read())
    _check_proinfo(d)
    cur = bytes(d[:13])
    if not (SERIAL_RE.match(cur) or cur == b'\0' * 13):
        raise SystemExit('в начале proinfo нет серийника вида PB/VB + 11 символов — это не proinfo P2?')
    d[:13] = b'\0' * 13
    if re.search(rb'(?<![A-Z0-9])[PV]B[0-9A-Z]{11}(?![A-Z0-9])', bytes(d)):
        raise SystemExit('в proinfo есть ещё одна копия серийника — шаблон не сделан')
    open(out, 'wb').write(bytes(d))
    return {'template': out, 'removed': cur.decode('latin1')}


def proinfo_serial(src, out, serial):
    sb = serial.strip().upper().encode('ascii')
    if not SERIAL_RE.match(sb):
        raise SystemExit('серийник должен быть вида PB + 11 букв/цифр (13 символов), например PB12345A67890')
    d = bytearray(open(src, 'rb').read())
    _check_proinfo(d)
    cur = bytes(d[:13])
    if not (SERIAL_RE.match(cur) or cur == b'\0' * 13):
        raise SystemExit('в начале файла нет места под серийник — это не proinfo P2 и не шаблон')
    d[:13] = sb
    open(out, 'wb').write(bytes(d))
    return {'proinfo': out, 'serial': sb.decode()}


# ---------------- упаковка релиза ----------------
def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for c in iter(lambda: f.read(8 << 20), b''):
            h.update(c)
    return h.hexdigest()


def pack(src, out):
    os.makedirs(out, exist_ok=True)
    files = []
    for name in sorted(os.listdir(src)):
        p = os.path.join(src, name)
        if not os.path.isfile(p) or not re.search(r'\.(bin|img)$', name):
            continue
        gz = os.path.join(out, name + '.gz')
        with open(p, 'rb') as fi, open(gz, 'wb') as raw, gzip.GzipFile(filename='', mode='wb', compresslevel=6, fileobj=raw, mtime=0) as fo:
            for c in iter(lambda: fi.read(8 << 20), b''):
                fo.write(c)
        files.append({'file': name, 'bytes': os.path.getsize(p), 'sha256': sha256_file(p),
                      'gz': name + '.gz', 'gz_bytes': os.path.getsize(gz), 'gz_sha256': sha256_file(gz)})
        print('упакован', name, os.path.getsize(p), '->', os.path.getsize(gz))
    return files


def unpack(manifest, gzdir, out):
    m = json.load(open(manifest, encoding='utf-8-sig'))
    os.makedirs(out, exist_ok=True)
    for f in m['files']:
        dst = os.path.join(out, f['file'])
        if os.path.exists(dst) and os.path.getsize(dst) == f['bytes'] and sha256_file(dst) == f['sha256']:
            print('уже есть', f['file']); continue
        src = os.path.join(gzdir, f['gz'])
        if sha256_file(src) != f['gz_sha256']:
            raise SystemExit('повреждён архив ' + f['gz'] + ': скачайте его заново')
        with gzip.open(src, 'rb') as fi, open(dst + '.part', 'wb') as fo:
            for c in iter(lambda: fi.read(8 << 20), b''):
                fo.write(c)
        if sha256_file(dst + '.part') != f['sha256']:
            raise SystemExit('после распаковки не совпала контрольная сумма ' + f['file'])
        os.replace(dst + '.part', dst)
        print('распакован', f['file'])


def main(a):
    if not a:
        print(__doc__); return 1
    c = a[0]
    if c == 'gpt-list':
        print(json.dumps(gpt_parse(a[1]), ensure_ascii=False, indent=1))
    elif c == 'gpt-backup':
        print(json.dumps(gpt_backup(a[1], a[2])))
    elif c == 'boot-key':
        print(json.dumps(boot_key(a[1], a[2], a[3], a[4] if len(a) > 4 else None)))
    elif c == 'boot-unroot':
        print(json.dumps(boot_unroot(a[1], a[2])))
    elif c == 'boot-info':
        print(json.dumps(boot_info(a[1])))
    elif c == 'scan':
        return scan(a[1], a[2:])
    elif c == 'serial':
        print('\n'.join(serial(a[1])))
    elif c == 'proinfo-template':
        print(json.dumps(proinfo_template(a[1], a[2]), ensure_ascii=False))
    elif c == 'proinfo-serial':
        print(json.dumps(proinfo_serial(a[1], a[2], a[3]), ensure_ascii=False))
    elif c == 'pack':
        files = pack(a[1], a[2])
        json.dump({'files': files}, open(os.path.join(a[2], 'files.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    elif c == 'unpack':
        unpack(a[1], a[2], a[3])
    else:
        print(__doc__); return 1
    return 0


if __name__ == '__main__':
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding='utf-8')
        except Exception:
            pass
    sys.exit(main(sys.argv[1:]))
