"""Headless libretro runner: boot a disc in a libretro core, press buttons, save screenshots.

Run under WSL/Linux with the Genesis Plus GX core:
  python3 retro_run.py --core genesis_plus_gx_libretro.so --system DIR --content game.iso \
      --frames 600 --shot 300:a.png --shot 600:b.png --press 400:start:5

DIR must hold the BIOS as bios_CD_E.bin / bios_CD_U.bin / bios_CD_J.bin.
Buttons: b y select start up down left right a x l r (libretro joypad names; on the
Mega Drive pad in Genesis Plus GX: y = A, b = B, a = C). The core reads the pad as one
bitmask (RETRO_DEVICE_ID_JOYPAD_MASK), which is answered too.
"""
import argparse, ctypes as C, struct, sys, zlib

ENV_GET_CAN_DUPE, ENV_SET_PIXEL_FORMAT, ENV_GET_SYSTEM_DIRECTORY = 3, 10, 9
ENV_GET_VARIABLE, ENV_GET_VARIABLE_UPDATE, ENV_GET_LOG_INTERFACE = 15, 17, 27
ENV_GET_SAVE_DIRECTORY = 31
BUTTONS = ['b', 'y', 'select', 'start', 'up', 'down', 'left', 'right', 'a', 'x', 'l', 'r']


class GameInfo(C.Structure):
    _fields_ = [('path', C.c_char_p), ('data', C.c_void_p), ('size', C.c_size_t), ('meta', C.c_char_p)]


class Variable(C.Structure):
    _fields_ = [('key', C.c_char_p), ('value', C.c_char_p)]


ENV_CB = C.CFUNCTYPE(C.c_bool, C.c_uint, C.c_void_p)
VIDEO_CB = C.CFUNCTYPE(None, C.c_void_p, C.c_uint, C.c_uint, C.c_size_t)
AUDIO_CB = C.CFUNCTYPE(None, C.c_int16, C.c_int16)
AUDIO_BATCH_CB = C.CFUNCTYPE(C.c_size_t, C.c_void_p, C.c_size_t)
POLL_CB = C.CFUNCTYPE(None)
STATE_CB = C.CFUNCTYPE(C.c_int16, C.c_uint, C.c_uint, C.c_uint, C.c_uint)
LOG_CB = C.CFUNCTYPE(None, C.c_int, C.c_char_p)  # variadic in C; we print the format only


