// 帧率表（10-26，体系提升方案 D「60 帧一律放开」）：按主程序构建号放开游戏的帧率上限。位置和改法取自社区资料（FPSLocker-Warehouse 等）指出的事实，
//   我方原生实现、实跑核过；补丁原文不进包、不进仓库。
// 表：<模块目录>/fps.tsv（出包按构建号从仓库 runtime/fps/<主程序构建号>.tsv 拷进来）；S2A_FPS_TABLE=<路径> 覆盖。
// 开关（维护者 10-27：60 帧缺省打进包，宿主设置里启停，关掉回原帧率）：起局时 S2A_FPS60=0 为关、否则开（帧率上限 S2A_FPS 不管本表）；运行中 s2a_fps_set_enabled 热切（设置页调）。
//   表不管开关都读：改写器打进代码的读槽指令一直在，槽必须有值（关时写 30 帧口径：速度槽 1.0、slot 行的关时值），否则游戏读到 0（塞尔达速度 0 冻住）。
//   关时：w 行写回首次读到的原值（起局就关则一处不写）；present display 只在起局开时设（起局关不设，L1 交换间隔按游戏），运行中关由 s2a_fps_present_hook 返回 1 退回游戏自己设的间隔；
//   word 改指令行已打进代码、改不回（日志黄一行）。
// 行（# 起注释）：
//   build <主程序构建号前 16 位>      与 s2a_main_build_id 不符整表不用（报红：表配错款 / 版本）
//   present display                  出图不按游戏设的间隔、每个显示节拍一帧（同 DM_PRESENT_INTERVAL=display，hle_nvn.c；只在没显式给时设）
//   w <模块> <偏移> i32|f32 <值> [*<偏移2>]   游戏数据区的值，装载后每 100 ms 写一次（游戏自己会改回的变量，如巫师3 的 LimitFPS）；只许写数据段。
//                                    带 *<偏移2>：<模块>+<偏移> 处是指针（游戏堆里的对象，如虚幻 4 控制台变量），写到「指针 + 偏移2」；指针为空（还没初始化）就等下一轮，
//                                    读写都走 vm_read_overwrite / vm_write（地址无效只返回错误，不崩）
//   w … if <模块> <偏移> u8|i32 ==|!= <值>   按条件写：每轮先读条件地址（数据段），条件成立才写这一条（如异度3：过场标志 ≠ 0 时切回 30 帧口径的那几条）
//   slot <槽> f32|i32 <值> [<关时值>]  主程序键页槽的值（改写器 c 行里 ldr_slot / bl_rec 用的槽，2032–2047）：开时写值、关时写关时值（缺省同值），开关一变写一次
//   speed <槽> <最小> <最大>           动态步长：游戏每次提交出图时，按真实帧间隔 ÷ (1/30 秒) 写进槽（f32），夹在 [最小, 最大]；
//                                    60 帧 0.5、掉到 30 帧自动回 1.0（塞尔达这类按帧推进的款，游戏速度函数改读这个槽）
//   speed <槽> <最小> <最大> <秒槽>    同上，另把同一步长换成秒（÷ 30）写进秒槽（关时 1/30）：游戏按 {倍率 / 30, 倍率} 写死一对时钟的地方（王国之泪布料 / 头发）改读这两槽
//   present30 if slot <槽> ==|!= <值>  条件成立时出图间隔退回游戏自己设的（如塞尔达预渲染过场要按 30 帧放）
//   c …                              改指令行（出包时由改写器读，runtime/rewriter），这里跳过
// 首次写入时日志记原值（核位置对不对：原值应是游戏的 30 帧口径）
// 随包表：fps.tsv（出包组装 pack/ship_ext.py 从产物根拷进 App，runtime/build.mk 按这行自动收清单）
#include "native.h"
#include "s2a_unattended.h"
#include "caps.h"   // s2a_caps_own：我方帧率表缺省不装
#include <errno.h>
static _Thread_local FILE *g_boot_file;
void s2a_fps_abort_boot_inputs(void) {
    FILE *file = g_boot_file; g_boot_file = NULL;
    if (file && fclose(file)) LOG("【红】失败装载的帧率表关闭失败 errno=%d", errno);
}
#include "../../platform/plat.h"
#include <unistd.h>
#include <stdatomic.h>
typedef struct { module_t *m; uint64_t off, off2, ch[6]; int f32, deref, nch, said, has_orig, has_off; uint32_t bits, orig, offbits; char what[48];   // ch：多级指针链（deref 时 <模块>+off 处是指针，前 nch−1 级再各取一次指针，最后一级 off2 = ch[nch−1] 是写入偏移）
                 module_t *cm; uint64_t coff; int csz, ceq; int32_t cval; } fps_w;   // cm：条件地址的模块（NULL = 无条件）；csz 1 / 4 字节；ceq 1 = 「==」0 = 「!=」
