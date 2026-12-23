// t_pool_loop.py 的 GPU 一侧，用法：t_pool_loop_run <.metal> <旧核> <新核>。造随机池表（布局见 nvn_mtl.m gmem_map：每项 8 字 = 起点、终点、偏移、粗查提示、通知位 + 1；第 0 项的偏移两字放位图地址；
//   未常驻的项终点 = 起点、偏移两字放真终点），两个核查同一批地址，打印：返回值不同的个数、位图不同的表数、命中数、落空数、置了新位的表数
#import <Metal/Metal.h>
#include <stdio.h>
enum { E = 8192, N = 1 << 18, ROUNDS = 12, BITS = 8192 };
static uint64_t r64(void) { return ((uint64_t)random() << 33) ^ ((uint64_t)random() << 13) ^ (uint64_t)random(); }
int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 4) return 2;
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); MTLCompileOptions *o = [MTLCompileOptions new]; o.languageVersion = MTLLanguageVersion3_1; NSError *e = nil;
    id<MTLLibrary> L = [d newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil] options:o error:&e];
    if (!L) { printf("LIB %s\n", e.localizedDescription.UTF8String); return 1; }
    id<MTLComputePipelineState> P[2]; id<MTLBuffer> R[2], M[2];
    for (int k = 0; k < 2; k++) {
        P[k] = [d newComputePipelineStateWithFunction:[L newFunctionWithName:@(argv[2 + k])] error:&e]; if (!P[k]) { printf("PSO %s\n", e.localizedDescription.UTF8String); return 1; }
        R[k] = [d newBufferWithLength:N * 4 options:0]; M[k] = [d newBufferWithLength:BITS options:0];
    }
    const uint32_t size = E * 32; id<MTLCommandQueue> Q = [d newCommandQueue]; id<MTLBuffer> T = [d newBufferWithLength:size options:0], A = [d newBufferWithLength:N * 8 options:0];
    long bad = 0, bits = 0, hit = 0, miss = 0, set = 0; uint8_t was[BITS]; srandom(7);
    for (int round = 0; round < ROUNDS; round++) {
        uint32_t *t = T.contents; memset(t, 0, size); for (int k = 1; k < E; k++) t[k * 8] = t[k * 8 + 1] = ~0u;
        const int n = round == 0 ? 1 : round == 1 ? E : 2 + (int)(random() % (E - 2)); uint64_t a = round % 3 == 2 ? (1ull << 40) - (1ull << 30) : (1ull << 32) - (64ull << 20);
        for (int k = 1; k < n; k++) {
            if (random() % 3 == 0) a += r64() % (8ull << 20) & ~255ull;
            const uint64_t lo = a, hi = lo + 256 + (r64() % (random() % 4 ? 1ull << 20 : 9ull << 20) & ~255ull); const int cold = random() % 3 == 0;
            const uint64_t end = cold ? lo : hi, delta = cold ? hi : r64(); memcpy(t + k * 8, &lo, 8); memcpy(t + k * 8 + 2, &end, 8); memcpy(t + k * 8 + 4, &delta, 8);
            t[k * 8 + 7] = random() % 3 ? 1 + (uint32_t)(random() % (BITS * 8)) : 0; a = hi;
            for (uint64_t c = (lo + (1 << 21) - 1) >> 21; c < hi >> 21 && c < 1ull << 19; c++) t[c % E * 8 + 6] = (uint32_t)(c << 13 | (uint64_t)k);
        }
        uint64_t *q = A.contents;
        for (int i = 0; i < N; i++) {
            const int k = (int)(random() % n); uint64_t s, v; memcpy(&s, t + k * 8, 8);
            switch (random() % 5) { case 0: v = s; break; case 1: v = s - 1; break; case 2: memcpy(&v, t + k * 8 + (random() % 2 ? 2 : 4), 8); v -= (uint64_t)(random() % 2); break;
                case 3: v = s + r64() % (9ull << 20); break; default: v = r64() % (1ull << (33 + random() % 10)); }
            q[i] = v;
        }
        for (int i = 0; i < BITS; i++) was[i] = (uint8_t)(random() & random() & random());
        for (int k = 0; k < 2; k++) {
            memcpy(M[k].contents, was, BITS); const uint64_t g = M[k].gpuAddress; memcpy(t + 4, &g, 8);
            id<MTLCommandBuffer> c = [Q commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder]; [x setComputePipelineState:P[k]]; [x setBuffer:T offset:0 atIndex:0]; [x setBytes:&size length:4 atIndex:1];
            [x setBuffer:A offset:0 atIndex:2]; [x setBuffer:R[k] offset:0 atIndex:3]; [x useResource:M[k] usage:MTLResourceUsageRead | MTLResourceUsageWrite];
            [x dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [x endEncoding]; [c commit]; [c waitUntilCompleted];
            if (c.error) { printf("GPU %s\n", c.error.localizedDescription.UTF8String); return 1; }
        }
        const int32_t *x = R[0].contents, *y = R[1].contents; for (int i = 0; i < N; i++) { bad += x[i] != y[i]; hit += x[i] > 0; miss += x[i] < 0; }
        bits += memcmp(M[0].contents, M[1].contents, BITS) != 0; set += memcmp(was, M[0].contents, BITS) != 0;
    }
    printf("%ld %ld %ld %ld %ld\n", bad, bits, hit, miss, set); return 0;
}}
