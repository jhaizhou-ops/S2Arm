package org.s2arm.android;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;

/**
 * Draws TouchPad over the game surface and feeds it the touches. Built in code only (no XML
 * constructor), and a gamepad surface rather than a clickable control: every touch is pad input,
 * so there is no click to report.
 */
@android.annotation.SuppressLint({"ViewConstructor", "ClickableViewAccessibility"})
final class TouchPadView extends View {
    interface Listener {
        void onTouchPad(TouchPad pad);
        /** Exactly four fingers held for MENU_HOLD_MS (the iOS gesture): the in-game touch menu. */
        default void onTouchMenu() { }
    }
    static final long MENU_HOLD_MS = 1500;

    private final TouchPad pad = new TouchPad();
    // d2 战斗触屏（D2Touch）：开着时战斗态用它，按了菜单 / 「手柄」切到通用手柄，左上「战斗」再切回
    private final D2Touch d2 = new D2Touch();
    private boolean d2Enabled, d2Combat = true;
    private final Runnable d2Tick = this::d2Tick;
    private final Listener listener;
    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    private int lastButtons;
    private final long[] viewport = new long[8];
    private final GameTouch gameTouch = new GameTouch(this::publishGameTouch);
    private boolean controlsVisible = true;
    private boolean trace;
    private boolean editing;
    private int opacityPercent = 100;

    int opacityPercent() { return opacityPercent; }
    void setOpacityPercent(int percent) {
        opacityPercent = Math.max(0, Math.min(100, percent));
        invalidate();
    }

    void scaleEditingButtons(double factor) {
        if (!editing) return;
        // Snapshot drags before rebuilding controls; Save/Cancel still own persistence.
        setLayout(pad.editedLayout(TouchLayoutStore.MINE, "My layout").withButtonScale(factor));
    }

    private int appearanceColor(int color) {
        if (editing) return color; // keep controls discoverable even at zero runtime opacity
        int alpha = ((color >>> 24) * opacityPercent + 50) / 100;
        return (color & 0x00FFFFFF) | (alpha << 24);
    }
    private TouchPad.Control dragging;
    private int dragPointer = -1;
    private float dragX, dragY;
    interface EditDragListener { void onEditDrag(boolean dragging); }
    private EditDragListener editDrag = dragging -> { };
    /** The editor bar fades while a control is dragged, so a control can pass under it. */
    void setEditDragListener(EditDragListener listener) { editDrag = listener; }
    private final Runnable menuHold = this::openMenu;
    void setTrace(boolean enabled) { trace = enabled; TouchInputBridge.touchTrace(enabled); }

    boolean gameTouchEnabled() { return gameTouch.enabled(); }
    boolean controlsVisible() { return controlsVisible; }
    void setControlsVisible(boolean visible) {
        if (controlsVisible == visible) return;
        release();
        controlsVisible = visible;
        invalidate();
    }

    void setGameTouchEnabled(boolean enabled) {
        release();
        int result = TouchInputBridge.touchEnable(enabled);
        if (result != 0) throw new IllegalStateException("experimental touch unavailable: " + result);
        gameTouch.enable(enabled);
    }

    // A-W6 candidate: Switch touch region, excluding widescreen extensions.
    // Handheld mode only; compositor supplies geometry/rotation, never guessed here.
    // The diagnostic presenter intentionally never calls it.
    void setGameViewport(long generation, long revision, float left, float top, float width, float height) {
        gameTouch.viewport(generation, revision, left, top, width, height);
    }

    void revokeGameViewport() {
        gameTouch.revokeViewport();
        TouchInputBridge.touchViewportRevoke();
    }

    void retireGameViewport() {
        gameTouch.revokeViewport();
        TouchInputBridge.touchViewportRetire();
    }

    private int publishGameTouch(int[] points, int count, int flags, long ns) {
        int result = TouchInputBridge.touchFrame(points, count, flags, ns, viewport[0], viewport[1]);
        if (trace) android.util.Log.i("S2Arm", "touch publish: count=" + count + " flags=" + flags
            + " result=" + result + (count == 0 ? "" : " first=" + points[0] + ":" + points[1] + "," + points[2]));
        // A compositor change raced this event. Native code already cancelled
        // the old contacts; do not publish coordinates from the previous image.
        if (result == -3) return 0;
        return result;
    }

