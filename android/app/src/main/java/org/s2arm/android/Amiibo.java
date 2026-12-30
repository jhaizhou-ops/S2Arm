// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;

/**
 * 虚拟 amiibo 纯逻辑（零 Android 依赖，供宿主单测直接校验）：
 * 型号 ID 归一化、标准 NTAG215 {@code .bin} 备份明文区（页 21–22，偏移 {@code 0x54..0x5A}）型号提取、
 * 安全文件名清洗、本地已导入备份列举。
 */
final class Amiibo {
    static final int STATUS_OK = 0;
    static final int STATUS_NOT_RUNNING = 1;
    static final int STATUS_NOT_SEARCHING = 2;
    static final int STATUS_INVALID_ARGUMENT = 3;
    static final int STATUS_FILE_ERROR = 4;
    static final int STATUS_INTERNAL_ERROR = 5;

    static final int MIN_BIN_LENGTH = 532;
    static final int MAX_BIN_LENGTH = 572;

    private static final char[] HEX = "0123456789ABCDEF".toCharArray();

    private Amiibo() { }

    static final class BinEntry {
        final File file;
        final String name;
        final String amiiboId;

        BinEntry(File file, String name, String amiiboId) {
            this.file = file;
            this.name = name;
            this.amiiboId = amiiboId;
        }
    }

    /** 清洗并校验 16 位十六进制型号 ID（允许可选 0x 前缀、空格、横线），返回大写 16 位串或 null。 */
    static String normalizeId(String raw) {
        if (raw == null) return null;
        String s = raw.trim();
        if (s.startsWith("0x") || s.startsWith("0X")) s = s.substring(2);
        char[] out = new char[16];
        int n = 0;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '-' || c == '_' || c == ' ') continue;
            if (n >= 16) return null;
            if (c >= '0' && c <= '9') out[n++] = c;
            else if (c >= 'a' && c <= 'f') out[n++] = (char) (c - 'a' + 'A');
            else if (c >= 'A' && c <= 'F') out[n++] = c;
            else return null;
        }
        return n == 16 ? new String(out) : null;
    }

    /**
     * 从标准 NTAG215 amiibo 备份（532–572 字节）的明文区（偏移 0x54..0x5A）提取 16 位大写型号 ID，
     * 与服务层 {@code AmiiboExports.ExtractIdFromBin} / Ryujinx {@code AmiiboBinReader.ReadBinFile} 一致。
     */
    static String extractIdFromBin(byte[] data) {
        if (data == null || data.length < MIN_BIN_LENGTH || data.length > MAX_BIN_LENGTH) return null;
        boolean anyNonZero = false;
        char[] out = new char[16];
        for (int i = 0; i < 7; i++) {
            int b = data[0x54 + i] & 0xFF;
            if (b != 0) anyNonZero = true;
            out[i * 2] = HEX[b >>> 4];
            out[i * 2 + 1] = HEX[b & 0x0F];
        }
        if (!anyNonZero) return null;
        out[14] = '0';
        out[15] = '2';
        return new String(out);
    }

    /** 清洗导入文件名，防止路径穿越，并保证以 .bin 结尾。 */
    static String safeFileName(String rawName, String fallbackId) {
        String name = rawName == null ? "" : rawName.trim();
        int slash = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
        if (slash >= 0) name = name.substring(slash + 1);
        name = name.replaceAll("[\\x00-\\x1F:*?\"<>|]", "_");
        while (name.startsWith(".")) name = name.substring(1);
        if (name.isEmpty()) {
            name = (fallbackId != null ? fallbackId : "amiibo") + ".bin";
        } else if (!name.toLowerCase(Locale.ROOT).endsWith(".bin")) {
            name = name + ".bin";
        }
        return name;
    }

    /** 列举目录中有效的 .bin 备份（按文件名排序），坏文件跳过。 */
    static List<BinEntry> listBins(File dir) {
        List<BinEntry> result = new ArrayList<>();
        if (dir == null || !dir.isDirectory()) return result;
        File[] files = dir.listFiles();
        if (files == null) return result;
        Arrays.sort(files, Comparator.comparing(File::getName, String.CASE_INSENSITIVE_ORDER));
        for (File file : files) {
            if (!file.isFile()) continue;
            if (!file.getName().toLowerCase(Locale.ROOT).endsWith(".bin")) continue;
            long len = file.length();
            if (len < MIN_BIN_LENGTH || len > MAX_BIN_LENGTH) continue;
            try {
                String id = extractIdFromBin(Files.readAllBytes(file.toPath()));
                if (id != null) result.add(new BinEntry(file, file.getName(), id));
            } catch (IOException ignored) {
                // 单文件不可读不拖垮整张列表
            }
        }
        return result;
    }
}
