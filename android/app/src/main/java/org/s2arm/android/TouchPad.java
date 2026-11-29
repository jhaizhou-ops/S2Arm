package org.s2arm.android;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * On-screen gamepad state: layout and multi-touch tracking, no Android types (unit-tested).
 * Same Npad bits and signed stick range as GamepadState. A pointer that lands on a stick
 * keeps it until lifted; other pointers press whatever button or D-pad sector they are over,
 * so a finger can slide between face buttons as on a physical pad.
 */
final class TouchPad {
    static final int BUTTON = 0, DPAD = 1, STICK = 2;
    static final float STICK_DEADZONE = 0.12f;
    static final float DPAD_DEADZONE = 0.25f;

    static final class Control {
        final int kind, bit;   // bit: Npad button (BUTTON); unused for DPAD; 0 = left, 1 = right (STICK)
        final String id, label; // id: F01 button id, "DPAD", or F01 stick id
        float x, y, radius;    // view pixels; radius = half the longer side of a BUTTON
        float homeX, homeY;    // centre from the layout (an editor drag moves x, y only)
        float halfWidth, halfHeight, corner;   // BUTTON: F01 frame (a round key has corner == half side)
        boolean pressed;       // drawing only
        float knobX, knobY;    // STICK: deflection in [-1, 1], y down (drawing only)
        Control(int kind, int bit, String id, String label) {
            this.kind = kind; this.bit = bit; this.id = id; this.label = label;
        }
        /** Within the drawn shape grown by its slack: a disc for sticks and the D-pad, the rounded frame for keys. */
        boolean hit(float px, float py) {
            if (kind != BUTTON) {
                float slack = kind == STICK ? 1.25f : 1.2f;
                float dx = px - x, dy = py - y, r = radius * slack;
                return dx * dx + dy * dy <= r * r;
            }
            // Signed distance to the rounded rectangle; equals |p - c| - r for a round key.
            float qx = Math.abs(px - x) - (halfWidth - corner), qy = Math.abs(py - y) - (halfHeight - corner);
            float outside = (float) Math.hypot(Math.max(qx, 0), Math.max(qy, 0));
            float distance = outside + Math.min(Math.max(qx, qy), 0) - corner;
            return distance <= 0.15f * Math.min(halfWidth, halfHeight);
        }
    }

    private static final String[][] KEYS = {   // F01 id, label, Npad bit
        {"A", "A", "0"}, {"B", "B", "1"}, {"X", "X", "2"}, {"Y", "Y", "3"}, {"LS", "LS", "4"}, {"RS", "RS", "5"},
        {"L", "L", "6"}, {"R", "R", "7"}, {"ZL", "ZL", "8"}, {"ZR", "ZR", "9"}, {"PLUS", "+", "10"}, {"MINUS", "−", "11"}};

    private final List<Control> controls = new ArrayList<>();
    private final Map<Integer, float[]> pointers = new HashMap<>();   // id -> {x, y}
    private final Map<Integer, Control> sticks = new HashMap<>();     // id -> captured stick
    private int buttons;
    private final int[] axes = new int[4];   // lx, ly, rx, ry
    private TouchLayout custom;              // null: Android's built-in layout for the current box
    private TouchLayout current;
    private final float[] box = new float[4];

    List<Control> controls() { return controls; }

    boolean hit(float x, float y) {
        for (Control c : controls) if (c.hit(x, y)) return true;
        return false;
    }

    /** Use an F01 layout (null = built-in). Takes effect at the next layout(), which drops held contacts. */
    void setLayout(TouchLayout layout) { custom = layout; }

    /** The F01 layout of the last layout(), and the pad box it was projected into (left, top, width, height). */
    TouchLayout layoutModel() { return current; }
    float[] box() { return box.clone(); }

    /**
     * Lay the controls out in the area left, top, width x height (view pixels, inside the system
     * bars). Landscape uses the whole area; portrait puts the pad in a landscape-shaped box at
     * the bottom. Geometry is the F01 layout projected into that box; the four direction keys
     * become one D-pad disc and sticks sit fixed at their activation centres.
     */
    int layouts;   // how many times layout() ran (debug logging)

