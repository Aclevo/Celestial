/*
 * Celestial crash screen.
 *
 * This is /init of the dedicated kexec crash initrd. It runs as PID 1 in the
 * crash kernel after a kernel panic, extracts the panic message from the
 * crashed kernel's /proc/vmcore with makedumpfile, saves a log on a best-effort
 * basis to the installed system's @log subvolume, draws the same Celestial
 * crash screen as the userspace crash screen command (/usr/local/bin/
 * celestial-crash-screen) on /dev/fb0 and reboots after the countdown expires
 * or on R/Enter.
 *
 * The screen layout, palette, fonts, wording and keys match the userspace
 * crash screen: dark surface #14181d, Celestial blue #4040d9, the stop code
 * KERNEL_PANIC, the help-link QR code, D details, O Restart options, R restart
 * and Esc restart now on the main page (Esc goes back on subpages). The
 * kernel-specific countdown/progress bar and the saved log
 * status sit below the stop-code card and at the bottom left.
 *
 * It needs no shell, no udev, no systemd and no GPU driver beyond the
 * framebuffer.
 */
#define _GNU_SOURCE

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <linux/kd.h>
#include <linux/module.h>
#include <math.h>
#include <qrencode.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "crash-font.h"

#define LOGO_PATH "/usr/lib/celestial/crash/logo.ppm"
#define LOG_DIR "/var/log/celestial-crash"
#define DEFAULT_HELP_URL "https://github.com/Aclevo/Celestial/issues"
#define DOT "\xC2\xB7" /* UTF-8 middle dot */

/* Kept in .rodata so the binary strings carry the shared stop code. */
const char *kernel_stop_code = "KERNEL_PANIC";

struct rgb {
	uint8_t r, g, b;
};

/* Palette shared with the userspace crash screen and the recovery screen. */
static const struct rgb COL_BG = {20, 24, 29};
static const struct rgb COL_PANEL = {35, 42, 51};
static const struct rgb COL_BORDER = {51, 64, 78};
static const struct rgb COL_WHITE = {255, 255, 255};
static const struct rgb COL_BODY = {207, 216, 227};
static const struct rgb COL_MUTED = {147, 160, 174};
static const struct rgb COL_YELLOW = {242, 212, 76};
static const struct rgb COL_BLUE = {64, 64, 217};
static const struct rgb COL_BLUE_LIGHT = {92, 92, 238};
static const struct rgb COL_DETAIL_PANEL = {15, 19, 23};
static const struct rgb COL_DETAIL_TEXT = {215, 224, 234};
static const struct rgb COL_CAP_BLUE = {48, 48, 160};
static const struct rgb COL_SELECTED = {40, 48, 130};
static const struct rgb COL_BAR_TRACK = {35, 42, 51};
static const struct rgb COL_BAR_FILL = {92, 92, 238};

struct crash_info {
	char timestamp_iso[32];
	char timestamp_display[32];
	char timestamp_file[24];
	char stop_code[64];
	char kernel[96];
	char task[96];
	char reason[256];
	char hostname[128];
	char message[160];
	char help_url[512];
	char help_url_stop[600];
	char log_file[128];
	char log_path[320]; /* /var/log/celestial-crash/... or "no writable ..." */
	int log_saved;
	char *dmesg;
	size_t dmesg_len;
	char *details;
	int timeout;
};

struct screen {
	int w, h;
	uint8_t *px; /* RGB, row-major */
};

struct fbdev {
	int fd;
	int w, h, bpp, stride;
	struct fb_var_screeninfo var;
	struct fb_fix_screeninfo fix;
	uint8_t *mem;
	size_t maplen;
};

#define VIEW_MAIN 0
#define VIEW_DETAILS 1
#define VIEW_OPTIONS 2
#define RESTART_OPTION_COUNT 3

static const char *const restart_option_title[RESTART_OPTION_COUNT] = {
	"Restart userspace (Soft Reboot Low)",
	"Restart kernel (Soft Reboot High)",
	"Full restart",
};

static const char *const restart_option_detail[RESTART_OPTION_COUNT] = {
	"Restart systemd, all services and apps. The kernel, drivers and firmware stay loaded.",
	"Start the installed kernel and initrd again with kexec. Apps close; firmware stays loaded.",
	"Normal reboot. Apps, services, kernel and firmware all restart.",
};

struct ui_state {
	int view;
	int options_choice;
	int scroll;
	char options_message[256];
	int reboot_now;
	int power_off_now;
};

/* ---------------------------------------------------------------- helpers */

static void csay(const char *fmt, ...)
{
	va_list ap;
	char buf[512];
	int n;

	va_start(ap, fmt);
	n = snprintf(buf, sizeof(buf), "celestial-crash: ");
	if (n < 0)
		n = 0;
	vsnprintf(buf + n, sizeof(buf) - (size_t)n, fmt, ap);
	va_end(ap);
	n = (int)strlen(buf);
	if (n < (int)sizeof(buf) - 1) {
		buf[n++] = '\n';
		buf[n] = 0;
	}
	/* fd 1 is /dev/console (the serial console on the test VMs). */
	if (write(1, buf, (size_t)n) < 0) {
		/* Nothing useful to do if the console is gone. */
	}
}

static int64_t now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static char *read_file(const char *path, size_t *len_out)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	size_t cap = 65536, len = 0;
	char *buf;

	if (fd < 0)
		return NULL;
	buf = malloc(cap + 1);
	if (!buf) {
		close(fd);
		return NULL;
	}
	for (;;) {
		ssize_t n;

		if (len == cap) {
			char *nb;

			if (cap >= 32u * 1024 * 1024)
				break;
			cap *= 2;
			nb = realloc(buf, cap + 1);
			if (!nb) {
				free(buf);
				close(fd);
				return NULL;
			}
			buf = nb;
		}
		n = read(fd, buf + len, cap - len);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (n == 0)
			break;
		len += (size_t)n;
	}
	close(fd);
	buf[len] = 0;
	if (len_out)
		*len_out = len;
	return buf;
}

static void write_all(int fd, const char *buf, size_t len)
{
	size_t off = 0;

	while (off < len) {
		ssize_t n = write(fd, buf + off, len - off);

		if (n < 0) {
			if (errno == EINTR)
				continue;
			return;
		}
		if (n == 0)
			return;
		off += (size_t)n;
	}
}

static void trim_inplace(char *s)
{
	size_t len;
	char *p;

	if (!s)
		return;
	len = strlen(s);
	while (len > 0 && (s[len - 1] == '\n' || s[len - 1] == '\r' ||
			   s[len - 1] == ' ' || s[len - 1] == '\t'))
		s[--len] = 0;
	p = s;
	while (*p == ' ' || *p == '\t')
		p++;
	if (p != s)
		memmove(s, p, strlen(p) + 1);
}

static int cmdline_value(const char *cmdline, const char *key, char *out,
			 size_t outsz)
{
	size_t klen = strlen(key);
	const char *p = cmdline;

	while (p && *p) {
		const char *end;

		while (*p == ' ' || *p == '\t')
			p++;
		if (!*p)
			break;
		end = p;
		while (*end && *end != ' ' && *end != '\t')
			end++;
		if ((size_t)(end - p) > klen && strncmp(p, key, klen) == 0 &&
		    p[klen] == '=') {
			size_t vlen = (size_t)(end - p) - klen - 1;

			if (vlen >= outsz)
				vlen = outsz - 1;
			memcpy(out, p + klen + 1, vlen);
			out[vlen] = 0;
			return 1;
		}
		p = end;
	}
	return 0;
}

/* ------------------------------------------------------------- modules */

static int load_module_list(const char *listpath)
{
	size_t len;
	char *list = read_file(listpath, &len);
	int loaded[128] = {0};
	int last_err[128] = {0};
	char *paths[128];
	int n = 0, remaining, fails = 0;
	char *p;

	if (!list)
		return 0;
	p = list;
	while (*p && n < 128) {
		char *nl = strchr(p, '\n');
		char *line = p;

		if (nl) {
			*nl = 0;
			p = nl + 1;
		} else {
			p += strlen(p);
		}
		trim_inplace(line);
		if (*line)
			paths[n++] = line;
	}
	remaining = n;
	for (int pass = 0; pass < 10 && remaining > 0; pass++) {
		int progress = 0;

		for (int i = 0; i < n; i++) {
			char full[512];
			int fd, rc, e;

			if (loaded[i])
				continue;
			snprintf(full, sizeof(full), "/%s", paths[i]);
			fd = open(full, O_RDONLY | O_CLOEXEC);
			if (fd < 0) {
				loaded[i] = 1;
				remaining--;
				continue;
			}
			/* The modules in the initrd are .xz; let the stock kernel
			 * decompress them (CONFIG_MODULE_DECOMPRESS=y). */
			rc = (int)syscall(SYS_finit_module, fd, "",
					  MODULE_INIT_COMPRESSED_FILE);
			e = errno;
			close(fd);
			if (rc == 0 || e == EEXIST) {
				loaded[i] = 1;
				remaining--;
				progress = 1;
			} else {
				last_err[i] = e;
			}
		}
		if (!progress)
			break;
	}
	for (int i = 0; i < n; i++) {
		if (!loaded[i]) {
			fails++;
			csay("module %s failed: %s", paths[i],
			     strerror(last_err[i]));
		}
	}
	free(list);
	return fails;
}

/* ------------------------------------------------------------- canvas */