static fps_w g_fw[32]; static int g_nfw;
static module_t *g_fm;   // 主程序模块（键页槽所在）
static int g_spd_slot = -1, g_spd_sec = -1, g_p30_slot = -1, g_p30_eq; static float g_spd_lo, g_spd_hi; static int32_t g_p30_val;
static uint64_t g_present_last;
static uint8_t *g_key_rw;   // 按模块下标，g_mod_cap 项（第一次用时分配，会话复位释放）
// The loader and late display configuration may both request a writer. This
// lock owns creation/publication and join; the writer itself never takes it.
static pthread_mutex_t g_writer_mu = PTHREAD_MUTEX_INITIALIZER;
static int g_writer_started, g_writer_closed, g_writer_admit, g_writer_error;
static pthread_t g_writer;
static _Atomic int g_writer_stop;
static int g_default_present;
static pthread_mutex_t g_control_mu = PTHREAD_MUTEX_INITIALIZER;
static int g_ready;
// Called with writer_mu held, after the complete table has been published.
static void controls_ready(void) {
    pthread_mutex_lock(&g_control_mu); g_ready = 1; pthread_mutex_unlock(&g_control_mu);
    g_writer_admit = 1;
}
static void *key_slot(int slot) { return g_fm ? g_fm->base + g_fm->key_page_off + (uint64_t)slot * 8 : NULL; }
// 键页槽与帧步页（g_fs_page）是宿主自己的页，不是游戏数据：键页在安卓不进共享背板（android/native/module.c 映射时排除 text / 键页 / 补丁区），
//   帧步页是本文件的静态数组。两者都不能走 plat_guest_store32——安卓那条走客体 VM 的 checked 写（fps_provider.c），私有页 / 窗口外地址写不进就报红中止。
//   苹果 plat_guest_store32 本来就是这一句原子存，行为不变（#48 D2）
static void host_store32(void *p, uint32_t v) { __atomic_store_n((uint32_t *)p, v, __ATOMIC_RELAXED); }
// 起局开关只认 S2A_FPS60：S2A_FPS 是帧率上限（出图封顶，graphics/nvn nvn_fps.c、通用层 FramePacingPolicy），和游戏逻辑步长的 60 帧表是两件事
//   （#619 审计 F-fps-cap-disables-table：原先 S2A_FPS=30 也算关，设置页上限选 30、60 帧开关留开时起局仍按关写表）
// 11-11 维护者：出包默认就是游戏原本的帧率，60 帧改成玩家手动开——只有 S2A_FPS60=1（设置页 / 启动器按款开了）才开；没设或 0 一律回游戏原生帧率
static int fps_on_at_start(void) { const char *f = getenv("S2A_FPS60"); return f && !strcmp(f, "1"); }
static _Atomic int g_on = 1, g_have;   // g_on：60 帧开 / 关（运行中可切）；g_have：这款有表（设置页据此决定显不显示开关）
// 不按发热 / 低电量自动关 60 帧（11-13 维护者「不读电量、不设自己挡自己的闸」「不许堵门」）：玩家自己开的 60 帧不替他关，真热到系统降频是系统的事；
//   原先热状态危急或低电量模式开着就按关生效（审计 P1-80 / 情报 10-28 的降档原因 1 / 2），整段删了，帧率跟不跟得上交给实际帧率（宿主帧步、档位梯子按实测帧率）
// 3 = 逻辑速度同局 A/B 正在测原帧率那一段（自动玩家 tests/autoplay/autoplay.c speed_ab 调 s2a_fps_ab_set）：同档位梯子压回一条路生效——
//   帧率表 w 行写回原值、槽写关时值、出图间隔退回游戏自己设的（hle_nvn.c 看 s2a_fps_cap_reason）、社区帧率补丁跟随，所以测到的「关」就是玩家关 60 帧时的样子
static _Atomic int g_ab;   // 同局 A/B 阶段：0 照常、1 回原帧率、2 放开（普查 A/B 模式下给「60 帧没开」的款测开段用）
// 普查同局 A/B 模式（S2A_FPS_AB=1，tools/census 设，同时设 DM_PRESENT_INTERVAL=display）：60 帧没开的款（包内能力 fps60=0：没来源 / 强信号）
//   整局照原帧率跑（降档原因 3），普查五问读数不变；只在自动玩家测开段时放开（阶段 2）。60 帧开着的款不受影响
static int ab_mode(void) { const char *e = getenv("S2A_FPS_AB"); return e && !strcmp(e, "1"); }   // 每次读：单测中途设；每帧一次 getenv 不贵
// 档位梯子压回原生帧率（runtime/src/qladder.c，维护者 11-06 优雅降级）：60 帧开着、按档位暂时退回游戏原帧率，放开就回 60（与降档原因同一条热切路径，不动用户开关）
static _Atomic int g_hold;
// 我方帧率表那一半（槽 / w 行 / 宿主帧步 / 放开出图间隔）只在旧口径（S2A_CAPS_OWN=1，caps.h s2a_caps_own）按 60 帧开关生效，缺省一律按「关」写
//   （11-14 撤我方 60 帧）。表照装：改写器打进游戏代码的读槽指令一直在，槽必须有 30 帧口径的值——11-14 起初整张表不装，槽留 0，
//   带表的包起局后游戏步长读到 0、停在加载黑屏（iPhone 实机同包同局：纯主线进局、不装表的一直黑屏）。60 帧开关此后只管社区帧率补丁（cpatch_follow 照跟 eff）
static int g_own;
// own 行（11-27）：这张表在本平台真机验过，我方帧率表对这一款按 60 帧开关生效，不看全局 S2A_CAPS_OWN（别的款照旧只用社区补丁）
static int g_own_row;
// 3D 渲染比例（scale3d 行，11-27 d2 1.0.33 SM-S918B：营地 60 帧时 GPU 满载 90%，每帧约 17.5 毫秒、约 54 帧）。
//   游戏自带的 3D 内部渲染比例（渲染器对象上一个 float，原版恒 1.0）：游戏重建 3D 目标时按「比例 × 输出宽高」建，界面与最终合成仍按输出尺寸，
//   由游戏自己的放大遍放回。改了比例要游戏重建一次：请求服务层发一次性能模式变化（s2a_perf_refresh_request），1 秒后读回游戏记下的 3D 宽核对，
//   没重建就再请求，5 次都不成报红。60 帧开着：从配置值（S2A_3D_SCALE，缺省 0.85）起，按实际上屏掉帧一档档往下（每档 0.05，下限 S2A_3D_SCALE_FLOOR，
//   缺省 0.65），30 秒一帧不掉再往上回一档；S2A_3D_SCALE_DYN=0 钉在配置值。60 帧关：回 1.0（原画质）。
//   行：scale3d <模块> <渲染器指针偏移（数据段）> <比例字段偏移> <3D 尺寸字段偏移>（u32 宽、高，其后 +0x10 是输出宽、高）
void s2a_perf_refresh_request(void);   // runtime/src/os.c（接口 v2.18）
// 触发重建两条路：① 同模式刷新（s2a_perf_refresh_request，服务层发模式变化消息、模式不变）；② 切一次运行模式再切回（s2a_console_mode_set，
//   输出尺寸真变一次，游戏一定按当前比例重建：11-27 真机手动切模式验过）。改比例后先走 ①（每 3 秒一次、最多 90 秒，起局时游戏还不收消息），
//   不成再走 ② 一次；② 成了就记住（bounce_works），以后改档直接走 ②
void s2a_console_mode_set(int docked); int s2a_console_mode(void);   // runtime/src/os.c（接口 v2.15）
static struct { module_t *m; uint64_t ptr, fld, sz; float cfg, floor; int dyn, maxlv, said, verify, tries, bounce, restore, bounce_works; uint64_t req_at, first_req, bounce_at; } g_s3;
static _Atomic int g_s3_level;   // 当前档（0 = 配置值）；游戏线程的掉帧控制写，写入线程读
// 能不能按比例重建（写入线程读回核对后定）：0 = 还没确认，1 = 确认过（读回的 3D 宽 = 比例 × 输出宽），2 = 请求 5 次都没重建（停自动升降：改档只会白发请求）。
//   g_s3_busy：刚改了比例、还在等核对。掉帧控制只在「确认过、不在等」时判（11-27 第54轮：没确认就判，片头 / 读盘的慢帧把比例一路降到底）
static _Atomic int g_s3_ok, g_s3_busy;
static struct { double win_ms; unsigned n, late; uint16_t wn[30], wl[30]; int nw, good, regood; uint64_t hold, last_up; } g_s3c;   // 只在游戏线程（出图钩子）动
static float s3_scale(int lv) { float s = g_s3.cfg - 0.05f * (float)lv; return s < g_s3.floor ? g_s3.floor : s; }
static void s3_hold(uint64_t now, uint64_t ns) { g_s3c.hold = now + ns; g_s3c.win_ms = 0; g_s3c.n = g_s3c.late = 0; g_s3c.nw = 0; g_s3c.good = 0; }
// 每次出图（游戏线程，60 帧生效时）：按上一帧到这一帧的间隔记掉帧。间隔 > 25 毫秒（60 帧周期的 1.5 倍）算掉一帧；每 2 秒一窗，留 30 窗。
//   降：最近 5 窗（10 秒）掉帧 > 5% → 降一档、停判 3 秒；升：连续 15 窗（30 秒）一帧不掉 → 升一档，升上去 15 秒内又降，下次升要 45 窗。
//   间隔超 1 秒（读档、暂停、切后台）不算
static void s3_feed(uint64_t now, uint64_t last) {
    if (!g_s3.m || !g_s3.dyn || atomic_load(&g_s3_ok) != 1 || atomic_load(&g_s3_busy) || !last || now <= last || now - last > 1000000000ull || now < g_s3c.hold) return;
    double iv = (double)(now - last) / 1e6;
    g_s3c.n++; if (iv > 25.0) g_s3c.late++;
    g_s3c.win_ms += iv; if (g_s3c.win_ms < 2000) return;
    // 不到 30 帧的窗（读盘、菜单、过场里的慢帧）不是 3D 渲染吃紧，降比例也没用：整窗不算（GPU 吃紧的局内一般在 45–58 帧）
    if (g_s3c.n * 1000.0 < 30.0 * g_s3c.win_ms) { g_s3c.win_ms = 0; g_s3c.n = g_s3c.late = 0; return; }
    memmove(g_s3c.wn + 1, g_s3c.wn, sizeof g_s3c.wn - sizeof g_s3c.wn[0]); memmove(g_s3c.wl + 1, g_s3c.wl, sizeof g_s3c.wl - sizeof g_s3c.wl[0]);
    g_s3c.wn[0] = (uint16_t)(g_s3c.n > 65535 ? 65535 : g_s3c.n); g_s3c.wl[0] = (uint16_t)(g_s3c.late > 65535 ? 65535 : g_s3c.late); if (g_s3c.nw < 30) g_s3c.nw++;
    int clean = g_s3c.late == 0; g_s3c.win_ms = 0; g_s3c.n = g_s3c.late = 0;
    unsigned n5 = 0, l5 = 0; for (int i = 0; i < 5 && i < g_s3c.nw; i++) { n5 += g_s3c.wn[i]; l5 += g_s3c.wl[i]; }
    int lv = atomic_load(&g_s3_level);
    if (g_s3c.nw >= 5 && n5 && (double)l5 / n5 > 0.05 && lv < g_s3.maxlv) {
        if (g_s3c.last_up && now - g_s3c.last_up < 15000000000ull) g_s3c.regood = 45;
        atomic_store(&g_s3_level, lv + 1); s3_hold(now, 3000000000ull);
        LOG("帧率表：3D 比例降一档 → %.2f（最近 10 秒掉帧 %.1f%%）", (double)s3_scale(lv + 1), 100.0 * l5 / n5); return; }
    if (clean) { if (++g_s3c.good >= (g_s3c.regood ? g_s3c.regood : 15) && lv > 0) {
        atomic_store(&g_s3_level, lv - 1); g_s3c.last_up = now; g_s3c.regood = 0; s3_hold(now, 3000000000ull);
        LOG("帧率表：3D 比例升一档 → %.2f（30 秒没掉帧）", (double)s3_scale(lv - 1)); } }
    else g_s3c.good = 0;
}
// 写入线程每 100 毫秒：按生效状态把比例写进渲染器、请求重建、读回核对
static void s3_tick(int on) {
    if (!g_s3.m) return;
    float want = on ? s3_scale(atomic_load(&g_s3_level)) : 1.0f; uint32_t wb; memcpy(&wb, &want, 4);
    uint64_t r = plat_guest_load64((uintptr_t)(g_s3.m->base + g_s3.ptr)); uint32_t old;
    if (!r || r + g_s3.fld < r || plat_mem_read32(r + g_s3.fld, &old)) return;   // 渲染器还没建好
    uint64_t now = plat_now_ns();
    if (old != wb) {
        if (!g_s3.said) { float of; memcpy(&of, &old, 4); g_s3.said = 1; LOG("帧率表：3D 比例 *(%s+%#llx)+%#llx 原值 %g", g_s3.m->name, (unsigned long long)g_s3.ptr, (unsigned long long)g_s3.fld, (double)of); }
        if (plat_mem_write32(r + g_s3.fld, wb)) { if (g_s3.said == 1) { g_s3.said = 2; LOG("【红】帧率表：3D 比例写不进（目标页不可写）"); } return; }
        g_s3.verify = 1; g_s3.tries = 0; g_s3.bounce = 0; g_s3.first_req = g_s3.req_at = now; atomic_store(&g_s3_busy, 1);
        if (g_s3.bounce_works) g_s3.first_req = 0;   // 之前验过只有切模式管用：直接走 ②（下面）
        else { s2a_perf_refresh_request(); g_s3.tries = 1; }
        LOG("帧率表：3D 比例写成 %.2f（60 帧%s），请游戏重建 3D 目标（%s）", (double)want, on ? "开" : "关", g_s3.bounce_works ? "切一次运行模式" : "同模式刷新"); return; }
    if (!g_s3.verify) return;
    if (g_s3.bounce == 1) {   // ② 进行中：切过去 0.5 秒后切回
        if (now - g_s3.bounce_at >= 500000000ull) { s2a_console_mode_set(g_s3.restore); g_s3.bounce = 2; g_s3.req_at = now; LOG("帧率表：3D 比例：切回%s模式", g_s3.restore ? "主机" : "掌机"); }
        return; }
    if (now - g_s3.req_at < 1000000000ull) return;
    uint32_t w3 = 0, h3 = 0, ow = 0, oh = 0;
    if (plat_mem_read32(r + g_s3.sz, &w3) || plat_mem_read32(r + g_s3.sz + 4, &h3) || plat_mem_read32(r + g_s3.sz + 0x10, &ow) || plat_mem_read32(r + g_s3.sz + 0x14, &oh)) return;
    uint32_t ew = (uint32_t)(want * (float)ow + 0.5f);   // 游戏按 fcvtau（就近取整）算
    if (ow && w3 == ew) {
        if (g_s3.bounce == 2 && !g_s3.bounce_works) { g_s3.bounce_works = 1; LOG("帧率表：3D 比例：同模式刷新不管用、切一次运行模式管用，以后改档直接切模式"); }
        g_s3.verify = 0; atomic_store(&g_s3_ok, 1); atomic_store(&g_s3_busy, 0);
        LOG("帧率表：3D 比例 %.2f 已生效：3D %ux%u / 输出 %ux%u（%s）", (double)want, w3, h3, ow, oh, g_s3.bounce == 2 ? "切模式后" : "同模式刷新后"); return; }
    if (g_s3.bounce == 2) {   // ② 也没成：停自动升降
        g_s3.verify = 0; atomic_store(&g_s3_ok, 2); atomic_store(&g_s3_busy, 0);
        LOG("【红】帧率表：3D 比例 %.2f 同模式刷新 %d 次、切模式 1 次游戏都没重建（3D %ux%u / 输出 %ux%u，应为宽 %u），自动升降停了", (double)want, g_s3.tries, w3, h3, ow, oh, ew); return; }
    if (g_s3.first_req && now - g_s3.first_req < 90000000000ull) {   // ① 同模式刷新：每 3 秒一次、最多 90 秒
        if (now - g_s3.req_at >= 3000000000ull) { s2a_perf_refresh_request(); g_s3.tries++; g_s3.req_at = now; }
        return; }
    int cur = s2a_console_mode(); if (cur < 0) { const char *d = getenv("S2A_DOCKED"); cur = d && !strcmp(d, "1"); }
    g_s3.restore = cur; s2a_console_mode_set(!cur); g_s3.bounce = 1; g_s3.bounce_at = now;
    LOG("帧率表：3D 比例：%s，切到%s模式 0.5 秒再切回，让游戏按当前比例重建", g_s3.first_req ? "同模式刷新 90 秒没生效" : "按记下的办法", cur ? "掌机" : "主机");
}
static int eff(void) { return atomic_load(&g_on) && atomic_load(&g_ab) != 1 && !atomic_load(&g_hold); }   // 60 帧实际生效 = 用户开着、不在同局 A/B 的原帧率段、档位梯子没压
int s2a_fps_cap_reason(void) {
    int ab = atomic_load(&g_ab);
    if (ab == 1 || (ab != 2 && ab_mode() && !fps_on_at_start())) return 3;
    return atomic_load(&g_hold) ? 4 : 0;   // 4 = 档位梯子压回原帧率（s2a_fps_hold）；1 / 2（热 / 低电量）11-13 起不再有
}
// 运行中关 60 帧（玩家点「切回原生帧率」、档位梯子压回）能不能真退回原帧率：表里每条 w 行都写了关值才能（槽 / 速度 / 出图间隔本来就能热切）。
//   0 = 有 w 行没关值：运行中关只退出图间隔与槽，游戏自己的限帧变量留在 60 帧口径，要重启（下一局表从起局就关、游戏的值没人碰）才完全回原帧率。体验线提示据此写「重启后生效」
int s2a_fps_hot_revert_ok(void) { for (int i = 0; i < g_nfw; i++) if (!g_fw[i].has_off) return 0; return 1; }
int s2a_fps_effective(void) { return eff(); }   // 60 帧此刻真在生效（撑不住就问玩家 runtime/src/qprompt_host.c 逐帧读）
static struct { int sl; uint32_t on, off; } g_sl[16]; static int g_nsl, g_word_rows, g_present_row;   // g_present_row：表里有 present display
static void spd_store(float v) {   // 步长槽（30 帧为 1）与秒槽（÷ 30）同写
    host_store32(key_slot(g_spd_slot), *(uint32_t *)&v);
    if (g_spd_sec >= 0) { float sec = v / 30.0f; host_store32(key_slot(g_spd_sec), *(uint32_t *)&sec); }
}
static void slots_apply(int on) {   // 槽按开关写：slot 行开 / 关时值；速度槽关时固定 1.0（开时由钩子按帧间隔写）
    for (int i = 0; i < g_nsl; i++) host_store32(key_slot(g_sl[i].sl), on ? g_sl[i].on : g_sl[i].off);
    if (g_spd_slot >= 0 && !on) spd_store(1.0f);
}
// 社区帧率补丁（直连线 cpatch，双路 + 键页槽 2046 掩码）跟着同一个「60 帧开」走：开关一变（起局一次 + 运行中每次切）通知 cpatch 把帧率类那几位写成对应值。
//   弱定义缺省空实现 / 0 份：cpatch 运行时给强定义就覆盖（静态链接选强定义）。维护者 10-27：设置里一个开关管 60 帧
__attribute__((weak)) void s2a_cpatch_fps_follow(int on) { (void)on; }
__attribute__((weak)) int s2a_cpatch_fps_count(void) { return 0; }   // 本包收下的社区帧率补丁份数（设置页据此也显示开关）
static void cpatch_follow(int on) { s2a_cpatch_fps_follow(on); }
// 宿主帧步（10-29 维护者，调研 the reference port FRAME_STEP：维护者「高帧率时同时低功耗，而不是高帧率高功耗这个能力就不给玩家了」）：表里有 speed 行（按帧推进、游戏速度改读步长槽的款）
//   就把直连宿主的帧步状态页接上（graphics/nvn hle_nvn.c fstep_tick + nvn_fstep.h：每帧定「这一帧在屏上保持几个 vsync」，60 撑不住连续 3 帧迟到就稳定落到 30，
//   合身 30 帧再试 60，迟到的时间按每帧多 1 vsync 补回，游戏时间 = 真实时间），出图按它保持整数个 vsync（不再 32–45 帧来回抖、GPU 一直满跑）。
//   页布局（graphics/nvn/host/hle.h dm_fps_state）：+0 f32 目标帧率（0 = 帧步关）、+4 过场标记（1 = 按 30）、+0x20 宿主给下一帧的步长（vsync 数）。
//   步长槽改读 +0x20：步长 × 1/60 秒 ÷ 1/30 秒 = 步长 × 0.5（保持 1 → 0.5、2 → 1.0、补欠账时 +0.5）；通用模式没有帧步（+0x20 恒 0）照旧按真实帧间隔算。
//   S2A_FSTEP=0 不接（对照局）。强定义覆盖 hle_nvn.c 的弱定义
uint8_t *dm_fps_state;
static uint8_t g_fs_page[4096] __attribute__((aligned(16)));
static void fs_target(int on) {
    if (!dm_fps_state) return;
    float t = on ? 60.0f : 0.0f; uint32_t b; memcpy(&b, &t, 4); host_store32(dm_fps_state, b);
}
static int fs_step(void) { return dm_fps_state ? (int)plat_guest_load32((uintptr_t)(dm_fps_state + 0x20)) : 0; }
// 生效状态一变（用户开关或降档原因）：槽与社区帧率补丁按生效值写；w 行由写入线程每 100 ms 按 eff() 写
static int eff_table(void) { return g_own && eff(); }   // 我方帧率表此刻按「开」写
static void apply(void) { int e = eff(); slots_apply(g_own && e); cpatch_follow(e); fs_target(g_own && e); }
// 帧率表键页槽的当前值（graphics/nvn hle_nvn.c 每 300 帧「render targets」那行带出；11-02 塞尔达户外落 30 看动态分辨率系数 / 步长）：「2041=200 (0x43480000)」；类型表里没记，浮点与原始字都给
void s2a_fps_slots_note(char *buf, size_t n) {
    size_t o = 0; buf[0] = 0; if (!g_fm) return;
    for (int i = 0; i < g_nsl + (g_spd_slot >= 0) && o + 48 < n; i++) {
        int sl = i < g_nsl ? g_sl[i].sl : g_spd_slot; uint32_t v = plat_guest_load32((uintptr_t)key_slot(sl)); float f; memcpy(&f, &v, 4);
        o += (size_t)snprintf(buf + o, n - o, "%s%d=%g (%#x)", o ? ", " : "", sl, (double)f, v); }
}
// 档位梯子压回 / 恢复告诉玩家（ios/app.m 横幅「已暂时回到原生帧率」，runtime/src/qladder_host.c 调）。Mac / 单测没有界面
__attribute__((weak)) void s2a_ios_fps_capped(int reason) { (void)reason; }
// 同局 A/B（自动玩家调，任意线程）：phase 1 = 回原帧率（降档原因 3）、2 = 放开（开段）、0 = 照常（测完）。不改用户开关，只在自动化局里用。
//   没有帧率表的款（出图间隔由引擎推导或 DM_PRESENT_INTERVAL=display 放开）g_ready = 0，只靠降档原因让 hle_nvn.c 退回 / 放开游戏间隔
void s2a_fps_ab_set(int phase) {
    if (phase < 0 || phase > 2 || atomic_exchange(&g_ab, phase) == phase) return;
    pthread_mutex_lock(&g_control_mu); if (g_ready) apply(); pthread_mutex_unlock(&g_control_mu);
    LOG("帧率表：逻辑速度同局 A/B %s", phase == 1 ? "回游戏原帧率（降档原因 3）" : phase == 2 ? "放开（测开段）" : "测完，回到照常");
}
int s2a_fps_available(void) { return atomic_load(&g_have) || s2a_cpatch_fps_count() > 0; }
// 有能真改游戏帧率的来源：表里除 present display 外还有行（w / slot / speed / word 改指令），或社区帧率补丁。只有 present display（含引擎通用第一层）时，
//   游戏自己设交换间隔 1 就已是 60 帧、没东西可放开（撑不住就问玩家 / 设置页「本款原生 60 帧」，runtime/src/qprompt_host.c）
int s2a_fps_real_source(void) { return (g_own && atomic_load(&g_have) && (g_nfw > 0 || g_nsl > 0 || g_spd_slot >= 0 || g_word_rows > 0)) || s2a_cpatch_fps_count() > 0; }
int s2a_fps_enabled(void) { return atomic_load(&g_on); }
// 本帧帧率来源（11-14，补帧进主线）：2 = 真帧率来源开着（社区帧率补丁；S2A_CAPS_OWN=1 时也含我方帧率表）——出图补帧这一帧让路，游戏自己跑 60；
//   1 = 没有，补帧可补（graphics/nvn/gfx/nvn/nvn_present_fi.inc fi_wanted 每帧读，弱定义恒 1）。优先级：社区帧率补丁 > 补帧 > 原帧率；60 帧开关局中切换随即跟上
int s2a_fps_source(void) { return atomic_load(&g_on) && s2a_fps_real_source() ? 2 : 1; }
void s2a_fps_hold(int hold) {
    pthread_mutex_lock(&g_control_mu);
    if (atomic_exchange(&g_hold, hold ? 1 : 0) != (hold ? 1 : 0)) { if (g_ready) apply(); LOG("帧率表：档位梯子%s", hold ? "压回游戏原帧率" : "放开，回 60 帧"); }
    pthread_mutex_unlock(&g_control_mu);
}
void s2a_fps_set_enabled(int on) {
    pthread_mutex_lock(&g_control_mu);
    on = !!on;
    if (!g_ready || atomic_exchange(&g_on, on) == on) { pthread_mutex_unlock(&g_control_mu); return; }
    apply();
    const char *pi = getenv("DM_PRESENT_INTERVAL"); int itv_off = on && g_present_row && !(pi && !strcmp(pi, "display"));
    LOG("帧率表：60 帧%s（运行中切换）%s%s", on ? "开" : "关，回游戏原生帧率", !on && g_word_rows ? "；【黄】改指令 word 行出包时已打进代码，关时保留" : "",
        itv_off ? "；【黄】起局时 60 帧关、出图间隔没放开，这一局仍按游戏间隔出图（重开局生效）" : "");
    pthread_mutex_unlock(&g_control_mu);
}
static module_t *mod_named(const char *n) { for (int i = 0; i < g_nmod; i++) if (!strcmp(g_mod[i].name, n)) return &g_mod[i]; return NULL; }
// 原值按地址只记一次（同一地址可有多条互斥的条件行；后读到的那条读的是前一条写进去的值，不是游戏原值）
static void note_orig(fps_w *w, uint32_t old) {
    for (int j = 0; j < g_nfw; j++) { fps_w *o = &g_fw[j];
        if (o != w && o->has_orig && o->m == w->m && o->off == w->off && o->deref == w->deref && o->nch == w->nch && !memcmp(o->ch, w->ch, sizeof o->ch)) { w->orig = o->orig; w->has_orig = 1; return; } }
    w->orig = old; w->has_orig = 1;
}
static void *writer(void *a) { s2a_thread_name("s2a-fps-writer");
    (void)a; (void)plat_thread_name("s2a-帧率表");
    // 诊断（S2A_FPS_HOLD_AT=<起秒>-<止秒>，写入线程起来后计秒）：这段时间按档位梯子压回原帧率，验 60 ↔ 原帧率局中双向热切（frames.tsv 看帧间隔）
    long ha = -1, hb = -1; { const char *e = getenv("S2A_FPS_HOLD_AT"); if (e && sscanf(e, "%ld-%ld", &ha, &hb) != 2) ha = hb = -1; }
    for (unsigned k = 0; !atomic_load(&g_writer_stop); k++) {
        if (ha >= 0 && k % 10 == 0) { long sec = (long)(k / 10); if (sec == ha) s2a_fps_hold(1); else if (sec == hb) s2a_fps_hold(0); }
        int on = eff_table();
        for (int i = 0; i < g_nfw; i++) { fps_w *w = &g_fw[i]; uint32_t old;
            // 关时只写表里明写的关值（off）。不写回第一次读到的「原值」（11-02 原生崩溃线：那是游戏还没初始化时的快照——八方2 t.MaxFPS 0、
            //   巫师3 LimitFPS 0、怪猎上限 6000，写回去等于解除限帧；异度3 写回 −1 也退不回 30）。没有关值的行运行中关不了，重启后生效（s2a_fps_hot_revert_ok）
            if (!on && (!w->has_orig || !w->has_off)) continue;   // 起局就关（开时从没写过）：游戏自己的值没人动过，不碰
            uint32_t want = on ? w->bits : w->offbits;
            // 条件只管开时写哪个值；关值无条件
            if (on && w->cm) { const void *cp = w->cm->base + w->coff;
                int32_t cv = w->csz == 1 ? (int32_t)plat_guest_load8((uintptr_t)cp) : (int32_t)plat_guest_load32((uintptr_t)cp);
                if ((cv == w->cval) != w->ceq) continue; }
            if (w->deref) {   // 指针那一格在模块数据段（装载时核过）；目标在游戏堆，安全拷贝读写
                uint64_t ptr = plat_guest_load64((uintptr_t)(w->m->base + w->off)); int ok = 1;
                for (int j = 0; ok && j < w->nch - 1; j++) {   // 中间各级：ptr + ch[j] 处再取一个指针（游戏堆，按两次 32 位安全读）
                    uint32_t lo, hi; ok = ptr && ptr + w->ch[j] >= ptr && !plat_mem_read32(ptr + w->ch[j], &lo) && !plat_mem_read32(ptr + w->ch[j] + 4, &hi);
                    if (ok) ptr = (uint64_t)hi << 32 | lo; }
                if (!ok || !ptr || ptr + w->off2 < ptr || plat_mem_read32(ptr + w->off2, &old)) continue;
                if (!w->said) { float of; memcpy(&of, &old, 4); w->said = 1; note_orig(w, old);
                    LOG("帧率表：*(%s+%#llx)+%#llx（%s）原值 %s %g", w->m->name, (unsigned long long)w->off, (unsigned long long)w->off2, w->what, w->f32 ? "f32" : "i32", w->f32 ? (double)of : (double)(int32_t)old); }
                if (old != want && plat_mem_write32(ptr + w->off2, want) && w->said == 1) {
                    w->said = 2; LOG("【红】帧率表：*(%s+%#llx)+%#llx 写不进（目标页不可写）", w->m->name, (unsigned long long)w->off, (unsigned long long)w->off2); }
                continue; }
            uint32_t *p = (uint32_t *)(void *)(w->m->base + w->off); old = plat_guest_load32((uintptr_t)p);
            if (!w->said) { float of; memcpy(&of, &old, 4); w->said = 1; note_orig(w, old); LOG("帧率表：%s+%#llx（%s）原值 %s %g", w->m->name, (unsigned long long)w->off, w->what, w->f32 ? "f32" : "i32",
                                                                        w->f32 ? (double)of : (double)(int32_t)old); }
            if (old != want) plat_guest_store32((uintptr_t)p, want); }
        s3_tick(on);
        usleep(100000);
    }
    return NULL;
}
// 游戏每次提交出图时调（graphics/nvn hle_nvn.c present_period，游戏线程）：动态步长写槽；返回 1 = 这一帧出图间隔退回游戏自己设的（present30 条件成立）
//   两帧间隔 > 1 秒（读档、暂停、切后台）不更新：那一帧不是游戏帧，按它算的步长会让游戏猛跳一下
int s2a_fps_present_at(uint64_t now);   // 核心按传入的时间算（单测传精确时间戳）
int s2a_fps_present_hook(void) { return s2a_fps_present_at(plat_now_ns()); }
int s2a_fps_present_at(uint64_t now) {
    // 关着时也记，再开的第一帧按真实帧间隔算；换局时清零。
    if (!eff_table()) { g_present_last = now; return g_own && atomic_load(&g_have); }
    s3_feed(now, g_present_last);   // 3D 比例的掉帧控制（scale3d 行；没有就直接回）
    if (g_spd_slot >= 0) {
        int st = fs_step();
        if (st > 0) {   // 帧步在跑：步长是宿主定的整数 vsync，出图也按它保持
            float v = st * 0.5f; if (v < g_spd_lo) v = g_spd_lo; if (v > g_spd_hi) v = g_spd_hi;
            spd_store(v);
        } else if (g_present_last && now - g_present_last < 1000000000ull) {
            float v = (float)((double)(now - g_present_last) / (1e9 / 30.0)); if (v < g_spd_lo) v = g_spd_lo; if (v > g_spd_hi) v = g_spd_hi;
            spd_store(v); }
    }
    g_present_last = now;
    if (g_p30_slot >= 0) {
        int32_t cv = (int32_t)plat_guest_load32((uintptr_t)key_slot(g_p30_slot)); int p30 = (cv == g_p30_val) == g_p30_eq;
        if (dm_fps_state) host_store32(dm_fps_state + 4, (uint32_t)p30);   // 帧步在跑时过场靠这一位稳定按 30（出图间隔跟帧步，不看钩子返回值）
        return p30;
    }
    return 0;
}
// 键页改可写：装载器把键页封成只读，只有宽屏表（s2a_widen_load）会改回可写；帧率表写槽（slot / speed）和改写器 bl_rec 跳板的 str 也写这一页，
// 主程序没有宽屏表时当场写只读页会崩（原生层线 10-26 审出），所以有这几种行就自己改（同 widen.c 的写法）
static void key_rw(module_t *m) {
    if (!m) return;
    if (!g_key_rw && !(g_key_rw = calloc((size_t)g_mod_cap, 1))) die("帧率表键页标记 %d 项分配失败", g_mod_cap);
    if (g_key_rw[m - g_mod]) return;
    if (s2a_key_page_writable(m)) die("%s 键页改可写失败（帧率表槽）", m->name);
    g_key_rw[m - g_mod] = 1;
}
static int writer_start_locked(void) {
    if (g_writer_error) return g_writer_error;
    if (!g_writer_admit || g_writer_closed || g_writer_started) return 0;
    atomic_store(&g_writer_stop, 0);
    int error = pthread_create(&g_writer, NULL, writer, NULL);
    if (error) {
        atomic_store(&g_writer_stop, 1); g_writer_error = error;
        return error;
    }
    g_writer_started = 1;
    return 0;
}
static void start_published(int need_writer, int have_table) {
    pthread_mutex_lock(&g_writer_mu);
    // A stop that overlapped loader work cannot be undone by late publication.
    if (g_writer_closed) { pthread_mutex_unlock(&g_writer_mu); return; }
    atomic_store(&g_have, have_table);
    controls_ready();
    int error = need_writer ? writer_start_locked() : 0;
    pthread_mutex_unlock(&g_writer_mu);
    if (error) LOG("【红】帧率表写入线程创建失败：%d，未发布 writer，禁止退休会话", error);
}
// ---------- d2 多页背包：第一步只读探测（bag 行 + 观察点 7）----------
// 行：bag <模块> <本机玩家槽偏移> <单位 id 表偏移> <物品表指针偏移>（全十六进制，数据段）。同表另有 c 行把观察点 7 挂在服务端每帧入口（x0 = game）。
// 观察点回调在游戏线程上、每帧一次；这里只读不写：每 250 帧一次，找本机玩家、背包、物品件数，打日志，用来核 1.0.33 的结构偏移。
// 游戏对象里单位表的位置版本间会挪（1.0.26 在 game+0x2230），先按「表[id & 127] 指向 类型 0 且 id 相符的单位」在 game 里扫出来（只扫一次）。
void s2a_obs_set(int id, void (*fn)(uint64_t *regs));   // runtime/src/gate.c
static struct { module_t *m; uint64_t slot, idtab, items, vt, writer; uint64_t frames; int64_t unit_off; int inv_off, said, dumped; } g_bag = {.unit_off = -1, .inv_off = -1};
static int r32(uint64_t a, uint32_t *v) { return a < 0x10000 || plat_mem_read32(a, v); }
static int r64(uint64_t a, uint64_t *v) { uint32_t lo, hi; if (r32(a, &lo) || r32(a + 4, &hi)) return 1; *v = (uint64_t)hi << 32 | lo; return 0; }
#if defined(__aarch64__)
static void bag_service(uint64_t game, uint64_t player, uint64_t vt);
#endif
static void bag_probe(uint64_t *regs) {
    if (!g_bag.m) return;
    ++g_bag.frames;
#if defined(__aarch64__)
    if (g_bag.unit_off >= 0 && g_bag.inv_off >= 0 && g_bag.vt && g_bag.frames % 25 == 0) {   // 换页请求（每 25 帧看一次）
        uint64_t b = (uint64_t)(uintptr_t)g_bag.m->base, pl = 0, vt = 0; uint32_t sl = 0, pid = 0;
        if (!r32(b + g_bag.slot, &sl) && sl <= 7 && !r32(b + g_bag.idtab + sl * 4, &pid) && !r64(regs[0] + (uint64_t)g_bag.unit_off + (pid & 127) * 8, &pl) && pl && !r64(b + g_bag.vt, &vt) && vt)
            bag_service(regs[0], pl, vt);
    }
#endif
    if (g_bag.frames % 250) return;
    uint64_t game = regs[0], base = (uint64_t)(uintptr_t)g_bag.m->base, unit = 0, inv = 0, first = 0;
    uint32_t frame = 0, slot = 0, id = 0;
    if (r32(game + 0x170, &frame) || r32(base + g_bag.slot, &slot) || slot > 7 || r32(base + g_bag.idtab + slot * 4, &id)) {
        if (g_bag.said < 3) { g_bag.said++; LOG("背包探测：game=%#llx 帧号 / 玩家槽读不到（槽 %u）", (unsigned long long)game, slot); } return; }
    if (g_bag.unit_off < 0) {   // 扫单位表：game + off + (id & 127) * 8 → 单位 u，*(u32 *)u == 0（玩家）且 *(u32 *)(u + 8) == id
        for (int64_t off = 0; off < 0x30000; off += 8) {
            uint64_t u; uint32_t ty, uid;
            if (r64(game + (uint64_t)off + (id & 127) * 8, &u) || !u || (u & 7) || r32(u, &ty) || ty || r32(u + 8, &uid) || uid != id) continue;
            g_bag.unit_off = off; LOG("背包探测：单位表在 game+%#llx（1.0.26 是 +0x2230），本机玩家 id %u", (unsigned long long)off, id); break; }
        if (g_bag.unit_off < 0) { if (g_bag.said < 3) { g_bag.said++; LOG("背包探测：game=%#llx 里没扫到单位表（玩家 id %u，帧 %u）", (unsigned long long)game, id, frame); } g_bag.unit_off = -2; return; }
    }
    if (g_bag.unit_off == -2) return;
    if (r64(game + (uint64_t)g_bag.unit_off + (id & 127) * 8, &unit) || !unit) return;
    if (g_bag.inv_off < 0) {   // 背包：玩家结构里第一个指向 magic 0x01020304 的指针（1.0.26 在 +0x90）
        for (int o = 0; o < 0x400; o += 8) { uint64_t p; uint32_t mg; if (!r64(unit + o, &p) && p && !(p & 7) && !r32(p, &mg) && mg == 0x01020304) { g_bag.inv_off = o; break; } }
        LOG("背包探测：玩家 %#llx 的背包指针在 +%#x（1.0.26 是 +0x90）", (unsigned long long)unit, g_bag.inv_off);
        if (g_bag.inv_off < 0) { g_bag.inv_off = -2; return; }
    }
    if (g_bag.inv_off == -2 || r64(unit + g_bag.inv_off, &inv) || !inv || r64(inv + 0x10, &first)) return;
    // 物品链（1.0.26：item+0x10 data，data+0xb0 下一件，data+0x55 页，item+0xc 模式，item+0 类型 4）
    unsigned total = 0, bag0 = 0, bad = 0; uint64_t it = first;
    for (; it && total < 2048; total++) {
        uint32_t ty = 0, mode = 0, pg = 0; uint64_t data = 0;
        if (r32(it, &ty) || ty != 4 || r64(it + 0x10, &data) || !data || r32(it + 0xc, &mode) || r32(data + 0x54, &pg)) { bad = 1; break; }
        if (mode == 0 && ((pg >> 8) & 0xff) == 0) bag0++;
        if (r64(data + 0xb0, &it)) { bad = 1; break; }
    }
    uint64_t itab = 0; uint32_t c8 = 0, c30 = 0; r64(base + g_bag.items, &itab); r32(base + g_bag.items + 8, &c8); r32(base + g_bag.items + 0x30, &c30);
    LOG("背包探测：帧 %u 玩家 %#llx 背包 %#llx：链上 %u 件%s，其中背包格（模式 0 页 0）%u 件；物品表 %#llx 条数候选 +8=%u +0x30=%u",
        frame, (unsigned long long)unit, (unsigned long long)inv, total, bad ? "（链在中途读不通，偏移不对）" : "", bag0, (unsigned long long)itab, c8, c30);
#if defined(__aarch64__)
    // 抓页（只读）：背包格每件用游戏自己的物品序列化（1.0.33 main+0x57da10，参数同原版物品拷贝路径 0x654d14：物品, 写入器, 1, 1, 0, 上下文；
    //   上下文 = *(main+0x2115bf8) + 0x10），把字节打进日志，好与存档 .d2s 逐字节对照。每次进局只做一次；只读物品，不改游戏状态
    if (!bad && g_bag.vt && !g_bag.dumped) {
        uint64_t vt = 0; if (r64(base + g_bag.vt, &vt) || !vt) return;
        g_bag.dumped = 1; unsigned k = 0;
        for (it = first; it && k < 64; ) {
            uint32_t mode = 0, pg = 0, cls = 0; uint64_t data = 0, path = 0, next = 0; int32_t x = -1, y = -1;
            if (r64(it + 0x10, &data) || r32(it + 0xc, &mode) || r32(data + 0x54, &pg) || r64(data + 0xb0, &next)) break;
            if (mode == 0 && ((pg >> 8) & 0xff) == 0) {
                r32(it + 4, &cls); if (!r64(it + 0x38, &path) && path) { r32(path + 0x10, (uint32_t *)&x); r32(path + 0x14, (uint32_t *)&y); }
                static uint8_t out[1024];
                struct { uint64_t buf, cap, n, bits; uint32_t error, pad; uint8_t rest[0x60]; } w; uint64_t ctx[2] = {vt + 0x10, 0};
                memset(&w, 0, sizeof w); memset(out, 0, sizeof out); w.buf = (uint64_t)(uintptr_t)out; w.cap = sizeof out * 8;
                ((void (*)(uint64_t, void *, int, int, int, void *))(uintptr_t)(base + g_bag.writer))(it, &w, 1, 1, 0, ctx);
                uint64_t n = w.n + (w.bits != 0);
                char hex[2 * 160 + 1]; size_t hn = 0; for (uint64_t i = 0; i < n && i < 160; i++) hn += (size_t)snprintf(hex + hn, sizeof hex - hn, "%02x", out[i]);
                // 物品表核对（1.0.33：idx = item+0x1bd，表 = *(*(main+0x2d5a948 + idx*16) + 0x15c0)，记录 0x1c0，宽高推测 +0x11e/+0x11f）
                uint32_t iw = 0, ih = 0, cnt = 0; { uint32_t wd; uint64_t tabs = 0, tab = 0;
                    if (!r32((it + 0x1bc) & ~3ull, &wd)) { unsigned idx = (wd >> 8) & 0xff;
                        if (idx < 8 && !r64(base + g_bag.items + idx * 16, &tabs) && tabs && !r64(tabs + 0x15c0, &tab) && tab && !r32(tabs + 0x15c8, &cnt) && cls < cnt) {
                            uint32_t ww; if (!r32((tab + (uint64_t)cls * 0x1c0 + 0x11c), &ww)) { iw = (ww >> 16) & 0xff; ih = (ww >> 24) & 0xff; } } } }
                LOG("背包抓页 #%u 类 %u 格 (%d,%d) 宽高 %ux%u（表 %u 条）错 %u 长 %llu：%s", k, cls, x, y, iw, ih, cnt, w.error, (unsigned long long)n, hex);
                k++;
            }
            it = next;
        }
        LOG("背包抓页：共 %u 件", k);
    }
#endif
}