    void layout(float left, float top, float width, float height) {
        layouts++;
        float bw = width, bh = height, by = top;
        if (height > width) { bh = width * 0.56f; by = top + height - bh; }
        box[0] = left; box[1] = by; box[2] = bw; box[3] = bh;
        current = custom != null ? custom : TouchLayout.androidDefault(bw, bh);
        double unit = Math.min(bw, bh);
        pointers.clear();
        sticks.clear();
        controls.clear();
        for (TouchLayout.Stick s : current.sticks) {
            boolean leftStick = "left".equals(s.id);
            Control c = new Control(STICK, leftStick ? 0 : 1, s.id, leftStick ? "L" : "R");
            double[] p = current.stickCentre(s.id, left, by, bw, bh);
            c.x = (float) p[0]; c.y = (float) p[1]; c.radius = (float) (s.radius * unit);
            add(c);
        }
        boolean dpad = false;
        for (TouchLayout.Button b : current.buttons) {
            if (b.id.equals("UP") || b.id.equals("DOWN") || b.id.equals("LEFT") || b.id.equals("RIGHT")) {
                if (dpad) continue;
                dpad = true;
                double[] d = current.dpad(left, by, bw, bh);
                Control c = new Control(DPAD, 0, "DPAD", "");
                c.x = (float) d[0]; c.y = (float) d[1]; c.radius = (float) d[2];
                add(c);
                continue;
            }
            String[] key = null;
            for (String[] k : KEYS) if (k[0].equals(b.id)) key = k;
            TouchLayout.Rect f = current.frameForButton(b.id, left, by, bw, bh);
            Control c = new Control(BUTTON, Integer.parseInt(key[2]), b.id, key[1]);
            c.halfWidth = (float) (f.width / 2); c.halfHeight = (float) (f.height / 2);
            c.x = (float) (f.x + f.width / 2); c.y = (float) (f.y + f.height / 2);
            c.corner = (float) Math.min(b.cornerRadius * unit, Math.min(f.width, f.height) / 2);
            c.radius = Math.max(c.halfWidth, c.halfHeight);
            add(c);
        }
        update();
    }

    private void add(Control c) {
        c.homeX = c.x; c.homeY = c.y;
        controls.add(c);
    }

    /** Editor pick: keys and the D-pad first (they are small and may sit inside a stick's reach), then sticks. */
    Control controlAt(float x, float y) {
        for (Control c : controls) if (c.kind != STICK && c.hit(x, y)) return c;
        for (Control c : controls) if (c.kind == STICK && c.hit(x, y)) return c;
        return null;
    }

    /** Editor drag: move a control's centre, kept inside the pad box. Input state is not touched. */
    void moveControl(Control c, float x, float y) {
        c.x = Math.max(box[0], Math.min(box[0] + box[2], x));
        c.y = Math.max(box[1], Math.min(box[1] + box[3], y));
    }

    boolean edited() {
        for (Control c : controls) if (c.x != c.homeX || c.y != c.homeY) return true;
        return false;
    }

    /**
     * Editor save: the current layout with every dragged control at its new place, as a new user
     * layout (TouchLayout.withButtonCenters). A dragged D-pad moves its four keys together; a dragged
     * stick moves its activation region with it, kept inside the box. Throws IllegalArgumentException
     * when the result is not a valid F01 layout (e.g. stick regions dragged onto each other).
     */
    TouchLayout editedLayout(String id, String name) {
        double left = box[0], top = box[1], width = box[2], height = box[3];
        Map<String, double[]> centres = new HashMap<>();
        for (Control c : controls) {
            if (c.x == c.homeX && c.y == c.homeY) continue;
            if (c.kind == BUTTON) centres.put(c.id, new double[] {c.x, c.y});
            else if (c.kind == DPAD)
                for (String key : new String[] {"UP", "DOWN", "LEFT", "RIGHT"}) {
                    TouchLayout.Rect f = current.frameForButton(key, left, top, width, height);
                    centres.put(key, new double[] {f.x + f.width / 2 + (c.x - c.homeX), f.y + f.height / 2 + (c.y - c.homeY)});
                }
        }
        TouchLayout out = current.withButtonCenters(centres, left, top, width, height, id, name);
        for (Control c : controls) {
            if (c.kind != STICK || (c.x == c.homeX && c.y == c.homeY)) continue;
            TouchLayout.Stick s = out.stick(c.id);
            TouchLayout.Rect a = s.activation;
            double x = Math.max(0, Math.min(1 - a.width, a.x + (c.x - c.homeX) / width));
            double y = Math.max(0, Math.min(1 - a.height, a.y + (c.y - c.homeY) / height));
            out = out.withStick(c.id, x, y, a.width, a.height, s.radius);
        }
        return out;
    }

