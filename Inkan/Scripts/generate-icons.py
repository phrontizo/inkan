#!/usr/bin/env python3
"""Generate Inkan app icons — dark background with vermillion seal."""
import struct
import zlib
import os
import math

def create_png(width, height, pixels):
    """Create a PNG file from RGBA pixel data."""
    def chunk(chunk_type, data):
        c = chunk_type + data
        return struct.pack('>I', len(data)) + c + struct.pack('>I', zlib.crc32(c) & 0xffffffff)

    raw = b''
    for y in range(height):
        raw += b'\x00'  # filter: none
        for x in range(width):
            idx = (y * width + x) * 4
            raw += pixels[idx:idx+4]

    return (b'\x89PNG\r\n\x1a\n' +
            chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(raw)) +
            chunk(b'IEND', b''))

def draw_icon(size):
    """Draw the Inkan seal icon at the given size."""
    pixels = bytearray(size * size * 4)
    bg = (0x1a, 0x1a, 0x1a, 0xff)       # #1a1a1a
    seal = (0xc0, 0x39, 0x2b, 0xff)      # #c0392b

    cx, cy = size / 2, size / 2
    outer_r = size * 0.42
    inner_r = size * 0.34
    ring_w = size * 0.025

    for y in range(size):
        for x in range(size):
            idx = (y * size + x) * 4
            dx = x - cx
            dy = y - cy
            dist = math.sqrt(dx * dx + dy * dy)

            # Default: background
            r, g, b, a = bg

            # Outer ring
            if abs(dist - outer_r) < ring_w:
                r, g, b, a = seal

            # Inner ring
            if abs(dist - inner_r) < ring_w * 0.7:
                r, g, b, a = seal

            # Kanji 印 — simplified geometric approximation
            # Draw a stylized seal mark in the center
            nx = (x - cx) / (size * 0.25)  # normalize to -1..1 within seal area
            ny = (y - cy) / (size * 0.25)

            if dist < inner_r - ring_w:
                # Left vertical stroke of 印
                if -0.55 < nx < -0.25 and -0.5 < ny < 0.5:
                    r, g, b, a = seal
                # Right vertical stroke
                if 0.15 < nx < 0.45 and -0.5 < ny < 0.6:
                    r, g, b, a = seal
                # Top horizontal stroke
                if -0.55 < nx < 0.45 and -0.5 < ny < -0.25:
                    r, g, b, a = seal
                # Middle horizontal stroke
                if -0.55 < nx < 0.15 and -0.1 < ny < 0.1:
                    r, g, b, a = seal
                # Bottom-left hook
                if -0.55 < nx < -0.05 and 0.25 < ny < 0.5:
                    r, g, b, a = seal
                # Right bottom serif
                if 0.45 < nx < 0.65 and 0.3 < ny < 0.6:
                    r, g, b, a = seal

            pixels[idx] = r
            pixels[idx+1] = g
            pixels[idx+2] = b
            pixels[idx+3] = a

    return bytes(pixels)

# Generate icons at required sizes for iOS 7 on iPhone
output_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'build', 'icons')
os.makedirs(output_dir, exist_ok=True)

sizes = {
    'Icon.png': 57,
    'Icon@2x.png': 114,
    'Icon-60@2x.png': 120,
}

for name, size in sizes.items():
    pixels = draw_icon(size)
    png = create_png(size, size, pixels)
    path = os.path.join(output_dir, name)
    with open(path, 'wb') as f:
        f.write(png)
    print(f"Generated {name} ({size}x{size})")

print(f"\nIcons in: {output_dir}")
