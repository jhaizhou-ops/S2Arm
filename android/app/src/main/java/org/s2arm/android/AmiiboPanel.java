// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
package org.s2arm.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Typeface;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.view.Gravity;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Locale;

/**
 * 游戏内「扫描 amiibo」面板（Issue #859，四指 / 齿轮菜单进入）：
 * <ul>
 * <li>支持三类扫描来源：导入本地 NTAG215 {@code .bin} 备份（不修改原文件）、内置常用虚拟 amiibo 列表（可搜索）、手动输入 16 位型号 ID。</li>
 * <li>提供「每次扫描使用随机序列号」开关（默认关闭，持久化保存）：关闭时沿用固定 UID，开启时每次扫描生成新 UID。</li>
 * <li>记住上次扫描项，支持一键再次扫描；面板打开期间每秒刷新一次游戏是否正在等待扫描。</li>
 * </ul>
 */
final class AmiiboPanel {
    static final String DIR = "amiibo";
    static final int PICK = 6;   // MainActivity 的 startActivityForResult 请求号（1–5 已用）

    private static final String PREFS = "s2a";
    private static final String PREF_RANDOM_UUID = "amiibo_random_uuid";
    private static final String PREF_LAST_KIND = "amiibo_last_kind";
    private static final String PREF_LAST_VALUE = "amiibo_last_value";
    private static final String PREF_LAST_LABEL = "amiibo_last_label";

    private final Activity activity;
    private final File dir;
    private final Runnable pickBin;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private AlertDialog dialog;
    private LinearLayout root;
    private TextView statusView;
    private LinearLayout catalogBox;
    private String searchQuery = "";

    private final Runnable statusTick = new Runnable() {
        @Override public void run() {
            if (dialog == null || !dialog.isShowing()) return;
            updateStatusBanner();
            handler.postDelayed(this, 1000);
        }
    };

    AmiiboPanel(Activity activity, File dir, Runnable pickBin) {
        this.activity = activity;
        this.dir = dir;
        this.pickBin = pickBin;
    }

    void show() {
        if (activity.isFinishing()) return;
        if (dialog != null && dialog.isShowing()) {
            rebuild();
            return;
        }
        root = new LinearLayout(activity);
        root.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(16);
        root.setPadding(pad, dp(10), pad, dp(8));

        ScrollView scroll = new ScrollView(activity);
        scroll.addView(root);
        rebuild();

        dialog = new AlertDialog.Builder(activity)
            .setTitle(R.string.amiibo_title)
            .setView(scroll)
            .setNegativeButton(android.R.string.cancel, null)
            .create();
        dialog.setOnDismissListener(d -> handler.removeCallbacks(statusTick));
        dialog.show();
        handler.removeCallbacks(statusTick);
        handler.postDelayed(statusTick, 1000);
    }

    void reload() {
        if (dialog != null && dialog.isShowing()) rebuild();
        else show();
    }

    void dismiss() {
        handler.removeCallbacks(statusTick);
        if (dialog != null && dialog.isShowing()) dialog.dismiss();
    }

