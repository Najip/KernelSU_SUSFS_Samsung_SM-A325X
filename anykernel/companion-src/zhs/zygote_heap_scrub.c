/*
 * zygote_heap_scrub.c - Userspace ART heap scrubber for Zygote startup residue.
 *
 * Reads HMA-OSS config.json (+ optional extra_packages.txt), locates allocated
 * (present or swapped) pages of [anon:dalvik-main space...] in zygote64/zygote,
 * validates 16-byte compressed art::mirror::String headers, and replaces hidden
 * package names in-place with equal-length benign package identifiers when
 * Zygote is idle (do_sys_poll / ep_poll) without ptrace or code injection.
 *
 * Vendored into the A325X Aigis Najip Companion module from the MIT-licensed
 * project zygote-heap-scrub by hongphong5115 (author "epcd"):
 *   https://github.com/hongphong5115/zygote-heap-scrub
 * See src/zhs/LICENSE for the MIT text. Local changes (kept small on purpose):
 *   - --pkg <name> adds an explicit target package from the command line and
 *     keeps it across target reloads, so the companion can hand the daemon the
 *     installed root-manager package without editing any file.
 *   - --version prints the build tag.
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define MAX_TARGETS     256
#define MAX_PKG_LEN     192
#define MAX_RUN_BYTES   (2 * 1024 * 1024)
#define MAX_CONFIG_SIZE (512 * 1024)
#define MAX_LOG_SIZE    (64 * 1024)
#define PAGE_SIZE_4K    4096ULL

#define DEFAULT_MODULE_DIR "/data/adb/zygote_heap_scrub"
#define DEFAULT_EXTRA_FILE DEFAULT_MODULE_DIR "/extra_packages.txt"
#define DEFAULT_LOG_FILE   DEFAULT_MODULE_DIR "/runtime.log"

#define ZHS_VERSION "zhs 1.0.0 (companion port)"
#define MAX_CLI_PKGS 32

typedef struct {
    char pkgs[MAX_TARGETS][MAX_PKG_LEN];
    size_t lens[MAX_TARGETS];
    int count;
    char hma_config_path[PATH_MAX];
    time_t hma_mtime;
    time_t extra_mtime;
} target_list_t;

typedef struct {
    uintptr_t start;
    uintptr_t end;
} mem_range_t;

typedef struct {
    uintptr_t dalvik_start;
    uintptr_t dalvik_end;
    bool has_dalvik;
    mem_range_t boot_art[8];
    int boot_art_count;
} zygote_maps_t;

typedef struct {
    pid_t pid;
    const char *name;
    long last_vol_ctx;
    bool initialized;
} watched_proc_t;

static volatile sig_atomic_t g_stop = 0;
static FILE *g_log_fp = NULL;
static char g_log_path[PATH_MAX] = "";

/* Target packages passed on the command line (--pkg). Kept separately from the
 * HMA/extra-file targets so they survive every target reload. */
static char g_cli_pkgs[MAX_CLI_PKGS][MAX_PKG_LEN];
static int g_cli_pkg_count = 0;

static void handle_sig(int sig) {
    (void)sig;
    g_stop = 1;
}

static void log_msg(const char *level, const char *fmt, ...) {
    time_t now = time(NULL);
    struct tm tm_now;
    char tbuf[32] = "0000-00-00 00:00:00";
    if (localtime_r(&now, &tm_now)) {
        strftime(tbuf, sizeof(tbuf), "%Y-%m-%d %H:%M:%S", &tm_now);
    }

    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "[%s] [%s] ", tbuf, level);
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    va_end(ap);

    if (g_log_fp) {
        struct stat st;
        if (g_log_path[0] && stat(g_log_path, &st) == 0 && st.st_size > MAX_LOG_SIZE) {
            fclose(g_log_fp);
            g_log_fp = fopen(g_log_path, "w");
        }
        if (g_log_fp) {
            va_start(ap, fmt);
            fprintf(g_log_fp, "[%s] [%s] ", tbuf, level);
            vfprintf(g_log_fp, fmt, ap);
            fprintf(g_log_fp, "\n");
            fflush(g_log_fp);
            va_end(ap);
        }
    }
}

static void add_target(target_list_t *list, const char *pkg) {
    if (!pkg) return;
    size_t len = strlen(pkg);
    if (len < 3 || len >= MAX_PKG_LEN) return;
    if (!strchr(pkg, '.')) return;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)pkg[i];
        if (!(isalnum(c) || c == '.' || c == '_')) return;
    }
    for (int i = 0; i < list->count; i++) {
        if (strcmp(list->pkgs[i], pkg) == 0) return;
    }
    if (list->count >= MAX_TARGETS) return;
    memcpy(list->pkgs[list->count], pkg, len + 1);
    list->lens[list->count] = len;
    list->count++;
}

