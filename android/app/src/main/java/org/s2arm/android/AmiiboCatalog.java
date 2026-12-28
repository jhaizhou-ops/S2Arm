// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/**
 * 内置常用虚拟 amiibo 型号清单（纯公开 16 位型号 ID，不含任何受版权保护的图片或密钥）。
 * 玩家也可在面板内导入任意本地 {@code .bin} 备份或直接输入 16 位型号 ID。
 */
final class AmiiboCatalog {
    static final class Entry {
        final String id;
        final String seriesEn;
        final String seriesZh;
        final String nameEn;
        final String nameZh;

        Entry(String id, String seriesEn, String seriesZh, String nameEn, String nameZh) {
            this.id = id;
            this.seriesEn = seriesEn;
            this.seriesZh = seriesZh;
            this.nameEn = nameEn;
            this.nameZh = nameZh;
        }

        String displayName(boolean zh) {
            return zh ? nameZh : nameEn;
        }

        String displaySeries(boolean zh) {
            return zh ? seriesZh : seriesEn;
        }

        boolean matches(String queryLower) {
            if (queryLower == null || queryLower.isEmpty()) return true;
            return nameZh.toLowerCase(Locale.ROOT).contains(queryLower)
                || nameEn.toLowerCase(Locale.ROOT).contains(queryLower)
                || seriesZh.toLowerCase(Locale.ROOT).contains(queryLower)
                || seriesEn.toLowerCase(Locale.ROOT).contains(queryLower)
                || id.toLowerCase(Locale.ROOT).contains(queryLower);
        }
    }

    private static final String Z_EN = "The Legend of Zelda";
    private static final String Z_ZH = "塞尔达传说";
    private static final String M_EN = "Super Mario";
    private static final String M_ZH = "超级马力欧";
    private static final String S_EN = "Splatoon";
    private static final String S_ZH = "斯普拉遁";
    private static final String K_EN = "Kirby";
    private static final String K_ZH = "星之卡比";
    private static final String MT_EN = "Metroid";
    private static final String MT_ZH = "密特罗德";
    private static final String AC_EN = "Animal Crossing";
    private static final String AC_ZH = "动物森友会";
    private static final String FE_EN = "Fire Emblem";
    private static final String FE_ZH = "火焰纹章";

    static final List<Entry> ALL = Collections.unmodifiableList(build());

    private AmiiboCatalog() { }

