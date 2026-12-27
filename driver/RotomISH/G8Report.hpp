// SPDX-License-Identifier: GPL-2.0-only
#pragma once
// Dec 6 fixture profile. Use only after matching descriptors on the G8.
// Outputs signed raw values in the corresponding Linux IIO channel order.
namespace G8 {
struct Layout { unsigned id, length, count, width; const char *name; };
constexpr Layout reports[] = {
    {6,31,1,4,"als"}, {4,135,3,4,"gyro_3d"}, {6,136,3,4,"accel_3d"},
    {7,39,3,4,"gravity"}, {4,44,4,4,"magn_3d"}, {3,41,3,4,"incli_3d"},
    {2,37,4,2,"dev_rotation"}, {3,35,4,2,"geomagnetic_orientation"},
    {4,35,4,2,"relative_orientation"}
};
inline const Layout *decode(const unsigned char *p, unsigned n, int (&out)[4]) {
    if (!p || n < 3 || p[1]!=2 || p[2]!=6) return nullptr;
    for (const auto &r: reports) {
        if (r.id!=p[0] || r.length!=n || 27+r.width*r.count>n) continue;
        for (unsigned i=0; i<r.count; ++i) {
            // Magnetic heading precedes XYZ on the wire.
            unsigned index = n==44 ? (i+1)%4 : i;
            auto b = p + 27 + index*r.width;
            unsigned bits = b[0] | (unsigned(b[1])<<8);
            if (r.width==4) bits |= (unsigned(b[2])<<16) | (unsigned(b[3])<<24);
            else if (bits & 0x8000) bits |= 0xffff0000U;
            out[i] = static_cast<int>(bits);
        }
        return &r;
    }
    return nullptr;
}
}