static const char *skip_ws(const char *p) {
    while (*p && (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')) p++;
    return p;
}

static const char *parse_json_str(const char *p, char *out, size_t out_sz) {
    if (*p != '"') return NULL;
    p++;
    size_t i = 0;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) {
            p++;
        }
        if (i + 1 < out_sz) {
            out[i++] = *p;
        }
        p++;
    }
    if (*p != '"') return NULL;
    out[i] = '\0';
    return p + 1;
}

static const char *skip_json_val(const char *p) {
    p = skip_ws(p);
    if (*p == '"') {
        p++;
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) p++;
            p++;
        }
        return (*p == '"') ? p + 1 : p;
    }
    if (*p == '{' || *p == '[') {
        char open_c = *p;
        char close_c = (open_c == '{') ? '}' : ']';
        int depth = 0;
        while (*p) {
            if (*p == '"') {
                p++;
                while (*p && *p != '"') {
                    if (*p == '\\' && p[1]) p++;
                    p++;
                }
                if (*p == '"') p++;
                continue;
            }
            if (*p == open_c) depth++;
            else if (*p == close_c) {
                depth--;
                if (depth == 0) return p + 1;
            }
            p++;
        }
        return p;
    }
    while (*p && *p != ',' && *p != '}' && *p != ']' && !isspace((unsigned char)*p)) {
        p++;
    }
    return p;
}

/* Locate matching '{' or '[' object for a named top-level key in config.json */
static const char *find_json_key_in_obj(const char *obj, const char *target_key) {
    const char *p = skip_ws(obj);
    if (*p != '{') return NULL;
    p++;
    char key[128];
    while (*p) {
        p = skip_ws(p);
        if (*p == '}') return NULL;
        if (*p == ',') {
            p++;
            continue;
        }
        if (*p != '"') return NULL;
        p = parse_json_str(p, key, sizeof(key));
        if (!p) return NULL;
        p = skip_ws(p);
        if (*p != ':') return NULL;
        p = skip_ws(p + 1);
        if (strcmp(key, target_key) == 0) {
            return p;
        }
        p = skip_json_val(p);
    }
    return NULL;
}

static void collect_string_array(const char *arr, target_list_t *list) {
    const char *p = skip_ws(arr);
    if (*p != '[') return;
    p++;
    char val[MAX_PKG_LEN];
    while (*p) {
        p = skip_ws(p);
        if (*p == ']') return;
        if (*p == ',') {
            p++;
            continue;
        }
        if (*p == '"') {
            p = parse_json_str(p, val, sizeof(val));
            if (!p) return;
            add_target(list, val);
        } else {
            p = skip_json_val(p);
        }
    }
}

typedef struct {
    char name[128];
    bool is_whitelist;
    bool active;
    const char *app_list_ptr;
} hma_template_t;

static void parse_hma_config(const char *json, target_list_t *list) {
    hma_template_t tpls[64];
    int tpl_cnt = 0;
    memset(tpls, 0, sizeof(tpls));

    const char *templates_obj = find_json_key_in_obj(json, "templates");
    if (templates_obj && *skip_ws(templates_obj) == '{') {
        const char *p = skip_ws(templates_obj) + 1;
        while (*p && tpl_cnt < 64) {
            p = skip_ws(p);
            if (*p == '}') break;
            if (*p == ',') { p++; continue; }
            if (*p != '"') break;
            char tname[128];
            p = parse_json_str(p, tname, sizeof(tname));
            if (!p) break;
            p = skip_ws(p);
            if (*p != ':') break;
            p = skip_ws(p + 1);
            if (*p == '{') {
                const char *wl = find_json_key_in_obj(p, "isWhitelist");
                const char *al = find_json_key_in_obj(p, "appList");
                strncpy(tpls[tpl_cnt].name, tname, sizeof(tpls[tpl_cnt].name) - 1);
                tpls[tpl_cnt].is_whitelist = (wl && strncmp(skip_ws(wl), "true", 4) == 0);
                tpls[tpl_cnt].app_list_ptr = al;
                tpls[tpl_cnt].active = false;
                tpl_cnt++;
            }
            p = skip_json_val(p);
        }
    }

    const char *scope_obj = find_json_key_in_obj(json, "scope");
    if (scope_obj && *skip_ws(scope_obj) == '{') {
        const char *p = skip_ws(scope_obj) + 1;
        while (*p) {
            p = skip_ws(p);
            if (*p == '}') break;
            if (*p == ',') { p++; continue; }
            if (*p != '"') break;
            char checker[MAX_PKG_LEN];
            p = parse_json_str(p, checker, sizeof(checker));
            if (!p) break;
            p = skip_ws(p);
            if (*p != ':') break;
            p = skip_ws(p + 1);
            if (*p == '{') {
                const char *extra = find_json_key_in_obj(p, "extraAppList");
                if (extra) collect_string_array(extra, list);

                const char *applied = find_json_key_in_obj(p, "applyTemplates");
                if (applied && *skip_ws(applied) == '[') {
                    const char *ap = skip_ws(applied) + 1;
                    char ref[128];
                    while (*ap) {
                        ap = skip_ws(ap);
                        if (*ap == ']') break;
                        if (*ap == ',') { ap++; continue; }
                        if (*ap == '"') {
                            ap = parse_json_str(ap, ref, sizeof(ref));
                            if (!ap) break;
                            for (int i = 0; i < tpl_cnt; i++) {
                                if (strcmp(tpls[i].name, ref) == 0) {
                                    tpls[i].active = true;
                                }
                            }
                        } else {
                            ap = skip_json_val(ap);
                        }
                    }
                }
            }
            p = skip_json_val(p);
        }
    }

    bool any_active = false;
    for (int i = 0; i < tpl_cnt; i++) {
        if (tpls[i].active) any_active = true;
    }
    for (int i = 0; i < tpl_cnt; i++) {
        if (!tpls[i].is_whitelist && tpls[i].app_list_ptr && (tpls[i].active || !any_active)) {
            collect_string_array(tpls[i].app_list_ptr, list);
        }
    }
}