def png(path, w, h, rgb):
    raw = b''.join(b'\0' + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))
    chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
                           + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--core', required=True)
    ap.add_argument('--system', required=True)
    ap.add_argument('--content', required=True)
    ap.add_argument('--frames', type=int, default=600)
    ap.add_argument('--shot', action='append', default=[], help='FRAME:file.png')
    ap.add_argument('--press', action='append', default=[], help='FRAME:button[:frames]')
    ap.add_argument('--opt', action='append', default=[], help='core option key=value')
    ap.add_argument('--quiet', action='store_true')
    ap.add_argument('--ram', action='append', default=[], help='FRAME:file.bin: dump 68k work RAM (64KB)')
    a = ap.parse_args()

    opts = {k.encode(): v.encode() for k, v in (o.split('=', 1) for o in a.opt)}
    keep = []  # keep C strings alive
    sysdir = C.c_char_p(a.system.encode())
    fmt = [0]
    frame = [None]

    def log(level, msg):
        if not a.quiet and level >= 1:
            sys.stderr.write('[core] ' + msg.decode(errors='replace'))

    log_cb = LOG_CB(log)

    def env(cmd, data):
        if cmd in (ENV_GET_SYSTEM_DIRECTORY, ENV_GET_SAVE_DIRECTORY):
            C.cast(data, C.POINTER(C.c_char_p))[0] = sysdir.value
            return True
        if cmd == ENV_SET_PIXEL_FORMAT:
            fmt[0] = C.cast(data, C.POINTER(C.c_int))[0]
            return True
        if cmd == ENV_GET_CAN_DUPE:
            C.cast(data, C.POINTER(C.c_bool))[0] = True
            return True
        if cmd == ENV_GET_VARIABLE:
            v = C.cast(data, C.POINTER(Variable))[0]
            if v.key in opts:
                s = C.c_char_p(opts[v.key]); keep.append(s)
                C.cast(data, C.POINTER(Variable))[0].value = s.value
                return True
            return False
        if cmd == ENV_GET_VARIABLE_UPDATE:
            C.cast(data, C.POINTER(C.c_bool))[0] = False
            return True
        if cmd == ENV_GET_LOG_INTERFACE:
            C.cast(data, C.POINTER(C.c_void_p))[0] = C.cast(log_cb, C.c_void_p)
            return True
        return False

    def video(data, w, h, pitch):
        if not data:
            return  # duped frame
        buf = C.string_at(data, pitch * h)
        rgb = bytearray(w * h * 3)
        for y in range(h):
            row = buf[y * pitch:y * pitch + w * (2 if fmt[0] == 2 else 4)]
            o = y * w * 3
            if fmt[0] == 2:  # RGB565
                for x, (p,) in enumerate(struct.iter_unpack('<H', row)):
                    rgb[o + x * 3] = (p >> 11) << 3 | p >> 13
                    rgb[o + x * 3 + 1] = (p >> 5 & 63) << 2 | (p >> 9 & 3)
                    rgb[o + x * 3 + 2] = (p & 31) << 3 | (p >> 2 & 7)
            else:  # XRGB8888
                for x in range(w):
                    rgb[o + x * 3:o + x * 3 + 3] = bytes((row[x * 4 + 2], row[x * 4 + 1], row[x * 4]))
        frame[0] = (w, h, bytes(rgb))

    held = set()
    cbs = [ENV_CB(env), VIDEO_CB(lambda d, w, h, p: video(d, w, h, p) if want[0] else None),
           AUDIO_CB(lambda l, r: None), AUDIO_BATCH_CB(lambda d, n: n), POLL_CB(lambda: None),
           STATE_CB(lambda port, dev, idx, bid: 0 if port or dev != 1 else
                    sum(1 << b for b in held) if bid == 256 else (1 if bid in held else 0))]
    want = [False]

    core = C.CDLL(a.core)
    core.retro_set_environment(cbs[0])
    core.retro_set_video_refresh(cbs[1])
    core.retro_set_audio_sample(cbs[2])
    core.retro_set_audio_sample_batch(cbs[3])
    core.retro_set_input_poll(cbs[4])
    core.retro_set_input_state(cbs[5])
    core.retro_init()
    gi = GameInfo(a.content.encode(), None, 0, None)
    core.retro_load_game.restype = C.c_bool
    if not core.retro_load_game(C.byref(gi)):
        sys.exit('retro_load_game failed (missing BIOS?)')

    shots = {}
    for s in a.shot:
        f, p = s.split(':', 1); shots.setdefault(int(f), []).append(p)
    presses = []
    for s in a.press:
        parts = s.split(':'); presses.append((int(parts[0]), BUTTONS.index(parts[1]), int(parts[2]) if len(parts) > 2 else 4))

    for n in range(1, a.frames + 1):
        held.clear()
        for f, b, d in presses:
            if f <= n < f + d:
                held.add(b)
        want[0] = n in shots
        core.retro_run()
        for f, path in [r.split(':', 1) for r in a.ram]:
            if int(f) == n:
                core.retro_get_memory_data.restype = C.c_void_p
                core.retro_get_memory_size.restype = C.c_size_t
                ptr, size = core.retro_get_memory_data(2), core.retro_get_memory_size(2)
                open(path, 'wb').write(C.string_at(ptr, size))
                print('ram', path, size)
        for p in shots.get(n, []):
            if frame[0]:
                png(p, *frame[0])
                print('saved', p, f'{frame[0][0]}x{frame[0][1]}')
    core.retro_unload_game()
    core.retro_deinit()


if __name__ == '__main__':
    main()