#if defined(__aarch64__)
// ---------- d2 多页背包：换页（第一版：页只存在内存，调试属性 debug.s2a.bag_page = 目标页号 1–10 触发；持久化见边车文件，下一步）----------
// 全部用游戏自己的函数（1.0.33，地址见 E:\S2Arm-build\bag-1033-relocation.md）：序列化 0x57da10；反序列化 0x575270(game[0x106], 字节, 长, 1, 信息, 105)；
// 建物品 0x650b60(game, 0, 字节, 长, 1, 信息, &用掉, 105)；镶嵌 0x6eb590(game, player, &子, &父)；放置 0x642f20(player, &位置, &id, 1, 1)；
// 取下 0x55a5b0(item)；销毁 0x6530d0(game, item)；通知 0x63deb0(game, player, item, 动作, 模式, 0, 页, y, xy)。
// 顺序：抓当前页 → 先把目标页全部建好（有一件建不成就全销毁、放弃，背包不动）→ 取下并销毁当前页 → 放目标页 → 再抓一遍核件数。
enum { BAG_PAGES = 10, BAG_ITEMS = 48, BAG_BLOB = 512 };
typedef struct { int16_t x, y; uint16_t len, ver; uint8_t bits[BAG_BLOB]; } bag_item;   // ver：物品字节的存档版本（0 = 105，游戏自己序列化的；99 = 从原型旧版存档导入的）
typedef struct { unsigned n; bag_item it[BAG_ITEMS]; } bag_page;
static bag_page g_pages[BAG_PAGES];
static struct { int active, loaded, busy, req_seen; uint64_t game, player; } g_bx;
static int r8(uint64_t a, uint8_t *v) { uint32_t w; if (r32(a & ~3ull, &w)) return 1; *v = (uint8_t)(w >> (8 * (a & 3))); return 0; }
#define BAGF(off) ((uint64_t)(uintptr_t)g_bag.m->base + (off))
static int bag_capture(uint64_t player, uint64_t vt, bag_page *p, uint64_t *handles) {
    uint64_t inv = 0, it = 0; p->n = 0;
    if (r64(player + (uint64_t)g_bag.inv_off, &inv) || !inv || r64(inv + 0x10, &it)) return -1;
    for (unsigned walked = 0; it && walked < 2048; walked++) {
        uint32_t ty = 0, mode = 0, pg = 0; uint64_t data = 0, next = 0, path = 0; int32_t x = -1, y = -1;
        if (r32(it, &ty) || ty != 4 || r64(it + 0x10, &data) || !data || r32(it + 0xc, &mode) || r32(data + 0x54, &pg) || r64(data + 0xb0, &next)) return -1;
        if (mode == 0 && ((pg >> 8) & 0xff) == 0) {
            if (p->n >= BAG_ITEMS || r64(it + 0x38, &path) || !path || r32(path + 0x10, (uint32_t *)&x) || r32(path + 0x14, (uint32_t *)&y) || x < 0 || x > 15 || y < 0 || y > 15) return -1;
            bag_item *d = &p->it[p->n];
            struct { uint64_t buf, cap, n, bits; uint32_t error, pad; uint8_t rest[0x60]; } w; uint64_t ctx[2] = {vt + 0x10, 0};
            memset(&w, 0, sizeof w); memset(d->bits, 0, sizeof d->bits); w.buf = (uint64_t)(uintptr_t)d->bits; w.cap = sizeof d->bits * 8;
            ((void (*)(uint64_t, void *, int, int, int, void *))(uintptr_t)BAGF(0x57da10))(it, &w, 1, 1, 0, ctx);
            uint64_t n = w.n + (w.bits != 0);
            if (w.error || !n || n > BAG_BLOB) return -1;
            d->x = (int16_t)x; d->y = (int16_t)y; d->len = (uint16_t)n; d->ver = 0;
            if (handles) handles[p->n] = it;
            p->n++;
        }
        it = next;
    }
    return it ? -1 : 0;
}
// 由字节建出一件（连同镶嵌物，镶嵌物紧跟在父物品字节后面）；返回父物品，失败 0（已建的都销毁）
static uint64_t bag_make(uint64_t game, uint64_t player, const bag_item *d) {
    uint8_t flag = 0; r8(game + 0x106, &flag);
    typedef void (*rd_fn)(int, const void *, int64_t, int, void *, int);
    typedef uint64_t (*mk_fn)(uint64_t, uint64_t, const void *, int, int, void *, int *, int);
    rd_fn rd = (rd_fn)(uintptr_t)BAGF(0x575270); mk_fn mk = (mk_fn)(uintptr_t)BAGF(0x650b60);
    void (*destroy)(uint64_t, uint64_t) = (void (*)(uint64_t, uint64_t))(uintptr_t)BAGF(0x6530d0);
    uint8_t info[0x200]; int used = 0; int32_t cls; const int ver = d->ver ? d->ver : 105;   // 旧版字节（99）交给游戏读旧存档的同一条路径转换
    memset(info, 0, sizeof info); rd(flag, d->bits, d->len, 1, info, ver); memcpy(&cls, info, 4);
    if (cls < 0) return 0;
    uint64_t parent = mk(game, 0, d->bits, d->len, 1, info, &used, ver);
    if (!parent || used <= 0 || used > d->len) { if (parent) destroy(game, parent); return 0; }
    int off = used;
    while (off < d->len) {   // 镶嵌物
        memset(info, 0, sizeof info); rd(flag, d->bits + off, d->len - off, 1, info, ver); memcpy(&cls, info, 4);
        if (cls < 0) { destroy(game, parent); return 0; }
        used = 0; uint64_t child = mk(game, 0, d->bits + off, d->len - off, 1, info, &used, ver);
        if (!child || used <= 0 || used > d->len - off) { if (child) destroy(game, child); destroy(game, parent); return 0; }
        ((void (*)(uint64_t, uint64_t, uint64_t *, uint64_t *))(uintptr_t)BAGF(0x6eb590))(game, player, &child, &parent);
        off += used;
    }
    return parent;
}
static int bag_exchange(uint64_t game, uint64_t player, uint64_t vt, int target) {
    static bag_page cur, check; static uint64_t handles[BAG_ITEMS], made[BAG_ITEMS];
    uint64_t inv = 0, cursor = 0;
    if (r64(player + (uint64_t)g_bag.inv_off, &inv) || !inv || r64(inv + 0x40, &cursor)) return -1;
    if (cursor) { LOG("背包换页：光标上拿着物品，不换"); return -1; }
    if (bag_capture(player, vt, &cur, handles)) { LOG("背包换页：抓当前页失败，不换"); return -1; }
    void (*destroy)(uint64_t, uint64_t) = (void (*)(uint64_t, uint64_t))(uintptr_t)BAGF(0x6530d0);
    void (*take)(uint64_t) = (void (*)(uint64_t))(uintptr_t)BAGF(0x55a5b0);
    int (*place)(uint64_t, void *, void *, int, int) = (int (*)(uint64_t, void *, void *, int, int))(uintptr_t)BAGF(0x642f20);
    void (*notify)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t) = (void (*)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t))(uintptr_t)BAGF(0x63deb0);
    bag_page *tp = &g_pages[target];
    for (unsigned i = 0; i < tp->n; i++) {   // ① 先全部建好
        made[i] = bag_make(game, player, &tp->it[i]);
        if (!made[i]) { for (unsigned j = 0; j < i; j++) destroy(game, made[j]); LOG("背包换页：第 %u 页第 %u 件建不出来，放弃（背包没动）", target + 1, i); return -1; }
    }
    g_pages[g_bx.active] = cur;   // ② 当前页存进内存页，再取下销毁
    for (unsigned i = 0; i < cur.n; i++) {
        take(handles[i]);
        notify(game, player, handles[i], 0x20, 4, 0, 0, cur.it[i].y, (uint64_t)(uint32_t)cur.it[i].x);
        destroy(game, handles[i]);
    }
    unsigned placed = 0; static uint8_t okv[BAG_ITEMS];
    for (unsigned i = 0; i < tp->n; i++) {   // ③ 放目标页
        okv[i] = 0;
        uint64_t u = made[i], data = 0; uint8_t loc = 0; uint32_t id = 0;
        r64(u + 0x10, &data); if (data) r8(data + 0x54, &loc); r32(u + 8, &id);
        struct { uint32_t zero, page; uint16_t x, y; uint32_t loc; } where = {0, 0, (uint16_t)tp->it[i].x, (uint16_t)tp->it[i].y, loc};
        uint32_t idbox[2] = {id, 0};
        int ok = place(player, &where, idbox, 1, 1) & 1;
        if (ok) { notify(game, player, u, 1, 2, 0, 0, 0, (uint64_t)(uint16_t)tp->it[i].x | (uint64_t)(uint16_t)tp->it[i].y << 16); placed++; okv[i] = 1; }
        else { destroy(game, u); LOG("【红】背包换页：第 %u 页第 %u 件放不进 (%d,%d)，退回第 %d 页保存", target + 1, i, tp->it[i].x, tp->it[i].y, g_bx.active + 1); }
    }
    int prev = g_bx.active; g_bx.active = target;
    // 放不进的那几件没进背包（已销毁游戏里那份）：字节追加回来源页保存，切回来源页还在；不会和背包里的重复
    for (unsigned i = 0; i < tp->n; i++) if (!okv[i] && g_pages[prev].n < BAG_ITEMS) g_pages[prev].it[g_pages[prev].n++] = tp->it[i];
    tp->n = 0;   // 活动页的物品只在游戏里
    int cap = bag_capture(player, vt, &check, NULL);
    LOG("背包换页：%d → %d 页：存下 %u 件，放回 %u 件，换后背包格 %d 件", prev + 1, target + 1, cur.n, placed, cap ? -1 : (int)check.n);
    return 0;
}
// ---------- 持久化：边车文件 <角色>/<角色>.s2bag 只随游戏自己的存档提交落盘 ----------
// 版本：每次进局 / 换页后的页面状态（活动页号 + 其余页的物品）。快照：游戏每次把角色序列化成 .d2s 字节时（观察点 8，main+0x6ebfac，
//   紧接着 0x6ebfb0 把缓冲区交给存盘：x1 = 缓冲区、x2 = 长度）记下「这份字节的哈希 → 当时的版本」。存档事务提交前（services → s2a_bag_before_commit）
//   对工作目录里的 .d2s 算同样的哈希，只有等于某份快照才把那份版本写成边车（并记下这个哈希），和 .d2s 一起原子提交；对不上就不写。
// 进局读边车时再算一遍 .d2s 哈希，等于边车里记的才启用其余页，否则停用分页、报红（边车原样保留）：任何情况下都不复制物品。
// 哈希把 8–15 字节当 0（文件长度 / 校验和可能在交给存盘之后才补上）。
enum { BAG_VERS = 8, BAG_SNAPS = 16 };
typedef struct { uint32_t id; int active; bag_page pages[BAG_PAGES]; } bag_version;
static bag_version g_ver[BAG_VERS]; static uint32_t g_ver_next = 1, g_ver_cur;
typedef struct { uint64_t hash; uint32_t len, ver; uint64_t seq; } bag_snap;
static bag_snap g_snap[BAG_SNAPS]; static uint64_t g_snap_seq;
static pthread_mutex_t g_bag_mu = PTHREAD_MUTEX_INITIALIZER;
static char g_bag_dirs[4][768]; static int g_bag_ndirs;
static char g_bag_name[17]; static int g_bag_off;   // g_bag_off：边车与 .d2s 对不上，本局停用分页
static uint64_t d2s_hash(const uint8_t *p, size_t n) {
    uint64_t h = 1469598103934665603ull ^ (uint64_t)n;
    for (size_t i = 0; i < n; i++) { h ^= (i >= 8 && i < 16) ? 0 : p[i]; h *= 1099511628211ull; }
    return h;
}
static void ver_publish_locked(void) {   // 当前 g_pages / 活动页存成新版本（槽轮换，最多留 8 个）
    bag_version *v = &g_ver[g_ver_next % BAG_VERS];
    v->id = g_ver_next++; v->active = g_bx.active; memcpy(v->pages, g_pages, sizeof g_pages);
    g_ver_cur = v->id;
}
static const bag_version *ver_find_locked(uint32_t id) { for (int i = 0; i < BAG_VERS; i++) if (g_ver[i].id == id && id) return &g_ver[i]; return NULL; }
static int ver_trivial(const bag_version *v) { if (v->active) return 0; for (int i = 0; i < BAG_PAGES; i++) if (v->pages[i].n) return 0; return 1; }
// 观察点 8：游戏刚把角色序列化好（x1 缓冲区、x2 长度），记快照
static void bag_on_serialized(uint64_t *regs) {
    if (!g_bag.m || !g_ver_cur) return;
    const uint8_t *buf = (const uint8_t *)(uintptr_t)regs[1]; uint64_t len = regs[2];
    if (!buf || len < 16 || len > 65536) return;
    uint64_t h = d2s_hash(buf, (size_t)len);
    pthread_mutex_lock(&g_bag_mu);
    bag_snap *s = &g_snap[g_snap_seq % BAG_SNAPS]; s->hash = h; s->len = (uint32_t)len; s->ver = g_ver_cur; s->seq = ++g_snap_seq;
    pthread_mutex_unlock(&g_bag_mu);
    static unsigned said; if (said++ < 6) LOG("背包存档点：序列化 %llu 字节，哈希 %016llx → 版本 %u", (unsigned long long)len, (unsigned long long)h, g_ver_cur);
}
static int read_file(const char *path, uint8_t **out, size_t *n) {
    FILE *f = fopen(path, "rb"); if (!f) return -1;
    uint8_t *b = malloc(1 << 20); size_t k = b ? fread(b, 1, 1 << 20, f) : 0; int bad = !b || ferror(f) || !feof(f); fclose(f);
    if (bad) { free(b); return -1; }
    *out = b; *n = k; return 0;
}
static uint32_t crc32b(const uint8_t *p, size_t n) { uint32_t c = 0xffffffffu; for (size_t i = 0; i < n; i++) { c ^= p[i]; for (int k = 0; k < 8; k++) c = c >> 1 ^ (0xedb88320u & (0u - (c & 1))); } return ~c; }
// 边车格式：「S2BAG\0v1」| u32 活动页 | u32 页数 | u64 .d2s 哈希 | u32 .d2s 长度 | 每页：u32 件数，每件 i16 x, i16 y, u16 长, 字节 | u32 crc32（前面全部）
// 长的最高位 = 这件是旧版（99）字节（从原型存档导入，换进背包时由游戏转换；再存下来就是 105）
static int bag_write_sidecar(const char *path, const bag_version *v, uint64_t hash, uint32_t len) {
    static uint8_t buf[BAG_PAGES * (4 + BAG_ITEMS * (6 + BAG_BLOB)) + 64]; size_t o = 0;
    memcpy(buf, "S2BAG\0v1", 8); o = 8;
    uint32_t a = (uint32_t)v->active, np = BAG_PAGES; memcpy(buf + o, &a, 4); o += 4; memcpy(buf + o, &np, 4); o += 4;
    memcpy(buf + o, &hash, 8); o += 8; memcpy(buf + o, &len, 4); o += 4;
    for (int i = 0; i < BAG_PAGES; i++) { const bag_page *p = &v->pages[i]; memcpy(buf + o, &p->n, 4); o += 4;
        for (unsigned k = 0; k < p->n; k++) { const bag_item *it = &p->it[k]; uint16_t lf = (uint16_t)(it->len | (it->ver == 99 ? 0x8000 : 0)); memcpy(buf + o, &it->x, 2); memcpy(buf + o + 2, &it->y, 2); memcpy(buf + o + 4, &lf, 2); o += 6; memcpy(buf + o, it->bits, it->len); o += it->len; } }
    uint32_t c = crc32b(buf, o); memcpy(buf + o, &c, 4); o += 4;
    char tmp[1024]; snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "wb"); if (!f) return -1;
    int ok = fwrite(buf, 1, o, f) == o && !fflush(f) && !fsync(fileno(f)); fclose(f);
    if (!ok || rename(tmp, path)) { remove(tmp); return -1; }
    return 0;
}
static int bag_read_sidecar(const char *path, bag_version *v, uint64_t *hash, uint32_t *len) {
    uint8_t *b = NULL; size_t n = 0;
    if (read_file(path, &b, &n)) return 1;   // 没有（或读不了）
    int ok = n >= 32 && !memcmp(b, "S2BAG\0v1", 8); uint32_t c = 0;
    if (ok) { memcpy(&c, b + n - 4, 4); ok = crc32b(b, n - 4) == c; }
    size_t o = 8; uint32_t a = 0, np = 0;
    if (ok) { memcpy(&a, b + o, 4); memcpy(&np, b + o + 4, 4); memcpy(hash, b + o + 8, 8); memcpy(len, b + o + 16, 4); o += 20; ok = a < BAG_PAGES && np == BAG_PAGES; }
    memset(v, 0, sizeof *v); v->active = (int)a;
    for (int i = 0; ok && i < BAG_PAGES; i++) { uint32_t cnt = 0; if (o + 4 > n - 4) { ok = 0; break; } memcpy(&cnt, b + o, 4); o += 4; if (cnt > BAG_ITEMS) { ok = 0; break; }
        v->pages[i].n = cnt;
        for (unsigned k = 0; ok && k < cnt; k++) { bag_item *it = &v->pages[i].it[k]; if (o + 6 > n - 4) { ok = 0; break; }
            memcpy(&it->x, b + o, 2); memcpy(&it->y, b + o + 2, 2); memcpy(&it->len, b + o + 4, 2); o += 6;
            it->ver = (it->len & 0x8000) ? 99 : 0; it->len &= 0x7fff;
            if (!it->len || it->len > BAG_BLOB || o + it->len > n - 4) { ok = 0; break; } memcpy(it->bits, b + o, it->len); o += it->len; } }
    free(b);
    return ok ? 0 : -1;
}
// 服务层：挂载了一棵存档目录（<…>/save/<id>，下有已提交 0 / 工作 1）
void s2a_bag_save_mounted(const char *dir) {
    if (!dir || strlen(dir) >= sizeof g_bag_dirs[0]) return;
    pthread_mutex_lock(&g_bag_mu);
    int have = 0; for (int i = 0; i < g_bag_ndirs; i++) have |= !strcmp(g_bag_dirs[i], dir);
    if (!have) { int k = g_bag_ndirs < 4 ? g_bag_ndirs++ : 3; strlcpy(g_bag_dirs[k], dir, sizeof g_bag_dirs[k]); }
    pthread_mutex_unlock(&g_bag_mu);
}
// 服务层：存档事务即将把工作目录（working）提交。对本局角色的 .d2s 挑快照、写边车；返回写了几个
int s2a_bag_before_commit(const char *working) {
    if (!working || !g_bag_name[0]) return 0;
    char d2s[1024], side[1024]; snprintf(d2s, sizeof d2s, "%s/%s/%s.d2s", working, g_bag_name, g_bag_name); snprintf(side, sizeof side, "%s/%s/%s.s2bag", working, g_bag_name, g_bag_name);
    uint8_t *b = NULL; size_t n = 0; if (read_file(d2s, &b, &n)) return 0;
    uint64_t h = d2s_hash(b, n); free(b);
    pthread_mutex_lock(&g_bag_mu);
    const bag_snap *best = NULL;
    for (int i = 0; i < BAG_SNAPS; i++) if (g_snap[i].seq && g_snap[i].hash == h && g_snap[i].len == n && (!best || g_snap[i].seq > best->seq)) best = &g_snap[i];
    const bag_version *v = best ? ver_find_locked(best->ver) : NULL;
    int wrote = 0;
    if (v) {
        FILE *e = fopen(side, "rb"); int exists = e != NULL; if (e) fclose(e);
        if (exists || !ver_trivial(v)) {   // 从没用过分页、也没有其余页物品：不留边车文件
            if (bag_write_sidecar(side, v, h, (uint32_t)n)) LOG("【红】背包：边车写不进 %s，这次提交不带边车", side);
            else { wrote = 1; LOG("背包：边车随提交写入（版本 %u，第 %d 页活动，.d2s %zu 字节哈希 %016llx）", v->id, v->active + 1, n, (unsigned long long)h); }
        }
    } else {
        uint64_t sh = 0; uint32_t sl = 0; static bag_version tmpv; int r = bag_read_sidecar(side, &tmpv, &sh, &sl);
        if (r == 0 && (sh != h || sl != n)) LOG("【红】背包：这次提交的 .d2s（哈希 %016llx）找不到对应的存档点快照，边车没更新：下次进局会停用分页（物品不复制，边车原样保留）", (unsigned long long)h);
    }
    pthread_mutex_unlock(&g_bag_mu);
    return wrote;
}
// 进局：读本角色已提交的边车并核对 .d2s 哈希；没有边车 = 全新（10 页都空，当前第 1 页）
static void bag_load(uint64_t player) {
    char name[17] = ""; uint64_t pd = 0;
    if (!r64(player + 0x10, &pd) && pd) for (int i = 0; i < 16; i++) { uint8_t ch = 0; if (r8(pd + (uint64_t)i, &ch)) break; name[i] = (char)ch; if (!ch) break; }
    name[16] = 0; int good = name[0] != 0;
    for (int i = 0; name[i]; i++) if (!((name[i] >= 'A' && name[i] <= 'Z') || (name[i] >= 'a' && name[i] <= 'z') || (name[i] >= '0' && name[i] <= '9') || name[i] == '_' || name[i] == '-')) good = 0;
    memset(g_pages, 0, sizeof g_pages); g_bx.active = 0; g_bag_off = 0;
    pthread_mutex_lock(&g_bag_mu);
    memset(g_snap, 0, sizeof g_snap); memset(g_ver, 0, sizeof g_ver); g_ver_cur = 0;
    if (!good) { g_bag_name[0] = 0; g_bag_off = 1; pthread_mutex_unlock(&g_bag_mu); LOG("【红】背包：读不出角色名（player+0x10），本局停用分页"); return; }
    strlcpy(g_bag_name, name, sizeof g_bag_name);
    const char *how = "没有边车：全新，当前第 1 页";
    for (int i = 0; i < g_bag_ndirs; i++) {
        char d2s[1024], side[1024]; snprintf(d2s, sizeof d2s, "%s/1/%s/%s.d2s", g_bag_dirs[i], name, name); snprintf(side, sizeof side, "%s/1/%s/%s.s2bag", g_bag_dirs[i], name, name);
        uint8_t *b = NULL; size_t n = 0; if (read_file(d2s, &b, &n)) continue;
        uint64_t h = d2s_hash(b, n); free(b);
        static bag_version v; uint64_t sh = 0; uint32_t sl = 0; int r = bag_read_sidecar(side, &v, &sh, &sl);
        if (r == 1) break;
        if (r < 0) { g_bag_off = 1; how = "边车坏了：停用分页（边车原样保留）"; break; }
        if (sh != h || sl != n) { g_bag_off = 1; how = "边车与 .d2s 对不上（存档被别的路径改过）：停用分页，物品不复制，边车原样保留"; break; }
        memcpy(g_pages, v.pages, sizeof g_pages); g_bx.active = v.active; how = "边车已核对，其余页已读回"; break;
    }
    if (!g_bag_off) ver_publish_locked();
    pthread_mutex_unlock(&g_bag_mu);
    unsigned stored = 0; for (int i = 0; i < BAG_PAGES; i++) stored += g_pages[i].n;
    LOG("%s背包：角色 %s，%s（当前第 %d 页，其余页共 %u 件）", g_bag_off ? "【红】" : "", name, how, g_bx.active + 1, stored);
}
// 界面（安卓触屏，经 JNI）：请求换到第 page 页（1–10），游戏线程在下一次 bag_service 时做；状态 = 活动页（1–10）| 0x100 停用 | 0x200 本局有角色
static _Atomic int g_bag_req;
void s2a_bag_request(int page) { if (page >= 1 && page <= BAG_PAGES) atomic_store(&g_bag_req, page); }
int s2a_bag_status(void) { return (g_bag_name[0] ? 0x200 : 0) | (g_bag_off ? 0x100 : 0) | (g_bx.active + 1); }
static void bag_request_save(uint64_t game) { uint64_t one = 1; memcpy((void *)(uintptr_t)(game + 0x5800), &one, 8); }   // 1.0.33：game+0x5800 是上次存档的毫秒时间戳，写 1 = 下一帧就自动存档