static bool find_hma_config_path(char *out, size_t out_sz) {
    DIR *d = opendir("/data/misc");
    if (!d) return false;
    struct dirent *de;
    bool found = false;
    while ((de = readdir(d)) != NULL) {
        if (strncmp(de->d_name, "hide_my_applist_", 16) == 0) {
            char candidate[PATH_MAX];
            snprintf(candidate, sizeof(candidate), "/data/misc/%s/config.json", de->d_name);
            if (access(candidate, R_OK) == 0) {
                snprintf(out, out_sz, "%s", candidate);
                found = true;
                break;
            }
        }
    }
    closedir(d);
    return found;
}

static void load_extra_file(const char *path, target_list_t *list) {
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        char *hash = strchr(line, '#');
        if (hash) *hash = '\0';
        char *s = line;
        while (*s && isspace((unsigned char)*s)) s++;
        size_t l = strlen(s);
        while (l > 0 && isspace((unsigned char)s[l - 1])) s[--l] = '\0';
        if (l > 0) add_target(list, s);
    }
    fclose(f);
}

static bool refresh_targets(target_list_t *list, const char *extra_file, bool force) {
    if (!list->hma_config_path[0]) {
        find_hma_config_path(list->hma_config_path, sizeof(list->hma_config_path));
    }

    struct stat st_hma, st_extra;
    time_t hma_mt = 0, extra_mt = 0;
    if (list->hma_config_path[0] && stat(list->hma_config_path, &st_hma) == 0) {
        hma_mt = st_hma.st_mtime;
    }
    if (extra_file && stat(extra_file, &st_extra) == 0) {
        extra_mt = st_extra.st_mtime;
    }

    if (!force && hma_mt == list->hma_mtime && extra_mt == list->extra_mtime && list->count > 0) {
        return false;
    }

    char saved_path[PATH_MAX];
    snprintf(saved_path, sizeof(saved_path), "%s", list->hma_config_path);
    memset(list, 0, sizeof(*list));
    snprintf(list->hma_config_path, sizeof(list->hma_config_path), "%s", saved_path);
    list->hma_mtime = hma_mt;
    list->extra_mtime = extra_mt;

    if (list->hma_config_path[0]) {
        FILE *f = fopen(list->hma_config_path, "rb");
        if (f) {
            char *buf = malloc(MAX_CONFIG_SIZE + 1);
            if (buf) {
                size_t n = fread(buf, 1, MAX_CONFIG_SIZE, f);
                buf[n] = '\0';
                parse_hma_config(buf, list);
                free(buf);
            }
            fclose(f);
        }
    }
    if (extra_file) {
        load_extra_file(extra_file, list);
    }
    /* Command-line targets are re-added on every rebuild so a reload of the
     * HMA config / extra file never drops them. */
    for (int i = 0; i < g_cli_pkg_count; i++) {
        add_target(list, g_cli_pkgs[i]);
    }
    return true;
}

