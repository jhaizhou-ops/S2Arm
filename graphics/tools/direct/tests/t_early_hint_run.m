// t_early_hint.py 的 GPU 一侧，用法：t_early_hint_run <.metal> <函数名前缀>。打印四个值：
//   先把深度清成 0、画 z = 0.25（Less，全被挡住）：main0 / main0_late 有没有置提示位；
//   再把深度清成 1、画 z = 0.25 且 alpha 测试（S2A_AT = 5，alpha 0 > 参考值 0.5 不成立）全丢：main0_late / main0 之后的深度
#import <Metal/Metal.h>
#include <stdio.h>
int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 3) return 2;
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); MTLCompileOptions *o = [MTLCompileOptions new]; o.languageVersion = MTLLanguageVersion3_1; NSError *e = nil;
    id<MTLLibrary> L = [d newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil] options:o error:&e];
    id<MTLLibrary> V = [d newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\nvertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0.25, 1.0); }" options:o error:nil];
    if (!L || !V) { printf("LIB %s\n", e.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> c = [d newTextureWithDescriptor:td]; td.pixelFormat = MTLPixelFormatDepth32Float; id<MTLTexture> z = [d newTextureWithDescriptor:td];
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new]; dd.depthCompareFunction = MTLCompareFunctionLess; dd.depthWriteEnabled = YES; id<MTLDepthStencilState> ds = [d newDepthStencilStateWithDescriptor:dd];
    id<MTLBuffer> hint = [d newBufferWithLength:4 options:MTLResourceStorageModeShared], out = [d newBufferWithLength:4096 * 4 options:MTLResourceStorageModeShared]; id<MTLCommandQueue> q = [d newCommandQueue];
    struct { uint64_t a, pad; float c[4]; } cb = { hint.gpuAddress, 0, {0, 0, 0, 0} }; float ref = 0.5f;
    for (int k = 0; k < 4; k++) {
        int late = k == 1 || k == 2, at = 5; MTLFunctionConstantValues *cv = [MTLFunctionConstantValues new]; if (k >= 2) [cv setConstantValue:&at type:MTLDataTypeInt atIndex:100];
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new]; pd.vertexFunction = [V newFunctionWithName:@"v"];
        pd.fragmentFunction = [L newFunctionWithName:[NSString stringWithFormat:@"%smain0%s", argv[2], late ? "_late" : ""] constantValues:cv error:&e];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        id<MTLRenderPipelineState> ps = pd.fragmentFunction ? [d newRenderPipelineStateWithDescriptor:pd error:&e] : nil; if (!ps) { printf("PSO %s\n", e.localizedDescription.UTF8String); return 1; }
        *(uint32_t *)hint.contents = 0;
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor new]; rp.colorAttachments[0].texture = c; rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.depthAttachment.texture = z; rp.depthAttachment.loadAction = MTLLoadActionClear; rp.depthAttachment.storeAction = MTLStoreActionStore; rp.depthAttachment.clearDepth = k < 2 ? 0 : 1;
        id<MTLCommandBuffer> b = [q commandBuffer]; id<MTLRenderCommandEncoder> r = [b renderCommandEncoderWithDescriptor:rp];
        [r setRenderPipelineState:ps]; [r setDepthStencilState:ds]; [r useResource:hint usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
        [r setFragmentBytes:&cb length:sizeof cb atIndex:0]; [r setFragmentBytes:&ref length:4 atIndex:(NSUInteger)atoi(argv[3])]; [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [r endEncoding];
        id<MTLBlitCommandEncoder> bl = [b blitCommandEncoder]; [bl copyFromTexture:z sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(16, 16, 1) toBuffer:out destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:4096];
        [bl endEncoding]; [b commit]; [b waitUntilCompleted]; if (b.error) { printf("GPU %s\n", b.error.localizedDescription.UTF8String); return 1; }
        if (k < 2) printf("%u ", *(uint32_t *)hint.contents); else printf("%.2f ", *(float *)out.contents);
    }
    printf("\n"); return 0;
}}
