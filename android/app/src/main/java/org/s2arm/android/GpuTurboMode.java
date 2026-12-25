// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

/**
 * 玩家「GPU 锁频」设置：自动（缺省，按帧率与 GPU 负载按需锁频）/ 关闭（不锁频，交给系统调频器，降低发热与耗电）。
 * 存在 display 偏好 {@link #PREF}；游戏进程起局时由 MainActivity 读、经 NativeBridge.configureGpuTurbo 交给原生。
 * 纯 Java，不碰 Android 类。
 */
final class GpuTurboMode {
    static final String PREF = "gpu_turbo_mode";
    /** 设置页下拉的顺序 = R.array.gpu_turbo_mode_labels 的顺序。 */
    static final String[] VALUES = {"auto", "off"};
    static final int AUTO = 0, OFF = 1;

    private GpuTurboMode() { }

    /** 存过的档位（没存过或无效值按「自动」）。 */
    static int index(String stored) {
        if (stored == null) return AUTO;
        for (int i = 0; i < VALUES.length; i++) if (VALUES[i].equals(stored)) return i;
        return AUTO;
    }

    /** 起局要交给原生的模式串（"auto" | "off"）。 */
    static String mode(String stored) {
        return VALUES[index(stored)];
    }

    /** 下拉第 which 项 → 要存的偏好值。 */
    static String value(int which) {
        if (which < 0 || which >= VALUES.length) throw new IllegalArgumentException("gpu turbo mode index " + which);
        return VALUES[which];
    }
}