    void down(int id, float x, float y) {
        pointers.put(id, new float[] {x, y});
        for (Control c : controls)
            if (c.kind == STICK && c.hit(x, y) && !sticks.containsValue(c)) { sticks.put(id, c); break; }
        update();
    }

    void move(int id, float x, float y) {
        float[] p = pointers.get(id);
        if (p == null) return;
        p[0] = x; p[1] = y;
        update();
    }

    void up(int id) {
        pointers.remove(id);
        sticks.remove(id);
        update();
    }

    void cancel() {
        pointers.clear();
        sticks.clear();
        update();
    }

    boolean active() { return !pointers.isEmpty(); }
    int buttons() { return buttons; }
    int leftX() { return axes[0]; }
    int leftY() { return axes[1]; }
    int rightX() { return axes[2]; }
    int rightY() { return axes[3]; }

    private static int axis(float v) { return Math.round(Math.max(-1f, Math.min(1f, v)) * 32767f); }

    private static int dpadBits(Control d, float x, float y) {
        float dx = (x - d.x) / d.radius, dy = (y - d.y) / d.radius;
        if (dx * dx + dy * dy < DPAD_DEADZONE * DPAD_DEADZONE) return 0;
        double angle = Math.toDegrees(Math.atan2(-dy, dx));   // 0 = right, 90 = up
        int sector = (int) Math.floor(((angle + 360 + 22.5) % 360) / 45);   // 0 = right, counter-clockwise
        final int left = 1 << 12, up = 1 << 13, right = 1 << 14, down = 1 << 15;
        switch (sector) {
            case 0: return right;
            case 1: return right | up;
            case 2: return up;
            case 3: return up | left;
            case 4: return left;
            case 5: return left | down;
            case 6: return down;
            default: return down | right;
        }
    }

    private void update() {
        buttons = 0;
        java.util.Arrays.fill(axes, 0);
        for (Control c : controls) { c.pressed = false; c.knobX = c.knobY = 0; }
        for (Map.Entry<Integer, float[]> e : pointers.entrySet()) {
            float x = e.getValue()[0], y = e.getValue()[1];
            Control stick = sticks.get(e.getKey());
            if (stick != null) {
                float dx = (x - stick.x) / stick.radius, dy = (y - stick.y) / stick.radius;
                float len = (float) Math.sqrt(dx * dx + dy * dy);
                if (len > 1) { dx /= len; dy /= len; len = 1; }
                stick.pressed = true; stick.knobX = dx; stick.knobY = dy;
                if (len > STICK_DEADZONE) {
                    axes[2 * stick.bit] = axis(dx);
                    axes[2 * stick.bit + 1] = axis(-dy);   // up is positive
                }
                continue;
            }
            for (Control c : controls) {
                if (c.kind == BUTTON && c.hit(x, y)) { buttons |= 1 << c.bit; c.pressed = true; break; }
                if (c.kind == DPAD && c.hit(x, y)) {
                    int bits = dpadBits(c, x, y);
                    buttons |= bits; c.pressed = bits != 0;
                    c.knobX = (x - c.x) / c.radius; c.knobY = (y - c.y) / c.radius;
                    break;
                }
            }
        }
    }
}

/**
 * d2 的战斗触屏（第一阶段：只用游戏自己的手柄语义，不读游戏内部状态）。没有 Android 类型，可单测。
 * 输出与 TouchPad 相同：Npad 按键位 + 两根摇杆（-32767..32767，上为正）。
 *
 * 游戏手柄规则（Switch 版本身）：A 主攻击；B / X / Y / R / ZR 技能；按住 ZL 用第二组技能，ZL 要先于技能键约 10 帧，
 * 同一帧按下游戏只认主键；十字键左 / 上 / 下 / 右 = 腰带第 1–4 列；+ 菜单；− 地图。
 *
 * 布局：左半屏起浮动摇杆（按下处为圆心，方向按「手指相对落点」算）；右下主键 + 五个技能键成弧，上方「Ⅱ」切第二组；
 * 腰带四格盖在游戏画面自己的腰带格上（游戏按 16:9 居中画，按画面矩形换算）；顶上地图、菜单、切到通用手柄。
 * 时序全靠 tick(nowMs)：调用方在 nextDeadline() 到点时再调一次并重新发布。
 */
