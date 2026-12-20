#!/usr/bin/env python3
"""Bit-accurate golden model of the lossless compressor pipeline.

Mirrors hw/rtl/dpcm_1d.sv -> hw/rtl/golomb_rice_encoder.sv -> hw/rtl/bit_packer.sv
(MSB-first 32-bit word packing). Pure Python, no third-party dependencies.

Subcommands:
  generate   build test vectors (input_frame.hex, expected_compressed.hex)
  check      compare two word dumps
  bench      report entropy / code-length statistics for a frame
"""

import argparse
import math
import os
import sys

# Must match lossless_compressor_top.sv defaults.
PIXEL_WIDTH = 14
K = 3
Q_LIMIT = 16
OUT_WIDTH = 32


def generate_pattern(width, height, kind="gradient"):
    """Build a RAW14 test frame as a flat list of ints."""
    if kind == "constant":
        return [8192] * (width * height)

    if kind == "noise":
        # Deterministic LCG so vectors are reproducible across machines.
        state = 0x2545F491
        frame = []
        for _ in range(width * height):
            state = (1103515245 * state + 12345) & 0x7FFFFFFF
            frame.append((state >> 8) & 0x3FFF)
        return frame

    if kind == "gradient":
        # Diagonal gradient 0..100 C with a hot spot, RAW14 = T / 100 * 16383.
        # Exact integer arithmetic: T(x, y) = 80 * x / (w-1) + 20 * y / (h-1) [C],
        # so raw = round(16383 * T / 100) without any floating point.
        wd = max(width - 1, 1)
        hd = max(height - 1, 1)
        den = wd * hd * 100
        frame = []
        for y in range(height):
            base_num = 16383 * 20 * y * wd
            for x in range(width):
                if height > 100 and width > 200 and 95 <= y < 145 and 115 <= x < 165:
                    num = 16383 * 85 * wd * hd       # hot spot at 85.00 C
                else:
                    num = 16383 * 80 * x * hd + base_num
                frame.append((num + den // 2) // den)
        return frame

    raise ValueError("unknown pattern: %s" % kind)


def zigzag(delta):
    """Signed delta -> unsigned N, identical to the RTL shift/xor."""
    return (delta << 1) if delta >= 0 else ((-delta << 1) - 1)


def code_length(n, k):
    """Code length in bits for zigzag value n (escape included)."""
    q = n >> k
    if q >= Q_LIMIT:
        return Q_LIMIT + PIXEL_WIDTH + 1
    return q + 1 + k


def encode(frame, width, height, k=K, q_limit=Q_LIMIT, pixel_width=PIXEL_WIDTH):
    """Encode a RAW14 frame into MSB-first 32-bit words."""
    mask_pix = (1 << pixel_width) - 1
    mask_k = (1 << k) - 1
    mask_n = (1 << (pixel_width + 1)) - 1
    esc_prefix = ((1 << q_limit) - 1) << (pixel_width + 1)
    esc_len = q_limit + pixel_width + 1

    words = []
    acc = 0
    acc_bits = 0

    for y in range(height):
        base = y * width
        prev = frame[base] & mask_pix
        acc = (acc << pixel_width) | prev
        acc_bits += pixel_width
        while acc_bits >= OUT_WIDTH:
            acc_bits -= OUT_WIDTH
            words.append((acc >> acc_bits) & 0xFFFFFFFF)
            acc &= (1 << acc_bits) - 1

        for x in range(1, width):
            cur = frame[base + x] & mask_pix
            n = zigzag(cur - prev)
            prev = cur

            q = n >> k
            if q >= q_limit:
                code = esc_prefix | (n & mask_n)
                length = esc_len
            else:
                code = (((1 << q) - 1) << 1 << k) | (n & mask_k)
                length = q + 1 + k

            acc = (acc << length) | code
            acc_bits += length
            while acc_bits >= OUT_WIDTH:
                acc_bits -= OUT_WIDTH
                words.append((acc >> acc_bits) & 0xFFFFFFFF)
                acc &= (1 << acc_bits) - 1

    if acc_bits > 0:
        words.append((acc << (OUT_WIDTH - acc_bits)) & 0xFFFFFFFF)
    return words


def decode(words, width, height, k=K, q_limit=Q_LIMIT, pixel_width=PIXEL_WIDTH):
    """Decode 32-bit words back into a RAW14 frame."""
    mask_pix = (1 << pixel_width) - 1
    mask_k = (1 << k) - 1
    mask_n = (1 << (pixel_width + 1)) - 1

    frame = [0] * (width * height)
    idx = 0
    n_words = len(words)
    buf = 0
    nbits = 0

    def read_bits(n):
        nonlocal idx, buf, nbits
        while nbits < n:
            if idx >= n_words:
                raise ValueError("unexpected end of compressed stream")
            buf = (buf << OUT_WIDTH) | words[idx]
            nbits += OUT_WIDTH
            idx += 1
        nbits -= n
        val = (buf >> nbits) & ((1 << n) - 1)
        buf &= (1 << nbits) - 1
        return val

    for y in range(height):
        base = y * width
        prev = read_bits(pixel_width) & mask_pix
        frame[base] = prev
        for x in range(1, width):
            q = 0
            while q < q_limit and read_bits(1) == 1:
                q += 1
            if q == q_limit:
                n = read_bits(pixel_width + 1) & mask_n
            else:
                n = (q << k) | (read_bits(k) & mask_k)
            delta = (n >> 1) ^ -(n & 1)
            prev = (prev + delta) & mask_pix
            frame[base + x] = prev
    return frame


def entropy_bits(values):
    """Empirical zero-order entropy in bits per symbol."""
    counts = {}
    for v in values:
        counts[v] = counts.get(v, 0) + 1
    total = float(len(values))
    h = 0.0
    for c in counts.values():
        p = c / total
        h -= p * math.log2(p)
    return h


def read_hex_words(path):
    with open(path) as f:
        return [int(line, 16) for line in f if line.strip()]


def read_hex_pixels(path):
    return read_hex_words(path)


def write_hex(path, values, digits):
    fmt = "%0" + str(digits) + "x\n"
    with open(path, "w") as f:
        for v in values:
            f.write(fmt % v)


def statistics(frame, words, width, height, fps=50):
    orig_bytes = width * height * 2
    comp_bytes = len(words) * 4
    bits = len(words) * OUT_WIDTH
    px = width * height
    deltas = []
    for y in range(height):
        base = y * width
        prev = frame[base]
        for x in range(1, width):
            deltas.append(zigzag(frame[base + x] - prev))
            prev = frame[base + x]
    return {
        "orig_bytes": orig_bytes,
        "comp_bytes": comp_bytes,
        "bits_per_pixel": bits / px,
        "cr": orig_bytes / comp_bytes,
        "mbit_per_s": bits * fps / 1e6,
        "entropy_raw": entropy_bits(frame),
        "entropy_delta": entropy_bits(deltas),
        "mean_abs_delta": sum(abs(d) for d in deltas) / len(deltas),
        "mean_zigzag": sum(deltas) / len(deltas),
    }


def cmd_generate(args):
    frame = generate_pattern(args.width, args.height, args.pattern)
    os.makedirs(args.out_dir, exist_ok=True)

    in_path = os.path.join(args.out_dir, "input_frame.hex")
    exp_path = os.path.join(args.out_dir, "expected_compressed.hex")

    words = encode(frame, args.width, args.height, k=args.k)
    write_hex(in_path, frame, 4)
    write_hex(exp_path, words, 8)

    st = statistics(frame, words, args.width, args.height)
    print("frame     : %dx%d, pattern=%s, RAW14" % (args.width, args.height, args.pattern))
    print("input     : %s (%d pixels)" % (in_path, len(frame)))
    print("expected  : %s (%d words)" % (exp_path, len(words)))
    print("size      : %d -> %d bytes, CR = %.2f:1, %.2f bit/px"
          % (st["orig_bytes"], st["comp_bytes"], st["cr"], st["bits_per_pixel"]))
    print("stream    : %.1f Mbit/s at 50 fps" % st["mbit_per_s"])


def cmd_check(args):
    a = read_hex_words(args.actual)
    e = read_hex_words(args.expected)
    if a == e:
        print("PASS: %d words identical to the golden model" % len(a))
        return 0
    print("FAIL: actual=%d words, expected=%d words" % (len(a), len(e)))
    for i, (wa, we) in enumerate(zip(a, e)):
        if wa != we:
            print("first mismatch at word #%d: actual=0x%08x golden=0x%08x" % (i, wa, we))
            break
    return 1


def cmd_bench(args):
    if args.frame:
        frame = read_hex_pixels(args.frame)
        if len(frame) != args.width * args.height:
            sys.exit("frame size %d != %d" % (len(frame), args.width * args.height))
    else:
        frame = generate_pattern(args.width, args.height, args.pattern)

    words = encode(frame, args.width, args.height, k=args.k)
    st = statistics(frame, words, args.width, args.height)

    print("frame     : %dx%d" % (args.width, args.height))
    print("entropy   : raw = %.3f bit/px, 1D DPCM delta = %.3f bit/px"
          % (st["entropy_raw"], st["entropy_delta"]))
    print("delta     : mean |zigzag| = %.2f, mean zigzag = %.2f"
          % (st["mean_abs_delta"], st["mean_zigzag"]))
    print("stream    : CR = %.2f:1, %.2f bit/px, %.1f Mbit/s at 50 fps"
          % (st["cr"], st["bits_per_pixel"], st["mbit_per_s"]))
    print("")
    print(" k    mean code length [bit/px]")
    for k in range(0, 8):
        w = encode(frame, args.width, args.height, k=k)
        print(" %d    %.3f" % (k, len(w) * OUT_WIDTH / (args.width * args.height)))
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add_common(p):
        p.add_argument("--width", type=int, default=1920)
        p.add_argument("--height", type=int, default=1080)

    g = sub.add_parser("generate", help="build test vectors")
    add_common(g)
    g.add_argument("--pattern", default="gradient",
                   choices=["gradient", "noise", "constant"])
    g.add_argument("--k", type=int, default=K)
    g.add_argument("--out-dir", default="build")
    g.set_defaults(func=cmd_generate)

    c = sub.add_parser("check", help="compare actual vs expected word dump")
    c.add_argument("--actual", default="actual_compressed.hex")
    c.add_argument("--expected", default="expected_compressed.hex")
    c.set_defaults(func=cmd_check)

    b = sub.add_parser("bench", help="entropy and code-length statistics")
    add_common(b)
    b.add_argument("--pattern", default="gradient",
                   choices=["gradient", "noise", "constant"])
    b.add_argument("--frame", default=None, help="RAW14 hex dump, one pixel per line")
    b.add_argument("--k", type=int, default=K)
    b.set_defaults(func=cmd_bench)

    args = ap.parse_args()
    return args.func(args) or 0


if __name__ == "__main__":
    sys.exit(main())