static void sput(struct screen *s, int x, int y, struct rgb c, uint8_t a)
{
	uint8_t *d;

	if (!s || !s->px || x < 0 || y < 0 || x >= s->w || y >= s->h || a == 0)
		return;
	d = &s->px[((size_t)y * (size_t)s->w + (size_t)x) * 3];
	if (a == 255) {
		d[0] = c.r;
		d[1] = c.g;
		d[2] = c.b;
		return;
	}
	{
		unsigned int ia = 255 - a;

		d[0] = (uint8_t)((c.r * a + d[0] * ia + 127) / 255);
		d[1] = (uint8_t)((c.g * a + d[1] * ia + 127) / 255);
		d[2] = (uint8_t)((c.b * a + d[2] * ia + 127) / 255);
	}
}

static void fill_rect(struct screen *s, int x, int y, int w, int h,
		      struct rgb c)
{
	int x0 = x < 0 ? 0 : x;
	int y0 = y < 0 ? 0 : y;
	int x1 = x + w > s->w ? s->w : x + w;
	int y1 = y + h > s->h ? s->h : y + h;

	for (int yy = y0; yy < y1; yy++)
		for (int xx = x0; xx < x1; xx++)
			sput(s, xx, yy, c, 255);
}

static int rr_inside(int x, int y, int x0, int y0, int x1, int y1, int r)
{
	int cx, cy, dx, dy;

	if (x < x0 || x > x1 || y < y0 || y > y1)
		return 0;
	cx = x < x0 + r ? x0 + r : (x > x1 - r ? x1 - r : -1);
	cy = y < y0 + r ? y0 + r : (y > y1 - r ? y1 - r : -1);
	if (cx < 0 || cy < 0)
		return 1;
	dx = x - cx;
	dy = y - cy;
	return dx * dx + dy * dy <= r * r;
}

static void fill_round_rect(struct screen *s, int x0, int y0, int x1, int y1,
			    int r, struct rgb c)
{
	if (x1 < x0 || y1 < y0)
		return;
	if (r < 0)
		r = 0;
	if (r * 2 > x1 - x0 + 1)
		r = (x1 - x0 + 1) / 2;
	if (r * 2 > y1 - y0 + 1)
		r = (y1 - y0 + 1) / 2;
	for (int y = y0; y <= y1; y++)
		for (int x = x0; x <= x1; x++)
			if (rr_inside(x, y, x0, y0, x1, y1, r))
				sput(s, x, y, c, 255);
}

static void draw_round_rect(struct screen *s, int x0, int y0, int x1, int y1,
			    int r, struct rgb fill, struct rgb outline, int width)
{
	if (width <= 0) {
		fill_round_rect(s, x0, y0, x1, y1, r, fill);
		return;
	}
	fill_round_rect(s, x0, y0, x1, y1, r, outline);
	if (x1 - x0 > 2 * width && y1 - y0 > 2 * width) {
		int nr = r - width;

		if (nr < 0)
			nr = 0;
		fill_round_rect(s, x0 + width, y0 + width, x1 - width,
				y1 - width, nr, fill);
	}
}

static void fill_ellipse(struct screen *s, double cx, double cy, double rx,
			 double ry, struct rgb c)
{
	int x0 = (int)floor(cx - rx - 1);
	int x1 = (int)ceil(cx + rx + 1);
	int y0 = (int)floor(cy - ry - 1);
	int y1 = (int)ceil(cy + ry + 1);

	for (int y = y0; y <= y1; y++) {
		for (int x = x0; x <= x1; x++) {
			double dx = (x + 0.5 - cx) / rx;
			double dy = (y + 0.5 - cy) / ry;

			if (dx * dx + dy * dy <= 1.0)
				sput(s, x, y, c, 255);
		}
	}
}

static void draw_ellipse_ring(struct screen *s, double cx, double cy,
			      double r, double thickness, struct rgb c)
{
	int x0 = (int)floor(cx - r - 1);
	int x1 = (int)ceil(cx + r + 1);
	int y0 = (int)floor(cy - r - 1);
	int y1 = (int)ceil(cy + r + 1);

	for (int y = y0; y <= y1; y++) {
		for (int x = x0; x <= x1; x++) {
			double dx = x + 0.5 - cx;
			double dy = y + 0.5 - cy;
			double d = sqrt(dx * dx + dy * dy);

			if (d <= r && d >= r - thickness)
				sput(s, x, y, c, 255);
		}
	}
}

static void draw_line_thick(struct screen *s, double x1, double y1,
			    double x2, double y2, double width, struct rgb c)
{
	double minx = fmin(x1, x2) - width - 1;
	double maxx = fmax(x1, x2) + width + 1;
	double miny = fmin(y1, y2) - width - 1;
	double maxy = fmax(y1, y2) + width + 1;
	double vx = x2 - x1, vy = y2 - y1;
	double len2 = vx * vx + vy * vy;
	double hw = width / 2.0;

	for (int y = (int)floor(miny); y <= (int)ceil(maxy); y++) {
		for (int x = (int)floor(minx); x <= (int)ceil(maxx); x++) {
			double px = x + 0.5 - x1, py = y + 0.5 - y1;
			double t = len2 > 0 ? (px * vx + py * vy) / len2 : 0;
			double dx, dy;

			if (t < 0)
				t = 0;
			else if (t > 1)
				t = 1;
			dx = px - t * vx;
			dy = py - t * vy;
			if (dx * dx + dy * dy <= hw * hw)
				sput(s, x, y, c, 255);
		}
	}
}

static void draw_arc_thick(struct screen *s, double cx, double cy, double rx,
			   double ry, double start, double end, double width,
			   struct rgb c)
{
	double prev_x = 0, prev_y = 0;
	int have_prev = 0;

	for (double a = start; a <= end + 0.001; a += 0.5) {
		double rad = a * M_PI / 180.0;
		double x = cx + rx * cos(rad);
		double y = cy + ry * sin(rad);

		if (have_prev)
			draw_line_thick(s, prev_x, prev_y, x, y, width, c);
		prev_x = x;
		prev_y = y;
		have_prev = 1;
	}
}

static unsigned int utf8_next(const char **pp)
{
	const unsigned char *p = (const unsigned char *)*pp;
	unsigned int c = *p;

	if (c == 0)
		return 0;
	if (c == 0xC2 && p[1] == 0xB7) {
		*pp += 2;
		return 0xB7;
	}
	(*pp)++;
	return c;
}

static const CrashGlyph *font_glyph(const CrashFont *f, unsigned int cp)
{
	unsigned short m = 0;

	if (cp < 128)
		m = f->map[cp];
	else if (cp == 0xB7)
		m = f->middot;
	if (!m || m > f->nglyphs)
		return NULL;
	return &f->glyphs[m - 1];
}

static double text_width_scaled(const CrashFont *f, double scale,
				const char *text)
{
	double w = 0;

	while (text && *text) {
		unsigned int cp = utf8_next(&text);
		const CrashGlyph *gl = font_glyph(f, cp);

		if (gl)
			w += gl->adv * scale;
		else
			w += 4 * scale;
	}
	return w;
}

static int draw_text_scaled(struct screen *s, const CrashFont *f, int x, int y,
			    double scale, const char *text, struct rgb c)
{
	int pen = x;

	while (text && *text) {
		unsigned int cp = utf8_next(&text);
		const CrashGlyph *gl = font_glyph(f, cp);

		if (!gl) {
			pen += (int)lround(4 * scale);
			continue;
		}
		if (gl->w && gl->h) {
			const unsigned char *bm = f->pixels + gl->off;
			int dw = (int)lround(gl->w * scale);
			int dh = (int)lround(gl->h * scale);
			int ox = (int)lround(gl->xoff * scale);
			int oy = (int)lround(gl->yoff * scale);

			if (dw < 1)
				dw = 1;
			if (dh < 1)
				dh = 1;
			for (int dy = 0; dy < dh; dy++) {
				int sy = (int)((dy + 0.5) / scale);

				if (sy >= gl->h)
					sy = gl->h - 1;
				for (int dx = 0; dx < dw; dx++) {
					int sx = (int)((dx + 0.5) / scale);
					unsigned char a;

					if (sx >= gl->w)
						sx = gl->w - 1;
					a = bm[sy * gl->w + sx];
					if (a)
						sput(s, pen + ox + dx,
						     y + oy + dy, c, a);
				}
			}
		}
		pen += (int)lround(gl->adv * scale);
	}
	return pen;
}

#define ALIGN_LEFT 0
#define ALIGN_CENTER 1
#define ALIGN_RIGHT 2
#define VALIGN_TOP 0
#define VALIGN_MIDDLE 1

static void draw_text_at(struct screen *s, const CrashFont *f, int x, int y,
			 double scale, const char *text, struct rgb c,
			 int halign, int valign)
{
	double w = text_width_scaled(f, scale, text);
	int dx = x, dy = y;

	if (halign == ALIGN_CENTER)
		dx = x - (int)lround(w / 2.0);
	else if (halign == ALIGN_RIGHT)
		dx = x - (int)lround(w);
	if (valign == VALIGN_MIDDLE)
		dy = y - (int)lround((f->line_height - 4) * scale / 2.0);
	draw_text_scaled(s, f, dx, dy, scale, text, c);
}

struct painter {
	struct screen *s;
	double scale;
	int ox, oy;
};

static struct painter make_painter(struct screen *s)
{
	struct painter p;
	double dw, dh;

	p.s = s;
	p.scale = fmin((double)s->w / 1280.0, (double)s->h / 800.0);
	if (p.scale <= 0)
		p.scale = 1.0;
	dw = 1280.0 * p.scale;
	dh = 800.0 * p.scale;
	p.ox = (int)((s->w - dw) / 2.0);
	p.oy = (int)((s->h - dh) / 2.0);
	return p;
}

static int pX(const struct painter *p, double v)
{
	return p->ox + (int)lround(v * p->scale);
}

