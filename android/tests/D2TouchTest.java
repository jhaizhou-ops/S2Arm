package org.s2arm.android;

/** D2Touch（在 TouchPad.java 里）的时序与路由（纯 Java，不依赖 Android）。
 *  运行：javac -d out TouchPad.java TouchLayout.java Json.java D2TouchTest.java && java -cp out org.s2arm.android.D2TouchTest */
public final class D2TouchTest {
    private static int failures;
    private static void check(boolean ok, String what) { if (!ok) { failures++; System.out.println("FAIL " + what); } else System.out.println("ok   " + what); }

    private static D2Touch.Target target(D2Touch t, int kind, int bit) {
        for (D2Touch.Target x : t.targets()) if (x.kind == kind && x.bit == bit) return x;
        throw new AssertionError("no target");
    }

    public static void main(String[] args) {
        D2Touch t = new D2Touch();
        t.layout(1544, 720, 1.75f, 0, 0, 0);
        D2Touch.Target a = target(t, D2Touch.MAIN, D2Touch.A), x = target(t, D2Touch.SKILL, D2Touch.X);

        // 第一组：按下即按键；短按补足 KEY_MIN_MS
        t.down(1, a.x, a.y, 1000);
        check(t.buttons() == D2Touch.A, "set1 main key down at once");
        t.up(1, 1010);
        check(t.buttons() == D2Touch.A && t.nextDeadline() == 1000 + D2Touch.KEY_MIN_MS, "set1 short tap held to min");
        t.tick(1000 + D2Touch.KEY_MIN_MS);
        check(t.buttons() == 0 && t.nextDeadline() == -1, "set1 pulse released");

        // 第二组：ZL 先按，技能键晚 ZL_LEAD_MS
        D2Touch.Target set = null; for (D2Touch.Target q : t.targets()) if (q.kind == D2Touch.SET) set = q;
        t.down(2, set.x, set.y, 2000); t.up(2, 2050);
        check(t.set2(), "set toggle");
        t.down(3, x.x, x.y, 3000);
        check(t.buttons() == D2Touch.ZL && t.nextDeadline() == 3000 + D2Touch.ZL_LEAD_MS, "set2 ZL leads");
        t.tick(3000 + D2Touch.ZL_LEAD_MS);
        check(t.buttons() == (D2Touch.ZL | D2Touch.X), "set2 key after lead");
        t.up(3, 3500);
        check(t.buttons() == 0, "set2 release");
        // 第二组短按：松手早于领先时间，到点补一下（ZL 一直按着）
        t.down(4, x.x, x.y, 4000); t.up(4, 4050);
        check(t.buttons() == D2Touch.ZL, "set2 short tap keeps ZL");
        t.tick(4000 + D2Touch.ZL_LEAD_MS);
        check(t.buttons() == (D2Touch.ZL | D2Touch.X), "set2 short tap pulse fires");
        t.tick(4000 + D2Touch.ZL_LEAD_MS + D2Touch.KEY_MIN_MS);
        check(t.buttons() == 0 && t.idle(), "set2 short tap done");

        // 喝药：腰带第 1 格 = 左；按着第二组技能时 ZL 和技能键让开
        D2Touch.Target b1 = target(t, D2Touch.BELT, D2Touch.LEFT);
        t.down(5, x.x, x.y, 5000); t.tick(5000 + D2Touch.ZL_LEAD_MS);
        t.down(6, b1.x, b1.y, 5300);
        check(t.buttons() == D2Touch.LEFT, "belt drops ZL and set2 skill");
        t.up(6, 5400);
        check(t.buttons() == (D2Touch.ZL | D2Touch.X), "skill back after belt");
        t.up(5, 5500);

        // 摇杆：左半屏任意处起，向上推 = 正
        t.down(7, 300, 400, 6000); t.move(7, 300, 300, 6010);
        check(t.leftY() > 25000 && Math.abs(t.leftX()) < 100, "floating stick up (100 px of a 112 px radius)");
        t.up(7, 6020);
        check(t.leftY() == 0, "stick released");

        // 菜单：发完 + 才请求切到通用手柄
        D2Touch.Target plus = target(t, D2Touch.KEY, D2Touch.PLUS);
        t.down(8, plus.x, plus.y, 7000);
        check(t.buttons() == D2Touch.PLUS && !t.idle(), "plus held, not idle");
        t.up(8, 7100);
        check(t.idle() && t.takePadRequest() && !t.takePadRequest(), "pad request after plus, once");

        // 补的三个键：跑 = LS、换武器 = RS、显示物品名 = L，按着就发、松开就收（短按补足）
        int[][] keys = {{D2Touch.LS, 11}, {D2Touch.RS, 12}, {D2Touch.L, 13}};
        for (int[] k : keys) {
            D2Touch.Target q = target(t, D2Touch.KEY, k[0]);
            t.down(k[1], q.x, q.y, 9000); boolean on = t.buttons() == k[0];
            t.up(k[1], 9100); boolean off = t.buttons() == 0;
            check(on && off, "key " + q.label + " sends bit " + k[0]);
        }
        // 大药水键：四个，从左到右 = 腰带第 1–4 列（左 / 上 / 下 / 右），和 BELT 一样让开第二组的 ZL
        int[] beltBits = {D2Touch.LEFT, D2Touch.UP, D2Touch.DOWN, D2Touch.RIGHT};
        boolean potOk = true; float lastX = -1;
        for (int i = 0; i < 4; i++) {
            D2Touch.Target p = target(t, D2Touch.POTION, beltBits[i]);
            potOk &= p.slot == i && p.x > lastX && p.r >= 30 * 1.75f - 0.01f; lastX = p.x;
            t.down(20 + i, p.x, p.y, 10000 + i * 200); potOk &= t.buttons() == beltBits[i];
            t.up(20 + i, 10100 + i * 200); potOk &= t.buttons() == 0;
        }
        check(potOk, "potion buttons send belt 1-4 left to right");
        D2Touch.Target p1 = target(t, D2Touch.POTION, D2Touch.LEFT);
        t.down(30, x.x, x.y, 11000); t.tick(11000 + D2Touch.ZL_LEAD_MS);
        t.down(31, p1.x, p1.y, 11300);
        check(t.buttons() == D2Touch.LEFT, "potion drops ZL and set2 skill");
        t.up(31, 11400); t.up(30, 11500);
        // 看一眼第二组：单按 ZL 到点松开；ZL 时段记录
        t.peekZl(12000, 500);
        check(t.buttons() == D2Touch.ZL && t.nextDeadline() == 12500, "peek holds ZL alone");
        t.tick(12500);
        check(t.buttons() == 0 && t.nextDeadline() == -1, "peek releases ZL");
        check(t.zlState(12100, 12400) == 2 && t.zlState(12600, 12900) == 0 && t.zlState(11900, 12100) == 1, "ZL history");
        // 控件两两不重叠（圆心距 ≥ 两半径之和）
        boolean apart = true; String clash = "";
        for (int i = 0; i < t.targets().size(); i++) for (int j = i + 1; j < t.targets().size(); j++) {
            D2Touch.Target p = t.targets().get(i), q = t.targets().get(j);
            if (Math.hypot(p.x - q.x, p.y - q.y) < p.r + q.r) { apart = false; clash = p.label + "/" + q.label; }
        }
        check(apart, "no overlapping targets " + clash);
        // 布局都在屏内
        boolean inside = true;
        for (D2Touch.Target q : t.targets()) inside &= q.x - q.r >= 0 && q.x + q.r <= 1544 && q.y - q.r >= 0 && q.y + q.r <= 720;
        check(inside, "all targets on screen");
        // 另一台手机的屏（SM-A9080：2400x1080，密度 2.625）同样不重叠、不出屏
        D2Touch t2 = new D2Touch(); t2.layout(2400, 1080, 2.625f, 0, 0, 0);
        boolean ok2 = true;
        for (int i = 0; i < t2.targets().size(); i++) { D2Touch.Target p = t2.targets().get(i);
            ok2 &= p.x - p.r >= 0 && p.x + p.r <= 2400 && p.y - p.r >= 0 && p.y + p.r <= 1080;
            for (int j = i + 1; j < t2.targets().size(); j++) { D2Touch.Target q = t2.targets().get(j); ok2 &= Math.hypot(p.x - q.x, p.y - q.y) >= p.r + q.r; } }
        check(ok2, "2400x1080 layout fits and does not overlap");
        System.out.println(failures == 0 ? "ALL PASS" : failures + " FAILED");
        if (failures != 0) System.exit(1);
    }
}
