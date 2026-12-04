#!/usr/bin/env python3
"""mkdisk.py - make a SCSI disk image with a Sun disk label for sun2_sim.

    mkdisk.py disk.img [miniroot-image [bootsd]]

The disk has 1000 cylinders of 8 heads and 17 sectors (68 MB).
Partition a is 300 cylinders at the start, b (swap) the next 200, g the
rest, c the whole disk.  If a miniroot image is given (file 6 of a SunOS
boot tape) it is copied to the start of partition b, which is what the
standalone "copy" program does during a real installation.

With a boot block as well (usr/mdec/bootsd, from the "usr" tar file of
the distribution) the miniroot goes to partition a instead and the boot
block to its sectors 1-15, as installboot does.  The PROM then boots
that disk by itself: sd(0,0,0) -> bootsd -> /boot -> /vmunix.
"""
import struct
import sys

NCYL, NHEAD, NSECT = 1000, 8, 17
SPC = NHEAD * NSECT
PARTS = {0: (0, 300), 1: (300, 200), 2: (0, NCYL), 6: (500, NCYL - 500)}


def label():
    lab = bytearray(512)
    text = b'sun2_sim disk cyl %d alt 0 hd %d sec %d' % (NCYL, NHEAD, NSECT)
    lab[0:len(text)] = text
    struct.pack_into('>H', lab, 430, 1)             # interleave
    struct.pack_into('>HHHH', lab, 432, NCYL, 0, NHEAD, NSECT)
    for p, (cyl, ncyl) in PARTS.items():
        struct.pack_into('>ii', lab, 444 + 8 * p, cyl, ncyl * SPC)
    struct.pack_into('>H', lab, 508, 0xDABE)
    ck = 0
    for i in range(0, 510, 2):
        ck ^= struct.unpack_from('>H', lab, i)[0]
    struct.pack_into('>H', lab, 510, ck)
    return lab


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    with open(sys.argv[1], 'wb') as f:
        f.truncate(NCYL * SPC * 512)
        f.write(label())
        if len(sys.argv) > 3:
            f.seek(PARTS[0][0] * SPC * 512)
            f.write(open(sys.argv[2], 'rb').read())
            boot = open(sys.argv[3], 'rb').read()
            if len(boot) > 15 * 512:
                sys.exit('boot block is more than 15 sectors')
            f.seek(PARTS[0][0] * SPC * 512 + 512)
            f.write(boot.ljust(15 * 512, b'\0'))
            f.seek(0)
            f.write(label())            # sector 0 of partition a
        elif len(sys.argv) > 2:
            f.seek(PARTS[1][0] * SPC * 512)
            f.write(open(sys.argv[2], 'rb').read())


if __name__ == '__main__':
    main()