#ifdef __ANDROID__
#include <sys/system_properties.h>
#endif
// ---------- 自动补药：腰带某列有空格，就从背包（先当前页，再其余页）挑同类药水补进去 ----------
// 腰带格数 = 0x3b7e28(单位)（4 / 8 / 12 / 16，格号 = 列 + 行 × 4）；腰带物品 = 链上 item+0xc 模式 2，path x = 格号。
// 同类 = 物品类号（item+4；其余页的字节用反序列化 0x575270 读出的类号）。整列喝空时用上次在这列见过的类号。
// 补的办法同读档：把药水字节的位置字段改成「模式 2、位置 0、x = 格号、y 0、页 0」（比特 35–37 / 38–41 / 42–45 / 46–49 / 50–52），
// 建物品 → 0x642f20 放置（参数取自物品自身数据，和读档 0x6f00ac 同法）。当前页的药水：抓字节 → 取下销毁 → 建新 → 放；
// 放不进就用原字节建回原格。其余页的药水：放进腰带才从那页删，随后发新版本并请求存档（同换页的一致性）。
// debug.s2a.belt_refill=0 关掉。
static uint32_t g_belt_type[4], g_belt_miss[4], g_belt_miss_ver[4]; static uint64_t g_belt_fail_until[16];
static unsigned g_belt_said;
static void belt_reset(void) { memset(g_belt_type, 0, sizeof g_belt_type); memset(g_belt_miss, 0, sizeof g_belt_miss); memset(g_belt_fail_until, 0, sizeof g_belt_fail_until); }
static void bits_set(uint8_t *b, unsigned start, unsigned n, uint32_t v) {
    for (unsigned i = 0; i < n; i++) { unsigned k = start + i; b[k >> 3] = (uint8_t)((b[k >> 3] & ~(1u << (k & 7))) | (((v >> i) & 1u) << (k & 7))); }
}
static int belt_ser(uint64_t it, uint64_t vt, bag_item *d) {   // 同 bag_capture 的序列化
    struct { uint64_t buf, cap, n, bits; uint32_t error, pad; uint8_t rest[0x60]; } w; uint64_t ctx[2] = {vt + 0x10, 0};
    memset(&w, 0, sizeof w); memset(d->bits, 0, sizeof d->bits); w.buf = (uint64_t)(uintptr_t)d->bits; w.cap = sizeof d->bits * 8;
    ((void (*)(uint64_t, void *, int, int, int, void *))(uintptr_t)BAGF(0x57da10))(it, &w, 1, 1, 0, ctx);
    uint64_t n = w.n + (w.bits != 0);
    if (w.error || !n || n > BAG_BLOB) return -1;
    d->len = (uint16_t)n; d->ver = 0; return 0;
}
static int32_t belt_blob_class(uint64_t game, const bag_item *d) {
    uint8_t flag = 0, info[0x200]; int32_t cls = -1; r8(game + 0x106, &flag); memset(info, 0, sizeof info);
    ((void (*)(int, const void *, int64_t, int, void *, int))(uintptr_t)BAGF(0x575270))(flag, d->bits, d->len, 1, info, d->ver ? d->ver : 105);
    memcpy(&cls, info, 4); return cls;
}
// 按 d（原字节）建一件放到腰带格 slot；成功返回 1
static int belt_put(uint64_t game, uint64_t player, const bag_item *src, int slot) {
    static bag_item b; b = *src;
    bits_set(b.bits, 35, 3, 2); bits_set(b.bits, 38, 4, 0); bits_set(b.bits, 42, 4, (uint32_t)slot); bits_set(b.bits, 46, 4, 0); bits_set(b.bits, 50, 3, 0);
    uint64_t u = bag_make(game, player, &b);
    if (!u) { if (g_belt_said++ < 40) LOG("【红】自动补药诊断：格 %d 建物品失败（长 %u 版本 %u）", slot, b.len, b.ver ? b.ver : 105); return 0; }
    int (*place)(uint64_t, void *, void *, int, int) = (int (*)(uint64_t, void *, void *, int, int))(uintptr_t)BAGF(0x642f20);
    void (*destroy)(uint64_t, uint64_t) = (void (*)(uint64_t, uint64_t))(uintptr_t)BAGF(0x6530d0);
    void (*notify)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t) = (void (*)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t))(uintptr_t)BAGF(0x63deb0);
    uint64_t data = 0, path = 0; uint8_t loc = 0, pg = 0; uint32_t id = 0, px = 0, py = 0;
    r64(u + 0x10, &data); if (data) { r8(data + 0x54, &loc); r8(data + 0x55, &pg); } r32(u + 8, &id);
    if (!r64(u + 0x38, &path) && path) { r32(path + 0x10, &px); r32(path + 0x14, &py); }
    // 放置参数第一个字段是放置类型：0 = 背包格子（页 / x / y），2 = 腰带（x = 格号，查玩家的腰带格表），见 0x643ea8
    struct { uint32_t kind, page; uint16_t x, y; uint32_t loc; } where = {2, 0xff, (uint16_t)slot, 0, 0};   // 0x562860：类型 2 要求 页 = 0xff、y = 0、位置字段 = 0、x < 16
    uint32_t idbox[2] = {id, 0};
    uint32_t umode = 0; r32(u + 0xc, &umode);
    int pr = place(player, &where, idbox, 1, 1);
    if (!(pr & 1)) {
        if (g_belt_said++ < 40) LOG("【红】自动补药诊断：格 %d 放置返回 %d；建出的物品 模式 %u 页 %u 位置 %u x %u y %u id %u", slot, pr, umode, pg, loc, px, py, id);
        destroy(game, u); return 0;
    }
    notify(game, player, u, 1, 2, 0, 0, 0, (uint64_t)(uint16_t)px | (uint64_t)(uint16_t)py << 16);
    return 1;
}
static void belt_service(uint64_t game, uint64_t player, uint64_t vt) {
#ifdef __ANDROID__
    { char v[PROP_VALUE_MAX] = ""; __system_property_get("debug.s2a.belt_refill", v); if (v[0] == '0') return; }
#endif
    uint64_t inv = 0, cursor = 0, it = 0;
    if (r64(player + (uint64_t)g_bag.inv_off, &inv) || !inv || r64(inv + 0x40, &cursor) || cursor || r64(inv + 0x10, &it)) return;
    int cap = ((int (*)(uint64_t))(uintptr_t)BAGF(0x3b7e28))(player);
    if (cap < 4 || cap > 16) return;
    uint32_t slot_cls[16] = {0}; int occ[16] = {0};
    static uint64_t cand[64]; static uint32_t cand_cls[64]; static int16_t cand_x[64], cand_y[64]; int nc = 0;
    for (unsigned walked = 0; it && walked < 2048; walked++) {
        uint32_t ty = 0, mode = 0, pg = 0, cls = 0; uint64_t data = 0, next = 0, path = 0; uint32_t x = 0, y = 0;
        if (r32(it, &ty) || ty != 4 || r64(it + 0x10, &data) || !data || r32(it + 0xc, &mode) || r32(data + 0x54, &pg) || r64(data + 0xb0, &next) || r32(it + 4, &cls)) return;
        if ((mode == 2 || (mode == 0 && ((pg >> 8) & 0xff) == 0)) && !r64(it + 0x38, &path) && path && !r32(path + 0x10, &x) && !r32(path + 0x14, &y)) {
            if (mode == 2 && x < 16) { occ[x] = 1; slot_cls[x] = cls; }
            else if (mode == 0 && nc < 64) { cand[nc] = it; cand_cls[nc] = cls; cand_x[nc] = (int16_t)x; cand_y[nc] = (int16_t)y; nc++; }
        }
        it = next;
    }
    if (it) return;
    int rows = cap / 4, changed_pages = 0;
    for (int c = 0; c < 4; c++) {
        for (int r = 0; r < rows; r++) if (occ[c + 4 * r]) { g_belt_type[c] = slot_cls[c + 4 * r]; break; }
        uint32_t want = g_belt_type[c]; if (!want) continue;
        for (int r = 0; r < rows; r++) {
            int slot = c + 4 * r; if (occ[slot]) continue;
            if (g_bag.frames < g_belt_fail_until[slot]) break;   // 这格刚失败过：30 秒内不再试，这列先放着
            { static int said_map; if (said_map++ < 6) { char m[17]; for (int i = 0; i < 16; i++) m[i] = occ[i] ? (char)('0' + (int)(slot_cls[i] % 10)) : '.'; m[16] = 0; LOG("自动补药：腰带 %d 格，占用 %s（格号 0–15，数字 = 类号个位），第 %d 列缺类 %u，背包同页候选 %d 件", cap, m, c + 1, want, nc); } }
            int done = 0;
            for (int k = 0; k < nc && !done; k++) {   // ① 当前页
                if (!cand[k] || cand_cls[k] != want) continue;
                static bag_item orig; if (belt_ser(cand[k], vt, &orig)) { cand[k] = 0; continue; }
                orig.x = cand_x[k]; orig.y = cand_y[k];
                void (*take)(uint64_t) = (void (*)(uint64_t))(uintptr_t)BAGF(0x55a5b0);
                void (*destroy)(uint64_t, uint64_t) = (void (*)(uint64_t, uint64_t))(uintptr_t)BAGF(0x6530d0);
                void (*notify)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t) = (void (*)(uint64_t, uint64_t, uint64_t, int, int, int, int, int, uint64_t))(uintptr_t)BAGF(0x63deb0);
                take(cand[k]); notify(game, player, cand[k], 0x20, 4, 0, 0, orig.y, (uint64_t)(uint32_t)orig.x); destroy(game, cand[k]); cand[k] = 0;
                if (belt_put(game, player, &orig, slot)) { done = 1; break; }
                // 放不进腰带：原字节建回原格
                uint64_t u = bag_make(game, player, &orig); int back = 0;
                if (u) {
                    int (*place)(uint64_t, void *, void *, int, int) = (int (*)(uint64_t, void *, void *, int, int))(uintptr_t)BAGF(0x642f20);
                    uint64_t data = 0; uint8_t loc = 0; uint32_t id = 0; r64(u + 0x10, &data); if (data) r8(data + 0x54, &loc); r32(u + 8, &id);
                    struct { uint32_t zero, page; uint16_t x, y; uint32_t loc; } where = {0, 0, (uint16_t)orig.x, (uint16_t)orig.y, loc}; uint32_t idbox[2] = {id, 0};
                    back = place(player, &where, idbox, 1, 1) & 1;
                    if (back) notify(game, player, u, 1, 2, 0, 0, 0, (uint64_t)(uint16_t)orig.x | (uint64_t)(uint16_t)orig.y << 16); else destroy(game, u);
                }
                if (!back && !g_bag_off && g_bx.active >= 0 && g_pages[g_bx.active == 0 ? 1 : 0].n < BAG_ITEMS) {   // 原格也放不回：字节存进一页其余页，不丢
                    int pg2 = g_bx.active == 0 ? 1 : 0; g_pages[pg2].it[g_pages[pg2].n++] = orig; changed_pages = 1;
                }
                LOG("%s自动补药：第 %d 格放不进腰带，药水%s", back ? "" : "【红】", slot, back ? "已放回原格" : "原格也放不回，存进其余页");
                g_belt_fail_until[slot] = g_bag.frames + 1800; break;
            }
            if (!done && !g_bag_off && g_bag.frames >= g_belt_fail_until[slot] && !(g_belt_miss[c] == want && g_belt_miss_ver[c] == g_ver_cur)) {   // ② 其余页（上次这类在其余页找不到、页面没变过就不再扫）
                for (int p = 0; p < BAG_PAGES && !done; p++) {
                    if (p == g_bx.active) continue;
                    for (unsigned k = 0; k < g_pages[p].n; k++) {
                        if (belt_blob_class(game, &g_pages[p].it[k]) != (int32_t)want) continue;
                        if (!belt_put(game, player, &g_pages[p].it[k], slot)) { LOG("【红】自动补药：第 %d 页的药水放不进腰带第 %d 格（留在原页，这格 30 秒后再试）", p + 1, slot); g_belt_fail_until[slot] = g_bag.frames + 1800; p = BAG_PAGES; break; }
                        g_pages[p].it[k] = g_pages[p].it[--g_pages[p].n]; changed_pages = 1; done = 1;
                        if (g_belt_said++ < 20) LOG("自动补药：腰带第 %d 格（第 %d 列）从第 %d 页补了一瓶（类 %u）", slot, c + 1, p + 1, want);
                        break;
                    }
                }
            } else if (done && g_belt_said++ < 20) LOG("自动补药：腰带第 %d 格（第 %d 列）从当前背包补了一瓶（类 %u）", slot, c + 1, want);
            if (!done) { if (g_bag.frames >= g_belt_fail_until[slot]) { g_belt_miss[c] = want; g_belt_miss_ver[c] = g_ver_cur; } break; }   // 这类药水没了（或这格刚失败）：这列不再找
            occ[slot] = 1;
        }
    }
    if (changed_pages) {   // 其余页少了药水：新版本 + 立即存档（边车随那次提交落盘）
        pthread_mutex_lock(&g_bag_mu); ver_publish_locked(); pthread_mutex_unlock(&g_bag_mu);
        bag_request_save(game);
    }
}
static void bag_service(uint64_t game, uint64_t player, uint64_t vt) {
#ifdef __ANDROID__
    if (g_bx.player != player || g_bx.game != game) { g_bx.player = player; g_bx.game = game; g_bx.req_seen = -1; bag_load(player); belt_reset(); }
    belt_service(game, player, vt);
    if (g_bag_off) return;
    int want = atomic_exchange(&g_bag_req, 0);   // 界面请求优先
    if (!want) {   // 调试：debug.s2a.bag_page 的值变了 = 请求
        char v[PROP_VALUE_MAX] = ""; __system_property_get("debug.s2a.bag_page", v);
        int pv = atoi(v);
        if (g_bx.req_seen < 0) { g_bx.req_seen = pv; return; }   // 进局时已有的值不算请求
        if (pv == g_bx.req_seen) return;
        g_bx.req_seen = pv; want = pv;
    }
    if (want < 1 || want > BAG_PAGES || want - 1 == g_bx.active) return;
    if (!bag_exchange(game, player, vt, want - 1)) {   // 换成了：新版本，请游戏马上存一次（边车随那次提交落盘；提交前崩溃 = 旧 .d2s + 旧边车，仍一致）
        pthread_mutex_lock(&g_bag_mu); ver_publish_locked(); pthread_mutex_unlock(&g_bag_mu);
        bag_request_save(game);
    }
#else
    (void)game; (void)player; (void)vt;
#endif
}
#else
void s2a_bag_save_mounted(const char *dir) { (void)dir; }
int s2a_bag_before_commit(const char *working) { (void)working; return 0; }
void s2a_bag_request(int page) { (void)page; }
int s2a_bag_status(void) { return 0; }
#endif