    private void refreshGameViewport() {
        if (!gameTouch.enabled()) return;
        int result = TouchInputBridge.touchViewport(viewport);
        if (trace) android.util.Log.i("S2Arm", "touch viewport: result=" + result + " generation=" + viewport[0]
            + " revision=" + viewport[1] + " rect=" + viewport[2] + "," + viewport[3] + "," + viewport[4] + "," + viewport[5]
            + " buffer=" + viewport[6] + "x" + viewport[7] + " view=" + getWidth() + "x" + getHeight());
        // viewport[6,7] 是发布坐标系 = 画面 surface 的像素尺寸。本 view 铺满整个窗口
        // （虚拟键留在两侧黑边上），画面 surface 在窗口里居中，所以发布的矩形平移
        // 半个边差即本 view 坐标；surface 还没被布进窗口时撤销等下一次。
        long bw = viewport[6], bh = viewport[7];
        if (result == -4 || bw <= 0 || bh <= 0 || bw > getWidth() || bh > getHeight()) {
            gameTouch.revokeViewport();
            return;
        }
        if (result != 0) throw new IllegalStateException("touch viewport unavailable: " + result);
        setGameViewport(viewport[0], viewport[1],
                viewport[2] + (getWidth() - bw) / 2, viewport[3] + (getHeight() - bh) / 2,
                viewport[4], viewport[5]);
    }

    private void movePointer(int id, float x, float y) {
        TouchRouting.move(pad, gameTouch, id, x, y);
    }

    TouchPadView(Context context, Listener listener) {
        super(context);
        this.listener = listener;
        ring.setStyle(Paint.Style.STROKE);
        ring.setStrokeWidth(3 * context.getResources().getDisplayMetrics().density);
        ring.setColor(0x99FFFFFF);
        text.setColor(0xCCFFFFFF);
        text.setTextAlign(Paint.Align.CENTER);
    }

    private int insetLeft, insetTop, insetRight, insetBottom;

    TouchPad pad() { return pad; }

    boolean d2Enabled() { return d2Enabled; }
    void setD2Enabled(boolean enabled) {
        if (d2Enabled == enabled) return;
        release();
        d2Enabled = enabled; d2Combat = true;
        relayout();
    }
    private boolean d2Active() { return d2Enabled && d2Combat && !editing; }
    /** 发给游戏的输入：d2 战斗态取 D2Touch，否则取通用手柄。 */
    int inputButtons() { return d2Active() ? d2.buttons() : pad.buttons(); }
    int inputLeftX() { return d2Active() ? d2.leftX() : pad.leftX(); }
    int inputLeftY() { return d2Active() ? d2.leftY() : pad.leftY(); }
    int inputRightX() { return d2Active() ? d2.rightX() : pad.rightX(); }
    int inputRightY() { return d2Active() ? d2.rightY() : pad.rightY(); }

    // d2 多页背包翻页（通用手柄态 = 游戏菜单开着时）：「−」与「+」之间画「◀ 页/10 ▶」，点 ◀ / ▶ 请求换页
    interface BagHost {
        int status();   // 活动页 1–10 | 0x100 停用 | 0x200 本局有角色
        void request(int page);
        /** HUD 截条（NativeBridge.hudPixels）；0 = 没有 */
        default int hud(int[] out, long[] meta, boolean force) { return 0; }
    }

    // d2 HUD 图标：截条覆盖游戏 1280x720 里 x 330..862、y 652..714（见 backend_vulkan_wsi.inc「HUD 截条」）。
    // 技能栏六格依次是 A B Y X R ZR（格左 x = 336 + 44.6i，y 666，约 43x39）；腰带四格格左 x = 676 + 44.3i，y 663，约 43x42。
    private static final float HUD_X0 = 330, HUD_Y0 = 652, HUD_GW = 532, HUD_GH = 62;
    private final int[] hudBuf = new int[532 * 2 * 62 * 2];
    private final long[] hudMeta = new long[2];
    private long hudSeq = -1, hudForceAt, hudPeekAt, hudSet2At;
    private android.graphics.Bitmap hudSkills1, hudSkills2, hudBelt;   // 第一组技能栏、第二组技能栏、腰带（取最新一张）
    private boolean hudPolling;
    private final Runnable hudTick = this::hudTick;
    private final android.graphics.Rect hudSrc = new android.graphics.Rect();
    private final android.graphics.RectF hudDst = new android.graphics.RectF();
    private final android.graphics.Path hudClip = new android.graphics.Path();
    private final Paint hudPaint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Paint small = new Paint(Paint.ANTI_ALIAS_FLAG);

