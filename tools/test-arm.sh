#!/bin/sh
# test-arm.sh - run the armel build (out/bootmenu) under qemu-arm (Cortex-A9) against a fake stick: app discovery,
# the ELF compatibility check, the app-info note (name, version, icon), programs encrypted with the unit's key (made
# here with a throwaway key by tools/encrypt-app.py), the official application under another file name, --decrypt,
# --resolve and the choice file. No GPU here, so the screen itself is not tested (tools/host-run.sh shows it on a PC).
#
#   tools/build.sh && tools/test-arm.sh          TOOLCHAIN_IMAGE as for build.sh; needs python3-cryptography
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
image=${TOOLCHAIN_IMAGE:-bootmenu-toolchain:1}
[ -f "$here/out/bootmenu" ] || { echo "no out/bootmenu: run tools/build.sh first" >&2; exit 1; }
t=$(mktemp -d "${TMPDIR:-/tmp}/bootmenu-arm.XXXXXX")
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/stick/apps/demo" "$t/stick/apps/plain" "$t/progs"

# --exec's probe: what a program started through it is given (environment, blocked and ignored signals)
cat > "$t/probe.c" <<'C'
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
static const char *v(const char *k) { const char *s = getenv(k); return s ? s : "-"; }
int main(void) {
    sigset_t set;
    struct sigaction sa;
    sigprocmask(SIG_BLOCK, NULL, &set);
    sigaction(SIGHUP, NULL, &sa);
    printf("FROM_FILE=%s KEPT=%s KEPT_P=%s DROPPED=%s EXEC_VARS=%s\n", v("FROM_FILE"), v("KEPT"), v("KEPT_PREFIX_X"),
           v("DROPPED"), v("BOOTMENU_EXEC_PRELOAD"));
    printf("LD_PRELOAD=%s\n", v("LD_PRELOAD"));
    printf("USR1_BLOCKED=%d HUP_IGNORED=%d\n", sigismember(&set, SIGUSR1), sa.sa_handler == SIG_IGN);
    return 0;
}
C

# 1) the test programs, built in the container
docker run --rm --user "$(id -u):$(id -g)" -v "$here":/work:ro -v "$t":/t "$image" sh -eu -c '
  cat > /t/demo.c <<C
#include <stdint.h>
struct Note { uint32_t namesz, descsz, type; char owner[8]; char magic[4]; uint16_t format, header;
              char name[48], version[24], id[40]; uint16_t w, h; uint32_t pixel_format; uint8_t px[16 * 16 * 4]; };
__attribute__((section(".note.appinfo"), aligned(4), used)) const struct Note note = {
    8, sizeof(struct Note) - 20, 1, "APPINFO", {65, 73, 78, 70}, 1, 128, "Demo App", "2.3.4", "org.example.demo", 16, 16, 1, {0}};
int main(void) { return 0; }
C
  cc="arm-linux-gnueabi-gcc -march=armv7-a -mfloat-abi=softfp -fno-pie -no-pie --sysroot=/opt/sp16/sysroot"
  $cc -o /t/stick/apps/demo/demo /t/demo.c
  echo "int main(void) { return 0; }" > /t/plain.c && $cc -o /t/stick/apps/plain/plain /t/plain.c
  $cc -o /t/progs/demo /t/demo.c
  # a stand-in for the official application: built with the RPATH of its build tree
  $cc -Wl,--disable-new-dtags -Wl,-rpath,/usr/X11R6/lib/:/home/iMX6/ltib/rootfs/usr/lib/ -o /t/progs/official /t/plain.c
  $cc -o /t/progs/probe /t/probe.c
  $cc -static -o /t/stick/static_hf /t/plain.c
  $cc -o /t/stick/dyn_hf /t/plain.c
  cc -o /t/stick/native /t/plain.c              # an x86-64 program: must be skipped

  cat > /t/panel_preload.c <<'"'"'PRELOAD'"'"'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum {
    REQ_MESSAGE_1    = 0x40107000UL,
    REQ_SET_TIMER    = 0x40017001UL,
    REQ_SET_INTERVAL = 0x40047002UL,
    REQ_SET_BITS     = 0x40027003UL,
    REQ_SET_BYTES    = 0x40047004UL,
    REQ_SET_ENDIAN   = 0x40017009UL,
};

struct subucom_ioc_transfer {
    uint8_t  multi_id;
    uint8_t  _reserved;
    uint8_t  part_id;
    uint8_t  part_num;
    uint32_t bytes;
    uint64_t tx_buf;
};

static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_ioctl)(int, unsigned long, ...);
static int (*real_close)(int);

static int fake_fd = -1;
static int step = 0;
static int msg_count = 0;
static int failed = 0;
static struct timespec t_msg2;

static void log_msg(const char *msg) {
    const char *lp = getenv("FAKE_PANEL_LOG");
    if (lp && *lp) {
        FILE *f = fopen(lp, "a");
        if (f) { fputs(msg, f); fclose(f); }
    }
}

static void fail_msg(const char *msg) {
    char buf[256];
    failed = 1;
    snprintf(buf, sizeof buf, "PRELOAD_FAIL step=%d: %s\n", step, msg);
    log_msg(buf);
    fprintf(stderr, "%s", buf);
}

static uint16_t crc_x25(const uint8_t *d, int n) {
    uint16_t crc = 0xffff;
    for (int i = 0; i < n; i++) {
        crc ^= d[i];
        for (int k = 0; k < 8; k++)
            crc = (crc & 1) ? (uint16_t)((crc >> 1) ^ 0x8408) : (uint16_t)(crc >> 1);
    }
    return (uint16_t)~crc;
}

static void init_syms(void) {
    if (!real_open)   real_open   = dlsym(RTLD_NEXT, "open");
    if (!real_open64) real_open64 = dlsym(RTLD_NEXT, "open64");
    if (!real_ioctl)  real_ioctl  = dlsym(RTLD_NEXT, "ioctl");
    if (!real_close)  real_close  = dlsym(RTLD_NEXT, "close");
}