final class D2Touch {
    static final int A = 1, B = 1 << 1, X = 1 << 2, Y = 1 << 3, LS = 1 << 4, RS = 1 << 5, L = 1 << 6, R = 1 << 7, ZL = 1 << 8, ZR = 1 << 9,
            PLUS = 1 << 10, MINUS = 1 << 11, LEFT = 1 << 12, UP = 1 << 13, RIGHT = 1 << 14, DOWN = 1 << 15;
    static final long ZL_LEAD_MS = 170;   // 第二组：ZL 领先技能键的时间
    static final long KEY_MIN_MS = 40;    // 任何键至少按住这么久（约 2 帧），太短的松手补足
    static final float STICK_DEADZONE = 0.12f;
    static final float AIM_START_DP = 18;   // 技能键上拖过这么远才算瞄准（右摇杆）

    /** 控件种类：MAIN / SKILL 走技能时序；BELT 发十字键；KEY 普通键；SET 切第二组；PAD 切到通用手柄；POTION 大药水键（同 BELT，放在原技能栏处）。 */
    static final int MAIN = 0, SKILL = 1, BELT = 2, KEY = 3, SET = 4, PAD = 5, POTION = 6;
    static boolean isBelt(int kind) { return kind == BELT || kind == POTION; }

    static final class Target {
        final int kind, bit; final String label;
        float x, y, r;
        int slot = -1;   // BELT / POTION：腰带第几列（0–3）
        boolean pressed;
        Target(int kind, int bit, String label) { this.kind = kind; this.bit = bit; this.label = label; }
        boolean hit(float px, float py, float slack) { float dx = px - x, dy = py - y, rr = r * slack; return dx * dx + dy * dy <= rr * rr; }
    }

    private static final class Finger {
        int id; Target target;   // null = 摇杆
        float downX, downY, x, y;
        long downMs, keyAtMs;    // keyAtMs：技能键该按下的时刻（第二组晚 ZL_LEAD_MS）
        boolean keyDown, aiming, set2;
    }
    /** 补发的一下：startMs 起按 bit 到 untilMs；zl = 第二组（ZL 从现在起就按着，领先到 startMs）。 */
    private static final class Pulse { int bit; long startMs, untilMs; boolean zl; Pulse(int b, long s, long u, boolean z) { bit = b; startMs = s; untilMs = u; zl = z; } }

    private final List<Target> targets = new ArrayList<>();
    private final List<Finger> fingers = new ArrayList<>();
    private final List<Pulse> pulses = new ArrayList<>();
    private float width, height, density = 1, insetL, insetR, insetB;
    private float stickZoneRight, stickZoneTop, stickZoneBottom, stickRadius, restX, restY;
    private Finger stick;
    private float stickOriginX, stickOriginY;
    private boolean set2;
    private boolean wantPad;   // 按了菜单 / 「手柄」：调用方切到通用手柄
    private int buttons;
    private final int[] axes = new int[4];
    private long now;

    List<Target> targets() { return targets; }
    boolean set2() { return set2; }
    int buttons() { return buttons; }
    int leftX() { return axes[0]; }
    int leftY() { return axes[1]; }
    int rightX() { return axes[2]; }
    int rightY() { return axes[3]; }
    float stickRadius() { return stickRadius; }
    /** 摇杆底盘画在哪、手柄在哪（没按着时在静止位）：{baseX, baseY, knobX, knobY, active} */
    float[] stickDraw() {
        if (stick == null) return new float[] {restX, restY, restX, restY, 0};
        float dx = stick.x - stick.downX, dy = stick.y - stick.downY, len = (float) Math.hypot(dx, dy);
        if (len > stickRadius) { dx = dx / len * stickRadius; dy = dy / len * stickRadius; }
        return new float[] {stickOriginX, stickOriginY, stickOriginX + dx, stickOriginY + dy, 1};
    }
    /** 没有手指、没有补发：可以安全切换布局（按菜单的那一下已经发完）。 */
    boolean idle() { return fingers.isEmpty() && pulses.isEmpty(); }
    /** 一次性取走「要切到通用手柄」的请求。 */
    boolean takePadRequest() { boolean w = wantPad; wantPad = false; return w; }

