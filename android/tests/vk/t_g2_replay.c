// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 只在实测过的那款 Mali G2 上换回放缺省值：驱动、厂商、型号、设备名、开关逐项改错一项都不能命中。
#include "backend_vulkan.c"

static int g2_flag = -1;
int nvn_plat_flag(const char *name, int dflt) {
    return !strcmp(name, "nvk_g2_replay") && g2_flag >= 0 ? g2_flag : dflt;
}

static int bad, checks;
#define CHECK(x) do { checks++; if (!(x)) { bad++; printf("【红】%s:%d %s\n", __FILE__, __LINE__, #x); } } while (0)

int main(void) {
    struct s2a_vk_device ok = {0}, d;
    ok.driver_id = VK_DRIVER_ID_MESA_PANVK;
    ok.properties.vendorID = 0x13b5;
    ok.properties.deviceID = 0xf0000103;
    strcpy(ok.properties.deviceName, "Mali-G2-Ultra-NX MC16");
    CHECK(use_g2_replay(&ok));
    d = ok; d.driver_id = VK_DRIVER_ID_ARM_PROPRIETARY; CHECK(!use_g2_replay(&d));
    d = ok; d.driver_id = VK_DRIVER_ID_MESA_TURNIP; CHECK(!use_g2_replay(&d));
    d = ok; d.properties.vendorID = 0x5143; CHECK(!use_g2_replay(&d));
    d = ok; d.properties.deviceID++; CHECK(!use_g2_replay(&d));
    d = ok; strcat(d.properties.deviceName, "X"); CHECK(!use_g2_replay(&d));
    g2_flag = 0; CHECK(!use_g2_replay(&ok));
    CHECK(!nvn_gpu_g2_replay());
    g.g2_replay = 1; CHECK(nvn_gpu_g2_replay());
    printf("t_g2_replay：%d 项检查，%d 项红\n", checks, bad);
    return bad != 0;
}