#if defined(__aarch64__)
#include <math.h>
// ---------- d2 界面触屏：游戏里有面板开着时，点画面 = 给游戏自己的界面管理器发鼠标消息；背包整理用游戏自带整理 ----------
// 思路借鉴原型（见 E:\S2Arm-build\touch-sort-1033.md）：场景靠界面管理器消息函数入口的观察点 9 跟踪（OpenPanel / ClosePanel …，
// 同时记下 UI 线程）；点按、按住 A、NPC 行、整理都在界面管理器每帧更新入口的观察点 10 里做（UI 线程、不在消息处理途中）。
// 地址只对 1.0.33（main 194361731c7b9f30），由帧率表 `ui main` 行启用。
static struct {
    module_t *m;
    _Atomic int ready, game, tid; _Atomic uint64_t panels, epoch;   // 观察点 9 写（UI 线程），别的线程读
    _Atomic uint32_t boot; _Atomic int boot_done; double boot_at, boot_next; unsigned boot_presses;   // 开场面板（商标 / 标题 / 开场动画）开着：自动按 A 跳到选人（boot_* 只在 UI 线程用）
    pthread_mutex_t mu;   // 保护下面的触点队列（安卓线程写、UI 线程读）
    int finger, dragged, used, stage, hover; float down_x, down_y, last_x, last_y; double down_at;
    struct { float x, y; uint64_t epoch; } q[8], cur; unsigned head, tail;
    int sort_req;
    // UI 线程自用
    double hold_until, key_until, menu_at; float hold_x, hold_y; uint32_t key; int menu_want, menu_tries; uint64_t menu_panel;
    _Atomic uint32_t pad;   // 并进手柄输入的键（s2a_ui_pad_extra）
} g_ui = {.mu = PTHREAD_MUTEX_INITIALIZER, .finger = -1, .menu_want = -1};
enum { UI_ROOT = 0x2efb388, UI_PMVT = 0x20b23f0, UI_HANDLER = 0xb175a0, UI_CURSOR = 0x2d08828, UI_TGT_ITEM = 0x2d08850, UI_TGT_MODE = 0x2d08858,
       UI_VIEW = 0x2113778, UI_GRIDVT = 0x207f980, UI_LISTVT = 0x20aeb30, UI_SORT_OK = 0x3beea0, UI_SORT = 0x3bf084, UI_SLOT = 0x2d16d7c, UI_PLAYER = 0x45c350,
       UI_CODE_END = 0x1b6d000, UI_IMAGE_END = 0x3200000 };