static pid_t find_pid_by_exact_comm(const char *comm_name) {
    DIR *d = opendir("/proc");
    if (!d) return -1;
    struct dirent *de;
    pid_t found = -1;
    while ((de = readdir(d)) != NULL) {
        if (!isdigit((unsigned char)de->d_name[0])) continue;
        char path[64], buf[128];
        snprintf(path, sizeof(path), "/proc/%s/cmdline", de->d_name);
        int fd = open(path, O_RDONLY);
        if (fd < 0) continue;
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n > 0) {
            buf[n] = '\0';
            if (strcmp(buf, comm_name) == 0) {
                found = (pid_t)atoi(de->d_name);
                break;
            }
        }
    }
    closedir(d);
    return found;
}

static bool read_proc_status_ctx_and_tracer(pid_t pid, long *vol_ctx, int *tracer_pid) {
    char path[64], line[256];
    snprintf(path, sizeof(path), "/proc/%d/status", pid);
    FILE *f = fopen(path, "r");
    if (!f) return false;
    long v = -1;
    int tp = -1;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "TracerPid:", 10) == 0) {
            tp = atoi(line + 10);
        } else if (strncmp(line, "voluntary_ctxt_switches:", 24) == 0) {
            v = atol(line + 24);
        }
    }
    fclose(f);
    if (vol_ctx) *vol_ctx = v;
    if (tracer_pid) *tracer_pid = tp;
    return v >= 0;
}

static bool read_proc_wchan(pid_t pid, char *out, size_t out_sz) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/wchan", pid);
    int fd = open(path, O_RDONLY);
    if (fd < 0) return false;
    ssize_t n = read(fd, out, out_sz - 1);
    close(fd);
    if (n <= 0) return false;
    out[n] = '\0';
    while (n > 0 && isspace((unsigned char)out[n - 1])) out[--n] = '\0';
    return true;
}

static bool is_zygote_idle(pid_t pid) {
    char wchan[64];
    if (!read_proc_wchan(pid, wchan, sizeof(wchan))) return false;
    return (strcmp(wchan, "do_sys_poll") == 0 ||
            strcmp(wchan, "ep_poll") == 0 ||
            strcmp(wchan, "poll_schedule_timeout") == 0);
}

static bool wait_zygote_idle(pid_t pid, int timeout_ms) {
    int waited = 0;
    while (waited <= timeout_ms && !g_stop) {
        if (is_zygote_idle(pid)) return true;
        usleep(20000);
        waited += 20;
    }
    return is_zygote_idle(pid);
}

static bool parse_zygote_maps(pid_t pid, zygote_maps_t *maps) {
    memset(maps, 0, sizeof(*maps));
    char path[64], line[512];
    snprintf(path, sizeof(path), "/proc/%d/maps", pid);
    FILE *f = fopen(path, "r");
    if (!f) return false;

    while (fgets(line, sizeof(line), f)) {
        uintptr_t s = 0, e = 0;
        if (sscanf(line, "%lx-%lx", &s, &e) != 2) continue;
        if (strstr(line, "[anon:dalvik-main space") != NULL) {
            if (!maps->has_dalvik) {
                maps->dalvik_start = s;
                maps->dalvik_end = e;
                maps->has_dalvik = true;
            }
        } else if (strstr(line, "[anon:dalvik-/system/framework/boot.art]") != NULL ||
                   strstr(line, "[anon:dalvik-/system/framework/boot-core-libart.art]") != NULL) {
            if (maps->boot_art_count < 8) {
                maps->boot_art[maps->boot_art_count].start = s;
                maps->boot_art[maps->boot_art_count].end = e;
                maps->boot_art_count++;
            }
        }
    }
    fclose(f);
    return maps->has_dalvik && maps->boot_art_count > 0;
}

static bool in_boot_art(const zygote_maps_t *maps, uint32_t klass) {
    for (int i = 0; i < maps->boot_art_count; i++) {
        if ((uintptr_t)klass >= maps->boot_art[i].start &&
            (uintptr_t)klass < maps->boot_art[i].end) {
            return true;
        }
    }
    return false;
}

static bool pread_exact(int fd, void *buf, size_t sz, off_t off) {
    size_t done = 0;
    uint8_t *p = (uint8_t *)buf;
    while (done < sz) {
        ssize_t n = pread(fd, p + done, sz - done, off + (off_t)done);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return false;
        }
        done += (size_t)n;
    }
    return true;
}

static bool pwrite_exact(int fd, const void *buf, size_t sz, off_t off) {
    size_t done = 0;
    const uint8_t *p = (const uint8_t *)buf;
    while (done < sz) {
        ssize_t n = pwrite(fd, p + done, sz - done, off + (off_t)done);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return false;
        }
        done += (size_t)n;
    }
    return true;
}

static uint32_t read_u32(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
}