    private static List<Entry> build() {
        List<Entry> list = new ArrayList<>(42);
        // 塞尔达传说（旷野之息 / 王国之泪 / 经典系列）
        list.add(new Entry("01030000024F0902", Z_EN, Z_ZH, "Midna & Wolf Link", "米多娜与狼林克"));
        list.add(new Entry("0100000003530902", Z_EN, Z_ZH, "Link (Archer)", "林克（弓箭）"));
        list.add(new Entry("0100000003540902", Z_EN, Z_ZH, "Link (Rider)", "林克（骑马）"));
        list.add(new Entry("0101000003560902", Z_EN, Z_ZH, "Zelda (Breath of the Wild)", "塞尔达（旷野之息）"));
        list.add(new Entry("0140000003550902", Z_EN, Z_ZH, "Guardian", "守护者"));
        list.add(new Entry("01410000035C0902", Z_EN, Z_ZH, "Bokoblin", "波克布林"));
        list.add(new Entry("0105000003580902", Z_EN, Z_ZH, "Daruk", "达尔克尔"));
        list.add(new Entry("0106000003590902", Z_EN, Z_ZH, "Urbosa", "乌尔波扎"));
        list.add(new Entry("01070000035A0902", Z_EN, Z_ZH, "Mipha", "米法"));
        list.add(new Entry("01080000035B0902", Z_EN, Z_ZH, "Revali", "力巴尔"));
        list.add(new Entry("01000000034C0902", Z_EN, Z_ZH, "Link (Majora's Mask)", "林克（梅祖拉的假面 / 鬼神）"));
        list.add(new Entry("01000000034D0902", Z_EN, Z_ZH, "Link (Twilight Princess)", "林克（黄昏公主）"));
        list.add(new Entry("01000000034B0902", Z_EN, Z_ZH, "Link (Ocarina of Time)", "林克（时之笛）"));
        list.add(new Entry("01000000034E0902", Z_EN, Z_ZH, "Link (Skyward Sword)", "林克（御天之剑）"));
        list.add(new Entry("01000000034F0902", Z_EN, Z_ZH, "8-Bit Link", "8-Bit 像素林克"));
        list.add(new Entry("0100010003500902", Z_EN, Z_ZH, "Toon Link (The Wind Waker)", "卡通林克（风之杖）"));
        list.add(new Entry("0101000003520902", Z_EN, Z_ZH, "Toon Zelda (The Wind Waker)", "卡通塞尔达（风之杖）"));
        list.add(new Entry("0100000000040002", Z_EN, Z_ZH, "Link (Super Smash Bros.)", "林克（大乱斗）"));
        list.add(new Entry("01010000000E0002", Z_EN, Z_ZH, "Zelda (Super Smash Bros.)", "塞尔达（大乱斗 / 黄昏弓）"));
        list.add(new Entry("0101010000170002", Z_EN, Z_ZH, "Sheik (Super Smash Bros.)", "希克（大乱斗）"));
        list.add(new Entry("01020100001B0002", Z_EN, Z_ZH, "Ganondorf (Super Smash Bros.)", "加侬多夫（大乱斗）"));
        list.add(new Entry("0100000003990902", Z_EN, Z_ZH, "Link (Link's Awakening)", "林克（织梦岛）"));
        list.add(new Entry("0100000004180902", Z_EN, Z_ZH, "Link (Tears of the Kingdom)", "林克（王国之泪）"));
        list.add(new Entry("0101000004190902", Z_EN, Z_ZH, "Zelda (Tears of the Kingdom)", "塞尔达（王国之泪）"));
        list.add(new Entry("01020100041A0902", Z_EN, Z_ZH, "Ganondorf (Tears of the Kingdom)", "加侬多夫（王国之泪）"));
        // 超级马力欧
        list.add(new Entry("0000000000340102", M_EN, M_ZH, "Mario", "马力欧"));
        list.add(new Entry("0001000000350102", M_EN, M_ZH, "Luigi", "路易吉"));
        list.add(new Entry("0002000000360102", M_EN, M_ZH, "Peach", "桃花公主"));
        list.add(new Entry("0005000000390102", M_EN, M_ZH, "Bowser", "酷霸王"));
        list.add(new Entry("0000000003710102", M_EN, M_ZH, "Mario (Wedding)", "马力欧（婚礼）"));
        list.add(new Entry("0000030003A60102", M_EN, M_ZH, "Cat Mario", "猫咪马力欧"));
        // 斯普拉遁
        list.add(new Entry("08000100003E0402", S_EN, S_ZH, "Inkling Girl", "鱿鱼女孩"));
        list.add(new Entry("08000200003F0402", S_EN, S_ZH, "Inkling Boy", "鱿鱼男孩"));
        list.add(new Entry("0800030000400402", S_EN, S_ZH, "Inkling Squid", "鱿鱼"));
        list.add(new Entry("08010000025D0402", S_EN, S_ZH, "Callie", "阿萤"));
        list.add(new Entry("08020000025E0402", S_EN, S_ZH, "Marie", "小萤"));
        // 星之卡比 / 密特罗德 / 动物森友会 / 火焰纹章
        list.add(new Entry("1F00000002540C02", K_EN, K_ZH, "Kirby", "卡比"));
        list.add(new Entry("1F01000002550C02", K_EN, K_ZH, "Meta Knight", "魅塔骑士"));
        list.add(new Entry("05C0000004121302", MT_EN, MT_ZH, "Samus (Metroid Dread)", "萨姆斯（生存恐惧）"));
        list.add(new Entry("0181000100440502", AC_EN, AC_ZH, "Isabelle", "西施惠"));
        list.add(new Entry("0183000100450502", AC_EN, AC_ZH, "Tom Nook", "狸克"));
        list.add(new Entry("21080000036F1202", FE_EN, FE_ZH, "Chrom", "库洛姆"));
        return list;
    }

    static Entry findById(String amiiboId) {
        if (amiiboId == null) return null;
        for (Entry e : ALL) {
            if (e.id.equalsIgnoreCase(amiiboId)) return e;
        }
        return null;
    }

    static List<Entry> filter(String query) {
        String q = query == null ? "" : query.trim().toLowerCase(Locale.ROOT);
        if (q.isEmpty()) return ALL;
        List<Entry> out = new ArrayList<>();
        for (Entry e : ALL) {
            if (e.matches(q)) out.add(e);
        }
        return out;
    }
}