    private SharedPreferences prefs() {
        return activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    private boolean isRandomUuid() {
        return prefs().getBoolean(PREF_RANDOM_UUID, false);
    }

    private void setRandomUuid(boolean enabled) {
        prefs().edit().putBoolean(PREF_RANDOM_UUID, enabled).apply();
    }

    private boolean isZhLocale() {
        String lang = Locale.getDefault().getLanguage();
        return "zh".equalsIgnoreCase(lang);
    }

    private void rebuild() {
        if (root == null) return;
        root.removeAllViews();
        boolean zh = isZhLocale();

        // 1. 实时状态横幅（游戏是否正在等待扫描）
        statusView = new TextView(activity);
        statusView.setTypeface(null, Typeface.BOLD);
        statusView.setPadding(0, 0, 0, dp(8));
        updateStatusBanner();
        root.addView(statusView);

        // 2. 随机序列号开关（默认关闭）
        Switch randomSwitch = new Switch(activity);
        randomSwitch.setText(R.string.amiibo_random_uuid);
        randomSwitch.setChecked(isRandomUuid());
        randomSwitch.setOnCheckedChangeListener((btn, checked) -> setRandomUuid(checked));
        root.addView(randomSwitch);

        TextView randomHint = new TextView(activity);
        randomHint.setText(R.string.amiibo_random_uuid_hint);
        randomHint.setTextSize(12);
        randomHint.setPadding(0, dp(2), 0, dp(10));
        root.addView(randomHint);

        // 3. 一键再次扫描上次的 amiibo（如有）
        String lastKind = prefs().getString(PREF_LAST_KIND, null);
        String lastValue = prefs().getString(PREF_LAST_VALUE, null);
        String lastLabel = prefs().getString(PREF_LAST_LABEL, null);
        if (lastKind != null && lastValue != null && lastLabel != null) {
            boolean usable = "id".equals(lastKind) || ("bin".equals(lastKind) && new File(lastValue).isFile());
            if (usable) {
                Button repeat = new Button(activity);
                repeat.setAllCaps(false);
                repeat.setText(activity.getString(R.string.amiibo_repeat_last, lastLabel));
                repeat.setOnClickListener(v -> {
                    if ("bin".equals(lastKind)) scanBinPath(lastValue, lastLabel);
                    else scanId(lastValue, lastLabel);
                });
                root.addView(repeat);
            }
        }

        // 4. 操作栏：导入 .bin / 输入型号 ID
        LinearLayout actions = new LinearLayout(activity);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setPadding(0, dp(4), 0, dp(10));

        Button importBtn = new Button(activity);
        importBtn.setAllCaps(false);
        importBtn.setText(R.string.amiibo_import_bin);
        importBtn.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
        importBtn.setOnClickListener(v -> pickBin.run());
        actions.addView(importBtn);

        Button manualBtn = new Button(activity);
        manualBtn.setAllCaps(false);
        manualBtn.setText(R.string.amiibo_enter_id);
        manualBtn.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
        manualBtn.setOnClickListener(v -> showManualIdDialog());
        actions.addView(manualBtn);
        root.addView(actions);

        // 5. 已导入的 .bin 文件列表
        List<Amiibo.BinEntry> bins = Amiibo.listBins(dir);
        if (!bins.isEmpty()) {
            addSectionHeader(R.string.amiibo_imported_section);
            for (Amiibo.BinEntry bin : bins) {
                AmiiboCatalog.Entry known = AmiiboCatalog.findById(bin.amiiboId);
                String label = known != null ? bin.name + " (" + known.displayName(zh) + ")" : bin.name;

                LinearLayout row = new LinearLayout(activity);
                row.setOrientation(LinearLayout.HORIZONTAL);
                row.setGravity(Gravity.CENTER_VERTICAL);

                Button scanBtn = new Button(activity);
                scanBtn.setAllCaps(false);
                scanBtn.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
                scanBtn.setText(label + "\n" + bin.amiiboId);
                scanBtn.setLayoutParams(new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
                scanBtn.setOnClickListener(v -> scanBinPath(bin.file.getAbsolutePath(), label));
                row.addView(scanBtn);

                Button delBtn = new Button(activity);
                delBtn.setAllCaps(false);
                delBtn.setText("×");
                delBtn.setContentDescription(activity.getString(R.string.amiibo_delete_bin));
                delBtn.setOnClickListener(v -> confirmDeleteBin(bin));
                row.addView(delBtn);

                root.addView(row);
            }
        }

        // 6. 内置常用虚拟 amiibo 列表（带实时搜索框）
        addSectionHeader(R.string.amiibo_catalog_section);
        EditText search = new EditText(activity);
        search.setHint(R.string.amiibo_search_hint);
        search.setSingleLine(true);
        search.setText(searchQuery);
        search.setSelection(searchQuery.length());
        search.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) { }
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) { }
            @Override public void afterTextChanged(Editable s) {
                searchQuery = s == null ? "" : s.toString();
                renderCatalog(zh);
            }
        });
        root.addView(search);

        catalogBox = new LinearLayout(activity);
        catalogBox.setOrientation(LinearLayout.VERTICAL);
        root.addView(catalogBox);
        renderCatalog(zh);
    }

    private void addSectionHeader(int stringRes) {
        TextView header = new TextView(activity);
        header.setText(stringRes);
        header.setTypeface(null, Typeface.BOLD);
        header.setPadding(0, dp(10), 0, dp(4));
        root.addView(header);
    }

    private void renderCatalog(boolean zh) {
        if (catalogBox == null) return;
        catalogBox.removeAllViews();
        List<AmiiboCatalog.Entry> items = AmiiboCatalog.filter(searchQuery);
        if (items.isEmpty()) {
            TextView empty = new TextView(activity);
            empty.setText(R.string.amiibo_search_empty);
            empty.setPadding(0, dp(8), 0, dp(8));
            catalogBox.addView(empty);
            return;
        }
        for (AmiiboCatalog.Entry entry : items) {
            Button row = new Button(activity);
            row.setAllCaps(false);
            row.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
            String title = entry.displayName(zh);
            row.setText(title + "\n" + entry.displaySeries(zh) + " · " + entry.id);
            row.setOnClickListener(v -> scanId(entry.id, title));
            catalogBox.addView(row);
        }
    }

    private void updateStatusBanner() {
        if (statusView == null) return;
        boolean searching = NativeBridge.amiiboSearching();
        statusView.setText(searching ? R.string.amiibo_status_waiting : R.string.amiibo_status_idle);
        statusView.setTextColor(searching ? 0xFF2E7D32 : 0xFF666666);
    }

    private void showManualIdDialog() {
        EditText input = new EditText(activity);
        input.setHint("01030000024F0902");
        input.setSingleLine(true);
        input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        int pad = dp(16);
        LinearLayout wrap = new LinearLayout(activity);
        wrap.setPadding(pad, dp(8), pad, 0);
        wrap.addView(input, new LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));

        new AlertDialog.Builder(activity)
            .setTitle(R.string.amiibo_enter_id_title)
            .setMessage(R.string.amiibo_enter_id_hint)
            .setView(wrap)
            .setPositiveButton(R.string.amiibo_scan_action, (d, which) -> {
                String normalized = Amiibo.normalizeId(input.getText() == null ? "" : input.getText().toString());
                if (normalized == null) {
                    Toast.makeText(activity, R.string.amiibo_invalid_id, Toast.LENGTH_LONG).show();
                    return;
                }
                AmiiboCatalog.Entry known = AmiiboCatalog.findById(normalized);
                String label = known != null ? known.displayName(isZhLocale()) : normalized;
                scanId(normalized, label);
            })
            .setNegativeButton(android.R.string.cancel, null)
            .show();
    }

    private void confirmDeleteBin(Amiibo.BinEntry bin) {
        new AlertDialog.Builder(activity)
            .setTitle(R.string.amiibo_delete_bin)
            .setMessage(bin.name)
            .setPositiveButton(R.string.amiibo_delete_bin, (d, which) -> {
                //noinspection ResultOfMethodCallIgnored
                bin.file.delete();
                rebuild();
            })
            .setNegativeButton(android.R.string.cancel, null)
            .show();
    }

    private void scanId(String amiiboId, String label) {
        int status = NativeBridge.scanAmiiboId(amiiboId, isRandomUuid());
        handleScanResult(status, label, "id", amiiboId);
    }

    private void scanBinPath(String path, String label) {
        int status = NativeBridge.scanAmiiboBin(path.getBytes(StandardCharsets.UTF_8), isRandomUuid());
        handleScanResult(status, label, "bin", path);
    }

    private void handleScanResult(int status, String label, String kind, String value) {
        updateStatusBanner();
        if (status == Amiibo.STATUS_OK) {
            prefs().edit()
                .putString(PREF_LAST_KIND, kind)
                .putString(PREF_LAST_VALUE, value)
                .putString(PREF_LAST_LABEL, label)
                .apply();
            dismiss();
            Toast.makeText(activity, activity.getString(R.string.amiibo_scan_ok, label), Toast.LENGTH_SHORT).show();
            return;
        }
        int msgRes;
        if (status == Amiibo.STATUS_NOT_SEARCHING) msgRes = R.string.amiibo_not_searching;
        else if (status == Amiibo.STATUS_INVALID_ARGUMENT) msgRes = R.string.amiibo_invalid_id;
        else if (status == Amiibo.STATUS_FILE_ERROR) msgRes = R.string.amiibo_file_error;
        else msgRes = R.string.amiibo_scan_failed;
        Toast.makeText(activity, msgRes, Toast.LENGTH_LONG).show();
    }

    private int dp(int v) {
        return Math.round(v * activity.getResources().getDisplayMetrics().density);
    }
}