static void make_benign_pkg(char *out, size_t len, unsigned seq) {
    static const char prefix[] = "com.app.r";
    if (len >= 12) {
        memcpy(out, prefix, 9);
        for (size_t i = 9; i < len; i++) {
            out[i] = '0' + ((seq + (unsigned)i) % 10);
        }
    } else if (len >= 6) {
        memcpy(out, "a.b.", 4);
        for (size_t i = 4; i < len; i++) {
            out[i] = 'a' + ((seq + (unsigned)i) % 26);
        }
    } else {
        for (size_t i = 0; i < len; i++) {
            out[i] = (i == 1 && len >= 3) ? '.' : 'a';
        }
    }
    out[len] = '\0';
}

static bool is_valid_left_boundary(const uint8_t *str, size_t pos) {
    if (pos == 0) return true;
    uint8_t prev = str[pos - 1];
    if (prev == '=' || prev == '/' || prev == ',' || prev == ':' || prev == ';' || prev == ' ') {
        return true;
    }
    if (prev == '.' && pos == 5 && memcmp(str, "wrap.", 5) == 0) {
        return true;
    }
    return false;
}

static bool is_valid_right_boundary(const uint8_t *str, size_t pos, size_t pkg_len, size_t slen) {
    size_t end = pos + pkg_len;
    if (end == slen) return true;
    if (end > slen) return false;
    uint8_t next = str[end];
    return (next == ':' || next == ',' || next == '/' || next == ' ' || next == ';');
}

/* Verify object starts on 8-byte alignment and matches art::mirror::String layout */
static bool validate_mirror_string(const uint8_t *buf, size_t buf_len, uintptr_t run_va,
                                   size_t hdr_off, const zygote_maps_t *maps,
                                   uint32_t known_string_klass, uint32_t *out_klass,
                                   uint32_t *out_len, uint32_t *out_hash) {
    if (hdr_off + 16 > buf_len) return false;
    if (((run_va + hdr_off) & 7ULL) != 0) return false;

    uint32_t klass = read_u32(buf + hdr_off);
    uint32_t monitor = read_u32(buf + hdr_off + 4);
    uint32_t count = read_u32(buf + hdr_off + 8);
    uint32_t hash = read_u32(buf + hdr_off + 12);

    if (!in_boot_art(maps, klass)) return false;
    if (known_string_klass && klass != known_string_klass) return false;
    if (monitor != 0) return false;
    if ((count & 1U) != 0) return false; /* Require compressed ASCII/Latin-1 string */

    uint32_t slen = count >> 1;
    if (slen < 3 || slen > 1024) return false;
    if (hdr_off + 16 + slen > buf_len) return false;

    const uint8_t *chars = buf + hdr_off + 16;
    for (uint32_t i = 0; i < slen; i++) {
        if (chars[i] < 0x20 || chars[i] > 0x7e) return false;
    }

    if (out_klass) *out_klass = klass;
    if (out_len) *out_len = slen;
    if (out_hash) *out_hash = hash;
    return true;
}

static uint32_t discover_string_klass(const uint8_t *buf, size_t buf_len, uintptr_t run_va,
                                      const zygote_maps_t *maps) {
    static const char *anchors[] = { "--package-name=", "--nice-name=", "--app-data-dir=" };
    static const size_t anchor_lens[] = { 15, 12, 15 };

    for (size_t off = 16; off + 32 <= buf_len; off += 8) {
        for (int a = 0; a < 3; a++) {
            if (off + anchor_lens[a] <= buf_len &&
                memcmp(buf + off, anchors[a], anchor_lens[a]) == 0) {
                uint32_t klass = 0;
                if (validate_mirror_string(buf, buf_len, run_va, off - 16, maps, 0, &klass, NULL, NULL)) {
                    return klass;
                }
            }
        }
    }
    return 0;
}