static int pY(const struct painter *p, double v)
{
	return p->oy + (int)lround(v * p->scale);
}

static int pS(const struct painter *p, double v)
{
	int r = (int)lround(v * p->scale);

	return r < 1 ? 1 : r;
}

struct line_list {
	char **items;
	int count;
	int cap;
};

static void lines_free(struct line_list *l)
{
	for (int i = 0; i < l->count; i++)
		free(l->items[i]);
	free(l->items);
	l->items = NULL;
	l->count = 0;
	l->cap = 0;
}

static void lines_add(struct line_list *l, const char *s, size_t len)
{
	char *copy;

	if (l->count == l->cap) {
		int nc = l->cap ? l->cap * 2 : 16;
		char **ni = realloc(l->items, (size_t)nc * sizeof(*ni));

		if (!ni)
			return;
		l->items = ni;
		l->cap = nc;
	}
	copy = malloc(len + 1);
	if (!copy)
		return;
	memcpy(copy, s, len);
	copy[len] = 0;
	l->items[l->count++] = copy;
}

static void wrap_paragraph(const CrashFont *f, double scale, int maxw,
			   const char *start, size_t plen, struct line_list *out)
{
	const char *q = start, *end = start + plen;
	char current[1024];
	double curw = 0;
	int line_start = 1;

	current[0] = 0;
	if (plen == 0) {
		lines_add(out, "", 0);
		return;
	}
	while (q < end) {
		const char *ws;
		char word[1024];
		size_t wl;
		double sp, ww;

		while (q < end && (*q == ' ' || *q == '\t'))
			q++;
		if (q >= end)
			break;
		ws = q;
		while (q < end && *q != ' ' && *q != '\t')
			q++;
		wl = (size_t)(q - ws);
		if (wl > sizeof(word) - 1)
			wl = sizeof(word) - 1;
		memcpy(word, ws, wl);
		word[wl] = 0;
		sp = line_start ? 0 : text_width_scaled(f, scale, " ");
		ww = text_width_scaled(f, scale, word);
		if (!line_start && curw + sp + ww > maxw) {
			lines_add(out, current, strlen(current));
			current[0] = 0;
			curw = 0;
			line_start = 1;
			sp = 0;
		}
		if (line_start && ww > maxw) {
			/* A word wider than the line: split it by characters. */
			const char *wp = word;
			char part[1024];
			int pl = 0;
			double pw = 0;

			part[0] = 0;
			while (*wp) {
				const char *save = wp;
				unsigned int cp = utf8_next(&wp);
				char tmp[8];
				int tl = 0;
				double cw;

				if (cp < 0x80) {
					tmp[0] = (char)cp;
					tl = 1;
				} else if (cp == 0xB7) {
					tmp[0] = (char)0xC2;
					tmp[1] = (char)0xB7;
					tl = 2;
				} else {
					tmp[0] = '?';
					tl = 1;
				}
				tmp[tl] = 0;
				cw = text_width_scaled(f, scale, tmp);
				if (pl > 0 && pw + cw > maxw) {
					lines_add(out, part, (size_t)pl);
					pl = 0;
					pw = 0;
					part[0] = 0;
				}
				if (pl + tl < (int)sizeof(part) - 1) {
					memcpy(part + pl, tmp, (size_t)tl);
					pl += tl;
					part[pl] = 0;
					pw += cw;
				}
				(void)save;
			}
			if (pl > 0)
				lines_add(out, part, (size_t)pl);
			line_start = 1;
			curw = 0;
			current[0] = 0;
			continue;
		}
		if (line_start) {
			snprintf(current, sizeof(current), "%s", word);
			curw = ww;
			line_start = 0;
		} else {
			size_t cl = strlen(current);

			if (cl + 1 + strlen(word) < sizeof(current)) {
				current[cl] = ' ';
				current[cl + 1] = 0;
				strcat(current, word);
				curw += sp + ww;
			} else {
				lines_add(out, current, cl);
				snprintf(current, sizeof(current), "%s",
					 word);
				curw = ww;
			}
		}
	}
	if (!line_start && current[0])
		lines_add(out, current, strlen(current));
}

static void wrap_text_lines(const CrashFont *f, double scale, int maxw,
			    const char *text, struct line_list *out)
{
	const char *p = text ? text : "";

	if (!*p) {
		lines_add(out, "", 0);
		return;
	}
	for (;;) {
		const char *nl = strchr(p, '\n');
		size_t plen = nl ? (size_t)(nl - p) : strlen(p);

		wrap_paragraph(f, scale, maxw, p, plen, out);
		if (!nl)
			break;
		p = nl + 1;
	}
}

static int draw_logo(struct screen *s, const char *path, int x, int y,
		     int maxw)
{
	size_t len;
	char *buf = read_file(path, &len);
	char *p;
	long iw, ih, maxv;
	int dw, dh;

	if (!buf || len < 12)
		goto fail;
	if (buf[0] != 'P' || buf[1] != '6')
		goto fail;
	p = buf + 2;
	for (int field = 0; field < 3; field++) {
		long *dst = field == 0 ? &iw : field == 1 ? &ih : &maxv;

		for (;;) {
			while (*p == ' ' || *p == '\t' || *p == '\n' ||
			       *p == '\r')
				p++;
			if (*p == '#') {
				while (*p && *p != '\n')
					p++;
				continue;
			}
			break;
		}
		*dst = strtol(p, &p, 10);
	}
	if (iw <= 0 || ih <= 0 || maxv != 255)
		goto fail;
	/* PPM has exactly one whitespace character before the binary data. */
	if (*p == '\r' && p[1] == '\n')
		p += 2;
	else if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')
		p++;
	{
		size_t hdr = (size_t)(p - buf);
		size_t need = (size_t)iw * (size_t)ih * 3;

		if (hdr + need > len)
			goto fail;
		if (iw > maxw) {
			dw = maxw;
			dh = (int)(ih * maxw / iw);
		} else {
			dw = (int)iw;
			dh = (int)ih;
		}
		for (int dy = 0; dy < dh; dy++) {
			int sy = (int)((long)dy * ih / dh);

			for (int dx = 0; dx < dw; dx++) {
				int sx = (int)((long)dx * iw / dw);
				const unsigned char *src =
					(const unsigned char *)p +
					((size_t)sy * (size_t)iw + (size_t)sx) * 3;
				struct rgb c = {src[0], src[1], src[2]};

				sput(s, x + dx, y + dy, c, 255);
			}
		}
	}
	free(buf);
	return dh;
fail:
	free(buf);
	return 0;
}

static int draw_qr_box(struct screen *s, int x, int y, int box,
		       const char *text)
{
	QRcode *q = QRcode_encodeString(text, 0, QR_ECLEVEL_M, QR_MODE_8, 1);
	int n, mod, size, ox, oy;

	if (!q)
		return 0;
	n = q->width + 8; /* 4 module quiet zone on each side */
	mod = box / n;
	if (mod < 1)
		mod = 1;
	size = mod * n;
	if (size < box)
		size = box;
	fill_rect(s, x, y, size, size, COL_WHITE);
	ox = x + (size - q->width * mod) / 2;
	oy = y + (size - q->width * mod) / 2;
	for (int qy = 0; qy < q->width; qy++) {
		for (int qx = 0; qx < q->width; qx++) {
			if (!(q->data[qy * q->width + qx] & 1))
				continue;
			for (int dy = 0; dy < mod; dy++)
				for (int dx = 0; dx < mod; dx++)
					sput(s, ox + qx * mod + dx,
					     oy + qy * mod + dy, COL_BG,
					     255);
		}
	}
	QRcode_free(q);
	return size;
}

/* ------------------------------------------------------------- fbdev */

/* Put the VGA console in graphics mode so fbcon stops drawing its text
 * cursor over the crash screen. */
static void quiet_console(void)
{
	int fd = open("/dev/tty0", O_RDWR | O_CLOEXEC);

	if (fd >= 0) {
		if (ioctl(fd, KDSETMODE, KD_GRAPHICS) < 0) {
			/* No VGA console (efifb-only boot): nothing to hide. */
		}
		close(fd);
	}
}

static int fb_open(struct fbdev *fb)
{
	size_t maplen;

	memset(fb, 0, sizeof(*fb));
	fb->fd = -1;
	fb->fd = open("/dev/fb0", O_RDWR | O_CLOEXEC);
	if (fb->fd < 0)
		return -1;
	if (ioctl(fb->fd, FBIOGET_VSCREENINFO, &fb->var) < 0)
		goto fail;
	if (ioctl(fb->fd, FBIOGET_FSCREENINFO, &fb->fix) < 0)
		goto fail;
	fb->w = fb->var.xres ? (int)fb->var.xres : (int)fb->var.xres_virtual;
	fb->h = fb->var.yres ? (int)fb->var.yres : (int)fb->var.yres_virtual;
	fb->bpp = (int)fb->var.bits_per_pixel;
	fb->stride = (int)fb->fix.line_length;
	if (fb->w < 320 || fb->h < 200 || fb->w > 8192 || fb->h > 8192 ||
	    fb->bpp < 8 || fb->bpp > 32 || fb->stride < fb->w * fb->bpp / 8)
		goto fail;
	maplen = (size_t)fb->stride * (size_t)fb->h;
	if (fb->fix.smem_len && maplen > fb->fix.smem_len)
		maplen = fb->fix.smem_len;
	fb->mem = mmap(NULL, maplen, PROT_READ | PROT_WRITE, MAP_SHARED,
		       fb->fd, 0);
	if (fb->mem == MAP_FAILED) {
		fb->mem = NULL;
		goto fail;
	}
	fb->maplen = maplen;
	return 0;
fail:
	if (fb->fd >= 0)
		close(fb->fd);
	fb->fd = -1;
	return -1;
}