    /** 视图尺寸（像素）、密度、安全区内缩。会放掉所有触点。 */
    void layout(float width, float height, float density, float insetL, float insetR, float insetB) {
        this.width = width; this.height = height; this.density = density;
        this.insetL = insetL; this.insetR = insetR; this.insetB = insetB;
        float d = density;
        targets.clear();
        float mainX = width - insetR - 78 * d, mainY = height - insetB - 74 * d;
        Target main = new Target(MAIN, A, "A"); main.x = mainX; main.y = mainY; main.r = 40 * d; targets.add(main);
        int[] bits = {B, X, Y, R, ZR}; String[] names = {"B", "X", "Y", "R", "ZR"};
        double[] deg = {190, 160, 130, 100, 70};
        float arc = 112 * d;
        for (int i = 0; i < bits.length; i++) {
            Target t = new Target(SKILL, bits[i], names[i]);
            double a = Math.toRadians(deg[i]);
            t.x = mainX + (float) (Math.cos(a) * arc); t.y = mainY - (float) (Math.sin(a) * arc); t.r = 27 * d;
            targets.add(t);
        }
        Target set = new Target(SET, 0, "Ⅱ");
        double a = Math.toRadians(128);
        set.x = mainX + (float) (Math.cos(a) * 172 * d); set.y = mainY - (float) (Math.sin(a) * 172 * d); set.r = 20 * d;
        targets.add(set);
        // 腰带：游戏画面按 16:9 居中，腰带四格在画面里的位置（1280x720 实测格心 x = 699 / 744 / 788 / 831，y = 683，格宽约 42）
        float gw = Math.min(width, height * 16f / 9f), gh = gw * 9f / 16f, gx = (width - gw) / 2, gy = (height - gh) / 2;
        float[] cx = {699f / 1280, 744f / 1280, 788f / 1280, 831f / 1280};
        int[] belt = {LEFT, UP, DOWN, RIGHT};   // 左 = 第 1 列、上 = 第 2 列、下 = 第 3 列、右 = 第 4 列
        for (int i = 0; i < 4; i++) {
            Target t = new Target(BELT, belt[i], String.valueOf(i + 1));
            t.x = gx + cx[i] * gw; t.y = gy + 683f / 720 * gh; t.r = 21f / 1280 * gw; t.slot = i;
            targets.add(t);
        }
        // 大药水键：盖在原技能栏处（技能已映射到右边的技能键上），从腰带左边往左排四个，第 1 列在最左
        float pr = 30 * d, step = 2 * pr + 6 * d, right = gx + 674f / 1280 * gw - 8 * d - pr;
        float py = Math.min(gy + gh, height - insetB) - pr - 6 * d;
        for (int i = 0; i < 4; i++) {
            Target t = new Target(POTION, belt[i], String.valueOf(i + 1));
            t.x = right - (3 - i) * step; t.y = py; t.r = pr; t.slot = i;
            targets.add(t);
        }
        Target map = new Target(KEY, MINUS, "图"); map.x = width - insetR - 34 * d; map.y = 34 * d; map.r = 22 * d; targets.add(map);
        Target menu = new Target(KEY, PLUS, "≡"); menu.x = width - insetR - 90 * d; menu.y = 34 * d; menu.r = 22 * d; targets.add(menu);
        Target pad = new Target(PAD, 0, "手柄"); pad.x = insetL + 40 * d; pad.y = 34 * d; pad.r = 24 * d; targets.add(pad);
        // 游戏帮助页（Switch 版键位）：L 显示地上物品名；按下左摇杆 = 跑 / 走切换；按下右摇杆 = 换武器（按住 = 表情轮，游戏自己分点按 / 按住）
        Target labels = new Target(KEY, L, "名"); labels.x = width - insetR - 146 * d; labels.y = 34 * d; labels.r = 22 * d; targets.add(labels);
        Target run = new Target(KEY, LS, "跑"); run.x = insetL + 46 * d; run.y = height - insetB - 214 * d; run.r = 22 * d; targets.add(run);
        Target swap = new Target(KEY, RS, "换"); swap.x = mainX - 176 * d; swap.y = mainY + 30 * d; swap.r = 22 * d; targets.add(swap);
        stickZoneRight = width * 0.45f; stickZoneTop = 64 * d; stickZoneBottom = height - Math.max(insetB, 20 * d);
        stickRadius = 64 * d; restX = insetL + 120 * d; restY = height - insetB - 110 * d;
        cancel();
    }

