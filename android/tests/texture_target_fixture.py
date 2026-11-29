# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Build a host fixture around the production texture-target dispatch block.

This executes the actual creator's target-selection statements. It does not
claim to exercise Vulkan allocation, upload, or device validation.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def dispatch(source):
    start = source.index('uint32_t target =', source.index('nvn_gpu_rc nvn_gpu_tex_create('))
    switch = source.index('switch (target)', start)
    end = source.index('{', switch) + 1
    depth = 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def fixture(snippet=None):
    code = dispatch((ROOT/'android/native/nvn/backend_vulkan.c').read_text('utf8')) if snippet is None else snippet
    return r'''
#include <stdio.h>
#include <string.h>
#include "nvn_backend.h"
#include <vulkan/vulkan.h>
''' + r'''
static struct { struct { VkPhysicalDeviceFeatures core_features; } *dev; } g;
struct mapped { VkImageType image; VkImageViewType view; uint32_t layers, depth; };
static nvn_gpu_rc fail(nvn_gpu_err *error, int value, const char *why, ...) {
    nvn_gpu_rc r = {value}; (void)error; (void)why; return r;
}
static nvn_gpu_rc plan(const nvn_gpu_tex_desc *d, struct mapped *out) {
    nvn_gpu_err errbuf, *err=&errbuf;
''' + code + r'''
    out->image=itype; out->view=vtype; out->layers=layers; out->depth=depth;
    { nvn_gpu_rc r={NVN_GPU_OK}; return r; }
}
#define CHECK(c) do { if (!(c)) { printf("FAIL target plan line %d: %s\n",__LINE__,#c); failures++; } } while (0)
int main(void) {
    int failures=0;
    struct { VkPhysicalDeviceFeatures core_features; } device;
    memset(&device,0,sizeof device); device.core_features.imageCubeArray=1;
    g.dev=(void *)&device;
    nvn_gpu_tex_desc d; struct mapped m;
    memset(&d,0,sizeof d); d.d.width=16;d.d.height=1;d.d.depth=1;
    d.d.target=NVN_TEXTURE_TARGET_1D;
    nvn_gpu_rc r=plan(&d,&m);
    CHECK(r.code==NVN_GPU_OK && m.image==VK_IMAGE_TYPE_1D && m.view==VK_IMAGE_VIEW_TYPE_1D && m.layers==1 && m.depth==1);
    d.d.height=2;CHECK(plan(&d,&m).code==NVN_GPU_E_ARG);
    d.d.height=1;d.d.depth=2;CHECK(plan(&d,&m).code==NVN_GPU_E_ARG);
    d.d.height=4;d.d.depth=1;d.d.target=NVN_TEXTURE_TARGET_2D;
    CHECK(plan(&d,&m).code==NVN_GPU_OK && m.image==VK_IMAGE_TYPE_2D && m.view==VK_IMAGE_VIEW_TYPE_2D);
    d.d.depth=2;d.d.target=NVN_TEXTURE_TARGET_3D;
    CHECK(plan(&d,&m).code==NVN_GPU_OK && m.image==VK_IMAGE_TYPE_3D && m.view==VK_IMAGE_VIEW_TYPE_3D);
    d.d.depth=1;d.d.target=NVN_TEXTURE_TARGET_CUBEMAP;
    CHECK(plan(&d,&m).code==NVN_GPU_OK && m.image==VK_IMAGE_TYPE_2D && m.view==VK_IMAGE_VIEW_TYPE_CUBE && m.layers==6);
    d.d.depth=3;d.d.target=NVN_TEXTURE_TARGET_2D_ARRAY;
    CHECK(plan(&d,&m).code==NVN_GPU_OK && m.view==VK_IMAGE_VIEW_TYPE_2D_ARRAY && m.layers==3);
    d.d.target=NVN_TEXTURE_TARGET_BUFFER;CHECK(plan(&d,&m).code==NVN_GPU_E_UNSUPPORTED);
    printf("texture-target-plan: 8 cases, %d failures\n",failures);
    return failures?1:0;
}
'''