static int scrub_run(int mem_fd, pid_t pid, uintptr_t run_va, uint8_t *buf, size_t buf_len,
                     const zygote_maps_t *maps, const target_list_t *targets,
                     uint32_t *known_string_klass, bool dry_run, unsigned *seq) {
    if (!*known_string_klass) {
        *known_string_klass = discover_string_klass(buf, buf_len, run_va, maps);
    }

    int hits = 0;
    /* Scan all 8-byte aligned candidate mirror::String headers inside this resident run */
    for (size_t hdr_off = 0; hdr_off + 16 + 3 <= buf_len; hdr_off += 8) {
        uint32_t klass = 0, slen = 0, hash = 0;
        if (!validate_mirror_string(buf, buf_len, run_va, hdr_off, maps,
                                    *known_string_klass, &klass, &slen, &hash)) {
            continue;
        }

        const uint8_t *chars = buf + hdr_off + 16;
        /* Quick filter: string must match one of the target packages */
        bool modified_str = false;
        uint8_t patched[1025];
        memcpy(patched, chars, slen);
        patched[slen] = '\0';

        for (int t = 0; t < targets->count; t++) {
            const char *pkg = targets->pkgs[t];
            size_t plen = targets->lens[t];
            if (plen > slen) continue;

            for (size_t pos = 0; pos + plen <= slen; ) {
                const uint8_t *hit = memmem(patched + pos, slen - pos, pkg, plen);
                if (!hit) break;
                size_t match_pos = (size_t)(hit - patched);
                if (is_valid_left_boundary(patched, match_pos) &&
                    is_valid_right_boundary(patched, match_pos, plen, slen)) {
                    char repl[MAX_PKG_LEN];
                    make_benign_pkg(repl, plen, (*seq)++);
                    if (!dry_run) {
                        memcpy(patched + match_pos, repl, plen);
                    }
                    modified_str = true;
                    hits++;
                    if (dry_run) {
                        char orig_snip[128];
                        size_t show = slen < sizeof(orig_snip) - 1 ? slen : sizeof(orig_snip) - 1;
                        memcpy(orig_snip, chars, show);
                        orig_snip[show] = '\0';
                        log_msg("DRY", "pid=%d va=0x%lx klass=0x%x len=%u str=\"%s\"",
                                pid, (unsigned long)(run_va + hdr_off + 16), klass, slen, orig_snip);
                        break;
                    }
                    pos = match_pos + plen;
                } else {
                    pos = match_pos + 1;
                }
            }
        }

        if (modified_str && !dry_run) {
            if (!is_zygote_idle(pid) && !wait_zygote_idle(pid, 300)) {
                log_msg("WARN", "pid=%d left idle state before write; aborting remaining batch", pid);
                return hits;
            }
            /* Re-verify the exact header + payload bytes right before writing */
            uint8_t check_hdr_and_str[16 + 1024];
            if (!pread_exact(mem_fd, check_hdr_and_str, 16 + slen, (off_t)(run_va + hdr_off))) {
                continue;
            }
            if (memcmp(check_hdr_and_str, buf + hdr_off, 16 + slen) != 0) {
                log_msg("WARN", "pid=%d va=0x%lx changed concurrently, skipped",
                        pid, (unsigned long)(run_va + hdr_off));
                continue;
            }
            if (hash != 0) {
                uint32_t zero_hash = 0;
                pwrite_exact(mem_fd, &zero_hash, sizeof(zero_hash), (off_t)(run_va + hdr_off + 12));
            }
            if (!pwrite_exact(mem_fd, patched, slen, (off_t)(run_va + hdr_off + 16))) {
                log_msg("ERR", "pid=%d pwrite failed at 0x%lx: %s",
                        pid, (unsigned long)(run_va + hdr_off + 16), strerror(errno));
            }
        }
    }

    return hits;
}