    private Target targetAt(float x, float y) {
        Target best = null;
        for (Target t : targets) if (t.hit(x, y, t.kind == BELT ? 1.25f : t.kind == POTION ? 1.05f : 1.15f) && (best == null || t.kind != MAIN)) best = t;
        return best;
    }

    boolean hit(float x, float y) { return targetAt(x, y) != null || inStickZone(x, y); }
    /** 点在某个控件上（不算摇杆区）：游戏面板开着时，其余地方的触点交给游戏的界面。 */
    boolean onTarget(float x, float y) { return targetAt(x, y) != null; }
    private boolean inStickZone(float x, float y) { return x <= stickZoneRight && y >= stickZoneTop && y <= stickZoneBottom; }

    void down(int id, float x, float y, long nowMs) {
        now = nowMs;
        Finger f = new Finger(); f.id = id; f.downX = f.x = x; f.downY = f.y = y; f.downMs = nowMs;
        Target t = targetAt(x, y);
        if (t == null) {
            if (stick != null || !inStickZone(x, y)) return;   // 一根摇杆；区外空白不管
            stick = f;
            stickOriginX = Math.max(insetL + stickRadius, Math.min(x, stickZoneRight));
            stickOriginY = Math.max(stickZoneTop + stickRadius / 2, Math.min(y, height - insetB - stickRadius));
        } else {
            f.target = t;
            if (t.kind == SET) { set2 = !set2; }
            else if (t.kind == PAD) { wantPad = true; }
            else if (t.kind == MAIN || t.kind == SKILL) {
                f.set2 = set2;
                f.keyAtMs = set2 ? nowMs + ZL_LEAD_MS : nowMs;
            }
            if (t.kind == KEY && t.bit == PLUS) wantPad = true;   // 菜单打开后要用方向键 / ABXY 导航
        }
        fingers.add(f);
        update();
    }

    void move(int id, float x, float y, long nowMs) {
        now = nowMs;
        Finger f = find(id);
        if (f == null) return;
        f.x = x; f.y = y;
        if (f.target != null && (f.target.kind == MAIN || f.target.kind == SKILL) && !f.aiming
                && Math.hypot(x - f.downX, y - f.downY) > AIM_START_DP * density) f.aiming = true;
        update();
    }

    void up(int id, long nowMs) {
        now = nowMs;
        Finger f = find(id);
        if (f == null) return;
        fingers.remove(f);
        if (f == stick) stick = null;
        else if (f.target != null) {
            int bit = f.target.kind == MAIN || f.target.kind == SKILL || isBelt(f.target.kind) || f.target.kind == KEY ? f.target.bit : 0;
            if (bit != 0) {
                long keyAt = f.target.kind == MAIN || f.target.kind == SKILL ? f.keyAtMs : f.downMs;
                if (nowMs < keyAt + KEY_MIN_MS) pulses.add(new Pulse(bit, keyAt, keyAt + KEY_MIN_MS, f.set2));   // 第二组没等到键 / 按得太短：补足
            }
        }
        update();
    }

    void cancel() {
        fingers.clear(); pulses.clear(); stick = null; zlPeekUntil = 0;
        update();
    }

    /** 到点的时序（第二组键按下、补发的脉冲收回）；返回输出是否变了。 */
    boolean tick(long nowMs) {
        now = nowMs;
        int before = buttons;
        update();
        return before != buttons;
    }