static int handle_open(const char *path, int flags, mode_t mode, int use64) {
    init_syms();
    const char *target = getenv("FAKE_PANEL_PATH");
    if (target && path && strcmp(path, target) == 0) {
        int fd = real_open("/dev/null", O_RDONLY);
        if (fd >= 0) {
            fake_fd = fd;
            step = 0;
            msg_count = 0;
            failed = 0;
        }
        return fd;
    }
    int (*fn)(const char *, int, ...) = use64 && real_open64 ? real_open64 : real_open;
    if (flags & O_CREAT) return fn(path, flags, mode);
    return fn(path, flags);
}

int open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return handle_open(path, flags, mode, 0);
}

int open64(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return handle_open(path, flags, mode, 1);
}

int ioctl(int fd, unsigned long req, ...) {
    init_syms();
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if (fake_fd < 0 || fd != fake_fd) return real_ioctl(fd, req, arg);

    switch (step) {
    case 0:
        if (req != REQ_SET_TIMER || !arg || *(const uint8_t *)arg != 0) {
            fail_msg("expected REQ_SET_TIMER=0 first (Trap A)"); errno = EINVAL; return -1;
        }
        step = 1; return 0;
    case 1:
        if (req != REQ_SET_BITS || !arg || *(const uint16_t *)arg != 32) {
            fail_msg("expected REQ_SET_BITS=32"); errno = EINVAL; return -1;
        }
        step = 2; return 0;
    case 2:
        if (req != REQ_SET_ENDIAN || !arg || *(const uint8_t *)arg != 1) {
            fail_msg("expected REQ_SET_ENDIAN=1"); errno = EINVAL; return -1;
        }
        step = 3; return 0;
    case 3:
        if (req != REQ_SET_BYTES || !arg || *(const uint32_t *)arg != 128) {
            fail_msg("expected REQ_SET_BYTES=128"); errno = EINVAL; return -1;
        }
        step = 4; return 0;
    case 4:
        if (req != REQ_SET_INTERVAL || !arg || *(const uint32_t *)arg != 3) {
            fail_msg("expected REQ_SET_INTERVAL=3"); errno = EINVAL; return -1;
        }
        step = 5; return 0;
    case 5:
        if (req != REQ_SET_TIMER || !arg || *(const uint8_t *)arg != 1) {
            fail_msg("expected REQ_SET_TIMER=1 before REQ_MESSAGE_1 (Trap B)"); errno = EINVAL; return -1;
        }
        step = 6; return 0;
    case 6:
    case 7: {
        if (req != REQ_MESSAGE_1 || !arg) {
            fail_msg("expected REQ_MESSAGE_1"); errno = EINVAL; return -1;
        }
        const struct subucom_ioc_transfer *x = (const struct subucom_ioc_transfer *)arg;
        const uint8_t *tx = (const uint8_t *)(uintptr_t)x->tx_buf;
        if (x->bytes != 128 || !tx) {
            fail_msg("invalid TX transfer size/buffer"); errno = EINVAL; return -1;
        }
        uint8_t want_standby = (step == 6) ? 0 : 1;
        uint16_t got_crc = (uint16_t)(tx[124] | ((uint16_t)tx[125] << 8));
        uint16_t want_crc = crc_x25(tx, 124);
        if (tx[0] != 0x02 || tx[102] != 1 || tx[103] != want_standby || tx[119] != 0xAA || got_crc != want_crc) {
            char m[160];
            snprintf(m, sizeof m, "bad TX frame #%d (hdr=0x%02x hm=%u sb=%u magic=0x%02x crc=0x%04x/0x%04x)",
                     step - 5, tx[0], tx[102], tx[103], tx[119], got_crc, want_crc);
            fail_msg(m); errno = EINVAL; return -1;
        }
        msg_count++;
        if (step == 7) clock_gettime(CLOCK_MONOTONIC, &t_msg2);
        step++;
        return 0;
    }
    case 8: {
        if (req != REQ_SET_TIMER || !arg || *(const uint8_t *)arg != 0) {
            fail_msg("expected final REQ_SET_TIMER=0"); errno = EINVAL; return -1;
        }
        struct timespec t_off;
        clock_gettime(CLOCK_MONOTONIC, &t_off);
        double ms = (double)(t_off.tv_sec - t_msg2.tv_sec) * 1000.0 +
                    (double)(t_off.tv_nsec - t_msg2.tv_nsec) / 1e6;
        if (ms < 8.0) {
            char m[128];
            snprintf(m, sizeof m, "Trap C violated: elapsed %.2f ms < 8.0 ms", ms);
            fail_msg(m); errno = EINVAL; return -1;
        }
        char ok[128];
        snprintf(ok, sizeof ok, "PRELOAD_PASS tx_frames=%d elapsed_ms=%.2f\n", msg_count, ms);
        log_msg(ok);
        step = 9;
        return 0;
    }
    default:
        fail_msg("unexpected extra ioctl"); errno = EINVAL; return -1;
    }
}

int close(int fd) {
    init_syms();
    if (fake_fd >= 0 && fd == fake_fd) {
        if (step != 9 || msg_count != 2) fail_msg("close() before standby sequence completed");
        fake_fd = -1;
    }
    return real_close(fd);
}
PRELOAD
  arm-linux-gnueabi-gcc -shared -fPIC -O2 -Wall -Werror --sysroot=/opt/sp16/sysroot -o /t/panel_preload.so /t/panel_preload.c -ldl

  cat > /t/backlight_preload.c <<'"'"'BLPRELOAD'"'"'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_fxstat)(int, int, struct stat *);
static int (*real_fxstat64)(int, int, struct stat64 *);
static int (*real_ioctl)(int, unsigned long, ...);
static int (*real_close)(int);

static int bl_fd = -1;
static int ioctl_count = 0;

