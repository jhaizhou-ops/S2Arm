# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""Windows local main menu; stdlib Tk, no Qt installation required."""
from pathlib import Path
import json
import os
import queue
import subprocess
import sys
import threading
import tkinter as tk
from tkinter import ttk, filedialog, messagebox

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from pack.targets.android import local_manager as m

KINDS = {'原始游戏目录': 'source', '已解包目录': 'extract', '刷新产物根': 'root', '已生成单游戏工程复编': 'project'}
CATEGORIES = ('通用', 'D2')
STATUS = {'packaged-not-device-tested': '已打包 / 未实测', 'first-frame-only': '已出帧 / 未验收完整游玩',
          'startup-only': '仅启动', 'not-accepted': '未接受启动', 'crash': '有崩溃'}


class Menu(ttk.Frame):
    def __init__(self, master):
        super().__init__(master, padding=12)
        self.pack(fill='both', expand=True)
        self.home = m.state_home()
        self.config_file = self.home / 'settings.json'
        self.registry = self.home / 'registry.json'
        cfg = m.read_json(self.config_file, {})
        self.fields = {k: tk.StringVar(value=cfg.get(k, '')) for k in ('source', 'out', 'runtime', 'adb', 'pack', 'bash')}
        self.kind = tk.StringVar(value=cfg.get('kind', next(iter(KINDS))))
        self.category = tk.StringVar(value=cfg.get('category', '通用'))
        self.dirty = tk.BooleanVar(value=cfg.get('dirty', False))
        self.debug = tk.BooleanVar(value=cfg.get('debug', False))
        self.events = queue.Queue(); self.busy = False; self.devices = []; self.releases = {}
        tabs = ttk.Notebook(self); tabs.pack(fill='both', expand=True)
        build = ttk.Frame(tabs, padding=10); manage = ttk.Frame(tabs, padding=10)
        tabs.add(build, text='本地一键打包'); tabs.add(manage, text='产物 / 设备 / 验收')
        ttk.Label(build, text='一款游戏一个 ARM64 APK。CPU / GPU 在设备上识别，不按机型另编包。').pack(anchor='w', pady=8)
        ttk.Combobox(build, textvariable=self.kind, values=list(KINDS), state='readonly').pack(fill='x')
        ttk.Combobox(build, textvariable=self.category, values=CATEGORIES, state='readonly').pack(fill='x', pady=4)
        for key, label in [('source', '游戏输入 / 已生成工程'), ('pack', '原始 direct-pack（仅工程复编）'), ('out', '输出目录（建议外置盘）'), ('runtime', '已准备的 Android 运行时目录'), ('adb', 'adb.exe'), ('bash', '本机 Git Bash（不使用 WSL）')]:
            row = ttk.Frame(build); row.pack(fill='x', pady=5)
            ttk.Label(row, text=label, width=29).pack(side='left')
            ttk.Entry(row, textvariable=self.fields[key]).pack(side='left', fill='x', expand=True)
            ttk.Button(row, text='选择', command=lambda k=key: self.pick(k)).pack(side='left')
        ttk.Checkbutton(build, text='开发快照：允许未提交的 tracked 修改（不带未跟踪文件）', variable=self.dirty).pack(anchor='w')
        ttk.Checkbutton(build, text='Debug 验证包（不勾选则 Release）', variable=self.debug).pack(anchor='w')
        actions = ttk.Frame(build); actions.pack(fill='x', pady=8)
        ttk.Button(actions, text='环境自检', command=self.check).pack(side='left')
        ttk.Button(actions, text='保存设置', command=self.save).pack(side='left')
        ttk.Button(actions, text='一键打包（不自动安装）', command=self.build).pack(side='left')
        ttk.Label(manage, text='测试结果绑定 APK 哈希 + 指定设备 + 日志。识别到 GPU 不代表兼容性通过。').pack(anchor='w')
        buttons = ttk.Frame(manage); buttons.pack(fill='x', pady=5)
        for text, fn in [('刷新设备', self.scan), ('登记已有交付', self.register), ('刷新列表', self.reload),
                         ('打开交付目录', self.open_release), ('安装到所选设备', self.install), ('记录验收日志', self.record)]:
            ttk.Button(buttons, text=text, command=fn).pack(side='left')
        self.release_table = ttk.Treeview(manage, columns=('hash', 'status', 'path'), show='headings', height=5)
        for key, title in [('hash', 'APK SHA-256'), ('status', '打包状态'), ('path', 'APK 路径')]:
            self.release_table.heading(key, text=title)
        self.release_table.pack(fill='x')
        self.device_table = ttk.Treeview(manage, columns=('model', 'soc', 'gpu', 'system'), show='headings', height=4)
        for key, title in [('model', '机型'), ('soc', 'SoC / ABI'), ('gpu', 'GPU / 驱动'), ('system', '系统 / 授权状态')]:
            self.device_table.heading(key, text=title)
        self.device_table.pack(fill='x', pady=8)
        self.test_table = ttk.Treeview(manage, columns=('hash', 'model', 'status', 'fps'), show='headings', height=5)
        for key, title in [('hash', 'APK SHA-256'), ('model', '机型'), ('status', '验收阶段'), ('fps', '上屏窗口 FPS（非基准测试）')]:
            self.test_table.heading(key, text=title)
        self.test_table.pack(fill='both', expand=True)
        self.log = tk.Text(self, height=10, wrap='word', state='disabled'); self.log.pack(fill='both', expand=True, pady=8)
        self.status = tk.StringVar(value='就绪。日志和设置只留本机，不上传。')
        ttk.Label(self, textvariable=self.status).pack(anchor='w')
        self.reload(); self.after(100, self.drain)
        master.protocol('WM_DELETE_WINDOW', self.close)

    def pick(self, key):
        value = filedialog.askopenfilename(filetypes=[('Executable', '*.exe')]) if key in ('adb', 'bash') else filedialog.askdirectory()
        if value: self.fields[key].set(value)

    def save(self):
        cfg = {k: v.get() for k, v in self.fields.items()}
        cfg.update(kind=self.kind.get(), category=self.category.get(), dirty=self.dirty.get(), debug=self.debug.get())
        m.write_json(self.config_file, cfg)
        self.status.set('设置已保存到本机用户目录')

    def run(self, work):
        if self.busy: messagebox.showwarning('任务运行中', '等待当前任务完成。'); return
        self.busy = True; self.status.set('任务运行中…')
        def worker():
            try: work()
            except Exception as e: self.events.put(('log', '失败：' + str(e)))
            finally: self.events.put(('done', None))
        threading.Thread(target=worker, daemon=True).start()

    def command(self, args, env=None):
        logdir = self.home / 'logs'; logdir.mkdir(parents=True, exist_ok=True)
        import uuid
        logpath = logdir / (uuid.uuid4().hex + '.log')
        found = None
        with logpath.open('w', encoding='utf-8') as log:
            p = subprocess.Popen(args, cwd=ROOT, env=env or dict(os.environ, PYTHONUTF8='1'),
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf-8', errors='replace')
            for line in p.stdout:
                log.write(line); log.flush(); self.events.put(('log', line.rstrip()))
                try:
                    obj = json.loads(line)
                    if isinstance(obj, dict) and 'apk' in obj and 'resources' in obj: found = obj
                except ValueError: pass
            code = p.wait()
        self.events.put(('log', f'退出码 {code}；私有日志 {logpath}'))
        if code: raise RuntimeError('任务失败，见日志；不会登记为成功')
        if found:
            digest = m.sha256(found['apk'])
            data = m.read_json(self.registry, {'releases': {}})
            if data['releases'].get(digest, {}).get('apk') != str(Path(found['apk']).resolve()):
                m.register_release(found['apk'], found['resources'], self.registry)

    def check(self):
        runtime = self.fields['runtime'].get()
        bash = self.fields['bash'].get()
        def work():
            m.windows_build.verify_runtime_payload(runtime)
            env = m.native_environment(os.environ, bash, self.home / 'tool-environment.json')
            self.command([env.get('S2A_PYTHON') or sys.executable, '-X', 'utf8', '-m', 'pack.orch.oneclick_win', '--target', 'android', '--check'], env)
        self.run(work)

    def build(self):
        self.save()
        if not self.fields['source'].get() or not self.fields['out'].get():
            messagebox.showerror('缺少路径', '请选游戏输入和输出目录。'); return
        cat = 'D2' if self.category.get() == 'D2' else 'standard'
        args = [sys.executable, '-X', 'utf8', '-m', 'pack.targets.android.local_manager', 'build',
                '--kind', KINDS[self.kind.get()], '--input', self.fields['source'].get(),
                '--out', self.fields['out'].get(), '--runtime', self.fields['runtime'].get(),
                '--category', cat]
        if self.fields['pack'].get(): args += ['--pack', self.fields['pack'].get()]
        if self.fields['bash'].get(): args += ['--bash', self.fields['bash'].get()]
        if self.dirty.get(): args.append('--allow-dirty-sources')
        if self.debug.get(): args.append('--debug')
        self.run(lambda: self.command(args))

    def scan(self):
        adb = self.fields['adb'].get()
        def work(): self.events.put(('devices', m.adb_devices(adb)))
        self.run(work)

    def reload(self):
        data = m.read_json(self.registry, {'releases': {}, 'devices': {}, 'tests': []})
        self.releases = data['releases']
        for table in (self.release_table, self.test_table):
            for i in table.get_children(): table.delete(i)
        for digest, row in self.releases.items():
            self.release_table.insert('', 'end', iid=digest, values=(digest[:16], STATUS.get(row['status'], row['status']), row['apk']))
        for i, row in enumerate(data['tests']):
            self.test_table.insert('', 'end', iid=str(i), values=(row['apkSha256'][:16], row['device'].get('model', 'unknown'),
                                   STATUS.get(row['status'], row['status']), ', '.join(map(str, row['fpsWindows']))))

    def register(self):
        apk = filedialog.askopenfilename(filetypes=[('APK', '*.apk')])
        if not apk: return
        resources = filedialog.askdirectory(title='与此 APK 匹配的完整 resources 目录')
        if resources: self.run(lambda: m.register_release(apk, resources, self.registry))

    def selected(self):
        rs, ds = self.release_table.selection(), self.device_table.selection()
        if not rs or not ds: raise ValueError('请先选一个交付包和一台已授权设备')
        device = self.devices[int(ds[0])]
        if device['state'] != 'device': raise ValueError('此设备尚未授权 USB 调试')
        return rs[0], self.releases[rs[0]], device

    def open_release(self):
        rows = self.release_table.selection()
        if rows: os.startfile(str(Path(self.releases[rows[0]]['apk']).parent))

    def install(self):
        try: digest, release, device = self.selected()
        except ValueError as e: messagebox.showerror('选择目标', str(e)); return
        if not messagebox.askyesno('安装确认', f'安装到 {device.get("model", "unknown")}，并导入配套资源？不会卸载或清空存档。'): return
        adb = self.fields['adb'].get()
        env = dict(os.environ, PYTHONUTF8='1', PATH=str(Path(adb).parent) + os.pathsep + os.environ.get('PATH', ''))
        def work():
            m.register_release(release['apk'], release['resources'], self.registry)
            self.command([sys.executable, str(ROOT / 'android/tools/deploy_game.py'), '--apk', release['apk'],
                          '--resources', release['resources'], '--serial', device['serial'], '--start'], env)
        self.run(work)

    def record(self):
        try: digest, release, device = self.selected()
        except ValueError as e: messagebox.showerror('选择目标', str(e)); return
        log = filedialog.askopenfilename(title='本 APK / 本设备的 threadtime 启动日志', filetypes=[('Logs', '*.log *.txt')])
        if log: self.run(lambda: m.record_device_test(self.registry, digest, device, log))

    def drain(self):
        while not self.events.empty():
            kind, value = self.events.get()
            if kind == 'log':
                self.log.configure(state='normal'); self.log.insert('end', value + '\n'); self.log.see('end'); self.log.configure(state='disabled')
            elif kind == 'devices':
                self.devices = value
                for i in self.device_table.get_children(): self.device_table.delete(i)
                for i, d in enumerate(value):
                    self.device_table.insert('', 'end', iid=str(i), values=(d.get('model', '未授权'), d.get('soc', '') + ' / ' + d.get('abi', ''),
                                         d.get('gpu', ''), d.get('android', '') + ' / ' + d['state']))
            elif kind == 'done': self.busy = False; self.status.set('任务结束，请核对日志退出码。'); self.reload()
        self.after(100, self.drain)

    def close(self):
        if self.busy: messagebox.showwarning('任务运行中', '请等任务结束后再关闭，不强停打包子进程。'); return
        self.master.destroy()


def main():
    root = tk.Tk(); root.title('S2Arm · Android 本地主菜单'); root.geometry('1120x820')
    Menu(root)
    if '--smoke-test' in sys.argv:
        root.after(400, root.destroy)
    root.mainloop()


if __name__ == '__main__':
    main()