static void fb_close(struct fbdev *fb)
{
	if (fb->mem && fb->mem != MAP_FAILED)
		munmap(fb->mem, fb->maplen);
	if (fb->fd >= 0)
		close(fb->fd);
	fb->mem = NULL;
	fb->fd = -1;
}

static unsigned int pack_channel(unsigned int c, const struct fb_bitfield *f)
{
	if (f->length == 0)
		return 0;
	if (f->length < 8)
		c >>= (8 - f->length);
	else if (f->length > 8)
		c <<= (f->length - 8);
	return (c << f->offset);
}

static void fb_present(struct fbdev *fb, const struct screen *s)
{
	int w = fb->w < s->w ? fb->w : s->w;
	int h = fb->h < s->h ? fb->h : s->h;

	for (int y = 0; y < h; y++) {
		uint8_t *row = fb->mem + (size_t)y * (size_t)fb->stride;
		const uint8_t *src = s->px + (size_t)y * (size_t)s->w * 3;

		if (fb->bpp == 32) {
			uint32_t *d = (uint32_t *)row;

			for (int x = 0; x < w; x++) {
				const uint8_t *p = src + x * 3;

				d[x] = pack_channel(p[0], &fb->var.red) |
				       pack_channel(p[1], &fb->var.green) |
				       pack_channel(p[2], &fb->var.blue) |
				       pack_channel(255, &fb->var.transp);
			}
		} else if (fb->bpp == 16) {
			uint16_t *d = (uint16_t *)row;

			for (int x = 0; x < w; x++) {
				const uint8_t *p = src + x * 3;

				d[x] = (uint16_t)(
					pack_channel(p[0], &fb->var.red) |
					pack_channel(p[1], &fb->var.green) |
					pack_channel(p[2], &fb->var.blue));
			}
		} else if (fb->bpp == 24) {
			for (int x = 0; x < w; x++) {
				const uint8_t *p = src + x * 3;
				uint8_t *d = row + x * 3;

				d[0] = p[2];
				d[1] = p[1];
				d[2] = p[0];
			}
		} else {
			break;
		}
	}
}

/* ------------------------------------------------------------- panic info */

static void run_makedumpfile(void)
{
	pid_t pid;
	int status = 0;
	int done = 0;

	unlink("/tmp/dmesg");
	if (access("/proc/vmcore", F_OK) != 0)
		return;
	pid = fork();
	if (pid == 0) {
		int fd = open("/dev/null", O_WRONLY);

		if (fd >= 0) {
			dup2(fd, 0);
			dup2(fd, 1);
			dup2(fd, 2);
			if (fd > 2)
				close(fd);
		}
		execl("/usr/bin/makedumpfile", "makedumpfile", "--dump-dmesg",
		      "/proc/vmcore", "/tmp/dmesg", (char *)NULL);
		_exit(127);
	}
	if (pid < 0)
		return;
	for (int i = 0; i < 300; i++) {
		pid_t r = waitpid(pid, &status, WNOHANG);

		if (r == pid) {
			done = 1;
			break;
		}
		if (r < 0)
			break;
		usleep(100000);
	}
	if (!done) {
		kill(pid, SIGKILL);
		waitpid(pid, &status, 0);
	}
}

static int line_has(const char *line, size_t len, const char *needle,
		    const char **after)
{
	size_t nlen = strlen(needle);
	const char *h = memmem(line, len, needle, nlen);

	if (!h)
		return 0;
	if (after)
		*after = h + nlen;
	return 1;
}

static void copy_token(const char *p, const char *end, char *out, size_t outsz)
{
	const char *s = p;
	size_t n;

	while (s < end && (*s == ' ' || *s == '\t'))
		s++;
	n = 0;
	while (s + n < end && n + 1 < outsz && s[n] != ' ' && s[n] != '\t' &&
	       s[n] != '\n' && s[n] != '\r')
		n++;
	memcpy(out, s, n);
	out[n] = 0;
}

static void extract_panic(struct crash_info *ci)
{
	const char *dmesg = ci->dmesg ? ci->dmesg : "";
	size_t len = ci->dmesg_len;
	const char *p = dmesg;
	char comm[96] = "";
	char taskline[96] = "";
	struct utsname uts;

	ci->reason[0] = 0;
	ci->task[0] = 0;
	ci->kernel[0] = 0;
	while (p && (size_t)(p - dmesg) < len && *p) {
		const char *nl = memchr(p, '\n', len - (size_t)(p - dmesg));
		size_t ll = nl ? (size_t)(nl - p) : len - (size_t)(p - dmesg);
		const char *after = NULL;

		if (ll > 0 && p[ll - 1] == '\r')
			ll--;
		if (line_has(p, ll, "Kernel panic - not syncing: ", &after)) {
			const char *e = p + ll;
			char tmp[256];

			if (after < e) {
				size_t al = (size_t)(e - after);

				if (al >= sizeof(tmp))
					al = sizeof(tmp) - 1;
				memcpy(tmp, after, al);
				tmp[al] = 0;
				trim_inplace(tmp);
				if (tmp[0]) {
					snprintf(ci->reason,
						 sizeof(ci->reason), "%.255s",
						 tmp);
				}
			}
		}
		if (line_has(p, ll, "Comm: ", &after)) {
			char tok[96];

			copy_token(after, p + ll, tok, sizeof(tok));
			if (tok[0])
				snprintf(comm, sizeof(comm), "%s", tok);
		}
		if (line_has(p, ll, "task:", &after)) {
			char tok[96];

			copy_token(after, p + ll, tok, sizeof(tok));
			if (tok[0])
				snprintf(taskline, sizeof(taskline), "%s",
					 tok);
		}
		if (ll > 14 && strncmp(p, "Linux version ", 14) == 0) {
			char tok[96];

			copy_token(p + 14, p + ll, tok, sizeof(tok));
			if (tok[0])
				snprintf(ci->kernel, sizeof(ci->kernel), "%s",
					 tok);
		}
		p = nl ? nl + 1 : p + ll;
	}
	if (!ci->reason[0])
		snprintf(ci->reason, sizeof(ci->reason), "kernel panic");
	if (comm[0])
		snprintf(ci->task, sizeof(ci->task), "%s", comm);
	else if (taskline[0])
		snprintf(ci->task, sizeof(ci->task), "%s", taskline);
	else
		snprintf(ci->task, sizeof(ci->task), "unknown");
	if (uname(&uts) == 0 && !ci->kernel[0])
		snprintf(ci->kernel, sizeof(ci->kernel), "%s", uts.release);
	/* One stop-code vocabulary with the userspace crash screen. */
	snprintf(ci->stop_code, sizeof(ci->stop_code), "%s",
		 kernel_stop_code);
}

static int celestial_root(const char *root)
{
	char path[512];
	size_t len = 0;
	char *buf;

	if (!root || !*root)
		return 0;
	snprintf(path, sizeof(path), "%s/etc/celestial", root);
	{
		struct stat st;

		if (stat(path, &st) == 0 && S_ISDIR(st.st_mode))
			return 1;
	}
	snprintf(path, sizeof(path), "%s/etc/os-release", root);
	buf = read_file(path, &len);
	if (!buf)
		return 0;
	{
		int ok = strstr(buf, "ID=celestial") != NULL;

		free(buf);
		return ok;
	}
}

static int write_log_file(const char *path, const char *meta, size_t metalen,
			  const char *dmesg, size_t dmesg_len)
{
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);

	if (fd < 0)
		return -1;
	write_all(fd, meta, metalen);
	if (dmesg_len)
		write_all(fd, dmesg, dmesg_len);
	fsync(fd);
	close(fd);
	return 0;
}

static int block_name(const char *n)
{
	return strncmp(n, "sd", 2) == 0 || strncmp(n, "vd", 2) == 0 ||
	       strncmp(n, "hd", 2) == 0 || strncmp(n, "xvd", 3) == 0 ||
	       strncmp(n, "nvme", 4) == 0 || strncmp(n, "mmcblk", 6) == 0;
}

static int save_crash_log(struct crash_info *ci, const char *meta,
			  size_t metalen)
{
	DIR *d;
	struct dirent *de;
	char names[64][64];
	int count = 0;

	mkdir("/mnt", 0755);
	d = opendir("/dev");
	if (!d)
		return 0;
	while ((de = readdir(d)) != NULL && count < 64) {
		if (!block_name(de->d_name))
			continue;
		snprintf(names[count], sizeof(names[count]), "%.60s",
			 de->d_name);
		count++;
	}
	closedir(d);

	for (int i = 0; i < count; i++) {
		char dev[96];
		char dir[512];
		char path[640];

		snprintf(dev, sizeof(dev), "/dev/%.60s", names[i]);
		/* Installed Celestial: btrfs top level, @ and @log subvolumes. */
		if (mount(dev, "/mnt", "btrfs", 0, "subvolid=5") == 0) {
			int cel = celestial_root("/mnt/@");
			struct stat st;

			if (cel) {
				if (stat("/mnt/@log", &st) == 0 &&
				    S_ISDIR(st.st_mode)) {
					snprintf(dir, sizeof(dir),
						 "/mnt/@log/celestial-crash");
					mkdir("/mnt/@log/celestial-crash", 0755);
					snprintf(path, sizeof(path), "%s/%s",
						 dir, ci->log_file);
					if (write_log_file(path, meta, metalen,
							   ci->dmesg,
							   ci->dmesg_len) == 0) {
						snprintf(ci->log_path,
							 sizeof(ci->log_path),
							 LOG_DIR "/%s",
							 ci->log_file);
						ci->log_saved = 1;
						sync();
						umount("/mnt");
						return 1;
					}
				}
				snprintf(dir, sizeof(dir),
					 "/mnt/@/var/log/celestial-crash");
				mkdir("/mnt/@/var", 0755);
				mkdir("/mnt/@/var/log", 0755);
				mkdir(dir, 0755);
				snprintf(path, sizeof(path), "%s/%s", dir,
					 ci->log_file);
				if (write_log_file(path, meta, metalen,
						   ci->dmesg,
						   ci->dmesg_len) == 0) {
					snprintf(ci->log_path,
						 sizeof(ci->log_path),
						 LOG_DIR "/%s",
						 ci->log_file);
					ci->log_saved = 1;
					sync();
					umount("/mnt");
					return 1;
				}
			}
			umount("/mnt");
		}
		/* Fallback: an ext4 Celestial root. */
		if (mount(dev, "/mnt", "ext4", 0, NULL) == 0) {
			if (celestial_root("/mnt")) {
				snprintf(dir, sizeof(dir),
					 "/mnt/var/log/celestial-crash");
				mkdir("/mnt/var", 0755);
				mkdir("/mnt/var/log", 0755);
				mkdir(dir, 0755);
				snprintf(path, sizeof(path), "%s/%s", dir,
					 ci->log_file);
				if (write_log_file(path, meta, metalen,
						   ci->dmesg,
						   ci->dmesg_len) == 0) {
					snprintf(ci->log_path,
						 sizeof(ci->log_path),
						 LOG_DIR "/%s",
						 ci->log_file);
					ci->log_saved = 1;
					sync();
					umount("/mnt");
					return 1;
				}
			}
			umount("/mnt");
		}
	}
	return 0;
}