static int scrub_process(pid_t pid, const char *proc_name, const target_list_t *targets,
                         bool dry_run, size_t *out_pages_scanned) {
    if (out_pages_scanned) *out_pages_scanned = 0;
    if (pid <= 0 || targets->count == 0) return 0;

    int tracer = 0;
    if (!read_proc_status_ctx_and_tracer(pid, NULL, &tracer) || tracer != 0) {
        log_msg("WARN", "%s(%d): TracerPid=%d, skipping", proc_name, pid, tracer);
        return -1;
    }

    if (!wait_zygote_idle(pid, 500)) {
        log_msg("WARN", "%s(%d): not idle in poll, skipping cycle", proc_name, pid);
        return -1;
    }

    zygote_maps_t maps;
    if (!parse_zygote_maps(pid, &maps)) {
        log_msg("WARN", "%s(%d): failed to parse dalvik-main/boot.art maps", proc_name, pid);
        return -1;
    }

    char pagemap_path[64], mem_path[64];
    snprintf(pagemap_path, sizeof(pagemap_path), "/proc/%d/pagemap", pid);
    snprintf(mem_path, sizeof(mem_path), "/proc/%d/mem", pid);

    int pm_fd = open(pagemap_path, O_RDONLY);
    int mem_fd = open(mem_path, dry_run ? O_RDONLY : O_RDWR);
    if (pm_fd < 0 || mem_fd < 0) {
        log_msg("ERR", "%s(%d): open pagemap/mem failed: %s", proc_name, pid, strerror(errno));
        if (pm_fd >= 0) close(pm_fd);
        if (mem_fd >= 0) close(mem_fd);
        return -1;
    }

    size_t total_pages = (maps.dalvik_end - maps.dalvik_start) / PAGE_SIZE_4K;
    const size_t PM_CHUNK = 1024;
    uint64_t pm_entries[1024];
    uint8_t *run_buf = malloc(MAX_RUN_BYTES);
    if (!run_buf) {
        close(pm_fd);
        close(mem_fd);
        return -1;
    }

    uintptr_t run_va = 0;
    size_t run_len = 0;
    size_t pages_scanned = 0;
    int total_hits = 0;
    uint32_t known_string_klass = 0;
    unsigned seq = 1;

    for (size_t p_idx = 0; p_idx < total_pages; p_idx += PM_CHUNK) {
        size_t cnt = total_pages - p_idx;
        if (cnt > PM_CHUNK) cnt = PM_CHUNK;

        off_t pm_off = (off_t)(((maps.dalvik_start / PAGE_SIZE_4K) + p_idx) * sizeof(uint64_t));
        if (!pread_exact(pm_fd, pm_entries, cnt * sizeof(uint64_t), pm_off)) {
            break;
        }

        for (size_t j = 0; j < cnt; j++) {
            uint64_t entry = pm_entries[j];
            /* Page is present in RAM (bit 63) OR swapped out to zRAM (bit 62) */
            bool allocated = (entry & ((1ULL << 63) | (1ULL << 62))) != 0;
            uintptr_t page_va = maps.dalvik_start + (p_idx + j) * PAGE_SIZE_4K;

            if (allocated) {
                pages_scanned++;
                if (run_len == 0) {
                    run_va = page_va;
                }
                if (run_len + PAGE_SIZE_4K > MAX_RUN_BYTES) {
                    if (pread_exact(mem_fd, run_buf, run_len, (off_t)run_va)) {
                        total_hits += scrub_run(mem_fd, pid, run_va, run_buf, run_len,
                                                &maps, targets, &known_string_klass, dry_run, &seq);
                    }
                    run_va = page_va;
                    run_len = 0;
                }
                run_len += PAGE_SIZE_4K;
            } else if (run_len > 0) {
                if (pread_exact(mem_fd, run_buf, run_len, (off_t)run_va)) {
                    total_hits += scrub_run(mem_fd, pid, run_va, run_buf, run_len,
                                            &maps, targets, &known_string_klass, dry_run, &seq);
                }
                run_len = 0;
            }
        }
    }

    if (run_len > 0) {
        if (pread_exact(mem_fd, run_buf, run_len, (off_t)run_va)) {
            total_hits += scrub_run(mem_fd, pid, run_va, run_buf, run_len,
                                    &maps, targets, &known_string_klass, dry_run, &seq);
        }
    }

    free(run_buf);
    close(pm_fd);
    close(mem_fd);
    if (out_pages_scanned) *out_pages_scanned = pages_scanned;
    return total_hits;
}

static int run_one_pass(const target_list_t *targets, bool dry_run) {
    const char *names[2] = { "zygote64", "zygote" };
    int sum_hits = 0;
    for (int i = 0; i < 2; i++) {
        pid_t pid = find_pid_by_exact_comm(names[i]);
        if (pid <= 0) continue;
        size_t pages = 0;
        int hits = scrub_process(pid, names[i], targets, dry_run, &pages);
        if (hits >= 0) {
            sum_hits += hits;
            log_msg(dry_run ? "DRY" : "INFO",
                    "%s(%d): scanned %zu pages (%zu KB), %s %d match(es)",
                    names[i], pid, pages, pages * 4,
                    dry_run ? "found" : "scrubbed", hits);
        }
    }
    return sum_hits;
}

