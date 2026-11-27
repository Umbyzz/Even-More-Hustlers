"""Dump a YOMI Hustle .replay file (Godot 3 File.store_var) as JSON.

Usage:
    python tools/replay_dump.py path/to/file.replay > replay.json
    python tools/replay_dump.py path/to/file.replay --turns

--turns prints one line per turn tick with every player's action, which is
the quickest way to see what happened in a 2v2 test match. A manual target
pick shows as "Move>P4".
"""
import struct, sys, json
# Minimal Godot 3 Variant (marshalls.cpp) decoder for File.store_var output.
def dec(b, p):
    t, = struct.unpack_from('<I', b, p); p += 4
    typ = t & 0xFFFF; flag64 = (t >> 16) & 1
    if typ == 0: return None, p
    if typ == 1: v, = struct.unpack_from('<I', b, p); return bool(v), p + 4
    if typ == 2:
        if flag64: v, = struct.unpack_from('<q', b, p); return v, p + 8
        v, = struct.unpack_from('<i', b, p); return v, p + 4
    if typ == 3:
        if flag64: v, = struct.unpack_from('<d', b, p); return v, p + 8
        v, = struct.unpack_from('<f', b, p); return v, p + 4
    if typ == 4:
        n, = struct.unpack_from('<I', b, p); p += 4
        s = b[p:p+n].decode('utf-8', 'replace'); p += n
        p += (4 - n % 4) % 4
        return s, p
    if typ == 5: x, y = struct.unpack_from('<ff', b, p); return [x, y], p + 8
    if typ == 18:
        n, = struct.unpack_from('<I', b, p); p += 4; n &= 0x7FFFFFFF
        d = {}
        for _ in range(n):
            k, p = dec(b, p); v, p = dec(b, p)
            d[str(k)] = v
        return d, p
    if typ == 19:
        n, = struct.unpack_from('<I', b, p); p += 4; n &= 0x7FFFFFFF
        a = []
        for _ in range(n):
            v, p = dec(b, p); a.append(v)
        return a, p
    if typ == 14:  # Color
        return list(struct.unpack_from('<ffff', b, p)), p + 16
    raise ValueError('unsupported variant type %d at %d' % (typ, p - 4))
if __name__ == '__main__':
    b = open(sys.argv[1], 'rb').read()
    v, _ = dec(b, 4)
    if '--turns' in sys.argv:
        frames = v.get('frames', {})
        ids = sorted(k for k in frames if k.isdigit())
        print('characters:', v.get('selected_characters'), 'emh:', v.get('emh'))
        ticks = sorted({int(t) for i in ids for t in frames[i]})
        def cell(inp):
            if not inp:
                return '-'
            s = str(inp.get('action', '-'))
            target = (inp.get('extra') or {}).get('emh_target')
            return s if target is None else '%s>P%s' % (s, target)
        for t in ticks:
            print(t, [cell(frames[i].get(str(t))) for i in ids])
    else:
        json.dump(v, sys.stdout, indent=1, default=str)