/* ------------------------------------------------------------- input */

struct infd {
	int fd;
	int serial;
	char path[96];
};

static struct infd infds[32];
static int ninfds;

static int have_path(const char *path)
{
	for (int i = 0; i < ninfds; i++)
		if (strcmp(infds[i].path, path) == 0)
			return 1;
	return 0;
}

static void add_infd(int fd, int serial, const char *path)
{
	if (fd < 0)
		return;
	if (ninfds < 32) {
		infds[ninfds].fd = fd;
		infds[ninfds].serial = serial;
		snprintf(infds[ninfds].path, sizeof(infds[ninfds].path),
			 "%.95s", path);
		ninfds++;
	} else {
		close(fd);
	}
}

static void scan_inputs(void)
{
	DIR *d = opendir("/dev/input");

	if (d) {
		struct dirent *de;

		while ((de = readdir(d)) != NULL) {
			char path[96];

			if (strncmp(de->d_name, "event", 5) != 0)
				continue;
			snprintf(path, sizeof(path), "/dev/input/%.64s",
				 de->d_name);
			if (have_path(path))
				continue;
			{
				int fd = open(path, O_RDONLY | O_NONBLOCK |
					      O_CLOEXEC);

				if (fd >= 0)
					add_infd(fd, 0, path);
			}
		}
		closedir(d);
	}
	if (!have_path("/dev/ttyS0")) {
		int fd = open("/dev/ttyS0",
			      O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);

		if (fd >= 0)
			add_infd(fd, 1, "/dev/ttyS0");
	}
}

#define KEY_P_KEY 25
#define KEY_PGUP 104
#define KEY_PGDN 109

/* Handles one key event (the same keys as the userspace crash screen). */
static int handle_key(int code, struct ui_state *ui)
{
	switch (ui->view) {
	case VIEW_MAIN:
		if (code == KEY_D || code == KEY_ENTER ||
		    code == KEY_KPENTER || code == KEY_F1 ||
		    code == KEY_SPACE) {
			ui->view = VIEW_DETAILS;
			ui->scroll = 0;
			return 1;
		}
		if (code == KEY_O) {
			ui->view = VIEW_OPTIONS;
			ui->options_choice = 0;
			ui->options_message[0] = 0;
			return 1;
		}
		if (code == KEY_R) {
			ui->reboot_now = 1;
			return 0;
		}
		if (code == KEY_ESC || code == KEY_Q) {
			/* Close the crash screen: reboot (there is no shell). */
			ui->reboot_now = 1;
			return 0;
		}
		break;
	case VIEW_DETAILS:
		if (code == KEY_D || code == KEY_ESC || code == KEY_ENTER ||
		    code == KEY_KPENTER || code == KEY_SPACE) {
			ui->view = VIEW_MAIN;
			return 1;
		}
		if (code == KEY_O) {
			ui->view = VIEW_OPTIONS;
			ui->options_choice = 0;
			ui->options_message[0] = 0;
			return 1;
		}
		if (code == KEY_R) {
			ui->reboot_now = 1;
			return 0;
		}
		if (code == KEY_Q) {
			ui->reboot_now = 1;
			return 0;
		}
		if (code == KEY_UP) {
			if (ui->scroll > 0)
				ui->scroll--;
			return 1;
		}
		if (code == KEY_DOWN) {
			ui->scroll++;
			return 1;
		}
		if (code == KEY_PGUP) {
			ui->scroll = ui->scroll > 12 ? ui->scroll - 12 : 0;
			return 1;
		}
		if (code == KEY_PGDN) {
			ui->scroll += 12;
			return 1;
		}
		break;
	case VIEW_OPTIONS:
		if (code == KEY_ESC) {
			ui->view = VIEW_MAIN;
			return 1;
		}
		if (code == KEY_UP) {
			ui->options_choice =
				(ui->options_choice + RESTART_OPTION_COUNT - 1) %
				RESTART_OPTION_COUNT;
			return 1;
		}
		if (code == KEY_DOWN) {
			ui->options_choice =
				(ui->options_choice + 1) %
				RESTART_OPTION_COUNT;
			return 1;
		}
		if (code == KEY_1 || code == KEY_2 || code == KEY_3) {
			ui->options_choice = code - KEY_1;
			return 1;
		}
		if (code == KEY_ENTER || code == KEY_KPENTER) {
			if (ui->options_choice == 2) {
				ui->reboot_now = 1;
				return 0;
			}
			snprintf(ui->options_message,
				 sizeof(ui->options_message),
				 "%s is not available from the kernel crash screen.",
				 restart_option_title[ui->options_choice]);
			return 1;
		}
		if (code == KEY_R) {
			ui->reboot_now = 1;
			return 0;
		}
		if (code == KEY_P_KEY) {
			ui->power_off_now = 1;
			return 0;
		}
		if (code == KEY_Q) {
			ui->reboot_now = 1;
			return 0;
		}
		break;
	default:
		break;
	}
	return 0;
}

static int poll_input(struct ui_state *ui)
{
	fd_set rfds;
	int maxfd = -1;
	int changed = 0;
	struct timeval tv;

	if (ninfds == 0) {
		usleep(100000);
		return 0;
	}
	FD_ZERO(&rfds);
	for (int i = 0; i < ninfds; i++) {
		FD_SET(infds[i].fd, &rfds);
		if (infds[i].fd > maxfd)
			maxfd = infds[i].fd;
	}
	tv.tv_sec = 0;
	tv.tv_usec = 100000;
	if (select(maxfd + 1, &rfds, NULL, NULL, &tv) <= 0)
		return 0;
	for (int i = 0; i < ninfds; i++) {
		if (!FD_ISSET(infds[i].fd, &rfds))
			continue;
		if (infds[i].serial) {
			char buf[32];
			ssize_t n = read(infds[i].fd, buf, sizeof(buf));

			for (ssize_t k = 0; k < n; k++) {
				int key = -1;

				if (buf[k] == ' ')
					key = KEY_SPACE;
				else if (buf[k] == '\r' || buf[k] == '\n')
					key = KEY_ENTER;
				else if (buf[k] == 'o' || buf[k] == 'O')
					key = KEY_O;
				else if (buf[k] == 'd' || buf[k] == 'D')
					key = KEY_D;
				else if (buf[k] == 'r' || buf[k] == 'R')
					key = KEY_R;
				else if (buf[k] == 'p' || buf[k] == 'P')
					key = KEY_P_KEY;
				else if (buf[k] == 'q' || buf[k] == 'Q')
					key = KEY_Q;
				else if (buf[k] == '1')
					key = KEY_1;
				else if (buf[k] == '2')
					key = KEY_2;
				else if (buf[k] == '3')
					key = KEY_3;
				else if (buf[k] == 27)
					key = KEY_ESC;
				if (key >= 0 && handle_key(key, ui))
					changed = 1;
			}
		} else {
			struct input_event evs[16];
			ssize_t n = read(infds[i].fd, evs, sizeof(evs));

			if (n <= 0)
				continue;
			for (size_t k = 0; k + sizeof(struct input_event) <=
					   (size_t)n;
			     k += sizeof(struct input_event)) {
				const struct input_event *ev =
					(const struct input_event *)
						((const char *)evs + k);

				if (ev->type == EV_KEY && ev->value == 1) {
					if (handle_key((int)ev->code, ui))
						changed = 1;
				}
			}
		}
	}
	return changed;
}

/* ------------------------------------------------------------- rendering */