enum { UI_A = 1, UI_UP = 1 << 13, UI_DOWN = 1 << 15 };
#define UIF(off) ((uint64_t)(uintptr_t)g_ui.m->base + (uint64_t)(off))
static uint64_t ui_fnv(const char *s) { uint64_t h = 0xcbf29ce484222325ull; while (*s) h = (h ^ (unsigned char)*s++) * 0x100000001b3ull; return h; }
static double ui_now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + (double)t.tv_nsec / 1e9; }
// 直接读（都在 UI 线程上、读游戏此刻自己在用的对象；安全读每 4 字节要映射一次页，控件树一遍几千次太慢，而且读不到线程栈上的消息）。
// 只挡明显的坏地址：低于 64 KB、超出 48 位、没对齐。
static int ui_ok(uint64_t a, unsigned al) { return a >= 0x10000 && a < (1ull << 48) && !(a & (al - 1)); }
static uint64_t ui_u64(uint64_t a) { return ui_ok(a, 8) ? *(volatile const uint64_t *)(uintptr_t)a : 0; }
static uint32_t ui_u32(uint64_t a) { return ui_ok(a, 4) ? *(volatile const uint32_t *)(uintptr_t)a : 0; }
static uint8_t ui_u8(uint64_t a) { return ui_ok(a, 1) ? *(volatile const uint8_t *)(uintptr_t)a : 0; }
static int ui_str(uint64_t a, char *out, size_t n) {   // 读一个以 0 结尾的可打印串；不是就返回 0
    if (!ui_ok(a, 1)) return 0;
    for (size_t i = 0; i + 1 < n; i++) { uint8_t c = ui_u8(a + i); out[i] = (char)c; if (!c) return 1; if (c < 32 || c > 126) return 0; }
    return 0;
}
static int ui_visible(uint64_t w) { return w && ui_u8(w + 0x50); }
static int ui_name_is(uint64_t w, const char *name) { char s[80]; return ui_str(ui_u64(w + 8), s, sizeof s) && !strcmp(s, name); }
static uint64_t ui_find_r(uint64_t w, const char *name, int depth, int *budget) {
    if (!w || depth > 7 || --*budget < 0) return 0;
    if (ui_name_is(w, name)) return w;
    uint64_t ch = ui_u64(w + 0x58), n = ui_u64(w + 0x60);
    if (!ch || n > 256) return 0;
    for (uint64_t i = 0; i < n; i++) { uint64_t f = ui_find_r(ui_u64(ch + 8 * i), name, depth + 1, budget); if (f) return f; }
    return 0;
}
static uint64_t ui_find(uint64_t w, const char *name) { int budget = 2048; return ui_find_r(w, name, 0, &budget); }
static int ui_hit(uint64_t w, int x, int y) {   // 控件自己的命中测试（vtable+0x48）；vtable / 函数不在本模块就不调
    uint64_t vt = ui_u64(w), fn = ui_u64(vt + 0x48), b = UIF(0);
    if (!ui_visible(w) || vt < b || vt >= b + UI_IMAGE_END || fn < b || fn >= b + UI_CODE_END) return 0;
    return ((int (*)(uint64_t, uint64_t))(uintptr_t)fn)(w, (uint32_t)x | (uint64_t)(uint32_t)y << 32) & 1;
}
static int ui_root(uint64_t *root) { uint64_t p = ui_u64(UIF(UI_ROOT)); if (!p || ui_u64(p) != UIF(UI_PMVT)) return 0; *root = p; return 1; }
static uint64_t ui_inv_grid(uint64_t root) {
    uint64_t pn = ui_find(root, "PlayerInventoryExpansionLayout"), g = ui_visible(pn) ? ui_find(pn, "grid") : 0;
    return g && ui_u64(g) == UIF(UI_GRIDVT) ? g : 0;
}
static int ui_targeting(void) { return ui_u32(UIF(UI_TGT_MODE)) == 5 && ui_u64(UIF(UI_TGT_ITEM)); }
static void ui_mouse(uint64_t root, const char *action, int x, int y) {
    int32_t xy[2] = {x, y}; memcpy((void *)(uintptr_t)UIF(UI_CURSOR), xy, sizeof xy);
    uint64_t payload[16] = {0}, msg[8] = {0};
    payload[0] = (uint64_t)(uint32_t)x << 32; payload[1] = (uint32_t)y;
    msg[0] = ui_fnv("InputMessage"); msg[1] = ui_fnv(action); msg[2] = (uint64_t)(uintptr_t)payload;
    ((void (*)(uint64_t, void *))(uintptr_t)UIF(UI_HANDLER))(root, msg);
}
static void ui_cancel_locked(void) { g_ui.finger = -1; g_ui.head = g_ui.tail = 0; g_ui.stage = 0; g_ui.used = 0; g_ui.sort_req = 0; }
// 观察点 9：界面管理器消息函数入口（x0 = 根，x1 = 消息）
static void ui_on_message(uint64_t *regs) {
    if (!g_ui.m) return;
    uint64_t root = 0; if (!ui_root(&root) || regs[0] != root) return;
    if (!atomic_load(&g_ui.ready)) { atomic_store(&g_ui.tid, (int)gettid()); atomic_store(&g_ui.ready, 1); LOG("界面触屏：认到界面管理器（UI 线程 %d）", (int)gettid()); }
    uint64_t m0 = ui_u64(regs[1]), m1 = ui_u64(regs[1] + 8), m2 = ui_u64(regs[1] + 16);
    static uint64_t h_pm, h_fe, h_open, h_openx, h_close, h_unload, h_unall, h_tofe;
    if (!h_pm) { h_pm = ui_fnv("PanelManager"); h_fe = ui_fnv("FrontEndNavigation"); h_open = ui_fnv("OpenPanel"); h_openx = ui_fnv("OpenExclusivePanel");
                 h_close = ui_fnv("ClosePanel"); h_unload = ui_fnv("UnloadPanel"); h_unall = ui_fnv("UnloadAll"); h_tofe = ui_fnv("ToFrontEnd"); }
    int game = atomic_load(&g_ui.game); uint64_t panels = atomic_load(&g_ui.panels);
    if (m0 == h_fe && m1 == h_tofe) { game = 0; panels = 0; }
    else if (m0 == h_pm) {
        static const char *names[] = {"PlayerInventoryExpansionLayout", "SkillsTreePanel", "PauseLayout", "PauseLayoutGarden", "CharacterStatsPanel", "QuestLogPanelExpansion",
            "BankExpansionLayout", "HoradricCubeLayout", "WaypointsPanelExpansion", "NpcDialogPanel", "NpcTradePanel", "ButtonBindingModal", "SkillSelect", "YouDiedModal"};
        char arg[96] = ""; if (m2) ui_str(m2, arg, sizeof arg);
        { static unsigned said; if (said++ < 60) LOG("界面触屏诊断：面板消息 动作 %016llx 参数「%s」", (unsigned long long)m1, arg); }
        int open = m1 == h_open || m1 == h_openx, close = m1 == h_close || m1 == h_unload;
        if (!strcmp(arg, "LoadScreenPanel")) { if (m1 == h_open) game = 0; if (m1 == h_unload) game = 1; }
        if (m1 == h_unall) panels = 0;
        {   // 开场面板：商标、标题「按 A 开始」、开场动画。开着时观察点 10 自动按 A；选人界面不在这里面，到了就停
            static const char *boot_names[] = {"LogoMenuPanel", "TitleScreenPanel", "TitleScreenHDPanel", "MoviePlayerPanel"};
            for (unsigned i = 0; i < sizeof boot_names / sizeof *boot_names; i++) if (!strcmp(arg, boot_names[i])) {
                uint32_t b = atomic_load(&g_ui.boot), nb = open ? (b | 1u << i) : close ? (b & ~(1u << i)) : b;
                if (nb != b) { atomic_store(&g_ui.boot, nb); LOG("开场跳过：%s %s", arg, open ? "开" : "关"); }
            }
            if (m1 == h_unall) atomic_store(&g_ui.boot, 0);
            // 到了主菜单 / 选人 / 建人：立刻停，本局不再自动按（绝不在选人界面按 A）
            if (open && (!strncmp(arg, "MainMenuPanel", 13) || !strncmp(arg, "MainMenuHDPanel", 15) || !strncmp(arg, "CharacterSelect", 15) || !strncmp(arg, "CharacterCreate", 15))) {
                if (!atomic_exchange(&g_ui.boot_done, 1)) LOG("开场跳过：到了 %s，停止自动按 A", arg);
                atomic_store(&g_ui.boot, 0);
            }
        }
        for (unsigned i = 0; i < sizeof names / sizeof *names; i++) if (!strcmp(arg, names[i])) { if (open) panels |= 1ull << i; if (close) panels &= ~(1ull << i); }
    } else return;
    if (game != atomic_load(&g_ui.game) || panels != atomic_load(&g_ui.panels)) {
        atomic_store(&g_ui.game, game); atomic_store(&g_ui.panels, panels); atomic_fetch_add(&g_ui.epoch, 1);
        pthread_mutex_lock(&g_ui.mu); ui_cancel_locked(); pthread_mutex_unlock(&g_ui.mu);
        g_ui.hold_until = 0; g_ui.key = 0; g_ui.menu_want = -1; atomic_store(&g_ui.pad, 0);
        static unsigned said; if (said++ < 40) LOG("界面触屏：场景 游戏=%d 面板=%llx", game, (unsigned long long)panels);
    }
}
static int ui_panel_mode(void) { return g_ui.m && atomic_load(&g_ui.ready) && atomic_load(&g_ui.game) && atomic_load(&g_ui.panels); }
// NPC 对话：点中的行号 / 当前选中行；找不到可信的列表就返回 0（照常发鼠标点）
static int ui_npc_rows(uint64_t root, int x, int y, uint64_t *panel, int *want, int *sel) {
    uint64_t pn = ui_find(root, "NpcDialogPanel"); if (!ui_visible(pn)) return 0;
    uint64_t ae = ui_find(pn, "ActiveElements"), ct = ae ? ui_find(ae, "Container") : 0;
    uint64_t ch = ui_u64(ct + 0x58), n = ui_u64(ct + 0x60); if (!ct || !ch || !n || n > 16) return 0;
    int target = -1;
    for (uint64_t i = 0; i < n; i++) { uint64_t row = ui_u64(ch + 8 * i); if (x >= 0 && ui_visible(row) && ui_hit(row, x, y)) target = (int)i; }
    uint64_t parent = ui_u64(ct + 0x30), cand[] = {ui_u64(pn + 0x248), ui_u64(pn + 0x240), parent, ui_u64(parent + 0x30)};
    for (unsigned i = 0; i < sizeof cand / sizeof *cand; i++) {
        uint64_t ls = cand[i]; uint32_t s = ui_u32(ls + 0x140);
        if (ls && ui_u64(ls) == UIF(UI_LISTVT) && ui_u64(ls + 0xd0) == ct && (int32_t)s >= -1 && (int32_t)s < (int)n) { *panel = pn; *want = target; *sel = (int32_t)s; return 1; }
    }
    return 0;
}
static void ui_sort(uint64_t root) {
    if (!ui_inv_grid(root) || ui_targeting()) { LOG("界面触屏：背包没开着（或在选目标），不整理"); return; }
    uint32_t slot = ui_u32(UIF(UI_SLOT));
    if (slot > 7) return;
    uint64_t player = ((uint64_t (*)(uint32_t))(uintptr_t)UIF(UI_PLAYER))(slot);
    if (!ui_ok(player, 8) || ui_u32(player) != 0) return;
    uint32_t owner = ui_u32(player + 8);
    int ok = ((int (*)(uint64_t, int))(uintptr_t)UIF(UI_SORT_OK))(player, 0) & 1;
    if (ok) ((void (*)(uint32_t, int))(uintptr_t)UIF(UI_SORT))(owner, 0);
    LOG("界面触屏：背包整理（游戏自带）%s", ok ? "已请求" : "游戏说现在不能整理");
}
// 观察点 10：界面管理器每帧更新入口（UI 线程）
static void ui_on_frame(uint64_t *regs) {
    (void)regs;
    if (!g_ui.m || !atomic_load(&g_ui.ready) || (int)gettid() != atomic_load(&g_ui.tid)) return;
    double t = ui_now();
    uint32_t pad = 0;
    if (t < g_ui.hold_until) pad |= UI_A;
    if (t < g_ui.key_until) pad |= g_ui.key;
    uint32_t boot_pad = 0;
    {   // 开场跳过：开场面板开着、不在游戏里 → 每 0.7 秒按 0.1 秒 A（面板刚开先等 0.3 秒）
        static int skip = -1;
        if (skip < 0) { skip = 1;
#ifdef __ANDROID__
            char v[PROP_VALUE_MAX] = ""; __system_property_get("debug.s2a.skip_intro", v); if (v[0] == '0') skip = 0;
#endif
        }
        if (skip && atomic_load(&g_ui.boot) && !atomic_load(&g_ui.game) && !atomic_load(&g_ui.boot_done) && g_ui.boot_presses < 25) {
            if (!g_ui.boot_at) { g_ui.boot_at = t; g_ui.boot_next = t + 0.3; }
            if (t >= g_ui.boot_next) { g_ui.boot_next = t + 0.7; g_ui.boot_presses++; static unsigned said; if (said++ < 12) LOG("开场跳过：按 A（第 %u 次）", g_ui.boot_presses); }
            if (t >= g_ui.boot_next - 0.7 && t < g_ui.boot_next - 0.6) boot_pad = UI_A;
        } else g_ui.boot_at = 0;
    }
    atomic_store(&g_ui.pad, (ui_panel_mode() ? pad : 0) | boot_pad);
    if (!ui_panel_mode()) return;
    uint64_t root = 0; int32_t vw[2] = {0, 0};
    vw[0] = (int32_t)ui_u32(UIF(UI_VIEW)); vw[1] = (int32_t)ui_u32(UIF(UI_VIEW) + 4);
    if (!ui_root(&root) || vw[0] < 320 || vw[0] > 4096 || vw[1] < 240 || vw[1] > 2160) return;
    uint64_t ep = atomic_load(&g_ui.epoch);
    pthread_mutex_lock(&g_ui.mu); int sorting = g_ui.sort_req; g_ui.sort_req = 0; pthread_mutex_unlock(&g_ui.mu);
    if (sorting) { ui_sort(root); return; }
    if (g_ui.menu_want >= 0 && t >= g_ui.menu_at) {   // NPC 行：上 / 下键把选中行挪到点中的那行，核对后按 A
        uint64_t pn = 0; int want = -1, sel = -1;
        if (!ui_npc_rows(root, -1, -1, &pn, &want, &sel) || pn != g_ui.menu_panel) g_ui.menu_want = -1;
        else if (sel == g_ui.menu_want) { g_ui.key = UI_A; g_ui.key_until = t + 0.10; g_ui.menu_want = -1; }
        else if (++g_ui.menu_tries <= 8) { g_ui.key = sel < g_ui.menu_want ? UI_DOWN : UI_UP; g_ui.key_until = t + 0.08; g_ui.menu_at = t + 0.24; }
        else { g_ui.menu_want = -1; LOG("【红】界面触屏：NPC 选行没对上，停下（没按确认）"); }
    }
    int action = 0; float px = 0, py = 0;
    pthread_mutex_lock(&g_ui.mu);
    if (g_ui.stage == 3) { px = g_ui.cur.x; py = g_ui.cur.y; g_ui.stage = 0; action = 3; }
    else {
        if (g_ui.stage && g_ui.cur.epoch != ep) g_ui.stage = 0;
        if (!g_ui.stage && g_ui.head != g_ui.tail) { g_ui.cur.x = g_ui.q[g_ui.head % 8].x; g_ui.cur.y = g_ui.q[g_ui.head % 8].y; g_ui.cur.epoch = g_ui.q[g_ui.head % 8].epoch; g_ui.head++; g_ui.stage = 1; g_ui.hover = 0; }
        if (g_ui.stage == 1) { px = g_ui.cur.x; py = g_ui.cur.y; action = 1; if (++g_ui.hover >= 2) g_ui.stage = 2; }
        else if (g_ui.stage == 2) { px = g_ui.cur.x; py = g_ui.cur.y; action = 2; g_ui.stage = 3; }
        else if (g_ui.finger >= 0) { px = g_ui.last_x; py = g_ui.last_y; action = 1; }
        else if (t < g_ui.hold_until) { px = g_ui.hold_x; py = g_ui.hold_y; action = 1; }
    }
    int held = action == 1 && g_ui.finger >= 0 && !g_ui.dragged && !g_ui.used && t - g_ui.down_at >= 0.45;
    pthread_mutex_unlock(&g_ui.mu);
    if (!action) return;
    int x = (int)lroundf(px * (float)(vw[0] - 1)), y = (int)lroundf(py * (float)(vw[1] - 1));
    ui_mouse(root, "MouseMove", x, y);   // 不拿锁调游戏：它会再进观察点 9
    if (held) {   // 背包格子上按住不动 → 原版「按住 A」（拿起 / 移动物品）
        uint64_t g = ui_inv_grid(root);
        if (g && ui_hit(g, x, y)) {
            pthread_mutex_lock(&g_ui.mu); g_ui.used = 1; pthread_mutex_unlock(&g_ui.mu);
            g_ui.hold_x = px; g_ui.hold_y = py; g_ui.hold_until = t + 0.90; atomic_fetch_or(&g_ui.pad, UI_A);
            static unsigned said; if (said++ < 20) LOG("界面触屏：背包里按住 → 原版按住 A（%d,%d）", x, y);
        }
    }
    if (action == 2) {
        uint64_t pn = 0; int want = -1, sel = -1;
        if (ui_npc_rows(root, x, y, &pn, &want, &sel) && want >= 0) {
            g_ui.menu_want = want; g_ui.menu_panel = pn; g_ui.menu_tries = 0; g_ui.menu_at = t;
            pthread_mutex_lock(&g_ui.mu); g_ui.stage = 0; pthread_mutex_unlock(&g_ui.mu);
            LOG("界面触屏：NPC 对话点了第 %d 行（当前选中 %d），用上下键选过去", want, sel); return;
        }
        uint64_t g = ui_inv_grid(root);
        if (ui_targeting() && g && ui_hit(g, x, y)) {   // 鉴定之类的选目标：直接用格子控件自己的「屏幕→格 / 格有效 / 执行」
            pthread_mutex_lock(&g_ui.mu); g_ui.stage = 0; pthread_mutex_unlock(&g_ui.mu);
            uint64_t vt = ui_u64(g), to_cell = ui_u64(vt + 0x98), valid = ui_u64(vt + 0x90), act = ui_u64(vt + 0xf8);
            if (to_cell != UIF(0x3b015c) || valid != UIF(0x3b010c) || act != UIF(0x3b0844)) { LOG("【红】界面触屏：背包格子控件函数不对，选目标不做"); return; }
            uint64_t cell = ((uint64_t (*)(uint64_t, uint64_t))(uintptr_t)to_cell)(g, (uint32_t)x | (uint64_t)(uint32_t)y << 32);
            if (((int (*)(uint64_t, uint64_t))(uintptr_t)valid)(g, cell) & 1) { ((void (*)(uint64_t, uint64_t))(uintptr_t)act)(g, cell); LOG("界面触屏：选目标点了格 (%d,%d)", (int32_t)cell, (int32_t)(cell >> 32)); }
            return;
        }
    }
    if (action == 2 || action == 3) {
        ui_mouse(root, action == 2 ? "LeftMouseButtonDown" : "LeftMouseButtonUp", x, y);
        static unsigned said; if (said++ < 24) LOG("界面触屏：鼠标%s（%d,%d），视口 %dx%d", action == 2 ? "按下" : "抬起", x, y, vw[0], vw[1]);
    }
}
// 安卓：触点（相 0 按下 / 1 移动 / 2 抬起 / 3 取消；x、y 按游戏画面 0–1 归一）
void s2a_ui_event(int phase, int slot, float x, float y) {
    if (!ui_panel_mode() || !(x >= 0 && x <= 1 && y >= 0 && y <= 1)) { if (phase == 3) { pthread_mutex_lock(&g_ui.mu); g_ui.finger = -1; pthread_mutex_unlock(&g_ui.mu); } return; }
    pthread_mutex_lock(&g_ui.mu);
    if (phase == 0 && g_ui.finger < 0) { g_ui.finger = slot; g_ui.dragged = g_ui.used = 0; g_ui.down_at = ui_now(); g_ui.down_x = g_ui.last_x = x; g_ui.down_y = g_ui.last_y = y; }
    else if (slot == g_ui.finger) {
        g_ui.last_x = x; g_ui.last_y = y; if (hypotf(x - g_ui.down_x, y - g_ui.down_y) > 0.025f) g_ui.dragged = 1;
        if (phase == 2) { if (!g_ui.dragged && !g_ui.used && g_ui.tail - g_ui.head < 8) { unsigned k = g_ui.tail++ % 8; g_ui.q[k].x = x; g_ui.q[k].y = y; g_ui.q[k].epoch = atomic_load(&g_ui.epoch); } g_ui.finger = -1; }
        else if (phase == 3) { g_ui.finger = -1; g_ui.dragged = 0; }
    }
    pthread_mutex_unlock(&g_ui.mu);
}
// 状态：位 0 = 界面态（触点交给游戏），位 1 = 认到了界面管理器，位 2 = 背包面板开着
int s2a_ui_status(void) { return (ui_panel_mode() ? 1 : 0) | (g_ui.m && atomic_load(&g_ui.ready) ? 2 : 0) | (atomic_load(&g_ui.panels) & 1 ? 4 : 0); }
void s2a_ui_sort(void) { if (!ui_panel_mode()) return; pthread_mutex_lock(&g_ui.mu); g_ui.sort_req = 1; pthread_mutex_unlock(&g_ui.mu); }
uint32_t s2a_ui_pad_extra(void) { return atomic_load(&g_ui.pad); }
static void ui_attach(module_t *m) {
    memset(&g_ui.q, 0, sizeof g_ui.q); g_ui.m = m; atomic_store(&g_ui.ready, 0); atomic_store(&g_ui.game, 0); atomic_store(&g_ui.panels, 0); atomic_store(&g_ui.pad, 0);
    pthread_mutex_lock(&g_ui.mu); ui_cancel_locked(); pthread_mutex_unlock(&g_ui.mu);
    g_ui.hold_until = g_ui.key_until = 0; g_ui.menu_want = -1;
    atomic_store(&g_ui.boot, 0); atomic_store(&g_ui.boot_done, 0); g_ui.boot_at = 0; g_ui.boot_presses = 0;
    s2a_obs_set(9, m ? ui_on_message : NULL); s2a_obs_set(10, m ? ui_on_frame : NULL);
}
#else
void s2a_ui_event(int phase, int slot, float x, float y) { (void)phase; (void)slot; (void)x; (void)y; }
int s2a_ui_status(void) { return 0; }
void s2a_ui_sort(void) { }
uint32_t s2a_ui_pad_extra(void) { return 0; }
static void ui_attach(module_t *m) { (void)m; }
#endif

