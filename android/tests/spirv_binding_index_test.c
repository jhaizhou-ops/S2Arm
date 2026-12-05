// Test real parse + build for graphics and compute with the same six image declarations.
#define main graphics_image_layout_main
#include "graphics_image_layout_test.c"
#undef main
#undef calloc
#include <time.h>

enum { MODULE_BOUND = 1009 };
static unsigned bound_allocations;
void *count_reflection_calloc(size_t n, size_t size) {
    if (n == MODULE_BOUND && size >= 12) ++bound_allocations;
    return calloc(n, size);
}

static void print_program(const struct rp_prog *p, unsigned st) {
    printf("program %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u\n",
           p->attr_mask, p->color_out_mask, p->support_bytes, p->spill_bytes, p->binst_unread,
           p->is_compute, p->z_raw, p->layer_out, p->adv_blend, p->lib_sourced, p->lib_bad,
           p->fu_readonly_stages, p->fu_storage_stages, p->c1_ok, p->nusrc, st, p->nent[st]);
    for (unsigned i = 0; i < p->nent[st]; ++i) {
        const nvn_gpu_layout_ent *e = &p->ent[st][i];
        printf("layout %u %u %u %u %u %u %u %u %u %u %u decl %u %u %u unused %u\n",
               e->set, e->binding, e->cls, e->src_kind, e->src_reg, e->src_reg2, e->src_off,
               e->access, e->stages, e->count, e->aid, p->dtt[st][i], p->dcls[st][i],
               p->difmt[st][i], p->sampler_unused[st][i]);
    }
    for (unsigned i = 0; i < p->nusrc; i++) {
        const struct rp_usrc *u = &p->usrc[i];
        printf("usrc %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u\n",
               u->tex.reg, u->tex.off, u->tex.sid, u->tex.pair, u->tex.pair_sid, u->tex.pair_reg, u->tex.pair_off,
               u->samp_kind, u->samp_reg, u->samp_pool, u->samp.reg, u->samp.off, u->samp.sid, u->samp.pair,
               u->samp.pair_sid, u->samp.pair_reg, u->samp.pair_off);
    }
}

static int check_build(int compute, unsigned iterations) {
    const struct img_decl decl[] = {{1,1,33}, {2,1,0}, {3,5,25}, {1,1,33}, {2,1,0}, {3,1,25}};
    module_build(decl, 6);
    g_w[3] = MODULE_BOUND;
    char spv[2048], bindings[1536] = "";
    b64((const uint8_t *)g_w, g_n * 4, spv);
    const char *stage = compute ? "cs" : "fs";
    for (int i = 0; i < 6; ++i) {
        size_t off = strlen(bindings);
        snprintf(bindings + off, sizeof bindings - off,
                 "%s{\"kind\":\"image\",\"set\":3,\"binding\":%d,\"count\":1,\"stage\":\"%s\",\"slot\":%d}",
                 i ? "," : "", i, stage, 72 + 2*i);
    }
    size_t off = strlen(bindings);
    snprintf(bindings + off, sizeof bindings - off,
             ",{\"kind\":\"texture\",\"set\":1,\"binding\":11,\"count\":1,\"stage\":\"%s\","
             "\"uboSlot\":2,\"uboOffset\":16,\"constSampler\":7}", stage);
    char json[8192];
    int n = snprintf(json, sizeof json,
        "{\"schema\":\"s2a-direct-program-v2\",\"content\":{\"contract\":\"s2a-direct-program-content-v2\","
        "\"kind\":\"%s\",\"hasUnalignedStorageBuffer\":false,\"c0Reads\":null,\"supportReads\":null,"
        "\"supportLayout\":{\"requiredSize\":2608},\"stages\":[%s{\"stage\":\"%s\",\"spirv\":\"%s\"}],"
        "\"bindings\":[%s]}}", compute ? "compute" : "graphics",
        compute ? "" : "{\"stage\":\"vs\",\"spirv\":\"" S2A_TEST_VERT_1 "\"},", stage, spv, bindings);
    if (n <= 0 || (size_t)n >= sizeof json) return 1;
    struct s2a_source_entry_view views[RP_PROG_STAGES] = {0};
    uint8_t key[32] = {1};
    bound_allocations = 0;
    clock_t start = clock();
    for (unsigned i = 0; i < iterations; ++i) {
        struct entry *e = compute ? build_compute((const uint8_t *)json, n, views, key, key, 0)
                                  : build((const uint8_t *)json, n, views, 3, key, 0);
        if (!e || e->failed) { fprintf(stderr, "FAIL: %s build: %s\n", stage, g_last_red); return 1; }
        if (i == 0) print_program(&e->prog, compute ? 0 : 1);
        free(e);
    }
    fprintf(stderr, "%s: %u bound-sized reflection allocations for %u builds, %.0f ns/build\n",
            stage, bound_allocations, iterations, (clock() - start) * (1e9 / CLOCKS_PER_SEC) / iterations);
    if (bound_allocations > iterations) {
        fprintf(stderr, "FAIL: %s allocates a new ID table per binding\n", stage);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    unsigned iterations = argc == 2 && !strcmp(argv[1], "--bench") ? 2000u : 1u;
    int graphics = check_build(0, iterations);
    return check_build(1, iterations) || graphics;
}