static void draw_face(const struct painter *p)
{
	struct screen *s = p->s;
	int cx = pX(p, 176), cy = pY(p, 278);
	int rad = pS(p, 76);
	int eye_y = pY(p, 278 - 76 * 0.24);
	int eye_dx = (int)lround(76 * 0.38 * p->scale);
	int eye_r = pS(p, 76 * 0.11);
	double mouth_rx = 76 * 0.46 * p->scale;
	double mouth_ry = 76 * 0.37 * p->scale;
	double mouth_cy = cy + 76 * 0.35 * p->scale;

	fill_ellipse(s, cx + 0.5, cy + 0.5, rad, rad, COL_BLUE);
	draw_ellipse_ring(s, cx + 0.5, cy + 0.5, rad, 3 * p->scale,
			  COL_BLUE_LIGHT);
	for (int sign = -1; sign <= 1; sign += 2) {
		int ex = cx + sign * eye_dx;

		fill_ellipse(s, ex + 0.5, eye_y + 0.5, eye_r, eye_r,
			     COL_WHITE);
		{
			double x1 = ex - sign * 76 * 0.12 * p->scale;
			double x2 = ex + sign * 76 * 0.16 * p->scale;
			double y1 = (278 - 76 * 0.24 - 76 * 0.24) * p->scale +
				    p->oy;
			double y2 = (278 - 76 * 0.24 - 76 * 0.18) * p->scale +
				    p->oy;

			draw_line_thick(s, x1, y1, x2, y2,
					fmax(2.0, 4.0 * p->scale), COL_WHITE);
		}
	}
	draw_arc_thick(s, cx + 0.5, mouth_cy, mouth_rx, mouth_ry, 200, 340,
		       fmax(2.0, 7.0 * p->scale), COL_WHITE);
}

static void draw_key_button(const struct painter *p, double x, double y,
			    double w, double h, const char *key,
			    const char *label, struct rgb fill,
			    struct rgb outline, struct rgb text_color)
{
	struct screen *s = p->s;
	int bx = pX(p, x), by = pY(p, y);
	int ex = pX(p, x + w), ey = pY(p, y + h);
	int pad = pS(p, 12), cap_w = pS(p, 44);
	int cx0 = bx + pad, cx1 = cx0 + cap_w;
	int cy0 = by + pad, cy1 = ey - pad;
	struct rgb cap_fill = COL_BG;
	struct rgb key_color = COL_YELLOW;

	if (fill.r == COL_BLUE.r && fill.g == COL_BLUE.g &&
	    fill.b == COL_BLUE.b) {
		cap_fill = COL_CAP_BLUE;
		key_color = COL_WHITE;
	}
	draw_round_rect(s, bx, by, ex, ey, pS(p, 8), fill, outline,
			pS(p, 1));
	draw_round_rect(s, cx0, cy0, cx1, cy1, pS(p, 5), cap_fill, outline,
			pS(p, 1));
	draw_text_at(s, &crash_font_mono_bold15, (cx0 + cx1) / 2,
		     (cy0 + cy1) / 2, p->scale, key, key_color, ALIGN_CENTER,
		     VALIGN_MIDDLE);
	draw_text_at(s, &crash_font_bold16, cx1 + pS(p, 12), (by + ey) / 2,
		     p->scale, label, text_color, ALIGN_LEFT, VALIGN_MIDDLE);
}

static void render_main(struct screen *sc, struct crash_info *ci,
			const struct ui_state *ui, int remaining, int timeout,
			int elapsed)
{
	struct painter p = make_painter(sc);
	int bxx = pX(&p, 72), byy = pY(&p, 660);
	int bh = pS(&p, 64);
	char meta[256], line[1024];
	struct line_list lines = {0};
	int card_w = pX(&p, 860) - pX(&p, 292);
	int bar_w = card_w;
	int bar_fill;

	fill_rect(sc, 0, 0, sc->w, sc->h, COL_BG);
	fill_rect(sc, p.ox, p.oy, pS(&p, 1280), pS(&p, 6), COL_BLUE);

	draw_logo(sc, LOGO_PATH, pX(&p, 72), pY(&p, 44), pS(&p, 72));
	draw_text_scaled(sc, &crash_font_bold24, pX(&p, 160), pY(&p, 46),
			 p.scale, "Celestial Linux", COL_WHITE);
	draw_text_scaled(sc, &crash_font_regular13, pX(&p, 160), pY(&p, 78),
			 p.scale, "Crash screen", COL_MUTED);

	snprintf(meta, sizeof(meta), "%s  " DOT "  kernel %s", ci->hostname,
		 ci->kernel);
	draw_text_at(sc, &crash_font_regular12, pX(&p, 1208), pY(&p, 56),
		     p.scale, meta, COL_MUTED, ALIGN_RIGHT, VALIGN_TOP);

	draw_face(&p);

	draw_text_scaled(sc, &crash_font_bold38, pX(&p, 292), pY(&p, 196),
			 p.scale, "Celestial ran into a problem", COL_WHITE);

	wrap_text_lines(&crash_font_regular20, p.scale, pS(&p, 540),
			ci->message, &lines);
	for (int i = 0; i < lines.count && i < 3; i++)
		draw_text_scaled(sc, &crash_font_regular20, pX(&p, 292),
				 pY(&p, 268) + i * pS(&p, 29), p.scale,
				 lines.items[i], COL_BODY);
	lines_free(&lines);

	draw_round_rect(sc, pX(&p, 292), pY(&p, 360), pX(&p, 860),
			pY(&p, 548), pS(&p, 10), COL_PANEL, COL_BORDER,
			pS(&p, 1));
	draw_text_scaled(sc, &crash_font_bold12, pX(&p, 316), pY(&p, 378),
			 p.scale, "STOP CODE", COL_MUTED);
	draw_text_scaled(sc, &crash_font_mono_bold28, pX(&p, 316),
			 pY(&p, 400), p.scale, ci->stop_code, COL_YELLOW);

	wrap_text_lines(&crash_font_regular16, p.scale, pS(&p, 512),
			ci->reason, &lines);
	for (int i = 0; i < lines.count && i < 3; i++)
		draw_text_scaled(sc, &crash_font_regular16, pX(&p, 316),
				 pY(&p, 454) + i * pS(&p, 23), p.scale,
				 lines.items[i], COL_BODY);
	lines_free(&lines);

	/* Kernel-specific countdown and progress bar, in the same palette. */
	if (remaining == 1)
		snprintf(line, sizeof(line), "Restarting in 1 second");
	else
		snprintf(line, sizeof(line), "Restarting in %d seconds",
			 remaining);
	draw_text_scaled(sc, &crash_font_bold16, pX(&p, 292), pY(&p, 574),
			 p.scale, line, COL_WHITE);
	fill_rect(sc, pX(&p, 292), pY(&p, 604), bar_w, pS(&p, 8),
		  COL_BAR_TRACK);
	if (timeout <= 0)
		timeout = 1;
	bar_fill = (int)((long)bar_w * elapsed / timeout);
	if (bar_fill < 0)
		bar_fill = 0;
	if (bar_fill > bar_w)
		bar_fill = bar_w;
	if (bar_fill > 0)
		fill_rect(sc, pX(&p, 292), pY(&p, 604), bar_fill,
			  pS(&p, 8), COL_BAR_FILL);

	if (ci->log_saved)
		snprintf(line, sizeof(line), "Log saved: %s", ci->log_path);
	else
		snprintf(line, sizeof(line), "Log not saved: %s",
			 ci->log_path);
	draw_text_scaled(sc, &crash_font_mono13, pX(&p, 72), pY(&p, 746),
			 p.scale, line, COL_MUTED);

	/* Help QR card, same content as the userspace screen: HELP_URL?stop=CODE */
	draw_round_rect(sc, pX(&p, 920), pY(&p, 190), pX(&p, 1176),
			pY(&p, 446), pS(&p, 12), COL_WHITE, COL_WHITE, 0);
	draw_qr_box(sc, pX(&p, 930), pY(&p, 200),
		    pS(&p, 256) - 2 * pS(&p, 10), ci->help_url_stop);
	draw_text_scaled(sc, &crash_font_bold18, pX(&p, 920), pY(&p, 466),
			 p.scale, "Scan for help", COL_WHITE);
	wrap_text_lines(&crash_font_regular12, p.scale, pS(&p, 256),
			ci->help_url_stop, &lines);
	for (int i = 0; i < lines.count && i < 3; i++)
		draw_text_scaled(sc, &crash_font_regular12, pX(&p, 920),
				 pY(&p, 496) + i * pS(&p, 17), p.scale,
				 lines.items[i], COL_MUTED);
	lines_free(&lines);

	draw_key_button(&p, 72, 660, 230, 64, "D", "Show details", COL_PANEL,
			COL_BORDER, COL_WHITE);
	draw_key_button(&p, 314, 660, 250, 64, "O", "Restart options",
			COL_PANEL, COL_BORDER, COL_WHITE);
	draw_key_button(&p, 576, 660, 220, 64, "R", "Restart now", COL_BLUE,
			COL_BLUE_LIGHT, COL_WHITE);
	draw_key_button(&p, 808, 660, 210, 64, "Esc", "Restart now",
			COL_PANEL, COL_BORDER, COL_BODY);
	(void)bxx;
	(void)byy;
	(void)bh;
	draw_text_scaled(sc, &crash_font_regular13, pX(&p, 1038),
			 pY(&p, 668), p.scale, "Saved locally.", COL_MUTED);
	draw_text_scaled(sc, &crash_font_regular12, pX(&p, 1038),
			 pY(&p, 688), p.scale, "Nothing is uploaded.", COL_MUTED);
	(void)ui;
}

static void render_details(struct screen *sc, struct crash_info *ci,
			   struct ui_state *ui, int remaining)
{
	struct painter p = make_painter(sc);
	struct line_list lines = {0};
	char line[1024];
	int panel_x0 = pX(&p, 48), panel_y0 = pY(&p, 212);
	int panel_x1 = pX(&p, 1232), panel_y1 = pY(&p, 688);
	int text_x = pX(&p, 66);
	int text_y = pY(&p, 228);
	int line_h = pS(&p, 19);
	int max_lines = (panel_y1 - text_y) / line_h;
	int scroll;

