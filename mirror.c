/* mirror.c — Mirror: the iPhone's own screen on the car's display, over the USB cable, only in Park.
 *
 * How it works (README.md has the long version):
 *   - This program (meego, g80app/1) draws the messages and owns a child X window for the picture.
 *   - The work that needs root (the iPhone's USB screen-capture mode, the video decoder) is done by
 *     bin/mirror_root.sh, started through the factory sudoers route the CarPlay app also uses:
 *     `sudo -n /bin/cp mirror_root.sh /tmp/AppUpgrade` then `sudo -n /tmp/AppUpgrade g80mirror ...`.
 *     It runs imirror (MIT, PAPA-H, patched) in its continuous mode and forwards our "start" / "stop"
 *     lines from its stdin to imirror's control FIFO. Closing that pipe ends it (phone handed back).
 *   - imirror writes its state ("CONNECTING", "PAIRING_WAIT", "STREAMING 1280x720", ...) to
 *     /tmp/g80mirror/status; we read it every 400 ms.
 *   - Safety: the picture is shown and the phone captured only while the launcher says the car is in P
 *     (parked 1). Not in P, or unknown: stopped (the phone handed back), a message instead. Reverse gear
 *     is not P, so the camera always gets the screen.
 *   - CarPlay running (its engine pid alive): we leave the phone alone and say how to stop CarPlay.
 *
 * Host-test hooks: MIRROR_ENGINE_CMD (a command instead of the sudo route; gets the same 4 arguments),
 * MIRROR_RUN_DIR (instead of /tmp/g80mirror), MIRROR_USB_ROOT (instead of /sys/bus/usb/devices),
 * MIRROR_CP_PID (instead of /tmp/g80carplay/engine.pid).
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "g80app.h"

#include <X11/Xlib.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define ROUTE       route_path()
#define ROUTE_LOCK  env_or("MIRROR_ROUTE_LOCK", "/tmp/g80carplay_route.lock")   /* shared with CarPlay: one route user at a time */
#define SUDO        env_or("MIRROR_SUDO", "sudo")    /* host tests: a stand-in that runs the command as the user */
#define ROUTE_MARK  "# Mirror app root helper"     /* second line of mirror_root.sh */
#define ROUTE_KEEP  env_or("MIRROR_ROUTE_KEEP", "/tmp/g80mirror_staged_AppUpgrade")  /* the staged card update; mirror_root.sh puts it back */
#define TICK_MS     400
#define NO_PIC_MS   30000                          /* phone there, capture asked, no picture: advice */
#define MAX_RESTART 3

typedef struct {
    g80_app *a;
    int parked, fg;
    /* the root engine */
    pid_t eng;
    int eng_in;               /* write end of its stdin, -1 = none */
    int restarts;
    char err[200];            /* why the engine is not running (shown), "" = none */
    int active;               /* "start" sent: the phone is held until Mirror closes */
    int shown_cmd;            /* last "show" (1) / "hide" (0) the engine got; "start" counts as show */
    uint64_t active_ms;
    int pw, ph;               /* the last upright (portrait) picture: the phone's own shape */
    /* what imirror says */
    char status[128];
    int sw, sh;               /* picture size while streaming, as the screen shows it (turned when rot is odd) */
    int rot;                  /* quarter-turns the sink gives the picture (imirror's "rot=N") */
    int phone, carplay;
    /* the picture window */
    Display *dpy;
    Window parent, video;
    int mapped, vx, vy, vw, vh;
    Window sinkwin;           /* the turning sink's own window (xvimagesink), moved into ours */
    int sinkrot;              /* the rot it was found for */
    char run_dir[256];
    int no_crop;              /* MIRROR_CROP=0 in Documents/mirror/config.txt (or MIRROR_NO_CROP in the environment) */
    FILE *log;
} mir;

static mir M;

static void lg(const char *fmt, ...)
{
    va_list ap;
    if (!M.log) return;
    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    fprintf(M.log, "%02d:%02d:%02d ", tm.tm_hour, tm.tm_min, tm.tm_sec);
    va_start(ap, fmt);
    vfprintf(M.log, fmt, ap);
    va_end(ap);
    fputc('\n', M.log);
    fflush(M.log);
}