void s2a_fps_start(const char *dir) {
    // The loader/coordinator serializes table parsing. It may die/longjmp from
    // cpatch_follow/key_rw, so never retain a mutex across that work or logging.
    pthread_mutex_lock(&g_writer_mu);
    int refused = g_writer_closed || g_writer_admit;
    if (!refused) {
        g_writer_admit = 0;
        pthread_mutex_lock(&g_control_mu); g_ready = 0; atomic_store(&g_have, 0); pthread_mutex_unlock(&g_control_mu);
    }
    pthread_mutex_unlock(&g_writer_mu);
    if (refused) { LOG("【红】帧率表尚未 reset 或已经发布，拒绝重复装载"); return; }
    g_own = s2a_caps_own(); atomic_store(&g_on, fps_on_at_start()); cpatch_follow(atomic_load(&g_on));   // 没有我方帧率表的款，社区帧率补丁也按这个开关定
    char path[1100]; const char *e = getenv("S2A_FPS_TABLE");
    if (e && *e) strlcpy(path, e, sizeof path); else snprintf(path, sizeof path, "%s/fps.tsv", dir);
    FILE *f = fopen(path, "r"); if (!f) { start_published(s2a_cpatch_fps_count() > 0, 0); return; }
    g_boot_file = f;
    char line[256]; int present = 0, bad = 0; const char *bid = s2a_main_build_id();
    while (fgets(line, sizeof line, f)) {
        // 超出缓冲的行（11-06 旷野之息表：中文注释 279 / 293 字节）：读完这一行剩下的部分丢掉，不当下一行解析（原先剩下那截报「不认的行」红）。
        //   超出的部分落在注释里（前半截已有 #）照常用；数据段本身超长整行报红、不用
        if (!strchr(line, '\n') && !feof(f)) { int ch; while ((ch = fgetc(f)) != EOF && ch != '\n') {}
            if (!strchr(line, '#')) { LOG("【红】帧率表 %s：行超过 %zu 字节且数据段没在其中结束，整行不用（前段：%.40s…）", path, sizeof line - 1, line); bad++; continue; } }
        char *h = strchr(line, '#'); if (h) *h = 0;
        char a[16], b[48], c[32], t[8], v[32], x[96] = "", cmod[48], coff[32], ct[8], cop[4], cval[32]; int cn = 0;
        char *iff = strstr(line, " if ");
        if (iff) { *iff = 0; cn = sscanf(iff + 4, "%47s %31s %7s %3s %31s", cmod, coff, ct, cop, cval); }
        char offv[32] = ""; { char *op = strstr(line, " off "); if (op) { *op = 0; sscanf(op + 5, "%31s", offv); } }   // w 行关值：w … <值> [*偏移] off <关值> [if …]——off 写在值 / 解引用之后、if 之前（从「 off 」截断，后面别的不认）；关 60 帧时写它，见 writer
        int n = sscanf(line, "%15s %47s %31s %7s %31s %95s", a, b, c, t, v, x);
        if (n <= 0) continue;
        // build 行：本包主程序构建号的前缀（仓库 runtime/fps/ 一律写 16 位十六进制 = 前 8 字节）。审计 P1-93：原先多短都认，「build 0」或几位前缀会套到别的版本上；
        //   现在至少 16 位且全是十六进制才算，不合格按对不上处理（整表不用、报红）
        if (!strcmp(a, "build") && n >= 2) { size_t bl = strlen(b); int ok = bl >= 16 && strspn(b, "0123456789abcdefABCDEF") == bl;
            if (!ok) LOG("【红】帧率表 %s 的 build 行「%s」不是至少 16 位的十六进制构建号：按对不上处理", path, b);
            if (!ok || strncasecmp(bid, b, bl)) { LOG("【红】帧率表 %s 是构建号 %s 的，本包主程序是 %s：整表不用", path, b, bid); fclose(f); g_boot_file = NULL; start_published(s2a_cpatch_fps_count() > 0, 0); return; } continue; }
        if (!strcmp(a, "present") && n >= 2 && !strcmp(b, "display")) { present = 1; continue; }
        if (!strcmp(a, "own")) { g_own_row = 1; continue; }   // 本平台真机验过（行后注释写依据）：我方表对这一款生效，见文件头 g_own_row
        if (!strcmp(a, "scale3d") && n >= 5) {   // scale3d <模块> <渲染器指针偏移> <比例字段偏移> <3D 尺寸字段偏移>（全十六进制）
            module_t *m = mod_named(b); uint64_t po = strtoull(c, NULL, 16);
            uint64_t end = m ? (m->patch_off < 0 ? m->image_size : (uint64_t)m->patch_off) : 0;
            if (!m || po < m->data_off || po > end || end - po < 8 || po % 8) { LOG("【红】帧率表 %s：scale3d 行的渲染器指针 %s+%s 不在数据段，跳过", path, b, c); bad++; continue; }
            const char *ce = getenv("S2A_3D_SCALE"), *fe = getenv("S2A_3D_SCALE_FLOOR"), *de = getenv("S2A_3D_SCALE_DYN");
            float cfg = ce ? strtof(ce, NULL) : 0.85f, fl = fe ? strtof(fe, NULL) : 0.65f;
            if (!(cfg >= 0.5f && cfg <= 1.0f)) { LOG("【红】帧率表：S2A_3D_SCALE=%s 不在 0.5–1.0，按 0.85", ce); cfg = 0.85f; }
            if (!(fl >= 0.5f && fl <= cfg)) fl = cfg < 0.65f ? cfg : 0.65f;
            memset(&g_s3, 0, sizeof g_s3); g_s3.m = m; g_s3.ptr = po; g_s3.fld = strtoull(t, NULL, 16); g_s3.sz = strtoull(v, NULL, 16);
            g_s3.cfg = cfg; g_s3.floor = fl; g_s3.dyn = !(de && !strcmp(de, "0"));
            g_s3.maxlv = (int)((cfg - fl) / 0.05f + 0.001f); atomic_store(&g_s3_level, 0); memset(&g_s3c, 0, sizeof g_s3c);
            LOG("帧率表：3D 渲染比例 *(%s+%#llx)+%#llx，60 帧时从 %.2f 起%s（下限 %.2f），60 帧关回 1.0", b, (unsigned long long)po, (unsigned long long)g_s3.fld, (double)cfg,
                g_s3.dyn ? "按掉帧自动升降" : "固定（S2A_3D_SCALE_DYN=0）", (double)fl);
            continue; }
        if (!strcmp(a, "ui")) {   // ui <模块>：d2 界面触屏 + 背包整理（地址固定对 1.0.33，见 fps.c「d2 界面触屏」；表里另有 c 行挂观察点 9 / 10）
            module_t *m = mod_named(b);
            if (!m) { LOG("【红】帧率表 %s：ui 行的模块 %s 不在", path, b); bad++; continue; }
            ui_attach(m); LOG("帧率表：d2 界面触屏启用（%s，观察点 9 消息 / 10 每帧）", b);
            continue; }
        if (!strcmp(a, "bag") && n >= 5) {   // bag <模块> <玩家槽> <单位 id 表> <物品表指针>：只读探测，挂观察点 7
            module_t *m = mod_named(b);
            if (!m) { LOG("【红】帧率表 %s：bag 行的模块 %s 不在", path, b); bad++; continue; }
            g_bag.m = m; g_bag.slot = strtoull(c, NULL, 16); g_bag.idtab = strtoull(t, NULL, 16); g_bag.items = strtoull(v, NULL, 16);
            {   // 第 6、7 列（可选）：序列化上下文 vtable 指针偏移、物品序列化函数偏移（通用解析只取到第 6 列，这里整行再取一次）
                char s1[16], s2[48], s3[32], s4[32], s5[32], s6[32] = "", s7[32] = "";
                g_bag.vt = g_bag.writer = 0;
                if (sscanf(line, "%15s %47s %31s %31s %31s %31s %31s", s1, s2, s3, s4, s5, s6, s7) == 7) { g_bag.vt = strtoull(s6, NULL, 16); g_bag.writer = strtoull(s7, NULL, 16); }
            }
            g_bag.frames = 0; g_bag.unit_off = -1; g_bag.inv_off = -1; g_bag.said = 0; g_bag.dumped = 0;
            s2a_obs_set(7, bag_probe);
#if defined(__aarch64__)
            s2a_obs_set(8, bag_on_serialized);   // 表里另有 c 行把观察点 8 挂在 main+0x6ebfac（角色序列化完、交给存盘之前）
#endif
            LOG("帧率表：背包只读探测（观察点 7）：玩家槽 %s+%#llx，单位 id 表 +%#llx，物品表 +%#llx", b, (unsigned long long)g_bag.slot, (unsigned long long)g_bag.idtab, (unsigned long long)g_bag.items);
            continue; }
        if (!strcmp(a, "c")) { key_rw(mod_named(b)); if (n >= 4 && !strcmp(t, "word")) g_word_rows++; continue; }   // 改指令：出包时改写器已经打进去；bl_rec 跳板运行时写键页
        if (!strcmp(a, "slot") || !strcmp(a, "speed") || !strcmp(a, "present30")) {
            if (!g_fm) g_fm = mod_named("main");
            int sl = !strcmp(a, "present30") ? (cn >= 4 && !strcmp(cmod, "slot") ? atoi(coff) : -1) : atoi(b);
            if (!g_fm || sl < 2032 || sl > 2047) { LOG("【红】帧率表 %s：行「%s」的槽不在 2032–2047 或没有主程序", path, a); bad++; continue; }
            key_rw(g_fm);
            if (!strcmp(a, "slot") && (n == 4 || n == 5) && g_nsl < 16) { uint32_t bits, offb; const char *ov = n == 5 ? v : t;
                if (!strcmp(c, "f32")) { float fv = strtof(t, NULL), fo = strtof(ov, NULL); memcpy(&bits, &fv, 4); memcpy(&offb, &fo, 4); }
                else { int32_t iv = (int32_t)strtol(t, NULL, 0), io = (int32_t)strtol(ov, NULL, 0); memcpy(&bits, &iv, 4); memcpy(&offb, &io, 4); }
                g_sl[g_nsl].sl = sl; g_sl[g_nsl].on = bits; g_sl[g_nsl].off = offb; g_nsl++;
                LOG("帧率表：键页槽 %d 开 %s %s / 关 %s", sl, c, t, ov); continue; }
            if (!strcmp(a, "speed") && (n == 4 || n == 5)) { int ss = n == 5 ? atoi(v) : -1;
                if (n == 5 && (ss < 2032 || ss > 2047 || ss == sl)) { LOG("【红】帧率表 %s：speed 行的秒槽 %s 不在 2032–2047 或与步长槽相同", path, v); bad++; continue; }
                g_spd_slot = sl; g_spd_sec = ss; g_spd_lo = strtof(c, NULL); g_spd_hi = strtof(t, NULL);
                spd_store(1.0f); LOG("帧率表：动态步长写键页槽 %d%s，夹在 [%g, %g]", sl, ss >= 0 ? "（另写秒槽）" : "", (double)g_spd_lo, (double)g_spd_hi); continue; }
            if (!strcmp(a, "present30") && iff && (!strcmp(ct, "==") || !strcmp(ct, "!="))) { g_p30_slot = sl; g_p30_eq = !strcmp(ct, "=="); g_p30_val = (int32_t)strtol(cop, NULL, 0);
                LOG("帧率表：键页槽 %d %s %d 时出图间隔退回游戏自己设的", sl, ct, g_p30_val); continue; }
            LOG("【红】帧率表 %s：行「%s」写法不认", path, a); bad++; continue; }
        if (!strcmp(a, "w") && (n == 5 || (n == 6 && x[0] == '*')) && g_nfw < 32) {
            uint64_t ch[6]; int nch = 0;   // *<偏移>[*<偏移>…]：一级到六级指针链（FPSLocker 补丁的 [MAIN, 偏移, 链…]，tools/patch_fps_yaml.py 转）
            char *q = n == 6 ? x : NULL;
            while (q && *q == '*' && nch < 6) { char *e2; ch[nch++] = strtoull(q + 1, &e2, 16); if (e2 == q + 1) { nch = -1; break; } q = e2; }
            if (n == 6 && (nch <= 0 || *q)) nch = -1;   // 没有偏移、写法不对、超过六级都不收
            if (nch < 0) { LOG("【红】帧率表 %s：行「w %s %s %s %s %s」指针链写法不认（*偏移 至多六级），跳过", path, b, c, t, v, x); bad++; continue; }
            module_t *m = mod_named(b); uint64_t off = strtoull(c, NULL, 16);
            uint64_t end = m ? (m->patch_off < 0 ? m->image_size : (uint64_t)m->patch_off) : 0; int dr = n == 6;
            if (!m || off < m->data_off || off > end || end - off < (uint64_t)(dr ? 8 : 4) || off % (dr ? 8 : 4) || (strcmp(t, "i32") && strcmp(t, "f32"))) { LOG("【红】帧率表 %s：行「w %s %s %s %s %s」不在 %s 的数据段或类型不认，跳过", path, b, c, t, v, x, b); bad++; continue; }
            module_t *cm2 = NULL; uint64_t co = 0; int csz = 0;
            if (iff) {   // 条件：数据段里 1 / 4 字节、== / !=
                cm2 = cn == 5 ? mod_named(cmod) : NULL; co = cm2 ? strtoull(coff, NULL, 16) : 0; csz = !strcmp(ct, "u8") ? 1 : !strcmp(ct, "i32") ? 4 : 0;
                uint64_t cend = cm2 ? (cm2->patch_off < 0 ? cm2->image_size : (uint64_t)cm2->patch_off) : 0;
                if (!cm2 || !csz || co < cm2->data_off || co > cend || cend - co < (uint64_t)csz || co % (uint64_t)csz || (strcmp(cop, "==") && strcmp(cop, "!="))) {
                    LOG("【红】帧率表 %s：行「w %s %s …」的条件「if %s %s %s %s %s」不认或不在数据段，跳过", path, b, c, cmod, coff, ct, cop, cval); bad++; continue; } }
            fps_w *w = &g_fw[g_nfw++]; memset(w, 0, sizeof *w); w->m = m; w->off = off; w->f32 = !strcmp(t, "f32"); w->deref = dr;
            if (dr) { memcpy(w->ch, ch, sizeof ch); w->nch = nch; w->off2 = ch[nch - 1]; }
            if (cm2) { w->cm = cm2; w->coff = co; w->csz = csz; w->ceq = !strcmp(cop, "=="); w->cval = (int32_t)strtol(cval, NULL, 0); }
            if (w->f32) { float x = strtof(v, NULL); memcpy(&w->bits, &x, 4); } else { int32_t x = (int32_t)strtol(v, NULL, 0); memcpy(&w->bits, &x, 4); }
            if (offv[0]) { w->has_off = 1; if (w->f32) { float x = strtof(offv, NULL); memcpy(&w->offbits, &x, 4); } else { int32_t x = (int32_t)strtol(offv, NULL, 0); memcpy(&w->offbits, &x, 4); } }
            snprintf(w->what, sizeof w->what, "%s %s", t, v); continue; }
        LOG("【红】帧率表 %s：不认的行「%s」", path, line); bad++;
    }
    fclose(f); g_boot_file = NULL;
    if (g_own_row && !g_own) { g_own = 1; LOG("帧率表 %s 带 own 行（本平台真机验过）：我方帧率表对这一款按 60 帧开关生效（不看 S2A_CAPS_OWN，别的款不变）", path); }
    // 出图间隔只在起局开时放开（关 = 三层都不动，L1 交换间隔按游戏）。原先开关都设 display、靠每帧钩子退回游戏间隔：出图虽回到游戏间隔，
    //   只看 display 模式的路径（hle_nvn.c nvn_game_fps → 帧节拍行 / 显示链接目标 / 浮层目标）照报 60（10-28 巫师3 关局：host.log「帧节拍 … 60 帧/秒」，frames.tsv 实测 30）。
    //   代价：起局关、运行中 s2a_fps_set_enabled(1) 不放开出图间隔（产品开关是起局环境变量 S2A_FPS60、下次启动生效，没有运行中开的调用方）
    g_present_row = present;
    if (present && g_own && atomic_load(&g_on) && !getenv("DM_PRESENT_INTERVAL") && !setenv("DM_PRESENT_INTERVAL", "display", 0)) g_default_present = 1;
    { const char *fe = getenv("S2A_FSTEP");
      if (g_spd_slot >= 0 && !(fe && !strcmp(fe, "0"))) { dm_fps_state = g_fs_page; LOG("帧率表：接宿主帧步（直连：每帧保持整数个 vsync，60 撑不住稳定 30、游戏速度不变；S2A_FSTEP=0 不接）"); } }
    slots_apply(g_own && atomic_load(&g_on)); fs_target(eff_table());
    { int no = 0; for (int i = 0; i < g_nfw; i++) no += !g_fw[i].has_off;
      if (no) LOG("帧率表：%d 条数据写入没写关值（off），运行中关 60 帧退不回这几处，重启后生效", no); }
    LOG("帧率表 %s：60 帧%s；出图间隔%s，数据写入 %d 处%s", path, !g_own ? "关（我方帧率表不用，按关值写；只用社区帧率补丁，S2A_CAPS_OWN=1 才按开关）" : atomic_load(&g_on) ? "开" : "关（S2A_FPS60=0，回游戏原生帧率）",
        present && g_own && atomic_load(&g_on) ? "放开（每个显示节拍一帧）" : present ? "按游戏（60 帧关：表里的 present display 不生效）" : "按游戏", g_nfw, bad ? "（有坏行，见上）" : "");
    start_published(1, 1);   // 包含只有槽/社区补丁的款；所有表读完后才允许创建写入线程。
}
static int writer_stop_locked(void) {
    g_writer_closed = 1; g_writer_admit = 0;
    pthread_mutex_lock(&g_control_mu); g_ready = 0; atomic_store(&g_have, 0); pthread_mutex_unlock(&g_control_mu);
    atomic_store(&g_writer_stop, 1);
    if (g_writer_error) return -1;
    if (g_writer_started) {
        int error = pthread_join(g_writer, NULL);
        if (error) { g_writer_error = error; return -1; }
        g_writer_started = 0;
    }
    return 0;
}
int s2a_fps_session_stop(void) {
    pthread_mutex_lock(&g_writer_mu);
    int result = writer_stop_locked();
    int error = g_writer_error;
    pthread_mutex_unlock(&g_writer_mu);
    if (result) LOG("【红】帧率表写入线程未能退休：%d，保留所有权/关闭准入", error);
    return result;
}
int s2a_fps_session_reset(void) {
    pthread_mutex_lock(&g_writer_mu);
    if (writer_stop_locked()) {
        int error = g_writer_error; pthread_mutex_unlock(&g_writer_mu);
        LOG("【红】帧率表写入线程未能退休：%d，保留所有权/关闭准入", error); return -1;
    }
    memset(g_fw, 0, sizeof g_fw); g_nfw = 0; g_fm = NULL;
    ui_attach(NULL); s2a_obs_set(7, NULL); s2a_obs_set(8, NULL); memset(&g_bag, 0, sizeof g_bag); g_bag.unit_off = -1; g_bag.inv_off = -1;
#if defined(__aarch64__)
    pthread_mutex_lock(&g_bag_mu); g_bag_name[0] = 0; memset(g_snap, 0, sizeof g_snap); memset(&g_bx, 0, sizeof g_bx); pthread_mutex_unlock(&g_bag_mu);
#endif
    g_own_row = 0; memset(&g_s3, 0, sizeof g_s3); memset(&g_s3c, 0, sizeof g_s3c); atomic_store(&g_s3_level, 0); atomic_store(&g_s3_ok, 0); atomic_store(&g_s3_busy, 0);
    free(g_key_rw); g_key_rw = NULL;
    g_spd_slot = g_spd_sec = g_p30_slot = -1; g_p30_eq = g_p30_val = 0;
    g_spd_lo = g_spd_hi = 0; g_present_last = 0;
    dm_fps_state = NULL; memset(g_fs_page, 0, sizeof g_fs_page);
    memset(g_sl, 0, sizeof g_sl); g_nsl = g_word_rows = g_present_row = 0;
    atomic_store(&g_on, 1);
    const char *present = getenv("DM_PRESENT_INTERVAL");
    if (g_default_present && present && !strcmp(present, "display")) unsetenv("DM_PRESENT_INTERVAL");
    g_default_present = 0;
    g_writer_closed = 0; // cap_watch still waits for the next complete fps_start
    pthread_mutex_unlock(&g_writer_mu);
    return 0;
}
