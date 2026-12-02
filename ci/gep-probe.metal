#include <metal_stdlib>
using namespace metal;

kernel void read_relative(device const uint *source [[buffer(0)]],
                          device uint *output [[buffer(1)]],
                          constant int &offset [[buffer(2)]],
                          uint id [[thread_position_in_grid]]) {
    output[id] = source[offset + int(id)];
}

kernel void read_wide_byte(device const uchar *source [[buffer(0)]],
                           device uint *output [[buffer(1)]],
                           constant long &offset [[buffer(2)]],
                           uint id [[thread_position_in_grid]]) {
    output[id] = source[offset + long(id)];
}