static const char *env_or(const char *name, const char *dflt)
{
    const char *v = getenv(name);
    return v && *v ? v : dflt;
}

static const char *route_path(void) { return env_or("MIRROR_ROUTE", "/tmp/AppUpgrade"); }

/* ------------------------------------------------------------------ what is on the bus / running */
static int phone_present(void)
{
    const char *root = env_or("MIRROR_USB_ROOT", "/sys/bus/usb/devices");
    DIR *d = opendir(root);
    struct dirent *e;
    int found = 0;
    if (!d) return 0;
    while (!found && (e = readdir(d)) != NULL) {
        char p[512], v[16] = {0};
        FILE *f;
        if (e->d_name[0] == '.') continue;
        snprintf(p, sizeof p, "%s/%s/idVendor", root, e->d_name);
        f = fopen(p, "r");
        if (!f) continue;
        if (fgets(v, sizeof v, f) && strncmp(v, "05ac", 4) == 0) found = 1;
        fclose(f);
    }
    closedir(d);
    return found;
}

static int carplay_running(void)
{
    char *s = g80_read_file(env_or("MIRROR_CP_PID", "/tmp/g80carplay/engine.pid"), 64, NULL);
    int pid = s ? atoi(s) : 0, alive = 0;
    free(s);
    if (pid > 1) alive = kill(pid, 0) == 0 || errno == EPERM;   /* root's process: EPERM = it is there */
    return alive;
}

static void read_status(void)
{
    char p[300];
    snprintf(p, sizeof p, "%s/status", M.run_dir);
    char *s = g80_read_file(p, 1024, NULL);
    if (!s) { M.status[0] = 0; return; }
    char *nl = strpbrk(s, "\r\n");
    if (nl) *nl = 0;
    if (strcmp(s, M.status) != 0) {
        lg("status: %s", s);
        snprintf(M.status, sizeof M.status, "%s", s);
    }
    free(s);
    M.sw = M.sh = 0;
    M.rot = 0;
    if (strncmp(M.status, "STREAMING", 9) == 0) sscanf(M.status + 9, " %dx%d rot=%d", &M.sw, &M.sh, &M.rot);
    if (M.sw > 0 && M.sh > M.sw && M.rot == 0) { M.pw = M.sw; M.ph = M.sh; }
    if (M.rot & 1) { int t = M.sw; M.sw = M.sh; M.sh = t; }
}

/* ------------------------------------------------------------------ the picture window */
static void video_init(void)
{
    const char *wid = getenv("G80_WID");
    if (g80_headless(M.a) || !wid) return;
    M.dpy = XOpenDisplay(NULL);
    if (!M.dpy) { lg("no X display for the picture window"); return; }
    M.parent = (Window)strtoul(wid, NULL, 0);
    M.video = XCreateSimpleWindow(M.dpy, M.parent, 0, 0, G80_APP_W, G80_APP_H, 0, 0, BlackPixel(M.dpy, DefaultScreen(M.dpy)));
    M.vx = M.vy = 0;
    M.vw = G80_APP_W;
    M.vh = G80_APP_H;
    XFlush(M.dpy);
    lg("picture window 0x%lx in 0x%lx", (unsigned long)M.video, (unsigned long)M.parent);
}

/* The phone's picture, as big as fits, centred (the decoder stretches to the window).
 * A turned iPhone sends a square picture (the box we ask for) with the wide screen as a band across the
 * middle: then the band is what has to fit, and the window is made as big as the whole square so the band
 * fills the screen; the parent window clips the black above and below. The band's height comes from the
 * phone's own shape (the last upright picture; 590x1280 on this iPhone). MIRROR_NO_CROP=1: never. */