    private static int skillSlot(int bit) {
        switch (bit) { case D2Touch.A: return 0; case D2Touch.B: return 1; case D2Touch.Y: return 2; case D2Touch.X: return 3; case D2Touch.R: return 4; case D2Touch.ZR: return 5; default: return -1; }
    }
    /** 每半秒取一次截条；有新图就按录下时 ZL 的状态归到第一 / 第二组。切到第二组而没有（或旧了）第二组图标时，单按 ZL 半秒并要一张。 */
    private void hudTick() {
        if (bagHost == null || !d2Active() || !controlsVisible) { hudPolling = false; return; }
        long now = android.os.SystemClock.uptimeMillis();
        boolean force = hudForceAt != 0 && now >= hudForceAt;
        if (force) hudForceAt = 0;
        int wh = bagHost.hud(hudBuf, hudMeta, force);
        if (wh != 0 && hudMeta[0] != hudSeq) {
            hudSeq = hudMeta[0];
            int w = wh >>> 16, h = wh & 0xffff;
            android.graphics.Bitmap bmp = android.graphics.Bitmap.createBitmap(hudBuf, 0, w, w, h, android.graphics.Bitmap.Config.ARGB_8888);
            long t = hudMeta[1];
            hudBelt = bmp;
            if (d2.zlState(t - 300, t + 30) == 0) hudSkills1 = bmp;
            else if (d2.zlState(t - 250, t + 20) == 2) { hudSkills2 = bmp; hudSet2At = now; }
            invalidate();
        }
        if (d2.set2() && d2.idle() && hudForceAt == 0 && now - hudPeekAt > 5000 && (hudSkills2 == null || now - hudSet2At > 60000)) {
            hudPeekAt = now;
            d2.peekZl(now, 520);
            listener.onTouchPad(pad);
            d2Schedule();
            hudForceAt = now + 270;
            postDelayed(hudTick, 280);
            return;
        }
        long next = hudForceAt != 0 ? Math.max(10, hudForceAt - now + 10) : 500;
        removeCallbacks(hudTick);
        postDelayed(hudTick, next);
    }
    /** 把截条里游戏坐标 (gx, gy, gw, gh) 那块画进圆 (cx, cy, r)，内容占圆的 fit 倍外接正方形。 */
    private void drawHudIcon(Canvas canvas, android.graphics.Bitmap bmp, float gx, float gy, float gw, float gh, float cx, float cy, float r, float fit) {
        float sx = bmp.getWidth() / HUD_GW, sy = bmp.getHeight() / HUD_GH;
        hudSrc.set(Math.round((gx - HUD_X0) * sx), Math.round((gy - HUD_Y0) * sy), Math.round((gx - HUD_X0 + gw) * sx), Math.round((gy - HUD_Y0 + gh) * sy));
        float half = r * fit;
        hudDst.set(cx - half, cy - half, cx + half, cy + half);
        hudClip.reset(); hudClip.addCircle(cx, cy, r, android.graphics.Path.Direction.CW);
        hudPaint.setAlpha(Math.max(0, Math.min(255, opacityPercent * 255 / 100)));
        canvas.save(); canvas.clipPath(hudClip); canvas.drawBitmap(bmp, hudSrc, hudDst, hudPaint); canvas.restore();
    }
    private BagHost bagHost;
    private final Runnable bagTick = this::invalidate;
    void setBagHost(BagHost host) { bagHost = host; invalidate(); }
    /** {◀ x, ▶ x, 页码 x, y, 半径}；不显示时 null */
    private float[] bagGeom() {
        if (bagHost == null || !d2Enabled || d2Combat || editing || !controlsVisible) return null;
        TouchPad.Control minus = null, plus = null;
        for (TouchPad.Control c : pad.controls()) { if ("MINUS".equals(c.id)) minus = c; else if ("PLUS".equals(c.id)) plus = c; }
        if (minus == null || plus == null) return null;
        float gap = plus.x - minus.x, r = Math.min(18 * getResources().getDisplayMetrics().density, gap * 0.14f);
        return new float[] {minus.x + gap * 0.3f, minus.x + gap * 0.7f, minus.x + gap * 0.5f, (minus.y + plus.y) / 2, r};
    }
    /** 点在 ◀（-1）/ ▶（+1）上就请求换页并返回 true */
    private boolean bagTap(float x, float y) {
        float[] g = bagGeom(); if (g == null) return false;
        int dir = Math.hypot(x - g[0], y - g[3]) <= g[4] * 1.3 ? -1 : Math.hypot(x - g[1], y - g[3]) <= g[4] * 1.3 ? 1 : 0;
        if (dir == 0) return false;
        int st = bagHost.status();
        if ((st & 0x200) == 0 || (st & 0x100) != 0) return true;   // 没有角色 / 停用：吃掉这一下，不发给游戏
        int cur = st & 0xff, next = ((cur - 1 + dir + 10) % 10) + 1;
        bagHost.request(next);
        performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
        removeCallbacks(bagTick); postDelayed(bagTick, 120);
        return true;
    }
    private void drawBag(Canvas canvas) {
        float[] g = bagGeom(); if (g == null) return;
        int st = bagHost.status(); boolean live = (st & 0x200) != 0 && (st & 0x100) == 0;
        fill.setColor(appearanceColor(live ? 0x55FFC864 : 0x22FFFFFF));
        for (int i = 0; i < 2; i++) { canvas.drawCircle(g[i], g[3], g[4], fill); canvas.drawCircle(g[i], g[3], g[4], ring); }
        text.setTextSize(g[4] * 0.9f);
        canvas.drawText("◀", g[0], g[3] + text.getTextSize() / 3, text);
        canvas.drawText("▶", g[1], g[3] + text.getTextSize() / 3, text);
        String label = (st & 0x100) != 0 ? "—" : (st & 0x200) == 0 ? "背包" : (st & 0xff) + "/10";
        text.setTextSize(g[4] * 0.85f);
        canvas.drawText(label, g[2], g[3] + text.getTextSize() / 3, text);
        float[] s = sortGeom();
        if (s != null) {   // 整理（游戏自带）
            fill.setColor(appearanceColor(0x55FFC864));
            canvas.drawCircle(s[0], s[1], s[2], fill); canvas.drawCircle(s[0], s[1], s[2], ring);
            text.setTextSize(s[2] * 0.62f);
            canvas.drawText("整理", s[0], s[1] + text.getTextSize() / 3, text);
        }
        removeCallbacks(bagTick); postDelayed(bagTick, 500);   // 页码跟着刷新
    }

