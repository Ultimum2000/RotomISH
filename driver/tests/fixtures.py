# SPDX-License-Identifier: GPL-2.0-only
"""Generate deterministic HID inputs, without recording any device or serial fields."""
import struct

# Node, ID, feature length, input length, count
for node, rid, feature, size, count in [
    (2,6,317,31,1003), (3,6,289,136,2861), (3,4,289,135,2885),
    (6,7,289,39,2012), (4,4,293,44,2906), (4,3,289,41,2035),
    (4,2,289,37,2017), (6,3,289,35,2852), (6,4,289,35,2016)
]:
    def emit(b):
        print("0 HID hidraw%d %s" % (node, b.hex()))
    for mode, power in [(1,6),(2,2)]:
        b=bytearray(feature)
        b[:5]=bytes([rid, mode, 2, 1, power])
        b[9]=100
        emit(b)
    for i in range(count):
        b=bytearray(size)
        b[:3]=bytes([rid,2,6])
        struct.pack_into("<i", b, 27, 1000*(1+i%25))
        for j in range(31, min(size,43)):
            b[j]=(i*3+j)%256
        emit(b)