static void video_fit(int w, int h)
{
    int vw = G80_APP_W, vh = G80_APP_H;
    if (w > 0 && h > 0) {
        int cw = w, ch = h;                        /* what has to be seen */
        if (w == h && !M.no_crop) {
            int pw = M.pw > 0 ? M.pw : 590, ph = M.ph > 0 ? M.ph : 1280;
            ch = (int)((long)w * pw / ph);
        }
        double s = (double)G80_APP_W / cw;
        if ((double)G80_APP_H / ch < s) s = (double)G80_APP_H / ch;
        vw = ((int)(w * s)) & ~1;
        vh = ((int)(h * s)) & ~1;
    }
    int vx = (G80_APP_W - vw) / 2, vy = (G80_APP_H - vh) / 2;
    if (vx == M.vx && vy == M.vy && vw == M.vw && vh == M.vh) return;
    M.vx = vx; M.vy = vy; M.vw = vw; M.vh = vh;
    lg("picture %dx%d -> window %dx%d at %d,%d", w, h, vw, vh, vx, vy);
    if (M.dpy) {
        XMoveResizeWindow(M.dpy, M.video, vx, vy, (unsigned)vw, (unsigned)vh);
        if (M.sinkwin) XResizeWindow(M.dpy, M.sinkwin, (unsigned)vw, (unsigned)vh);
        XFlush(M.dpy);
    }
}

/* A turned picture is decoded by a GStreamer chain that ends in xvimagesink, which makes its own top-level
 * window (named after gst-launch). Find it (a direct child of the root, or one level down if a window
 * manager framed it), wider than tall, and move it into our picture window, filling it. When that sink
 * ends (the phone upright again, or hidden), its window goes with it. */
static Window find_sink_window(Window w, int depth)
{
    Window root_r, par_r, *kids = NULL, found = 0;
    unsigned n = 0;
    if (!XQueryTree(M.dpy, w, &root_r, &par_r, &kids, &n)) return 0;
    for (unsigned i = n; i-- > 0 && !found;) {       /* newest (top of the stack) first */
        if (kids[i] == M.video || kids[i] == M.parent) continue;
        char *name = NULL;
        if (XFetchName(M.dpy, kids[i], &name) && name) {
            if (strcmp(name, "gst-launch-0.10") == 0) {
                XWindowAttributes wa;
                if (XGetWindowAttributes(M.dpy, kids[i], &wa) && wa.width > wa.height) found = kids[i];
            }
            XFree(name);
        }
        if (!found && depth > 0) found = find_sink_window(kids[i], depth - 1);
    }
    if (kids) XFree(kids);
    return found;
}

static void video_adopt(int want)
{
    if (!M.dpy) return;
    if (!want || M.sinkrot != M.rot) { M.sinkwin = 0; M.sinkrot = M.rot; }
    if (want && M.sinkwin) {                         /* still there? (a restarted sink makes a new one) */
        Window r, p, *kids = NULL;
        unsigned n = 0, alive = 0;
        if (XQueryTree(M.dpy, M.video, &r, &p, &kids, &n))
            for (unsigned i = 0; i < n; i++) if (kids[i] == M.sinkwin) alive = 1;
        if (kids) XFree(kids);
        if (!alive) M.sinkwin = 0;
    }
    if (!want || M.sinkwin) return;
    Window w = find_sink_window(DefaultRootWindow(M.dpy), 1);
    if (!w) return;
    M.sinkwin = w;
    XReparentWindow(M.dpy, w, M.video, 0, 0);
    XMoveResizeWindow(M.dpy, w, 0, 0, (unsigned)M.vw, (unsigned)M.vh);
    XMapRaised(M.dpy, w);
    XFlush(M.dpy);
    lg("turned picture: sink window 0x%lx moved into ours (%dx%d)", (unsigned long)w, M.vw, M.vh);
}

static void video_show(int on)
{
    if (on == M.mapped) return;
    M.mapped = on;
    lg("picture window %s", on ? "shown" : "hidden");
    if (!M.dpy) return;
    if (on) XMapRaised(M.dpy, M.video);
    else XUnmapWindow(M.dpy, M.video);
    XFlush(M.dpy);
}