static void bl_init(void) {
    if (!real_open)     real_open     = dlsym(RTLD_NEXT, "open");
    if (!real_open64)   real_open64   = dlsym(RTLD_NEXT, "open64");
    if (!real_fxstat)   real_fxstat   = dlsym(RTLD_NEXT, "__fxstat");
    if (!real_fxstat64) real_fxstat64 = dlsym(RTLD_NEXT, "__fxstat64");
    if (!real_ioctl)    real_ioctl    = dlsym(RTLD_NEXT, "ioctl");
    if (!real_close)    real_close    = dlsym(RTLD_NEXT, "close");
}

static void bl_log(const char *msg) {
    const char *lp = getenv("BM_TEST_BL_LOG");
    if (lp && *lp) {
        FILE *f = fopen(lp, "a");
        if (f) {
            fputs(msg, f);
            fclose(f);
        }
    }
}

static unsigned bl_env_u(const char *name, unsigned defv) {
    const char *v = getenv(name);
    if (!v || !*v) return defv;
    return (unsigned)strtoul(v, NULL, 10);
}

static mode_t bl_env_mode(void) {
    const char *m = getenv("BM_TEST_BL_MODE");
    if (m && strcmp(m, "reg") == 0) return (mode_t)(S_IFREG | 0644);
    return (mode_t)(S_IFCHR | 0666);
}

static int bl_handle_open(const char *path, int flags, mode_t mode, int use64) {
    bl_init();
    if (path && strcmp(path, "/dev/backlight") == 0) {
        int fd = real_open("/dev/null", O_RDONLY);
        if (fd >= 0) {
            bl_fd = fd;
            ioctl_count = 0;
        }
        return fd;
    }
    int (*fn)(const char *, int, ...) = use64 && real_open64 ? real_open64 : real_open;
    if (flags & O_CREAT) return fn(path, flags, mode);
    return fn(path, flags);
}

int open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return bl_handle_open(path, flags, mode, 0);
}

int open64(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return bl_handle_open(path, flags, mode, 1);
}

int __fxstat(int ver, int fd, struct stat *st) {
    bl_init();
    if (bl_fd >= 0 && fd == bl_fd) {
        memset(st, 0, sizeof *st);
        st->st_mode = bl_env_mode();
        st->st_rdev = makedev(bl_env_u("BM_TEST_BL_MAJOR", 156u), bl_env_u("BM_TEST_BL_MINOR", 0u));
        return 0;
    }
    return real_fxstat(ver, fd, st);
}

int __fxstat64(int ver, int fd, struct stat64 *st) {
    bl_init();
    if (bl_fd >= 0 && fd == bl_fd) {
        memset(st, 0, sizeof *st);
        st->st_mode = bl_env_mode();
        st->st_rdev = makedev(bl_env_u("BM_TEST_BL_MAJOR", 156u), bl_env_u("BM_TEST_BL_MINOR", 0u));
        return 0;
    }
    return real_fxstat64(ver, fd, st);
}

int ioctl(int fd, unsigned long req, ...) {
    bl_init();
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if (bl_fd >= 0 && fd == bl_fd) {
        char buf[128];
        int lvl = arg ? *(const int *)arg : -1;
        ioctl_count++;
        snprintf(buf, sizeof buf, "IOCTL req=0x%08lx level=%d count=%d\n", req, lvl, ioctl_count);
        bl_log(buf);
        return 0;
    }
    return real_ioctl(fd, req, arg);
}

int close(int fd) {
    bl_init();
    if (bl_fd >= 0 && fd == bl_fd) {
        char buf[64];
        int cnt = ioctl_count;
        bl_fd = -1;
        snprintf(buf, sizeof buf, "CLOSE ioctl_count=%d\n", cnt);
        bl_log(buf);
    }
    return real_close(fd);
}
BLPRELOAD
  arm-linux-gnueabi-gcc -shared -fPIC -O2 -Wall -Wextra -Werror --sysroot=/opt/sp16/sysroot -o /t/backlight_preload.so /t/backlight_preload.c -ldl

  cat > /t/panel_unit.c <<'"'"'UNIT'"'"'
#include "bm.h"
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

void bm_log(const char *fmt, ...) { (void)fmt; }
double bm_now(void) { return 0.0; }

static uint16_t crc_x25(const uint8_t *d, int n) {
    uint16_t crc = 0xffff;
    for (int i = 0; i < n; i++) {
        crc ^= d[i];
        for (int k = 0; k < 8; k++)
            crc = (crc & 1) ? (uint16_t)((crc >> 1) ^ 0x8408) : (uint16_t)(crc >> 1);
    }
    return (uint16_t)~crc;
}

static void make_rx(uint8_t *f, int pwr_bit, int bit62, int rx, int ry) {
    memset(f, 0, 128);
    f[0] = 0x01;
    if (pwr_bit) f[5] |= (1u << 4);
    if (bit62) f[62] |= 1u;
    f[0x2c] = (uint8_t)((rx >> 8) & 0xff);
    f[0x2d] = (uint8_t)(rx & 0xff);
    f[0x2e] = (uint8_t)((ry >> 8) & 0xff);
    f[0x2f] = (uint8_t)(ry & 0xff);
    uint16_t crc = crc_x25(f, 124);
    f[124] = (uint8_t)(crc & 0xff);
    f[125] = (uint8_t)((crc >> 8) & 0xff);
}

static int count_kind(const InputEvent *ev, int n, InputKind k) {
    int c = 0;
    for (int i = 0; i < n; i++) if (ev[i].kind == k) c++;
    return c;
}