	fill_rect(sc, 0, 0, sc->w, sc->h, COL_BG);
	fill_rect(sc, p.ox, p.oy, pS(&p, 1280), pS(&p, 6), COL_BLUE);

	draw_text_scaled(sc, &crash_font_bold34, pX(&p, 56), pY(&p, 40),
			 p.scale, "Crash details", COL_WHITE);
	draw_text_scaled(sc, &crash_font_mono_bold20, pX(&p, 56), pY(&p, 94),
			 p.scale, ci->stop_code, COL_YELLOW);
	wrap_text_lines(&crash_font_regular15, p.scale, pS(&p, 1130),
			ci->reason, &lines);
	for (int i = 0; i < lines.count && i < 2; i++)
		draw_text_scaled(sc, &crash_font_regular15, pX(&p, 56),
				 pY(&p, 128) + i * pS(&p, 21), p.scale,
				 lines.items[i], COL_BODY);
	lines_free(&lines);

	snprintf(line, sizeof(line), "Time %s   " DOT "   Kernel %s   " DOT
		 "   %s", ci->timestamp_display, ci->kernel, ci->hostname);
	draw_text_scaled(sc, &crash_font_regular12, pX(&p, 56), pY(&p, 180),
			 p.scale, line, COL_MUTED);

	draw_round_rect(sc, panel_x0, panel_y0, panel_x1, panel_y1,
			pS(&p, 8), COL_DETAIL_PANEL, COL_BORDER, pS(&p, 1));

	if (max_lines < 1)
		max_lines = 1;
	wrap_text_lines(&crash_font_mono13, p.scale,
			pX(&p, 1232) - pX(&p, 66) - pS(&p, 4),
			ci->details ? ci->details : "", &lines);
	scroll = ui->scroll;
	if (scroll < 0)
		scroll = 0;
	if (scroll > lines.count - max_lines)
		scroll = lines.count - max_lines;
	if (scroll < 0)
		scroll = 0;
	ui->scroll = scroll;
	for (int i = 0; i < max_lines && scroll + i < lines.count; i++)
		draw_text_scaled(sc, &crash_font_mono13, text_x,
				 text_y + i * line_h, p.scale,
				 lines.items[scroll + i], COL_DETAIL_TEXT);
	if (lines.count > max_lines) {
		int last = scroll + max_lines;

		if (last > lines.count)
			last = lines.count;
		snprintf(line, sizeof(line),
			 "lines %d-%d of %d  " DOT "  Up/Down to scroll",
			 scroll + 1, last, lines.count);
		draw_text_at(sc, &crash_font_regular12, pX(&p, 1232),
			     pY(&p, 186), p.scale, line, COL_MUTED,
			     ALIGN_RIGHT, VALIGN_TOP);
	}
	lines_free(&lines);

	draw_key_button(&p, 72, 712, 210, 56, "D", "Back", COL_PANEL,
			COL_BORDER, COL_WHITE);
	draw_key_button(&p, 292, 712, 250, 56, "O", "Restart options",
			COL_PANEL, COL_BORDER, COL_WHITE);
	draw_key_button(&p, 552, 712, 220, 56, "R", "Restart now", COL_BLUE,
			COL_BLUE_LIGHT, COL_WHITE);
	draw_key_button(&p, 782, 712, 210, 56, "Esc", "Close screen",
			COL_PANEL, COL_BORDER, COL_BODY);
	draw_text_at(sc, &crash_font_regular13, pX(&p, 1210), pY(&p, 740),
		     p.scale, "Up/Down scroll", COL_MUTED, ALIGN_RIGHT,
		     VALIGN_MIDDLE);
	if (remaining == 1)
		snprintf(line, sizeof(line), "Restarting in 1 second");
	else
		snprintf(line, sizeof(line), "Restarting in %d seconds",
			 remaining);
	draw_text_scaled(sc, &crash_font_regular12, pX(&p, 56), pY(&p, 784),
			 p.scale, line, COL_MUTED);
}

static void render_options(struct screen *sc, struct ui_state *ui,
			   int remaining)
{
	struct painter p = make_painter(sc);
	struct line_list lines = {0};
	char line[512];
	int y = 150;
	int choice = ui->options_choice;

	if (choice < 0 || choice >= RESTART_OPTION_COUNT)
		choice = 0;
	fill_rect(sc, 0, 0, sc->w, sc->h, COL_BG);
	fill_rect(sc, p.ox, p.oy, pS(&p, 1280), pS(&p, 6), COL_BLUE);

	draw_text_scaled(sc, &crash_font_bold34, pX(&p, 56), pY(&p, 40),
			 p.scale, "Restart options", COL_WHITE);
	draw_text_scaled(sc, &crash_font_regular16, pX(&p, 56), pY(&p, 94),
			 p.scale,
			 "Choose what to restart. Use Up and Down, then Enter. The normal restart is still R.",
			 COL_BODY);

	for (int i = 0; i < RESTART_OPTION_COUNT; i++) {
		int selected = i == choice;
		int row_h = 132;
		int ry = y;
		int rx0 = pX(&p, 56), rx1 = pX(&p, 1224);
		int rry0 = pY(&p, ry), rry1 = pY(&p, ry + row_h);
		struct rgb fill = selected ? COL_SELECTED : COL_PANEL;
		struct rgb outline = selected ? COL_YELLOW : COL_BORDER;
		int ncx0 = pX(&p, 80), ncx1 = pX(&p, 136);
		int ncy0 = pY(&p, ry + 26), ncy1 = pY(&p, ry + 82);
		char num[8];

		draw_round_rect(sc, rx0, rry0, rx1, rry1, pS(&p, 12), fill,
				outline, pS(&p, selected ? 2 : 1));
		draw_round_rect(sc, ncx0, ncy0, ncx1, ncy1, pS(&p, 8),
				selected ? COL_YELLOW : COL_BG, outline,
				pS(&p, 1));
		snprintf(num, sizeof(num), "%d", i + 1);
		draw_text_at(sc, &crash_font_mono_bold22, (ncx0 + ncx1) / 2,
			     (ncy0 + ncy1) / 2, p.scale, num,
			     selected ? COL_BG : COL_YELLOW, ALIGN_CENTER,
			     VALIGN_MIDDLE);
		draw_text_scaled(sc, &crash_font_bold22, pX(&p, 164),
				 pY(&p, ry + 34), p.scale,
				 restart_option_title[i],
				 selected ? COL_WHITE : COL_BODY);
		wrap_text_lines(&crash_font_regular16, p.scale, pS(&p, 1000),
				restart_option_detail[i], &lines);
		for (int k = 0; k < lines.count && k < 2; k++)
			draw_text_scaled(sc, &crash_font_regular16,
					 pX(&p, 164),
					 pY(&p, ry + 76) + k * pS(&p, 22),
					 p.scale, lines.items[k], COL_BODY);
		lines_free(&lines);
		y += row_h + 14;
	}
	if (ui->options_message[0]) {
		int my = y + 8;

		wrap_text_lines(&crash_font_bold16, p.scale, pS(&p, 1100),
				ui->options_message, &lines);
		for (int i = 0; i < lines.count && i < 3; i++)
			draw_text_scaled(sc, &crash_font_bold16, pX(&p, 56),
					 pY(&p, my) + i * pS(&p, 22),
					 p.scale, lines.items[i], COL_YELLOW);
		lines_free(&lines);
	}

	draw_key_button(&p, 56, 716, 210, 56, "Esc", "Back", COL_PANEL,
			COL_BORDER, COL_BODY);
	draw_key_button(&p, 286, 716, 250, 56, "Enter", "Restart", COL_BLUE,
			COL_BLUE_LIGHT, COL_WHITE);
	draw_text_at(sc, &crash_font_regular13, pX(&p, 1200), pY(&p, 744),
		     p.scale,
		     "1 2 3 choose  " DOT "  R normal restart  " DOT
		     "  P: Power off",
		     COL_MUTED, ALIGN_RIGHT, VALIGN_MIDDLE);
	if (remaining == 1)
		snprintf(line, sizeof(line), "Restarting in 1 second");
	else
		snprintf(line, sizeof(line), "Restarting in %d seconds",
			 remaining);
	draw_text_scaled(sc, &crash_font_regular12, pX(&p, 56), pY(&p, 784),
			 p.scale, line, COL_MUTED);
}

/* ------------------------------------------------------------- lifecycle */

static void do_reboot(void)
{
	csay("rebooting now");
	sync();
	for (int i = 0; i < 3; i++) {
		reboot(RB_AUTOBOOT);
		usleep(500000);
	}
	csay("reboot failed, powering off");
	reboot(RB_POWER_OFF);
	for (;;)
		pause();
}

static void do_poweroff(void)
{
	csay("powering off now");
	sync();
	for (int i = 0; i < 3; i++) {
		reboot(RB_POWER_OFF);
		usleep(500000);
	}
	csay("poweroff failed, rebooting");
	do_reboot();
}

static void serial_fallback(struct crash_info *ci)
{
	struct ui_state ui;
	int64_t start = now_ms();
	int last = -1;

	memset(&ui, 0, sizeof(ui));
	csay("no framebuffer; crash details on the serial console");
	csay("stop code: %s", ci->stop_code);
	csay("panic reason: %s", ci->reason);
	csay("task: %s  kernel: %s  time: %s", ci->task, ci->kernel,
	     ci->timestamp_display);
	csay("log: %s", ci->log_path);
	scan_inputs();
	for (;;) {
		int elapsed = (int)((now_ms() - start) / 1000);
		int remaining = ci->timeout - elapsed;

		if (remaining <= 0)
			do_reboot();
		if (remaining != last) {
			csay("restarting in %d s", remaining);
			last = remaining;
		}
		ui.reboot_now = 0;
		ui.power_off_now = 0;
		(void)poll_input(&ui);
		if (ui.reboot_now)
			do_reboot();
		if (ui.power_off_now)
			do_poweroff();
		scan_inputs();
	}
}