    private float d2ToggleX() { return insetLeft + 40 * getResources().getDisplayMetrics().density; }
    private float d2ToggleY() { return 34 * getResources().getDisplayMetrics().density; }
    private float d2ToggleR() { return 24 * getResources().getDisplayMetrics().density; }

    private void d2Tick() {
        if (!d2Active()) return;
        if (d2.tick(android.os.SystemClock.uptimeMillis())) { listener.onTouchPad(pad); invalidate(); }
        d2Schedule();
    }
    private void d2Schedule() {
        removeCallbacks(d2Tick);
        long due = d2.nextDeadline();
        if (due >= 0) postDelayed(d2Tick, Math.max(0, due - android.os.SystemClock.uptimeMillis()));
        else if (d2.idle() && d2.takePadRequest()) { d2Combat = false; d2.cancel(); pad.cancel(); listener.onTouchPad(pad); invalidate(); }
    }
    private void setD2Combat(boolean combat) {
        release();
        d2Combat = combat;
        listener.onTouchPad(pad);
        invalidate();
    }

    private boolean handleD2Event(MotionEvent e) {
        int index = e.getActionIndex();
        long t = e.getEventTime();
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN:
                d2.down(e.getPointerId(index), e.getX(index), e.getY(index), t);
                break;
            case MotionEvent.ACTION_MOVE:
                for (int i = 0; i < e.getPointerCount(); i++) d2.move(e.getPointerId(i), e.getX(i), e.getY(i), t);
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
                d2.up(e.getPointerId(index), t);
                break;
            case MotionEvent.ACTION_CANCEL:
                release();
                return true;
            default:
                return true;
        }
        int pressed = d2.buttons() & ~lastButtons;
        if (pressed != 0) performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
        lastButtons = d2.buttons();
        listener.onTouchPad(pad);
        d2Schedule();
        invalidate();
        return true;
    }

    /** Use a player layout (null = built-in) and lay it out now. */
    void setLayout(TouchLayout layout) {
        pad.setLayout(layout);
        relayout();
    }

    boolean editing() { return editing; }

    /** Drag mode: every control can be moved; nothing reaches the game or the pad's input state. */
    void beginEditing() {
        release();
        editing = true;
        invalidate();
    }

    /** Leave drag mode; the caller saves pad().editedLayout(...) first, or drops the drags with setLayout. */
    void endEditing() {
        editing = false;
        dragging = null;
        dragPointer = -1;
        relayout();
    }

    /** System bars / cutouts: keep the controls out from under them. */
    void setInsets(int left, int top, int right, int bottom) {
        insetLeft = left; insetTop = top; insetRight = right; insetBottom = bottom;
        relayout();
    }

    @Override protected void onSizeChanged(int w, int h, int oldw, int oldh) { relayout(); }

    private void relayout() {
        dragging = null;   // layout() rebuilds the controls; an editor drag restarts from the new places
        dragPointer = -1;
        if (getWidth() == 0 || getHeight() == 0) return;
        pad.cancel();
        revokeGameViewport();
        pad.layout(insetLeft, insetTop, getWidth() - insetLeft - insetRight, getHeight() - insetTop - insetBottom);
        d2.layout(getWidth(), getHeight(), getResources().getDisplayMetrics().density, insetLeft, insetRight, insetBottom);
        listener.onTouchPad(pad);
        invalidate();
    }

    // d2 界面触屏：游戏有面板开着（背包、NPC、储物箱……）时，没点在我方控件上的触点整段交给游戏自己的界面（原生转成鼠标点击）
    interface UiHost { int status(); void event(int phase, int id, float x, float y); void sort(); }
    private UiHost uiHost;
    private final java.util.HashSet<Integer> uiFingers = new java.util.HashSet<>();
    private int uiStatus; private long uiStatusAt;
    void setUiHost(UiHost host) { uiHost = host; }
    private int uiStatusNow() {
        long now = android.os.SystemClock.uptimeMillis();
        if (uiHost != null && now - uiStatusAt > 80) { uiStatus = uiHost.status(); uiStatusAt = now; }
        return uiHost == null ? 0 : uiStatus;
    }
    /** 游戏画面（16:9 居中）里的归一坐标；画面外返回 null */
    private float[] gameNorm(float x, float y) {
        float w = getWidth(), h = getHeight(), gw = Math.min(w, h * 16f / 9f), gh = gw * 9f / 16f, gx = (w - gw) / 2, gy = (h - gh) / 2;
        float nx = (x - gx) / gw, ny = (y - gy) / gh;
        return nx < 0 || nx > 1 || ny < 0 || ny > 1 ? null : new float[] {nx, ny};
    }
    private boolean ourControlAt(float x, float y) {
        if (!controlsVisible) return false;
        if (d2Active()) return d2.onTarget(x, y);
        if (d2Enabled) {
            float dx = x - d2ToggleX(), dy = y - d2ToggleY(), r = d2ToggleR() * 1.2f;
            if (dx * dx + dy * dy <= r * r) return true;
            float[] g = bagGeom();
            if (g != null && (Math.hypot(x - g[0], y - g[3]) <= g[4] * 1.3 || Math.hypot(x - g[1], y - g[3]) <= g[4] * 1.3 || sortHit(x, y))) return true;
        }
        return pad.hit(x, y);
    }
    /** 返回 true = 这个事件已经全部交给游戏界面 */
    private boolean routeUi(MotionEvent e) {
        int act = e.getActionMasked(), index = e.getActionIndex(), id = e.getPointerId(index);
        switch (act) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                if ((uiStatusNow() & 1) == 0 || ourControlAt(e.getX(index), e.getY(index))) return false;
                float[] n = gameNorm(e.getX(index), e.getY(index)); if (n == null) return false;
                uiFingers.add(id); uiHost.event(0, id, n[0], n[1]); return true;
            }
            case MotionEvent.ACTION_MOVE: {
                if (uiFingers.isEmpty()) return false;
                for (int i = 0; i < e.getPointerCount(); i++) {
                    int pid = e.getPointerId(i); if (!uiFingers.contains(pid)) continue;
                    float[] n = gameNorm(e.getX(i), e.getY(i)); if (n != null) uiHost.event(1, pid, n[0], n[1]);
                }
                return uiFingers.size() == e.getPointerCount();
            }
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP: {
                if (!uiFingers.remove(id)) return false;
                float[] n = gameNorm(e.getX(index), e.getY(index));
                if (n != null) uiHost.event(2, id, n[0], n[1]); else uiHost.event(3, id, 0, 0);
                return true;
            }
            case MotionEvent.ACTION_CANCEL:
                for (int pid : uiFingers) uiHost.event(3, pid, 0, 0);
                uiFingers.clear();
                return false;
            default:
                return false;
        }
    }
    /** 「整理」键：翻页条正下方（只在背包开着时画） */
    private float[] sortGeom() {
        float[] g = bagGeom(); if (g == null || (uiStatusNow() & 4) == 0) return null;
        return new float[] {g[2], g[3] + g[4] * 2.6f, g[4] * 1.15f};
    }
    private boolean sortHit(float x, float y) { float[] s = sortGeom(); return s != null && Math.hypot(x - s[0], y - s[1]) <= s[2] * 1.2; }

    @Override public boolean onTouchEvent(MotionEvent e) {
        if (editing) return handleEditEvent(e);
        if (uiHost != null && routeUi(e)) return true;
        watchMenuHold(e);
        if (d2Active() && controlsVisible) return handleD2Event(e);
        if (d2Enabled && controlsVisible && e.getActionMasked() == MotionEvent.ACTION_DOWN) {   // 通用手柄态：左上「战斗」切回
            float dx = e.getX() - d2ToggleX(), dy = e.getY() - d2ToggleY(), r = d2ToggleR() * 1.2f;
            if (dx * dx + dy * dy <= r * r) { setD2Combat(true); return true; }
            if (bagTap(e.getX(), e.getY())) return true;   // 翻页
            if (uiHost != null && sortHit(e.getX(), e.getY())) { uiHost.sort(); performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY); return true; }   // 整理（游戏自带）
        }
        try {
            return handleTouchEvent(e);
        } catch (IllegalArgumentException | IllegalStateException error) {
            // Invalid/overflowing contacts or a failed JNI publisher cancel the
            // experiment; they must not crash the Activity or leave controls held.
            gameTouch.enable(false);
            TouchInputBridge.touchEnable(false);
            release();
            android.util.Log.e("S2Arm", "Experimental touch disabled: " + error.getMessage());
            return true;
        }
    }

    private boolean handleTouchEvent(MotionEvent e) {
        refreshGameViewport();
        int index = e.getActionIndex();
        // Pointer transitions also carry updated positions of the other contacts.
        if (gameTouch.enabled() && e.getActionMasked() != MotionEvent.ACTION_MOVE)
            for (int i = 0; i < e.getPointerCount(); i++)
                if (gameTouch.owns(e.getPointerId(i)))
                    gameTouch.move(e.getPointerId(i), e.getX(i), e.getY(i));
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN:
                TouchRouting.down(pad, gameTouch, controlsVisible,
                        e.getPointerId(index), e.getX(index), e.getY(index));
                break;
            case MotionEvent.ACTION_MOVE:
                for (int h = 0; gameTouch.enabled() && h < e.getHistorySize(); h++) {
                    for (int i = 0; i < e.getPointerCount(); i++)
                        movePointer(e.getPointerId(i), e.getHistoricalX(i, h), e.getHistoricalY(i, h));
                    gameTouch.publish(e.getHistoricalEventTime(h) * 1_000_000L);
                }
                for (int i = 0; i < e.getPointerCount(); i++) movePointer(e.getPointerId(i), e.getX(i), e.getY(i));
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
                TouchRouting.up(pad, gameTouch, e.getPointerId(index));
                break;
            case MotionEvent.ACTION_CANCEL:
                android.util.Log.i("S2Arm", "touch MotionEvent ACTION_CANCEL");
                release();
                return true;
            default:
                return true;
        }
        gameTouch.publish(e.getEventTime() * 1_000_000L);
        int pressed = pad.buttons() & ~lastButtons;
        if (pressed != 0) performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
        // d2：通用手柄态下松开「+」= 游戏菜单关了，自动回战斗布局（B 不算：菜单里 B 也可能只是退回上一级）
        boolean plusReleased = d2Enabled && (lastButtons & (1 << 10)) != 0 && (pad.buttons() & (1 << 10)) == 0;
        lastButtons = pad.buttons();
        listener.onTouchPad(pad);
        if (plusReleased) { setD2Combat(true); return true; }
        invalidate();
        return true;
    }

    private void openMenu() {
        // The four fingers may be on the game (passthrough): lift them there before the menu opens.
        release();
        listener.onTouchMenu();
    }

    private void watchMenuHold(MotionEvent e) {
        int action = e.getActionMasked();
        int down = e.getPointerCount() - (action == MotionEvent.ACTION_POINTER_UP || action == MotionEvent.ACTION_UP ? 1 : 0);
        if (action == MotionEvent.ACTION_POINTER_DOWN && down == 4) postDelayed(menuHold, MENU_HOLD_MS);
        else if (down != 4 || action == MotionEvent.ACTION_CANCEL) removeCallbacks(menuHold);
    }

    private boolean handleEditEvent(MotionEvent e) {
        int index = e.getActionIndex();
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN:
                if (dragging != null) break;   // one control at a time
                dragging = pad.controlAt(e.getX(index), e.getY(index));
                if (dragging == null) break;
                dragPointer = e.getPointerId(index);
                dragX = dragging.x - e.getX(index); dragY = dragging.y - e.getY(index);
                editDrag.onEditDrag(true);
                performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                break;
            case MotionEvent.ACTION_MOVE: {
                int i = dragging == null ? -1 : e.findPointerIndex(dragPointer);
                if (i >= 0) pad.moveControl(dragging, e.getX(i) + dragX, e.getY(i) + dragY);
                break;
            }
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
                if (e.getPointerId(index) == dragPointer) { dragging = null; dragPointer = -1; editDrag.onEditDrag(false); }
                break;
            case MotionEvent.ACTION_CANCEL:
                dragging = null; dragPointer = -1;
                editDrag.onEditDrag(false);
                break;
            default:
                break;
        }
        invalidate();
        return true;
    }

    /** Lifted fingers we never saw (focus loss, pause): release everything. */
    void release() {
        removeCallbacks(menuHold);
        removeCallbacks(d2Tick);
        d2.cancel();
        pad.cancel();
        gameTouch.cancel();
        lastButtons = 0;
        listener.onTouchPad(pad);
        invalidate();
    }

    @Override protected void onDraw(Canvas canvas) {
        if (!controlsVisible && !editing) return;
        if (editing) canvas.drawColor(0x66000000);   // the game dims; every control can be dragged
        ring.setColor(appearanceColor(0x99FFFFFF));
        text.setColor(appearanceColor(0xCCFFFFFF));
        if (d2Active()) { drawD2(canvas); return; }
        if (d2Enabled && !editing) {   // 通用手柄态：左上「战斗」
            fill.setColor(appearanceColor(0x40FFC864));
            canvas.drawCircle(d2ToggleX(), d2ToggleY(), d2ToggleR(), fill);
            canvas.drawCircle(d2ToggleX(), d2ToggleY(), d2ToggleR(), ring);
            text.setTextSize(d2ToggleR() * 0.62f);
            canvas.drawText("战斗", d2ToggleX(), d2ToggleY() + text.getTextSize() / 3, text);
            drawBag(canvas);
        }
        for (TouchPad.Control c : pad.controls()) {
            fill.setColor(appearanceColor(editing ? (c == dragging ? 0x8800C8FF : 0x40FFFFFF) : c.pressed ? 0x66FFFFFF : 0x26FFFFFF));
            if (c.kind == TouchPad.BUTTON) {
                // F01 key frame; a round key (corner == half side) draws the same disc as before.
                canvas.drawRoundRect(c.x - c.halfWidth, c.y - c.halfHeight, c.x + c.halfWidth, c.y + c.halfHeight,
                        c.corner, c.corner, fill);
                canvas.drawRoundRect(c.x - c.halfWidth, c.y - c.halfHeight, c.x + c.halfWidth, c.y + c.halfHeight,
                        c.corner, c.corner, ring);
            } else {
                canvas.drawCircle(c.x, c.y, c.radius, fill);
                canvas.drawCircle(c.x, c.y, c.radius, ring);
            }
            if (c.kind == TouchPad.STICK) {
                fill.setColor(appearanceColor(c.pressed ? 0xAAFFFFFF : 0x55FFFFFF));
                canvas.drawCircle(c.x + c.knobX * c.radius, c.y + c.knobY * c.radius, c.radius * 0.45f, fill);
            } else if (c.kind == TouchPad.DPAD) {
                float a = c.radius * 0.55f;
                text.setTextSize(c.radius * 0.45f);
                canvas.drawText("▲", c.x, c.y - a + text.getTextSize() / 3, text);
                canvas.drawText("▼", c.x, c.y + a + text.getTextSize() / 3, text);
                canvas.drawText("◀", c.x - a, c.y + text.getTextSize() / 3, text);
                canvas.drawText("▶", c.x + a, c.y + text.getTextSize() / 3, text);
            } else {
                text.setTextSize(Math.min(c.halfWidth, c.halfHeight) * 0.8f);
                canvas.drawText(c.label, c.x, c.y + text.getTextSize() / 3, text);
            }
        }
    }

    private void drawD2(Canvas canvas) {
        float[] s = d2.stickDraw();
        float sr = d2.stickRadius();
        fill.setColor(appearanceColor(s[4] != 0 ? 0x33FFFFFF : 0x1AFFFFFF));
        canvas.drawCircle(s[0], s[1], sr, fill);
        canvas.drawCircle(s[0], s[1], sr, ring);
        fill.setColor(appearanceColor(s[4] != 0 ? 0xAAFFFFFF : 0x44FFFFFF));
        canvas.drawCircle(s[2], s[3], sr * 0.42f, fill);
        if (!hudPolling && bagHost != null) { hudPolling = true; post(hudTick); }
        android.graphics.Bitmap skills = d2.set2() ? hudSkills2 : hudSkills1;
        D2Touch.Target main = null;
        for (D2Touch.Target t : d2.targets()) if (t.kind == D2Touch.MAIN) main = t;
        small.setTextAlign(Paint.Align.CENTER);
        small.setColor(appearanceColor(0xDDFFFFFF));
        small.setShadowLayer(3 * getResources().getDisplayMetrics().density, 0, 0, appearanceColor(0xFF000000));
        for (D2Touch.Target t : d2.targets()) {
            int base;
            switch (t.kind) {
                case D2Touch.BELT: base = t.pressed ? 0x55FFFFFF : 0x00000000; break;   // 盖在游戏腰带格上：平时只画细圈
                case D2Touch.SET: base = t.pressed ? 0x88FFC864 : 0x26FFFFFF; break;
                case D2Touch.MAIN: base = t.pressed ? 0x66FF8060 : 0x33FF8060; break;
                case D2Touch.POTION: base = t.pressed ? 0x66FFFFFF : 0x40000000; break;
                default: base = t.pressed ? 0x66FFFFFF : 0x26FFFFFF; break;
            }
            fill.setColor(appearanceColor(base));
            canvas.drawCircle(t.x, t.y, t.r, fill);
            if (t.kind == D2Touch.BELT) {
                ring.setColor(appearanceColor(0x40FFFFFF));
                canvas.drawCircle(t.x, t.y, t.r, ring);
                ring.setColor(appearanceColor(0x99FFFFFF));
                continue;
            }
            boolean skill = t.kind == D2Touch.MAIN || t.kind == D2Touch.SKILL;
            int slot = skill ? skillSlot(t.bit) : -1;
            if (skill && skills != null && slot >= 0) {
                // 图标进圈，字母移到圈外变小（朝远离主键的方向；主键自己放左上）
                drawHudIcon(canvas, skills, 336 + 44.6f * slot + 3, 666 + 3, 37, 33, t.x, t.y, t.r, 1.0f);
                if (t.pressed) { fill.setColor(appearanceColor(0x55FFFFFF)); canvas.drawCircle(t.x, t.y, t.r, fill); }
                canvas.drawCircle(t.x, t.y, t.r, ring);
                float dx = -0.7071f, dy = -0.7071f;
                if (t != main && main != null) { float len = (float) Math.hypot(t.x - main.x, t.y - main.y); if (len > 0) { dx = (t.x - main.x) / len; dy = (t.y - main.y) / len; } }
                String label = d2.set2() ? "Ⅱ" + t.label : t.label;
                small.setTextSize(Math.max(11 * getResources().getDisplayMetrics().density, t.r * 0.42f));
                float off = t.r + small.getTextSize() * 0.75f;
                canvas.drawText(label, t.x + dx * off, t.y + dy * off + small.getTextSize() / 3, small);
                continue;
            }
            if (t.kind == D2Touch.POTION) {
                if (hudBelt != null) drawHudIcon(canvas, hudBelt, 676 + 44.3f * t.slot + 3, 663 + 3, 37, 36, t.x, t.y, t.r, 0.8f);
                if (t.pressed) { fill.setColor(appearanceColor(0x55FFFFFF)); canvas.drawCircle(t.x, t.y, t.r, fill); }
                canvas.drawCircle(t.x, t.y, t.r, ring);
                small.setTextSize(Math.max(10 * getResources().getDisplayMetrics().density, t.r * 0.36f));
                canvas.drawText(t.label, t.x - t.r * 0.72f, t.y - t.r * 0.62f + small.getTextSize() / 3, small);
                if (hudBelt == null) { text.setTextSize(t.r * 0.5f); canvas.drawText("药", t.x, t.y + text.getTextSize() / 3, text); }
                continue;
            }
            canvas.drawCircle(t.x, t.y, t.r, ring);
            String label = t.label;
            if (skill && d2.set2()) label = "Ⅱ" + label;
            text.setTextSize(t.r * (label.length() > 2 ? 0.5f : 0.7f));
            canvas.drawText(label, t.x, t.y + text.getTextSize() / 3, text);
        }
    }
}
