# receive_rgb.py  --  pip install pyserial pillow
# Run on the PC connected to the Basys 3. Press BTNU on the board to send one image.
# Handles format byte 02 = gray8, 03 = RGB565 (2 bytes/pixel), 04 = RGB332 (1 byte/pixel).
import struct, time

PORT, BAUD = "COM5", 9600
RESYNC = 8
SILENCE = 2.0
SYNC = b"\x2d\xd4"
BPP = {2: 1, 3: 2, 4: 1}                      # bytes per pixel for each format code
FMT_NAME = {2: "gray8", 3: "RGB565", 4: "RGB332"}

_T = []
for _i in range(256):
    _c = _i << 8
    for _ in range(8):
        _c = ((_c << 1) ^ 0x1021) & 0xFFFF if _c & 0x8000 else (_c << 1) & 0xFFFF
    _T.append(_c)

def crc16(data, crc=0xFFFF):
    for b in data:
        crc = ((crc << 8) & 0xFFFF) ^ _T[((crc >> 8) ^ b) & 0xFF]
    return crc

def parse_rows(buf, start, row_len, h):
    """Return raw row bytes (bad/missing rows stay zero) and a per-row status string."""
    raw = bytearray(row_len * h)
    status = []
    off = 0
    for y in range(h):
        base = start + y * (row_len + 2)
        found = None
        for s in sorted(range(-RESYNC, RESYNC + 1), key=abs):
            a = base + off + s
            if a < start or a + row_len + 2 > len(buf):
                continue
            if crc16(buf[a:a + row_len]) == int.from_bytes(buf[a + row_len:a + row_len + 2], "big"):
                found = (a, s)
                break
        if found:
            a, s = found
            raw[y * row_len:(y + 1) * row_len] = buf[a:a + row_len]
            off += s
            status.append("o" if s == 0 else "r")
        elif base + off + row_len + 2 > len(buf):
            status.append("-")
        else:
            status.append("x")
    return raw, "".join(status)

def to_image(raw, w, h, fmt):
    from PIL import Image
    if fmt == 2:
        return Image.frombytes("L", (w, h), bytes(raw))
    rgb = bytearray(w * h * 3)
    if fmt == 4:                                   # RGB332: RRRGGGBB
        for i, v in enumerate(raw):
            rgb[3 * i]     = ((v >> 5) & 7) * 255 // 7
            rgb[3 * i + 1] = ((v >> 2) & 7) * 255 // 7
            rgb[3 * i + 2] = (v & 3) * 255 // 3
    else:                                          # RGB565: RRRRRGGG GGGBBBBB
        for i in range(w * h):
            v = (raw[2 * i] << 8) | raw[2 * i + 1]
            rgb[3 * i]     = ((v >> 11) & 31) * 255 // 31
            rgb[3 * i + 1] = ((v >> 5) & 63) * 255 // 63
            rgb[3 * i + 2] = (v & 31) * 255 // 31
    return Image.frombytes("RGB", (w, h), bytes(rgb))

def stamp():
    return time.strftime("%H:%M:%S")

def main():
    import serial

    ser = serial.Serial(PORT, BAUD, timeout=0.1)
    ideal = BAUD / 10.0
    buf = bytearray()
    total = 0
    n_img = 0
    good_rows = all_rows = 0

    state = "idle"
    t_start = t_last_rx = t_report = time.time()
    last_report_bytes = 0
    w = h = fc = fmt = need = row_len = 0
    idle_bytes = 0
    idle_report = time.time()

    print(f"[{stamp()}] Listening on {PORT} at {BAUD} baud (ideal {ideal:.0f} B/s).")
    print("Press BTNU on the board to capture and send an image. Ctrl+C to quit.\n")
    try:
        while True:
            chunk = ser.read(max(1, ser.in_waiting))
            now = time.time()
            if chunk:
                buf += chunk
                total += len(chunk)
                t_last_rx = now
                if state == "idle":
                    idle_bytes += len(chunk)

            if state == "idle":
                if now - idle_report >= 5.0:
                    if idle_bytes:
                        print(f"[{stamp()}] bytes arriving but no valid header yet "
                              f"({idle_bytes} in last 5 s)")
                    idle_bytes = 0
                    idle_report = now

                i = buf.find(SYNC)
                if i < 0:
                    if len(buf) > 1:
                        del buf[:-1]
                    continue
                if len(buf) < i + 10:
                    continue
                hdr = bytes(buf[i + 2:i + 8])
                hcrc = int.from_bytes(buf[i + 8:i + 10], "big")
                w, h, fmt, fc = struct.unpack(">HHBB", hdr)
                if crc16(hdr) != hcrc or fmt not in BPP or not (1 <= w <= 1024 and 1 <= h <= 1024):
                    del buf[:i + 2]
                    continue
                del buf[:i]
                row_len = w * BPP[fmt]
                need = 10 + h * (row_len + 2)
                state = "receiving"
                t_start = t_report = now
                last_report_bytes = 0
                print(f"[{stamp()}] TX STARTED: {w}x{h} {FMT_NAME[fmt]}, frame counter {fc}, "
                      f"expecting {need} bytes (~{need / ideal:.1f} s)")
                continue

            if now - t_report >= 1.0:
                got = len(buf)
                rate = (got - last_report_bytes) / (now - t_report)
                print(f"[{stamp()}] receiving: {min(got, need)}/{need} bytes "
                      f"({100.0 * min(got, need) / need:.0f}%), {rate:.0f} B/s")
                t_report, last_report_bytes = now, got

            complete = len(buf) >= need
            silent = (now - t_last_rx) > SILENCE
            too_long = (now - t_start) > need / ideal * 2 + 3
            if not (complete or silent or too_long):
                continue

            dt = max(t_last_rx - t_start, 1e-6)
            got = min(len(buf), need)
            if complete:
                print(f"[{stamp()}] TX STOPPED: frame complete, {got} bytes in {dt:.1f} s "
                      f"({got / dt:.0f} B/s average)")
            else:
                print(f"[{stamp()}] TX STOPPED EARLY: only {got}/{need} bytes "
                      f"({100.0 * got / need:.0f}%) in {dt:.1f} s")

            raw, status = parse_rows(buf, 10, row_len, h)
            n_ok, n_rec = status.count("o"), status.count("r")
            n_bad, n_miss = status.count("x"), status.count("-")
            n_img += 1
            name = f"image_{n_img:03d}.png"
            to_image(raw, w, h, fmt).save(name)
            good_rows += n_ok + n_rec
            all_rows += h

            print(f"           rows: {n_ok} ok, {n_rec} recovered, {n_bad} bad (CRC fail), "
                  f"{n_miss} missing  (of {h})")
            print(f"           map : {status}   (o ok, r recovered, x bad, - missing)")
            print(f"           saved {name}  ({w}x{h} {FMT_NAME[fmt]}); bad/missing rows are black\n")

            del buf[:min(len(buf), need)]
            state = "idle"
            idle_bytes = 0
            idle_report = now
    except KeyboardInterrupt:
        pass

    print("\n--- summary ---")
    print(f"total bytes received: {total}")
    print(f"images saved: {n_img}")
    if all_rows:
        print(f"good rows: {good_rows}/{all_rows} ({100.0 * good_rows / all_rows:.0f}%)")

if __name__ == "__main__":
    main()