static char *build_details(struct crash_info *ci)
{
	const char *dmesg = ci->dmesg ? ci->dmesg : "";
	size_t start = 0, tail_len, header_len;
	char *out;
	const char *p;
	const int keep = 80;
	{
		int nl_count = 0;

		for (p = dmesg; *p; p++)
			if (*p == '\n')
				nl_count++;
		if (nl_count > keep) {
			int seen = 0;

			for (p = dmesg; *p; p++) {
				if (*p == '\n') {
					seen++;
					if (seen == nl_count - keep) {
						start = (size_t)(p - dmesg) + 1;
						break;
					}
				}
			}
		}
	}
	tail_len = strlen(dmesg + start);
	header_len = strlen("Celestial Linux crash details\n")
		     + 64 + strlen(ci->reason) + 256 + strlen(ci->task)
		     + strlen(ci->timestamp_display) + strlen(ci->kernel)
		     + strlen(ci->hostname) + strlen(ci->help_url_stop)
		     + strlen(ci->log_path) + 512;
	out = malloc(header_len + tail_len + 2);
	if (!out)
		return NULL;
	snprintf(out, header_len + tail_len + 2,
		 "Celestial Linux crash details\n"
		 "Stop code: %s\n"
		 "Reason: %s\n"
		 "Unit: (none)\n"
		 "Task: %s\n"
		 "Time: %s\n"
		 "Kernel: %s\n"
		 "Hostname: %s\n"
		 "Help: %s\n"
		 "Log: %s\n"
		 "\n"
		 "Panic log (tail):\n"
		 "%s",
		 ci->stop_code, ci->reason, ci->task,
		 ci->timestamp_display, ci->kernel, ci->hostname,
		 ci->help_url_stop,
		 ci->log_saved ? ci->log_path : "not saved",
		 dmesg + start);
	return out;
}

int main(void)
{
	struct crash_info ci;
	struct fbdev fb;
	char cmdline[4096] = "";
	size_t clen = 0;
	char *cbuf;
	time_t now;
	struct tm tm;
	int have_fb;
	struct screen sc;
	struct ui_state ui;
	int last_remaining = -1;
	int last_view = -1;
	int last_choice = -1;
	int last_scroll = -1;
	int64_t start;
	FILE *mf;
	size_t metalen;
	char *meta;

	memset(&ci, 0, sizeof(ci));
	memset(&ui, 0, sizeof(ui));
	mkdir("/proc", 0755);
	mkdir("/sys", 0755);
	mkdir("/dev", 0755);
	mkdir("/tmp", 01777);
	mkdir("/mnt", 0755);
	mount("devtmpfs", "/dev", "devtmpfs", 0, "mode=0755");
	mount("proc", "/proc", "proc", 0, NULL);
	mount("sysfs", "/sys", "sysfs", 0, NULL);
	csay("starting");

	cbuf = read_file("/proc/cmdline", &clen);
	if (cbuf) {
		snprintf(cmdline, sizeof(cmdline), "%s", cbuf);
		free(cbuf);
	}
	ci.timeout = 30;
	{
		char tmp[32];

		if (cmdline_value(cmdline, "celestial.crash_timeout", tmp,
				  sizeof(tmp))) {
			int v = atoi(tmp);

			if (v >= 5 && v <= 600)
				ci.timeout = v;
		}
	}
	snprintf(ci.hostname, sizeof(ci.hostname), "localhost");
	{
		char tmp[128];

		if (cmdline_value(cmdline, "celestial.hostname", tmp,
				  sizeof(tmp)) && tmp[0]) {
			snprintf(ci.hostname, sizeof(ci.hostname), "%s", tmp);
		} else {
			size_t hl;
			char *h = read_file("/proc/sys/kernel/hostname", &hl);

			if (h) {
				trim_inplace(h);
				if (h[0])
					snprintf(ci.hostname,
						 sizeof(ci.hostname), "%s", h);
				free(h);
			}
		}
	}
	snprintf(ci.message, sizeof(ci.message),
		 "The kernel stopped with a panic.");
	snprintf(ci.help_url, sizeof(ci.help_url), "%s", DEFAULT_HELP_URL);
	{
		char tmp[512];

		if (cmdline_value(cmdline, "celestial.help_url", tmp,
				  sizeof(tmp)) && tmp[0])
			snprintf(ci.help_url, sizeof(ci.help_url), "%s", tmp);
	}

	{
		int fails = load_module_list("/modules.base");

		if (fails > 0)
			csay("warning: %d modules failed to load", fails);
	}
	run_makedumpfile();
	ci.dmesg = read_file("/tmp/dmesg", &ci.dmesg_len);
	if (!ci.dmesg) {
		ci.dmesg = strdup("");
		ci.dmesg_len = 0;
	}
	extract_panic(&ci);
	snprintf(ci.help_url_stop, sizeof(ci.help_url_stop), "%s%cstop=%s",
		 ci.help_url, strchr(ci.help_url, '?') ? '&' : '?',
		 ci.stop_code);

	now = time(NULL);
	gmtime_r(&now, &tm);
	strftime(ci.timestamp_iso, sizeof(ci.timestamp_iso),
		 "%Y-%m-%dT%H:%M:%SZ", &tm);
	strftime(ci.timestamp_file, sizeof(ci.timestamp_file), "%Y%m%d-%H%M%S",
		 &tm);
	localtime_r(&now, &tm);
	strftime(ci.timestamp_display, sizeof(ci.timestamp_display),
		 "%Y-%m-%d %H:%M:%S", &tm);
	snprintf(ci.log_file, sizeof(ci.log_file), "crash-%s.log",
		 ci.timestamp_file);
	csay("stop code: %s (reason: %s, task: %s, kernel: %s)",
	     ci.stop_code, ci.reason, ci.task, ci.kernel);

	/* Build the metadata header; it goes at the top of the log file. */
	{
		char *buf = NULL;
		size_t sz = 0;

		mf = open_memstream(&buf, &sz);
		if (mf) {
			fprintf(mf, "Format: 1\n");
			fprintf(mf, "Timestamp: %s\n", ci.timestamp_iso);
			fprintf(mf, "Stop-Code: %s\n", ci.stop_code);
			fprintf(mf, "Kernel: %s\n", ci.kernel);
			fprintf(mf, "Task: %s\n", ci.task);
			fprintf(mf, "Panic-Reason: %s\n", ci.reason);
			fprintf(mf, "Hostname: %s\n", ci.hostname);
			fprintf(mf, "--- dmesg ---\n");
			fclose(mf);
		}
		meta = buf ? buf : strdup("Format: 1\n--- dmesg ---\n");
		metalen = buf ? sz : strlen(meta);
	}
	if (save_crash_log(&ci, meta, metalen)) {
		csay("log saved to %s", ci.log_path);
	} else {
		snprintf(ci.log_path, sizeof(ci.log_path),
			 "no writable Celestial filesystem");
		csay("log not saved (no writable Celestial filesystem)");
	}
	free(meta);
	ci.details = build_details(&ci);

	have_fb = (fb_open(&fb) == 0);
	if (have_fb)
		quiet_console();
	if (!have_fb) {
		int fails = load_module_list("/modules.drm");

		if (fails > 0)
			csay("warning: %d display modules failed to load",
			     fails);
		for (int i = 0; i < 25 && !have_fb; i++) {
			usleep(100000);
			have_fb = (fb_open(&fb) == 0);
		}
		if (have_fb)
			quiet_console();
	}
	if (!have_fb) {
		serial_fallback(&ci);
		return 0;
	}
	csay("framebuffer %dx%d %dbpp", fb.w, fb.h, fb.bpp);
	sc.w = fb.w;
	sc.h = fb.h;
	sc.px = malloc((size_t)sc.w * (size_t)sc.h * 3);
	if (!sc.px) {
		fb_close(&fb);
		serial_fallback(&ci);
		return 0;
	}
	scan_inputs();
	start = now_ms();
	ui.view = VIEW_MAIN;
	csay("crash screen up, reboot in %d s", ci.timeout);
	for (;;) {
		int elapsed = (int)((now_ms() - start) / 1000);
		int remaining = ci.timeout - elapsed;
		int dirty = 0;
		int prev_view = ui.view;

		if (remaining <= 0)
			do_reboot();
		ui.reboot_now = 0;
		ui.power_off_now = 0;
		if (poll_input(&ui))
			dirty = 1;
		if (ui.view != prev_view) {
			if (ui.view == VIEW_DETAILS)
				csay("details view");
			else if (ui.view == VIEW_OPTIONS)
				csay("restart options view");
			else
				csay("main view");
		}
		if (ui.reboot_now) {
			csay("restart key pressed");
			do_reboot();
		}
		if (ui.power_off_now) {
			csay("power off selected");
			do_poweroff();
		}
		if (remaining != last_remaining || dirty ||
		    ui.view != last_view ||
		    ui.options_choice != last_choice ||
		    ui.scroll != last_scroll) {
			if (ui.view == VIEW_DETAILS)
				render_details(&sc, &ci, &ui, remaining);
			else if (ui.view == VIEW_OPTIONS)
				render_options(&sc, &ui, remaining);
			else
				render_main(&sc, &ci, &ui, remaining,
					    ci.timeout, elapsed);
			fb_present(&fb, &sc);
			last_remaining = remaining;
			last_view = ui.view;
			last_choice = ui.options_choice;
			last_scroll = ui.scroll;
		}
		scan_inputs();
	}
}