static int run_daemon(target_list_t *targets, const char *extra_file) {
    watched_proc_t procs[2] = {
        { .pid = -1, .name = "zygote64", .last_vol_ctx = -1, .initialized = false },
        { .pid = -1, .name = "zygote",   .last_vol_ctx = -1, .initialized = false },
    };

    log_msg("INFO", "daemon started (targets=%d, hma=%s)",
            targets->count, targets->hma_config_path[0] ? targets->hma_config_path : "none");

    /* Initial boot/startup scrub */
    run_one_pass(targets, false);
    for (int i = 0; i < 2; i++) {
        procs[i].pid = find_pid_by_exact_comm(procs[i].name);
        if (procs[i].pid > 0) {
            read_proc_status_ctx_and_tracer(procs[i].pid, &procs[i].last_vol_ctx, NULL);
            procs[i].initialized = true;
        }
    }

    unsigned ticks = 0;
    while (!g_stop) {
        usleep(500000); /* 500ms lightweight poll */
        if (g_stop) break;
        ticks++;

        if (ticks % 10 == 0) {
            if (refresh_targets(targets, extra_file, false)) {
                log_msg("INFO", "reloaded targets: count=%d", targets->count);
                run_one_pass(targets, false);
            }
        }

        for (int i = 0; i < 2; i++) {
            long cur_ctx = -1;
            int tracer = 0;
            if (procs[i].pid <= 0 || !read_proc_status_ctx_and_tracer(procs[i].pid, &cur_ctx, &tracer)) {
                procs[i].pid = find_pid_by_exact_comm(procs[i].name);
                if (procs[i].pid > 0) {
                    read_proc_status_ctx_and_tracer(procs[i].pid, &procs[i].last_vol_ctx, NULL);
                    procs[i].initialized = true;
                }
                continue;
            }

            if (!procs[i].initialized) {
                procs[i].last_vol_ctx = cur_ctx;
                procs[i].initialized = true;
                continue;
            }

            if (cur_ctx != procs[i].last_vol_ctx) {
                /* Wait briefly so app startup args finish being allocated and zygote settles */
                usleep(400000);
                if (g_stop) break;
                refresh_targets(targets, extra_file, false);
                size_t pages = 0;
                int hits = scrub_process(procs[i].pid, procs[i].name, targets, false, &pages);
                if (hits > 0) {
                    log_msg("INFO", "auto-scrubbed %s(%d): %d match(es) across %zu KB",
                            procs[i].name, procs[i].pid, hits, pages * 4);
                }
                read_proc_status_ctx_and_tracer(procs[i].pid, &procs[i].last_vol_ctx, NULL);
            }
        }
    }

    log_msg("INFO", "daemon stopping");
    return 0;
}

static void print_usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [--list-targets | --dry-run | --once | --daemon | --version]\n"
            "          [--extra FILE] [--log FILE] [--pkg NAME ...]\n",
            prog);
}

int main(int argc, char **argv) {
    enum { MODE_NONE, MODE_LIST, MODE_DRY, MODE_ONCE, MODE_DAEMON } mode = MODE_NONE;
    const char *extra_file = DEFAULT_EXTRA_FILE;
    const char *log_file = NULL;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--list-targets") == 0) mode = MODE_LIST;
        else if (strcmp(argv[i], "--dry-run") == 0) mode = MODE_DRY;
        else if (strcmp(argv[i], "--once") == 0) mode = MODE_ONCE;
        else if (strcmp(argv[i], "--daemon") == 0) mode = MODE_DAEMON;
        else if (strcmp(argv[i], "--extra") == 0 && i + 1 < argc) extra_file = argv[++i];
        else if (strcmp(argv[i], "--log") == 0 && i + 1 < argc) log_file = argv[++i];
        else if (strcmp(argv[i], "--pkg") == 0 && i + 1 < argc) {
            const char *p = argv[++i];
            if (g_cli_pkg_count < MAX_CLI_PKGS && strlen(p) < MAX_PKG_LEN) {
                snprintf(g_cli_pkgs[g_cli_pkg_count], MAX_PKG_LEN, "%s", p);
                g_cli_pkg_count++;
            }
        }
        else if (strcmp(argv[i], "--version") == 0) {
            printf("%s\n", ZHS_VERSION);
            return 0;
        }
        else {
            print_usage(argv[0]);
            return 2;
        }
    }

    if (mode == MODE_NONE) {
        print_usage(argv[0]);
        return 2;
    }

    if (log_file) {
        snprintf(g_log_path, sizeof(g_log_path), "%s", log_file);
        g_log_fp = fopen(g_log_path, "a");
    }

    signal(SIGINT, handle_sig);
    signal(SIGTERM, handle_sig);

    target_list_t targets;
    memset(&targets, 0, sizeof(targets));
    refresh_targets(&targets, extra_file, true);

    if (mode == MODE_LIST) {
        printf("HMA config: %s\n", targets.hma_config_path[0] ? targets.hma_config_path : "(not found)");
        printf("Extra file: %s\n", extra_file);
        printf("Targets (%d):\n", targets.count);
        for (int i = 0; i < targets.count; i++) {
            printf("  - %s\n", targets.pkgs[i]);
        }
        if (g_log_fp) fclose(g_log_fp);
        return 0;
    }

    if (targets.count == 0) {
        log_msg("WARN", "no target packages found");
    }

    int rc = 0;
    if (mode == MODE_DRY) {
        run_one_pass(&targets, true);
    } else if (mode == MODE_ONCE) {
        run_one_pass(&targets, false);
    } else if (mode == MODE_DAEMON) {
        rc = run_daemon(&targets, extra_file);
    }

    if (g_log_fp) fclose(g_log_fp);
    return rc;
}