    /** 下一个需要 tick 的时刻（-1 = 没有）。 */
    long nextDeadline() {
        long next = Long.MAX_VALUE;
        for (Finger f : fingers) if (f.target != null && !f.keyDown && (f.target.kind == MAIN || f.target.kind == SKILL)) next = Math.min(next, f.keyAtMs);
        for (Pulse p : pulses) next = Math.min(next, now < p.startMs ? p.startMs : p.untilMs);
        if (now < zlPeekUntil) next = Math.min(next, zlPeekUntil);
        return next == Long.MAX_VALUE ? -1 : next;
    }

    private Finger find(int id) { for (Finger f : fingers) if (f.id == id) return f; return null; }

    private static int axis(float v) { return Math.round(Math.max(-1f, Math.min(1f, v)) * 32767f); }

    private void update() {
        pulses.removeIf(p -> now >= p.untilMs);
        int out = 0; boolean zl = false, belt = false;
        axes[0] = axes[1] = axes[2] = axes[3] = 0;
        for (Target t : targets) t.pressed = t.kind == SET ? set2 : false;
        for (Finger f : fingers) {
            if (f == stick) {
                float dx = (f.x - f.downX) / stickRadius, dy = (f.y - f.downY) / stickRadius;
                float len = (float) Math.hypot(dx, dy);
                if (len > 1) { dx /= len; dy /= len; len = 1; }
                if (len > STICK_DEADZONE) { axes[0] = axis(dx); axes[1] = axis(-dy); }
                continue;
            }
            Target t = f.target;
            if (t == null) continue;
            switch (t.kind) {
                case MAIN: case SKILL:
                    t.pressed = true;
                    if (f.set2) zl = true;
                    if (now >= f.keyAtMs) { f.keyDown = true; out |= t.bit; }
                    if (f.aiming) {   // 拖着技能键：方向交给右摇杆
                        float dx = (f.x - f.downX) / stickRadius, dy = (f.y - f.downY) / stickRadius;
                        float len = (float) Math.hypot(dx, dy);
                        if (len > 1) { dx /= len; dy /= len; }
                        axes[2] = axis(dx); axes[3] = axis(-dy);
                    }
                    break;
                case BELT: case POTION: t.pressed = true; out |= t.bit; belt = true; break;
                case KEY: t.pressed = true; out |= t.bit; break;
                default: t.pressed = t.kind == SET ? set2 : true; break;
            }
        }
        for (Pulse p : pulses) {
            if (p.zl) zl = true;
            if (now < p.startMs) continue;
            out |= p.bit;
            if ((p.bit & (LEFT | UP | DOWN | RIGHT)) != 0) belt = true;
        }
        // 喝药时不带 ZL（ZL + 十字键在手柄版是另一种操作），第二组的技能键也让开，松开药水后照规矩再领先
        if (!belt && now < zlPeekUntil) zl = true;   // 看一眼第二组（技能栏换成第二组，好截图标）
        if (belt) { if (zl) out &= ~(A | B | X | Y | R | ZR); zl = false; }
        if (zl) out |= ZL;
        buttons = out;
        if (zl != zlWas) {   // 记下 ZL 按着的时段：HUD 截图按录下时刻分辨是哪一组
            int i = zlN % ZL_HIST;
            if (zl) { zlOn[i] = now; zlOff[i] = Long.MAX_VALUE; } else { zlOff[i] = now; zlN++; }
            zlWas = zl;
        }
    }

    private static final int ZL_HIST = 16;
    private final long[] zlOn = new long[ZL_HIST], zlOff = new long[ZL_HIST];
    private int zlN; private boolean zlWas;
    private long zlPeekUntil;
    /** 单按 ZL 一会儿（不带别的键）：游戏技能栏换成第二组。 */
    void peekZl(long nowMs, long ms) { now = nowMs; zlPeekUntil = nowMs + ms; update(); }
    /** [a, b] 里 ZL：0 = 一直没按，2 = 一直按着，1 = 有按有松（或记录不够）。 */
    int zlState(long a, long b) {
        int n = zlWas ? zlN + 1 : zlN;
        for (int k = Math.max(0, n - ZL_HIST); k < n; k++) {
            int i = k % ZL_HIST; long on = zlOn[i], off = zlOff[i];
            if (on <= a && off >= b) return 2;
            if (on <= b && off >= a) return 1;
        }
        if (n > ZL_HIST && zlOn[n % ZL_HIST] > a) return 1;   // 更早的记录已被覆盖
        return 0;
    }
}