/* ------------------------------------------------------------------ the root engine */
static int run_wait(char *const argv[])
{
    pid_t p = fork();
    int st = 0;
    if (p < 0) return -1;
    if (p == 0) {
        int nul = open("/dev/null", O_RDWR);
        if (nul >= 0) { dup2(nul, 0); dup2(nul, 1); dup2(nul, 2); }
        execvp(argv[0], argv);
        _exit(127);
    }
    while (waitpid(p, &st, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

/* Only the head is read: the helper and a staged card update are far bigger than any read limit we want. */
static int route_is_ours(void)
{
    char head[257];
    FILE *f = fopen(ROUTE, "rb");
    if (!f) return 0;
    size_t n = fread(head, 1, sizeof head - 1, f);
    fclose(f);
    head[n] = 0;
    return strstr(head, ROUTE_MARK) != NULL;
}

static int same_file(const char *a, const char *b)
{
    size_t la = 0, lb = 0;
    char *x = g80_read_file(a, 64u << 20, &la), *y = g80_read_file(b, 64u << 20, &lb);
    int same = x && y && la == lb && memcmp(x, y, la) == 0;
    free(x);
    free(y);
    return same;
}

/* The unit copies a card's update program to the route in pieces: wait until it stops changing. */
static int settled(const char *path)
{
    struct stat a, b;
    int same = 0;
    for (int i = 0; i < 20 && same < 2; i++) {
        if (stat(path, &a) != 0) return 1;
        usleep(500000);
        if (stat(path, &b) != 0) return 1;
        same = (a.st_size == b.st_size && a.st_mtime == b.st_mtime && a.st_ino == b.st_ino) ? same + 1 : 0;
    }
    return same >= 2;
}

static void engine_spawn(char *const argv[], const char *logpath)
{
    int pfd[2];
    if (pipe(pfd) != 0) { snprintf(M.err, sizeof M.err, "Could not start (pipe: %s).", strerror(errno)); return; }
    pid_t p = fork();
    if (p < 0) {
        close(pfd[0]); close(pfd[1]);
        snprintf(M.err, sizeof M.err, "Could not start (fork: %s).", strerror(errno));
        return;
    }
    if (p == 0) {
        int lf = open(logpath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        dup2(pfd[0], 0);
        if (lf >= 0) { dup2(lf, 1); dup2(lf, 2); }
        close(pfd[0]); close(pfd[1]);
        if (lf > 2) close(lf);
        execvp(argv[0], argv);
        _exit(127);
    }
    close(pfd[0]);
    fcntl(pfd[1], F_SETFD, FD_CLOEXEC);
    M.eng = p;
    M.eng_in = pfd[1];
    lg("engine pid %d (%s)", (int)p, argv[0]);
}

static void engine_start(void)
{
    char appdir[512], datadir[512], xid[32], logpath[600], rootsh[600];
    snprintf(appdir, sizeof appdir, "%s", env_or("G80_APP_DIR", "."));
    snprintf(datadir, sizeof datadir, "%s", env_or("G80_DATA_DIR", "/tmp"));
    snprintf(xid, sizeof xid, "%lu", (unsigned long)M.video);
    snprintf(logpath, sizeof logpath, "%s/engine.log", datadir);
    M.err[0] = 0;
    const char *test = getenv("MIRROR_ENGINE_CMD");
    if (test && *test) {
        char *argv[] = { (char *)test, "g80mirror", appdir, datadir, xid, "nokeep", NULL };
        engine_spawn(argv, logpath);
        return;
    }
    /* the factory updater's root path, one user at a time (CarPlay takes the same lock) */
    int fd = open(ROUTE_LOCK, O_RDWR | O_CREAT, 0666);
    if (fd < 0) { snprintf(M.err, sizeof M.err, "Could not start (no route lock)."); return; }
    int locked = 0;
    for (int i = 0; i < 100 && !locked; i++) {
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) locked = 1;
        else usleep(50000);
    }
    if (!locked) { close(fd); snprintf(M.err, sizeof M.err, "CarPlay is starting. Try again in a moment."); return; }
    /* With the map card in, the unit keeps the card's update program staged at the route (CarPlay meets the
     * same): copy it aside, never overwrite it; mirror_root.sh puts it back before it does anything else. */
    int kept = 0;
    if (access(ROUTE, F_OK) == 0 && !route_is_ours()) {
        char *keep[] = { (char *)SUDO, "-n", "/bin/cp", "-p", (char *)ROUTE, (char *)ROUTE_KEEP, NULL };
        /* the copy is compared when we may read it (a root-only staged file: cp's own result counts) */
        if (!settled(ROUTE) || run_wait(keep) != 0 || (access(ROUTE, R_OK) == 0 && !same_file(ROUTE, ROUTE_KEEP))) {
            flock(fd, LOCK_UN); close(fd);
            snprintf(M.err, sizeof M.err, "The car is copying a software update right now. Try again in a moment.");
            lg("route: the staged update could not be put aside (readable %d)", access(ROUTE, R_OK) == 0);
            return;
        }
        lg("route: the staged update put aside in %s", ROUTE_KEEP);
        kept = 1;
    }
    snprintf(rootsh, sizeof rootsh, "%s/bin/mirror_root.sh", appdir);
    /* --remove-destination: a new file with the helper's own mode, not the staged file's (cp onto an
     * existing file keeps that file's mode). A cp without the option: plain cp. */
    char *cp[] = { (char *)SUDO, "-n", "/bin/cp", "--remove-destination", rootsh, (char *)ROUTE, NULL };
    int rc = run_wait(cp);
    if (rc != 0 || !route_is_ours()) {
        char *cp2[] = { (char *)SUDO, "-n", "/bin/cp", rootsh, (char *)ROUTE, NULL };
        lg("route: cp --remove-destination rc=%d, plain cp", rc);
        rc = run_wait(cp2);
    }
    if (rc == 0 && route_is_ours() && access(ROUTE, X_OK) != 0) lg("route: the helper is not executable");
    if (rc != 0 || !route_is_ours()) {
        if (kept && !route_is_ours()) {
            char *back[] = { (char *)SUDO, "-n", "/bin/cp", "-p", (char *)ROUTE_KEEP, (char *)ROUTE, NULL };
            run_wait(back);
        }
        flock(fd, LOCK_UN); close(fd);
        snprintf(M.err, sizeof M.err, "Could not start the mirror helper (sudo cp rc=%d).", rc);
        lg("%s", M.err);
        return;
    }
    char *argv[] = { (char *)SUDO, "-n", (char *)ROUTE, "g80mirror", appdir, datadir, xid, kept ? "keep" : "nokeep", NULL };
    engine_spawn(argv, logpath);
    for (int i = 0; i < 100 && route_is_ours(); i++) usleep(50000);  /* the helper frees the name first */
    flock(fd, LOCK_UN);
    close(fd);
}

static void engine_send(const char *line)
{
    if (M.eng_in < 0) return;
    char b[64];
    int n = snprintf(b, sizeof b, "%s\n", line);
    if (write(M.eng_in, b, (size_t)n) != n) lg("engine write failed: %s", strerror(errno));
    else lg("-> %s", line);
}

static void engine_reap(void)
{
    int st;
    if (M.eng <= 0) return;
    pid_t r = waitpid(M.eng, &st, WNOHANG);
    if (r != M.eng) return;
    lg("engine ended (%s %d)", WIFEXITED(st) ? "exit" : "signal", WIFEXITED(st) ? WEXITSTATUS(st) : WTERMSIG(st));
    M.eng = 0;
    if (M.eng_in >= 0) { close(M.eng_in); M.eng_in = -1; }
    M.active = 0;
    video_show(0);
    if (++M.restarts > MAX_RESTART)
        snprintf(M.err, sizeof M.err, "The mirror helper keeps stopping. Details are in Documents/mirror on the card.");
}

static void engine_stop(void)
{
    if (M.eng <= 0) return;
    engine_send("quit");
    if (M.eng_in >= 0) { close(M.eng_in); M.eng_in = -1; }
    for (int i = 0; i < 30 && M.eng > 0; i++) {   /* <= 1.5 s: imirror hands the phone back */
        usleep(50000);
        engine_reap();
    }
}

/* ------------------------------------------------------------------ the rules */
static int want_capture(void)
{
    return M.parked == 1 && M.fg && !M.carplay && !M.err[0];
}

static void update(void)
{
    engine_reap();
    int cp = carplay_running();
    if (cp != M.carplay) lg("CarPlay engine %s", cp ? "running: hands off the iPhone" : "not running");
    M.carplay = cp;
    M.phone = phone_present();
    read_status();
    int want = want_capture();
    if (want && M.eng <= 0 && !M.err[0]) engine_start();
    if (want && M.eng > 0 && !M.active) {
        engine_send("start");
        M.active = 1;
        M.shown_cmd = 1;
        M.active_ms = g80_now_ms(M.a);
    }
    /* Once started, the phone stays held until Mirror closes: out of P or behind another screen only the
     * picture goes (the decoder ends, so the reverse camera always has the screen). Handing the phone back
     * and taking it again made it reconnect too fast and jam (car 2026-12-29), and dropped Bluetooth audio. */
    if (M.active && want != M.shown_cmd) {
        engine_send(want ? "show" : "hide");
        M.shown_cmd = want;
        if (want) M.active_ms = g80_now_ms(M.a);
    }
    if (M.active && strcmp(M.status, "TESTING") == 0) M.active_ms = g80_now_ms(M.a);   /* no "no picture" advice meanwhile */
    int show = M.active && want && M.sw > 0 && M.sh > 0;
    if (show) video_fit(M.sw, M.sh);
    video_show(show);
    video_adopt(show && M.rot != 0);
}

/* ------------------------------------------------------------------ drawing */
typedef struct { const char *title, *text; uint32_t col; } msg;

static msg current_msg(void)
{
    msg m = { "Mirror", "", G80_COL_TEXT };
    uint64_t now = g80_now_ms(M.a);
    if (M.err[0]) { m.title = "Mirror could not start"; m.text = M.err; m.col = G80_COL_WARN; return m; }
    if (M.carplay) {
        m.title = "CarPlay is using your iPhone";
        m.text = "Open CarPlay, press MENU and choose Stop CarPlay. Then open Mirror again.";
        return m;
    }
    if (M.parked != 1) {
        m.title = "Mirror works only in Park";
        m.text = M.parked == 0 ? "Put the car in P to see your iPhone's screen here."
                               : "Mirror cannot tell yet whether the car is in Park, so it stays off.";
        m.col = G80_COL_WARN;
        return m;
    }
    if (!M.phone) { m.title = "Plug in your iPhone"; m.text = "Use the USB port in the console, then unlock the iPhone."; return m; }
    if (strcmp(M.status, "TESTING") == 0) {
        m.title = "Testing this car's video speed";
        m.text = "Once only, about a minute. Then Mirror connects to your iPhone.";
        return m;
    }
    if (strcmp(M.status, "PAIRING_WAIT") == 0) { m.title = "Tap Trust on your iPhone"; m.text = "Then enter your iPhone passcode."; return m; }
    if (strcmp(M.status, "UNLOCK_PHONE") == 0) { m.title = "Unlock your iPhone"; m.text = "Mirror starts as soon as it is unlocked."; return m; }
    if (strcmp(M.status, "USER_DENIED") == 0) {
        m.title = "The iPhone said Don't Trust";
        m.text = "Unplug the iPhone, plug it in again, and tap Trust.";
        m.col = G80_COL_WARN;
        return m;
    }
    if (strncmp(M.status, "ERROR", 5) == 0 && strstr(M.status, "UNSUPPORTED_CODEC")) {
        m.title = "The iPhone sent a video type the car cannot show";
        m.text = "Details are in Documents/mirror on the card.";
        m.col = G80_COL_WARN;
        return m;
    }
    if (M.active && M.sw == 0 && now - M.active_ms > NO_PIC_MS) {
        m.title = "No picture from the iPhone yet";
        m.text = "If this lasts, restart the iPhone (turn it off and on), then open Mirror again.";
        m.col = G80_COL_WARN;
        return m;
    }
    m.title = "Connecting to your iPhone";
    m.text = "Keep the iPhone unlocked.";
    return m;
}

static void draw(g80_app *a, cairo_t *cr, void *ud)
{
    (void)a; (void)ud;
    if (M.mapped) {   /* the picture window covers the middle; black around it */
        cairo_set_source_rgb(cr, 0, 0, 0);
        cairo_paint(cr);
        return;
    }
    msg m = current_msg();
    g80_fill_background(cr, G80_APP_W, G80_APP_H);
    g80_text_box(cr, G80_FONT_BOLD, 54, 34, 100, 170, 1080, 140, G80_ALIGN_CENTER, m.col, m.title);
    g80_text_box(cr, G80_FONT_REGULAR, 36, 24, 140, 330, 1000, 150, G80_ALIGN_CENTER, G80_COL_TEXT2, m.text);
    if (M.err[0])
        g80_text_box(cr, G80_FONT_REGULAR, 30, 22, 140, 500, 1000, 60, G80_ALIGN_CENTER, G80_COL_TEXT2,
                     "Push the dial or tap the screen to try again. BACK closes Mirror.");
}

/* ------------------------------------------------------------------ events */
static char last_drawn[400];

static void tick(g80_app *a, void *ud)
{
    (void)ud;
    update();
    msg m = current_msg();
    char k[400];
    snprintf(k, sizeof k, "%d|%s|%s", M.mapped, m.title, m.text);
    if (strcmp(k, last_drawn) != 0) {
        snprintf(last_drawn, sizeof last_drawn, "%s", k);
        g80_set_title(a, M.mapped ? "showing your iPhone" : m.title);
        g80_redraw(a);
    }
}

static void retry(g80_app *a)
{
    if (!M.err[0]) return;
    lg("retry asked");
    M.err[0] = 0;
    M.restarts = 0;
    tick(a, NULL);
}

static void on_key(g80_app *a, g80_key k, g80_keystate st, int n, void *ud)
{
    (void)n; (void)ud;
    if (st != G80_PRESS) return;
    if (k == G80_KEY_BACK) { g80_back_unhandled(a); return; }
    if (k == G80_KEY_PUSH) retry(a);
}

static void on_tap(g80_app *a, int x, int y, void *ud)
{
    (void)x; (void)y; (void)ud;
    retry(a);
}

static void on_parked(g80_app *a, int parked, void *ud)
{
    (void)ud;
    lg("parked %d", parked);
    M.parked = parked;
    tick(a, NULL);
}

static void on_fg(g80_app *a, void *ud) { (void)ud; M.fg = 1; lg("fg"); tick(a, NULL); }

static void on_bg(g80_app *a, void *ud)
{
    (void)a; (void)ud;
    M.fg = 0;
    lg("bg");
    if (M.active && M.shown_cmd) { engine_send("hide"); M.shown_cmd = 0; }   /* SIGSTOP follows in 100 ms */
    video_show(0);
}

static void on_quit(g80_app *a, void *ud)
{
    (void)a; (void)ud;
    lg("quit");
    video_show(0);
    engine_stop();
    if (M.dpy) { XCloseDisplay(M.dpy); M.dpy = NULL; }   /* the launcher destroys the parent and with it our child */
    if (M.log) fclose(M.log);
    M.log = NULL;
}

int main(int argc, char **argv)
{
    memset(&M, 0, sizeof M);
    M.eng_in = -1;
    M.parked = -1;
    M.fg = 1;
    signal(SIGPIPE, SIG_IGN);
    M.a = g80_init(&argc, argv, "mirror");
    if (!M.a) return 1;
    snprintf(M.run_dir, sizeof M.run_dir, "%s", env_or("MIRROR_RUN_DIR", "/tmp/g80mirror"));
    char lp[512];
    if (g80_save_path(M.a, "mirror.log", lp, sizeof lp)) {
        struct stat sb;
        if (stat(lp, &sb) == 0 && sb.st_size > 256 * 1024) {
            char old[520];
            snprintf(old, sizeof old, "%s.old", lp);
            rename(lp, old);
        }
        M.log = fopen(lp, "a");
    }
    lg("Mirror starts (pid %d)", (int)getpid());
    M.no_crop = getenv("MIRROR_NO_CROP") != NULL;
    if (g80_save_path(M.a, "config.txt", lp, sizeof lp)) {
        char *c = g80_read_file(lp, 65536, NULL);
        if (c && strstr(c, "\nMIRROR_CROP=0")) M.no_crop = 1;
        free(c);
    }
    if (M.no_crop) lg("square pictures shown whole (MIRROR_CROP=0)");
    M.parked = g80_is_parked(M.a);
    video_init();
    g80_timer_add(M.a, 50, TICK_MS, 0, tick, NULL);
    g80_callbacks cb;
    memset(&cb, 0, sizeof cb);
    cb.on_draw = draw;
    cb.on_key = on_key;
    cb.on_tap = on_tap;
    cb.on_parked = on_parked;
    cb.on_fg = on_fg;
    cb.on_bg = on_bg;
    cb.on_quit = on_quit;
    int rc = g80_run(M.a, &cb, NULL);
    on_quit(M.a, NULL);
    return rc;
}