int main(void) {
    uint8_t f[128];
    InputEvent ev[16];
    int n, fail = 0;

    /* 1) Initial frames with RX[5] bit 4 == 0 (before released 1 seen) do NOT emit IN_POWER. */
    panel_reset();
    int pwr = 0;
    for (int i = 0; i < 30; i++) {
        make_rx(f, 0, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        if (n < 0) { printf("FAIL init decode\n"); return 1; }
        pwr += count_kind(ev, n, IN_POWER);
    }
    if (pwr != 0) { printf("FAIL 1: initial pressed emitted %d IN_POWER\n", pwr); fail = 1; }
    else printf("PASS 1: initial RX[5] bit4==0 suppressed\n");

    /* 2) Toggling RX[62] & 1 does NOT emit IN_POWER. */
    panel_reset();
    pwr = 0;
    for (int i = 0; i < 20; i++) {
        make_rx(f, 1, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        pwr += count_kind(ev, n, IN_POWER);
    }
    for (int i = 0; i < 40; i++) {
        make_rx(f, 1, i & 1, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        pwr += count_kind(ev, n, IN_POWER);
    }
    if (pwr != 0) { printf("FAIL 2: RX[62]&1 emitted %d IN_POWER\n", pwr); fail = 1; }
    else printf("PASS 2: RX[62]&1 toggle ignored\n");

    /* 3) 17 released frames arm; 16 pressed do NOT emit; 17th pressed emits once; extra pressed do not re-fire. */
    panel_reset();
    for (int i = 0; i < 17; i++) {
        make_rx(f, 1, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        if (count_kind(ev, n, IN_POWER) != 0) { printf("FAIL 3a: IN_POWER during arm\n"); fail = 1; }
    }
    for (int i = 0; i < 16; i++) {
        make_rx(f, 0, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        if (count_kind(ev, n, IN_POWER) != 0) { printf("FAIL 3b: IN_POWER at pressed frame %d\n", i + 1); fail = 1; }
    }
    make_rx(f, 0, 0, 0, 0);
    n = panel_decode_frame(f, ev, 16);
    if (count_kind(ev, n, IN_POWER) != 1) { printf("FAIL 3c: expected 1 IN_POWER on 17th pressed\n"); fail = 1; }
    for (int i = 0; i < 20; i++) {
        make_rx(f, 0, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        if (count_kind(ev, n, IN_POWER) != 0) { printf("FAIL 3d: re-fired while held\n"); fail = 1; }
    }
    for (int i = 0; i < 17; i++) { make_rx(f, 1, 0, 0, 0); panel_decode_frame(f, ev, 16); }
    for (int i = 0; i < 16; i++) {
        make_rx(f, 0, 0, 0, 0);
        n = panel_decode_frame(f, ev, 16);
        if (count_kind(ev, n, IN_POWER) != 0) { printf("FAIL 3e: early re-arm\n"); fail = 1; }
    }
    make_rx(f, 0, 0, 0, 0);
    n = panel_decode_frame(f, ev, 16);
    if (count_kind(ev, n, IN_POWER) != 1) { printf("FAIL 3f: second press failed\n"); fail = 1; }
    if (!fail) printf("PASS 3: 17-frame release arm + 17-frame press debounce\n");

    /* 4) panel_set_touch_cal() valid vs invalid span (< 100), preserving defaults (940,72,87,866). */
    int tx = -1, ty = -1;
    panel_set_touch_cal(100, 120, 50, 60);
    panel_set_touch_cal(100, 150, 87, 866);
    panel_set_touch_cal(940, 72, 100, 150);
    panel_reset();
    for (int i = 0; i < 3; i++) {
        make_rx(f, 1, 0, 940, 87);
        n = panel_decode_frame(f, ev, 16);
        for (int j = 0; j < n; j++) if (ev[j].kind == IN_TOUCH_DOWN) { tx = ev[j].x; ty = ev[j].y; }
    }
    if (tx != 40 || ty != 29) { printf("FAIL 4a: invalid cal changed default (%d,%d)\n", tx, ty); fail = 1; }
    panel_set_touch_cal(946, 75, 101, 882);
    panel_reset();
    tx = ty = -1;
    for (int i = 0; i < 3; i++) {
        make_rx(f, 1, 0, 946, 101);
        n = panel_decode_frame(f, ev, 16);
        for (int j = 0; j < n; j++) if (ev[j].kind == IN_TOUCH_DOWN) { tx = ev[j].x; ty = ev[j].y; }
    }
    if (tx != 40 || ty != 29) { printf("FAIL 4b: custom cal origin (%d,%d)\n", tx, ty); fail = 1; }
    panel_reset();
    tx = ty = -1;
    for (int i = 0; i < 3; i++) {
        make_rx(f, 1, 0, 940, 87);
        n = panel_decode_frame(f, ev, 16);
        for (int j = 0; j < n; j++) if (ev[j].kind == IN_TOUCH_DOWN) { tx = ev[j].x; ty = ev[j].y; }
    }
    if (tx != 45 || ty != 22) { printf("FAIL 4c: custom cal offset (%d,%d) != (45,22)\n", tx, ty); fail = 1; }
    else printf("PASS 4: panel_set_touch_cal() applies valid and rejects span < 100\n");

    return fail;
}
UNIT
  $cc -std=gnu99 -O2 -Wall -Wextra -Werror -I/work/src -o /t/panel-unit /t/panel_unit.c /work/src/panel.c /work/src/unit.c

  cat > /t/x11_unit.c <<'"'"'X11UNIT'"'"'
#include "bm.h"
#include <stdio.h>
#include <string.h>

void bm_log(const char *fmt, ...) { (void)fmt; }
double bm_now(void) { return 0.0; }

static int fail = 0;

static void check_case(const char *name, const char *cmd, size_t len, int want) {
    int got = x11_cmdline_is_cursor_helper(cmd, len);
    if (got != want) {
        printf("FAIL x11-unit %s: got=%d want=%d\n", name, got, want);
        fail = 1;
    } else {
        printf("PASS x11-unit %s (got=%d)\n", name, got);
    }
}

int main(void) {
    static const char c_other[]      = "/usr/bin/other\0--hide-cursor\0";
    static const char c_mybm[]       = "mybootmenu\0--hide-cursor\0";
    static const char c_extra_flag[] = "/tmp/bootmenu/bootmenu\0--hide-cursor-extra\0";
    static const char c_version[]    = "/tmp/bootmenu/bootmenu\0--version\0";
    static const char c_nonul_pad[]  = "bootmenu\0--hide-cursor-extra";
    static const char c_fullpath[]   = "/tmp/bootmenu/bootmenu\0--hide-cursor\0";
    static const char c_dash[]       = "bootmenu-armel\0--foo\0--hide-cursor\0";
    static const char c_dot[]        = "bootmenu.bin\0--hide-cursor\0";
    static const char c_dash_bare[]  = "bootmenu-\0--hide-cursor\0";
    static const char c_dot_bare[]   = "bootmenu.\0--hide-cursor\0";
    static const char c_slash[]      = "/\0--hide-cursor\0";
    static const char c_empty0[]     = "\0--hide-cursor\0";

    check_case("NULL len=0", NULL, 0, 0);
    check_case("NULL len=16", NULL, 16, 0);
    check_case("empty len=0", "", 0, 0);
    check_case("other binary", c_other, sizeof(c_other) - 1, 0);
    check_case("mybootmenu prefix", c_mybm, sizeof(c_mybm) - 1, 0);
    check_case("--hide-cursor-extra", c_extra_flag, sizeof(c_extra_flag) - 1, 0);
    check_case("--version flag", c_version, sizeof(c_version) - 1, 0);
    check_case("non-NUL-terminated exact len=22", c_nonul_pad, 22, 1);
    check_case("full path bootmenu --hide-cursor", c_fullpath, sizeof(c_fullpath) - 1, 1);
    check_case("bootmenu-armel --foo --hide-cursor", c_dash, sizeof(c_dash) - 1, 1);
    check_case("bootmenu.bin --hide-cursor", c_dot, sizeof(c_dot) - 1, 1);
    check_case("bare bootmenu- rejected", c_dash_bare, sizeof(c_dash_bare) - 1, 0);
    check_case("bare bootmenu. rejected", c_dot_bare, sizeof(c_dot_bare) - 1, 0);
    check_case("slash-only argv0 rejected", c_slash, sizeof(c_slash) - 1, 0);
    check_case("empty argv0 rejected", c_empty0, sizeof(c_empty0) - 1, 0);
    return fail;
}
X11UNIT
  $cc -std=gnu99 -O2 -Wall -Wextra -Werror -I/work/src -o /t/x11-unit /t/x11_unit.c /work/src/x11.c -ldl'

# 2) encrypted with a throwaway key on the host
echo "throwaway-test-key-not-for-any-unit" > "$t/test.key"
echo "another-throwaway-key" > "$t/wrong.key"
enc() { python3 "$here/tools/encrypt-app.py" --key "$t/test.key" "$1" --out "$2" >/dev/null; }
enc "$t/progs/demo" "$t/stick/secret.enc"               # an encrypted app with an app-info note
cp "$t/progs/official" "$t/stick/EP085_Main_R"           # the official application, plain
enc "$t/progs/official" "$t/stick/renamed_fw"            # ...and encrypted under another name
mkdir -p "$t/stick/renamed_fw-gui/Resource" "$t/stick/apps/stray-gui"   # its screen resources; a -gui folder in apps/
head -c 4096 /dev/urandom > "$t/stick/RANDOM.REC"        # not a program, whole sectors: must be ignored quietly
echo "description=no app info" > "$t/stick/apps/plain/app.ini"
echo "not a program" > "$t/stick/notes.txt"
echo "default=demo" > "$t/stick/bootmenu.conf"
# the official application's settings file (header, then 0x8c-byte records: id at +0, value at +0x88): LCD BRIGHTNESS
# (id 5) at 5, and a copy with it out of range
settings() { python3 -c 'import struct, sys
rec = lambda i, v: struct.pack("<i", i) + bytes(0x84) + struct.pack("<i", v)
open(sys.argv[1], "wb").write(bytes.fromhex("8f9e7b2a04000100") + rec(3, 2) + rec(5, int(sys.argv[2])) + rec(6, 32))' "$@"; }
settings "$t/settings.dat" 5
settings "$t/settings-bad.dat" 9
# A mod of the official software: the installed application with a library preloaded (not installed here)
mkdir -p "$t/stick/apps/mods"
printf 'name=Some mods\nexe=official\npreload=libmods.so\nneeds_official=1.22\nenv=MODS_CFG=${STICK}/mods/mods.txt\nenv=MODS_DIR=${APP_DIR}\n' \
  > "$t/stick/apps/mods/app.ini"
echo "not really a library" > "$t/stick/apps/mods/libmods.so"
mkdir -p "$t/stick2" && echo "default=mods" > "$t/stick2/bootmenu.conf" && cp -R "$t/stick/apps" "$t/stick2/"
# --exec's environment file and signal settings (SIGUSR1 = 10 blocked, SIGHUP = 1 ignored)
printf 'FROM_FILE=yes\nLD_PRELOAD=/from/the/file.so\nDROPPED=no\n' > "$t/official.env"
python3 -c 'import struct, sys
for p in sys.argv[1:]:
    b = bytearray(open(p, "rb").read())
    f = (struct.unpack_from("<I", b, 36)[0] & ~0x200) | 0x400
    struct.pack_into("<I", b, 36, f)
    open(p, "wb").write(b)' "$t/stick/static_hf" "$t/stick/dyn_hf"
mkdir -p "$t/stick/apps/scriptapp"
printf 'name=Script App\nexe=run.sh\nargs=--flag\n' > "$t/stick/apps/scriptapp/app.ini"
printf '#!/bin/sh\necho SCRIPT_OK\n' > "$t/stick/apps/scriptapp/run.sh"
printf '#!/bin/sh\necho stray\n' > "$t/stick/stray.sh"
printf '#!/bin/sh\necho loose\n' > "$t/stick/apps/loose.sh"
chmod 0755 "$t/stick/apps/scriptapp/run.sh" "$t/stick/stray.sh" "$t/stick/apps/loose.sh"

# 3) the tests
docker run --rm --user "$(id -u):$(id -g)" -v "$here":/work:ro -v "$t":/t "$image" sh -eu -c '
  t=/t
  run() { QEMU_CPU=cortex-a9 qemu-arm -L /opt/sp16/sysroot /work/out/bootmenu "$@"; }
  fail=0
  check() { if grep -q "$2" "$3"; then echo "PASS $1"; else echo "FAIL $1"; cat "$3"; fail=1; fi; }
  run --stick $t/stick --key $t/test.key --list > $t/list 2> $t/log
  check "the official software is listed first" "^official@official" $t/list
  check "an armel app is listed" "^plain@stick" $t/list
  check "the app-info name replaces the id" "^demo@stick	Demo App" $t/list
  check "the app-info version and icon are read" "app info \"Demo App\" 2.3.4, icon 16x16" $t/log
  check "an x86-64 program is skipped with a reason" "native: not 32-bit little-endian ARM" $t/log
  if grep -q "notes.txt\|RANDOM.REC" $t/list $t/log; then echo "FAIL a data file was considered"; fail=1; else echo "PASS other files are ignored"; fi
  check "an encrypted program is listed under its file name" "^secret@stick	Demo App	$t/stick/secret.enc" $t/list
  check "its app-info note is read through the key" "secret.enc: app info \"Demo App\" 2.3.4, icon 16x16 (encrypted)" $t/log
  check "the official application is recognised by content" "EP085_Main_R: the official (model unknown) application, unknown version" $t/log
  check "...under any name, encrypted too" "renamed_fw: the official (model unknown) application (encrypted)" $t/log
  check "...and listed under its file name" "^renamed_fw@stick	renamed_fw	" $t/list
  run --stick $t/stick --key $t/test.key --resolve renamed_fw --out $t/fw.sh 2>/dev/null
  check "it runs in /root/pdj" "^BM_DIR=./root/pdj.$" $t/fw.sh
  check "the choice says encrypted" "^BM_ENCRYPTED=.1.$" $t/fw.sh
  check "the choice says official application" "^BM_OFFICIAL_BUILD=.1.$" $t/fw.sh
  check "its <name>-gui folder is its screen resources" "^BM_GUI=.$t/stick/renamed_fw-gui.$" $t/fw.sh
  check "...and the row says so" "renamed_fw: screen resources from $t/stick/renamed_fw-gui" $t/log
  if grep -q "stray-gui" $t/list $t/log; then echo "FAIL a -gui folder was taken for an app"; fail=1; else echo "PASS -gui folders are not apps"; fi
  run --stick $t/stick --key $t/test.key --resolve plain --out $t/plain.sh 2>/dev/null
  check "a plain app is not encrypted" "^BM_ENCRYPTED=.0.$" $t/plain.sh
  check "an app without a -gui folder keeps the unit'"'"'s resources" "^BM_GUI=..$" $t/plain.sh
  run --key $t/test.key --decrypt $t/stick/renamed_fw > $t/dec 2>/dev/null
  n=$(wc -c < $t/progs/official)
  if head -c $n $t/dec | cmp -s - $t/progs/official; then echo "PASS the ARM build decrypts a program exactly"
  else echo "FAIL --decrypt output differs"; fail=1; fi
  run --stick $t/stick --key $t/wrong.key --list > $t/list2 2>/dev/null
  if grep -q "secret\|renamed_fw" $t/list2; then echo "FAIL listed with a wrong key"; fail=1; else echo "PASS a wrong key lists no encrypted program"; fi
  run --stick $t/stick --key $t/missing.key --list > /dev/null 2> $t/log3
  check "without a key file encrypted programs are left out, and the log says so" "no key at $t/missing.key" $t/log3
  rc=0; run --key $t/missing.key --decrypt $t/stick/renamed_fw > /dev/null 2>&1 || rc=$?
  [ $rc -eq 7 ] && echo "PASS --decrypt without a key fails" || { echo "FAIL --decrypt without a key: rc=$rc"; fail=1; }
  run --stick $t/stick --key $t/test.key --resolve default --out $t/choice.sh 2>/dev/null
  check "--resolve default writes the configured default" "^BM_ID=.demo.$" $t/choice.sh
  run --stick $t/stick --resolve stock --out $t/choice2.sh 2>/dev/null
  check "the old name stock still resolves to the official software" "^BM_KIND=.official.$" $t/choice2.sh
  rc=0; run --wake-backlight --settings $t/settings.dat 2> $t/bl || rc=$?
  check "the backlight follows the official LCD BRIGHTNESS" "LCD BRIGHTNESS 5 -> level 248" $t/bl
  [ $rc -eq 8 ] && echo "PASS --wake-backlight without /dev/backlight fails" || { echo "FAIL --wake-backlight: rc=$rc"; fail=1; }
  run --wake-backlight --settings $t/settings-bad.dat 2> $t/bl2 || true
  check "an out-of-range LCD BRIGHTNESS means the default" "LCD BRIGHTNESS 3 -> level 91" $t/bl2
  run --wake-backlight --settings $t/missing.dat 2> $t/bl3 || true
  check "no settings file means the default" "LCD BRIGHTNESS 3 -> level 91" $t/bl3
  run --version > $t/version
  check "--version prints the build version" "^bootmenu [0-9]" $t/version

  # the DJS-1000 (neither official application is installed here, so the unit is named)
  run --unit djs1000 --unit-info > $t/unit
  check "--unit-info names the DJS-1000" "^UNIT_KEY=.djs1000.$" $t/unit
  check "...and its official application" "^OFFICIAL_COMM=.EP113_Main_R.$" $t/unit
  run --unit-info > $t/unit0
  check "without either application the unit is the SP-16, as before" "^OFFICIAL_COMM=.EP085_Main_R.$" $t/unit0
  BOOTMENU_UNIT=djs1000 run --unit-info > $t/unit2
  check "BOOTMENU_UNIT names it too" "^UNIT_KEY=.djs1000.$" $t/unit2
  run --unit djs1000 --stick $t/stick --key $t/test.key --list > $t/dlist 2> $t/dlog
  check "the official row is the DJS-1000 software" "^official@official	Pioneer DJ - DJS-1000	/root/pdj/EP113_Main_R" $t/dlist
  check "the log says which unit" "unit=djs1000\|official: /root/pdj/EP113_Main_R not found" $t/dlog
  check "an exe=official entry is listed" "^mods@stick	Some mods	/root/pdj/EP113_Main_R" $t/dlist
  check "...and says why it cannot start here" "mods: the official DJS-1000 application with .*libmods.so, 2 environment line(s): Needs the official DJS-1000 software, which is not installed" $t/dlog
  run --unit djs1000 --stick $t/stick --key $t/test.key --resolve mods --out $t/mods.sh 2>/dev/null
  check "its choice runs the official application" "^BM_AS_OFFICIAL=.1.$" $t/mods.sh
  check "...with its library" "^BM_PRELOAD=.$t/stick/apps/mods/libmods.so.$" $t/mods.sh
  check "...its environment lines" "^BM_ENV_1=.MODS_CFG=\${STICK}/mods/mods.txt.$" $t/mods.sh
  check "...and keeps the settings of the unit" "^BM_DATA=.none.$" $t/mods.sh
  check "the choice names the unit" "^BM_UNIT=.djs1000.$" $t/mods.sh
  run --unit djs1000 --stick $t/stick2 --resolve default --out $t/def.sh 2>/dev/null
  check "a default that cannot start is never chosen without a screen" "^BM_KIND=.official.$" $t/def.sh

  # --exec: the environment of a file, names kept over it, a preload, signal settings. The program it starts is an
  # ARM one too: the host runs it through binfmt (qemu), told where the sysroot is by QEMU_LD_PREFIX (kept).
  QEMU_LD_PREFIX=/opt/sp16/sysroot BOOTMENU_EXEC_ENV=$t/official.env BOOTMENU_EXEC_KEEP="KEPT KEPT_PREFIX_* QEMU_*" \
    BOOTMENU_EXEC_PRELOAD=/ram/libmods.so BOOTMENU_EXEC_SIGNALS="SigBlk: 0000000000000200 SigIgn: 0000000000000001 " \
    KEPT=yes KEPT_PREFIX_X=yes DROPPED=yes LD_PRELOAD=/the/current.so run --exec -- $t/progs/probe > $t/exec 2>&1 || true
  if grep -q "FROM_FILE=" $t/exec; then
    check "--exec starts from the environment file" "FROM_FILE=yes" $t/exec
    check "...keeps the names it is given" "KEPT=yes KEPT_P=yes DROPPED=no EXEC_VARS=-" $t/exec
    check "...puts the preload first, before the current LD_PRELOAD, never the file'"'"'s" "^LD_PRELOAD=/ram/libmods.so:/the/current.so$" $t/exec
    check "...and applies the signal settings" "USR1_BLOCKED=1 HUP_IGNORED=1" $t/exec
  else
    echo "SKIP --exec: this host cannot start an ARM program from one (no binfmt for qemu-arm)"; sed -n 1,3p $t/exec
  fi

  rc=0; run --standby-ack --panel $t/missing-panel 2> $t/standby_miss || rc=$?
  [ $rc -eq 10 ] && echo "PASS --standby-ack missing panel returns rc=10" || { echo "FAIL --standby-ack missing: rc=$rc"; fail=1; }
  check "--standby-ack missing panel logs error" "cannot open $t/missing-panel" $t/standby_miss
  rc=0
  QEMU_CPU=cortex-a9 qemu-arm -E LD_PRELOAD=$t/panel_preload.so -E FAKE_PANEL_PATH=$t/fake-panel -E FAKE_PANEL_LOG=$t/preload.log \
    -L /opt/sp16/sysroot /work/out/bootmenu --standby-ack --panel $t/fake-panel 2> $t/standby_ok || rc=$?
  [ $rc -eq 0 ] && echo "PASS --standby-ack with LD_PRELOAD fake-panel returns rc=0" || { echo "FAIL --standby-ack fake-panel: rc=$rc"; cat $t/standby_ok; fail=1; }
  check "--standby-ack logs completion" "standby ACK sent to $t/fake-panel" $t/standby_ok
  check "LD_PRELOAD verified Trap A+B+C and TX CRC" "^PRELOAD_PASS " $t/preload.log
  if QEMU_CPU=cortex-a9 qemu-arm -L /opt/sp16/sysroot $t/panel-unit; then echo "PASS panel-unit"; else echo "FAIL panel-unit"; fail=1; fi

  # Test H1: Backlight fstat() 156:0 vs 155:0 (/dev/din_midi) and S_IFREG guard (INV-MS-BL)
  rm -f $t/bl_h1_ok.log
  rc=0
  QEMU_CPU=cortex-a9 qemu-arm -E LD_PRELOAD=$t/backlight_preload.so \
    -E BM_TEST_BL_MODE=chr -E BM_TEST_BL_MAJOR=156 -E BM_TEST_BL_MINOR=0 -E BM_TEST_BL_LOG=$t/bl_h1_ok.log \
    -L /opt/sp16/sysroot /work/out/bootmenu --wake-backlight --settings $t/settings.dat 2> $t/bl_h1_ok.err || rc=$?
  [ $rc -eq 0 ] && echo "PASS H1 (156:0 chr) --wake-backlight returns rc=0" || { echo "FAIL H1 (156:0 chr): rc=$rc"; cat $t/bl_h1_ok.err; fail=1; }
  check "H1 (156:0 chr) logs LCD BRIGHTNESS level 248" "LCD BRIGHTNESS 5 -> level 248" $t/bl_h1_ok.err
  check "H1 (156:0 chr) invoked ioctl 0x40047000 with level 248" "^IOCTL req=0x40047000 level=248 count=1$" $t/bl_h1_ok.log
  check "H1 (156:0 chr) closed with ioctl_count=1" "^CLOSE ioctl_count=1$" $t/bl_h1_ok.log

  rm -f $t/bl_h1_midi.log
  rc=0
  QEMU_CPU=cortex-a9 qemu-arm -E LD_PRELOAD=$t/backlight_preload.so \
    -E BM_TEST_BL_MODE=chr -E BM_TEST_BL_MAJOR=155 -E BM_TEST_BL_MINOR=0 -E BM_TEST_BL_LOG=$t/bl_h1_midi.log \
    -L /opt/sp16/sysroot /work/out/bootmenu --wake-backlight --settings $t/settings.dat 2> $t/bl_h1_midi.err || rc=$?
  [ $rc -eq 8 ] && echo "PASS H1 (155:0 chr /dev/din_midi) returns rc=8" || { echo "FAIL H1 (155:0 chr): rc=$rc"; cat $t/bl_h1_midi.err; fail=1; }
  check "H1 (155:0 chr) refuses ioctl" "refusing ioctl" $t/bl_h1_midi.err
  check "H1 (155:0 chr) closed with ioctl_count=0" "^CLOSE ioctl_count=0$" $t/bl_h1_midi.log
  if grep -q "^IOCTL " $t/bl_h1_midi.log; then echo "FAIL H1 (155:0 chr) invoked ioctl"; cat $t/bl_h1_midi.log; fail=1
  else echo "PASS H1 (155:0 chr) zero ioctl calls"; fi

  rm -f $t/bl_h1_minor.log
  rc=0
  QEMU_CPU=cortex-a9 qemu-arm -E LD_PRELOAD=$t/backlight_preload.so \
    -E BM_TEST_BL_MODE=chr -E BM_TEST_BL_MAJOR=156 -E BM_TEST_BL_MINOR=1 -E BM_TEST_BL_LOG=$t/bl_h1_minor.log \
    -L /opt/sp16/sysroot /work/out/bootmenu --wake-backlight --settings $t/settings.dat 2> $t/bl_h1_minor.err || rc=$?
  [ $rc -eq 8 ] && echo "PASS H1 (156:1 chr wrong minor) returns rc=8" || { echo "FAIL H1 (156:1 chr): rc=$rc"; cat $t/bl_h1_minor.err; fail=1; }
  check "H1 (156:1 chr) refuses ioctl" "refusing ioctl" $t/bl_h1_minor.err
  check "H1 (156:1 chr) closed with ioctl_count=0" "^CLOSE ioctl_count=0$" $t/bl_h1_minor.log

  rm -f $t/bl_h1_reg.log
  rc=0
  QEMU_CPU=cortex-a9 qemu-arm -E LD_PRELOAD=$t/backlight_preload.so \
    -E BM_TEST_BL_MODE=reg -E BM_TEST_BL_MAJOR=156 -E BM_TEST_BL_MINOR=0 -E BM_TEST_BL_LOG=$t/bl_h1_reg.log \
    -L /opt/sp16/sysroot /work/out/bootmenu --wake-backlight --settings $t/settings.dat 2> $t/bl_h1_reg.err || rc=$?
  [ $rc -eq 8 ] && echo "PASS H1 (S_IFREG regular file) returns rc=8" || { echo "FAIL H1 (S_IFREG): rc=$rc"; cat $t/bl_h1_reg.err; fail=1; }
  check "H1 (S_IFREG) refuses ioctl" "refusing ioctl" $t/bl_h1_reg.err
  check "H1 (S_IFREG) closed with ioctl_count=0" "^CLOSE ioctl_count=0$" $t/bl_h1_reg.log
  if grep -q "^IOCTL " $t/bl_h1_reg.log; then echo "FAIL H1 (S_IFREG) invoked ioctl"; cat $t/bl_h1_reg.log; fail=1
  else echo "PASS H1 (S_IFREG) zero ioctl calls"; fi

  # Test H3: x11_cmdline_is_cursor_helper() ARM unit test
  if QEMU_CPU=cortex-a9 qemu-arm -L /opt/sp16/sysroot $t/x11-unit; then echo "PASS x11-unit"; else echo "FAIL x11-unit"; fail=1; fi
  echo "touch_cal=100,120,50,60" > $t/stick/bootmenu.conf
  run --stick $t/stick --key $t/test.key --list > /dev/null 2> $t/cal_bad
  check "invalid touch_cal logs warning" "ignoring invalid touch_cal" $t/cal_bad
  echo "touch_cal=946,75,101,882" > $t/stick/bootmenu.conf
  run --stick $t/stick --key $t/test.key --list > /dev/null 2> $t/cal_ok
  if grep -q "ignoring invalid touch_cal" $t/cal_ok; then echo "FAIL valid touch_cal warned"; cat $t/cal_ok; fail=1
  else echo "PASS valid touch_cal accepted without warning"; fi
  check "static armhf ELF is listed" "^static_hf@stick" $t/list
  check "dynamic armhf ELF is skipped with reason" "dyn_hf: hard-float (armhf) build; this unit runs armel" $t/log
  if grep -q "^dyn_hf@stick" $t/list; then echo "FAIL dynamic armhf was listed"; fail=1; else echo "PASS dynamic armhf not listed"; fi
  check "script folder app is listed" "^scriptapp@stick	Script App" $t/list
  if grep -q "stray\.sh\|loose\.sh" $t/list $t/log; then echo "FAIL stray script was treated as an app"; fail=1
  else echo "PASS stray scripts outside explicit folder app are ignored"; fi
  run --stick $t/stick --key $t/test.key --resolve scriptapp --out $t/script.sh 2>/dev/null
  check "script app sets BM_SCRIPT=1" "^BM_SCRIPT=.1.$" $t/script.sh
  check "script app defaults to BM_RUN_FROM=stick" "^BM_RUN_FROM=.stick.$" $t/script.sh
  exit $fail'
