/*
 * Celestial crash screen.
 *
 * This is /init of the dedicated kexec crash initrd. It runs as PID 1 in the
 * crash kernel after a kernel panic, extracts the panic message from the
 * crashed kernel's /proc/vmcore with makedumpfile, saves a log on a best-effort
 * basis to the installed system's @log subvolume, draws a full-screen Celestial
 * crash screen on /dev/fb0 (efifb/vesafb built in, or bochs/virtio DRM loaded
 * from the initrd) and reboots after the countdown expires or on Enter.
 * O opens the keyboard Restart options page: Full restart (normal boot) and
 * Power off. Userspace soft reboot and kexec kernel restart need the running
 * system (systemd and /usr/libexec/celestial-restart-helper), which the panic
 * crash kernel does not have; the page says so.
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

#define BG_R 10
#define BG_G 42
#define BG_B 102
#define FG_R 245
#define FG_G 248
#define FG_B 255
#define DIM_R 170
#define DIM_G 190
#define DIM_B 225
#define LOGO_PATH "/usr/lib/celestial/crash/logo.ppm"
#define LOG_DIR "/var/log/celestial-crash"

struct crash_info {
	char timestamp_iso[32];
	char timestamp_file[24];
	char stop_code[64];
	char kernel[96];
	char task[96];
	char reason[256];
	char hostname[128];
	char log_file[128];
	char log_path[320]; /* /var/log/celestial-crash/... or "not saved: ..." */
	int log_saved;
	char *dmesg;
	size_t dmesg_len;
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
#define RESTART_OPTION_COUNT 2

static const char *const restart_option_title[RESTART_OPTION_COUNT] = {
	"Full restart (normal boot)",
	"Power off",
};

static const char *const restart_option_detail[RESTART_OPTION_COUNT] = {
	"Restart the whole computer normally. Everything starts again.",
	"Turn the computer off.",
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

static void sput(struct screen *s, int x, int y, uint8_t r, uint8_t g,
		 uint8_t b, uint8_t a)
{
	uint8_t *d;

	if (!s || !s->px || x < 0 || y < 0 || x >= s->w || y >= s->h || a == 0)
		return;
	d = &s->px[((size_t)y * (size_t)s->w + (size_t)x) * 3];
	if (a == 255) {
		d[0] = r;
		d[1] = g;
		d[2] = b;
		return;
	}
	{
		unsigned int ia = 255 - a;

		d[0] = (uint8_t)((r * a + d[0] * ia + 127) / 255);
		d[1] = (uint8_t)((g * a + d[1] * ia + 127) / 255);
		d[2] = (uint8_t)((b * a + d[2] * ia + 127) / 255);
	}
}

static void fill_rect(struct screen *s, int x, int y, int w, int h,
		      uint8_t r, uint8_t g, uint8_t b)
{
	int x0 = x < 0 ? 0 : x;
	int y0 = y < 0 ? 0 : y;
	int x1 = x + w > s->w ? s->w : x + w;
	int y1 = y + h > s->h ? s->h : y + h;

	for (int yy = y0; yy < y1; yy++)
		for (int xx = x0; xx < x1; xx++)
			sput(s, xx, yy, r, g, b, 255);
}

static int text_width(const CrashFont *f, const char *text, int scale)
{
	int w = 0;

	for (; *text; text++) {
		unsigned char ch = (unsigned char)*text;
		unsigned short m;

		if (ch >= 128)
			ch = '?';
		if (ch < 32)
			ch = ' ';
		m = f->map[ch];
		if (m) {
			const CrashGlyph *gl = &f->glyphs[m - 1];
			w += gl->adv * scale;
		} else {
			w += 4 * scale;
		}
	}
	return w;
}

static int draw_text(struct screen *s, const CrashFont *f, int x, int y,
		     int scale, const char *text, uint8_t r, uint8_t g,
		     uint8_t b)
{
	int pen = x;

	for (; *text; text++) {
		unsigned char ch = (unsigned char)*text;
		unsigned short m;
		const CrashGlyph *gl;
		const unsigned char *bm;

		if (ch >= 128)
			ch = '?';
		if (ch < 32)
			ch = ' ';
		m = f->map[ch];
		if (!m) {
			pen += 4 * scale;
			continue;
		}
		gl = &f->glyphs[m - 1];
		bm = f->pixels + gl->off;
		for (int gy = 0; gy < gl->h; gy++) {
			for (int gx = 0; gx < gl->w; gx++) {
				unsigned char a = bm[gy * gl->w + gx];
				int px0, py0;

				if (!a)
					continue;
				px0 = pen + gl->xoff * scale + gx * scale;
				py0 = y + gl->yoff * scale + gy * scale;
				for (int sy = 0; sy < scale; sy++)
					for (int sx = 0; sx < scale; sx++)
						sput(s, px0 + sx, py0 + sy,
						     r, g, b, a);
			}
		}
		pen += gl->adv * scale;
	}
	return pen;
}

static int wrap_text(struct screen *s, const CrashFont *f, int x, int y,
		     int maxw, int scale, int linegap, const char *text,
		     uint8_t r, uint8_t g, uint8_t b, int maxlines)
{
	int cur_y = y;
	int pen_x = x;
	int line_start = 1;
	int lines = 0;
	const char *p = text;

	while (*p && lines < maxlines) {
		const char *ws;
		int wl, sp, ww;
		char word[220];

		while (*p == ' ' || *p == '\t' || *p == '\n')
			p++;
		if (!*p)
			break;
		ws = p;
		while (*p && *p != ' ' && *p != '\t' && *p != '\n')
			p++;
		wl = (int)(p - ws);
		if (wl > (int)sizeof(word) - 1)
			wl = (int)sizeof(word) - 1;
		memcpy(word, ws, (size_t)wl);
		word[wl] = 0;
		sp = line_start ? 0 : text_width(f, " ", scale);
		ww = text_width(f, word, scale);
		if (!line_start && (pen_x - x) + sp + ww > maxw) {
			cur_y += f->line_height * scale + linegap;
			lines++;
			if (lines >= maxlines)
				break;
			pen_x = x;
			line_start = 1;
			sp = 0;
		}
		if (!line_start)
			pen_x += sp;
		pen_x = draw_text(s, f, pen_x, cur_y, scale, word, r, g, b);
		line_start = 0;
	}
	return cur_y + f->line_height * scale;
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

				sput(s, x + dx, y + dy, src[0], src[1], src[2],
				     255);
			}
		}
	}
	free(buf);
	return dh;
fail:
	free(buf);
	return 0;
}

static int draw_qr(struct screen *s, int x, int y, int box, const char *text)
{
	QRcode *q = QRcode_encodeString(text, 0, QR_ECLEVEL_M, QR_MODE_8, 1);
	int n, mod, size, ox, oy;

	if (!q)
		return 0;
	n = q->width + 8; /* 4 module quiet zone on each side */
	mod = box / n;
	if (mod < 2)
		mod = 2;
	size = mod * n;
	if (size < box)
		size = box;
	fill_rect(s, x, y, size, size, 255, 255, 255);
	ox = x + (size - q->width * mod) / 2;
	oy = y + (size - q->width * mod) / 2;
	for (int qy = 0; qy < q->width; qy++) {
		for (int qx = 0; qx < q->width; qx++) {
			if (!(q->data[qy * q->width + qx] & 1))
				continue;
			for (int dy = 0; dy < mod; dy++)
				for (int dx = 0; dx < mod; dx++)
					sput(s, ox + qx * mod + dx,
					     oy + qy * mod + dy, 0, 0, 0, 255);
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

	memset(ci->stop_code, 0, sizeof(ci->stop_code));
	{
		char tmp[64];
		int j = 0, last_us = 0;
		const char *src = ci->reason;

		for (const char *q = src; *q && j < 52; q++) {
			unsigned char c = (unsigned char)*q;

			if (isalnum(c)) {
				tmp[j++] = (char)toupper(c);
				last_us = 0;
			} else if (!last_us && j > 0) {
				tmp[j++] = '_';
				last_us = 1;
			}
		}
		while (j > 0 && tmp[j - 1] == '_')
			j--;
		if (j == 0) {
			strcpy(tmp, "PANIC");
			j = 5;
		}
		if (j > 36) {
			j = 36;
			while (j > 0 && tmp[j - 1] == '_')
				j--;
			tmp[j] = 0;
		} else {
			tmp[j] = 0;
		}
		snprintf(ci->stop_code, sizeof(ci->stop_code),
			 "CELESTIAL_%s", tmp);
	}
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
						 LOG_DIR "/%s", ci->log_file);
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
						 LOG_DIR "/%s", ci->log_file);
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

/* Handles one key event. Returns 1 if the view changed, sets reboot or
 * power_off. O opens the Restart options page, Esc goes back, Up/Down selects
 * and Enter runs the selected choice. */
static int handle_key(int code, int *view, int *options_choice,
		      int *reboot_now, int *power_off_now)
{
	switch (*view) {
	case VIEW_MAIN:
		if (code == KEY_SPACE) {
			*view = VIEW_DETAILS;
			return 1;
		}
		if (code == KEY_O) {
			*view = VIEW_OPTIONS;
			*options_choice = 0;
			return 1;
		}
		if (code == KEY_ENTER || code == KEY_KPENTER) {
			*reboot_now = 1;
			return 0;
		}
		break;
	case VIEW_DETAILS:
		if (code == KEY_SPACE || code == KEY_ESC) {
			*view = VIEW_MAIN;
			return 1;
		}
		if (code == KEY_O) {
			*view = VIEW_OPTIONS;
			*options_choice = 0;
			return 1;
		}
		if (code == KEY_ENTER || code == KEY_KPENTER) {
			*reboot_now = 1;
			return 0;
		}
		break;
	case VIEW_OPTIONS:
		if (code == KEY_ESC) {
			*view = VIEW_MAIN;
			return 1;
		}
		if (code == KEY_UP) {
			*options_choice = (*options_choice +
					   RESTART_OPTION_COUNT - 1) %
					  RESTART_OPTION_COUNT;
			return 1;
		}
		if (code == KEY_DOWN) {
			*options_choice = (*options_choice + 1) %
					  RESTART_OPTION_COUNT;
			return 1;
		}
		if (code == KEY_1) {
			*options_choice = 0;
			return 1;
		}
		if (code == KEY_2) {
			*options_choice = 1;
			return 1;
		}
		if (code == KEY_ENTER || code == KEY_KPENTER) {
			if (*options_choice == 0)
				*reboot_now = 1;
			else
				*power_off_now = 1;
			return 0;
		}
		break;
	default:
		break;
	}
	return 0;
}

static int poll_input(int *view, int *options_choice, int *reboot_now,
		      int *power_off_now)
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
				else if (buf[k] == '1')
					key = KEY_1;
				else if (buf[k] == '2')
					key = KEY_2;
				else if (buf[k] == 27)
					key = KEY_ESC;
				if (key >= 0 &&
				    handle_key(key, view, options_choice,
					       reboot_now, power_off_now))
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
					(const struct input_event *)((const char *)evs + k);

				if (ev->type == EV_KEY && ev->value == 1) {
					if (handle_key((int)ev->code, view,
						       options_choice,
						       reboot_now,
						       power_off_now))
						changed = 1;
				}
			}
		}
	}
	return changed;
}

/* ------------------------------------------------------------- rendering */

static int draw_progress(struct screen *s, int x, int y, int w, int elapsed,
			 int timeout)
{
	int h = 10;
	int fill;

	if (w < 10)
		w = 10;
	fill_rect(s, x, y, w, h, 28, 64, 138);
	if (timeout <= 0)
		timeout = 1;
	fill = (int)((long)w * elapsed / timeout);
	if (fill < 0)
		fill = 0;
	if (fill > w)
		fill = w;
	if (fill > 0)
		fill_rect(s, x, y, fill, h, 245, 248, 255);
	return y + h;
}

static void render_details(struct screen *sc, struct crash_info *ci,
			   int remaining, int timeout)
{
	int w = sc->w, h = sc->h;
	int mx = w / 20;
	int y;
	int maxw = w - 2 * mx;

	if (mx < 36)
		mx = 36;
	if (mx > 110)
		mx = 110;
	maxw = w - 2 * mx;
	fill_rect(sc, 0, 0, w, h, BG_R, BG_G, BG_B);
	y = h / 20;
	if (y < 28)
		y = 28;
	draw_text(sc, &crash_font_title, mx, y, 1,
		  "Celestial crash details", FG_R, FG_G, FG_B);
	y += crash_font_title.line_height + 12;
	{
		char line[512];

		snprintf(line, sizeof(line), "Stop code: %s", ci->stop_code);
		y = wrap_text(sc, &crash_font_bold, mx, y, maxw, 1, 2, line,
			      FG_R, FG_G, FG_B, 2);
	}
	{
		char line[512];

		snprintf(line, sizeof(line), "Panic reason: %s", ci->reason);
		y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2, line,
			      DIM_R, DIM_G, DIM_B, 2);
		snprintf(line, sizeof(line), "Task: %s   |   Kernel: %s",
			 ci->task, ci->kernel);
		y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2, line,
			      DIM_R, DIM_G, DIM_B, 2);
		snprintf(line, sizeof(line), "Time: %s   |   Host: %s",
			 ci->timestamp_iso, ci->hostname);
		y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2, line,
			      DIM_R, DIM_G, DIM_B, 2);
		snprintf(line, sizeof(line), "Log: %s", ci->log_path);
		y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2, line,
			      DIM_R, DIM_G, DIM_B, 2);
	}
	y += 8;
	fill_rect(sc, mx, y, maxw, 1, 70, 110, 190);
	y += 12;
	draw_text(sc, &crash_font_bold, mx, y, 1, "Panic log (tail):",
		  FG_R, FG_G, FG_B);
	y += crash_font_bold.line_height + 6;
	{
		int bottom = h - 70;
		int lh = crash_font_mono.line_height + 1;
		int avail = bottom - y;
		int nlines = avail > 0 ? avail / lh : 0;
		int cols = maxw / 9;
		int total = 0;
		int start = 0;
		const char *p = ci->dmesg;

		/* Count lines in the dmesg copy. */
		if (ci->dmesg) {
			while (*p) {
				if (*p == '\n')
					total++;
				p++;
			}
			if (ci->dmesg_len && ci->dmesg[ci->dmesg_len - 1] != '\n')
				total++;
		}
		if (total > nlines)
			start = total - nlines;
		if (ci->dmesg && nlines > 0 && cols > 4) {
			int idx = 0;
			p = ci->dmesg;
			while (*p && y + lh <= bottom) {
				const char *nl = strchr(p, '\n');
				size_t ll = nl ? (size_t)(nl - p) : strlen(p);
				char buf[220];
				size_t use = ll;

				if (idx >= start) {
					if ((int)use > cols)
						use = (size_t)cols;
					if (use > sizeof(buf) - 1)
						use = sizeof(buf) - 1;
					memcpy(buf, p, use);
					buf[use] = 0;
					draw_text(sc, &crash_font_mono, mx, y,
						  1, buf, DIM_R, DIM_G,
						  DIM_B);
					y += lh;
				}
				idx++;
				p = nl ? nl + 1 : p + ll;
			}
			if (total == 0) {
				draw_text(sc, &crash_font_mono, mx, y, 1,
					  "(no panic log available)",
					  DIM_R, DIM_G, DIM_B);
			}
		} else {
			draw_text(sc, &crash_font_mono, mx, y, 1,
				  "(no panic log available)", DIM_R, DIM_G,
				  DIM_B);
		}
	}
	{
		char hint[256];

		snprintf(hint, sizeof(hint),
			 "Space: back  -  O: restart options  -  Enter: restart now  -  Restarting in %d s",
			 remaining);
		draw_text(sc, &crash_font_body, mx, h - 58, 1, hint, FG_R,
			  FG_G, FG_B);
	}
	(void)timeout;
}

static void render_options(struct screen *sc, int remaining, int choice)
{
	int w = sc->w, h = sc->h;
	int mx = w / 20;
	int y;
	int maxw;

	if (mx < 36)
		mx = 36;
	if (mx > 110)
		mx = 110;
	maxw = w - 2 * mx;
	fill_rect(sc, 0, 0, w, h, BG_R, BG_G, BG_B);
	y = h / 20;
	if (y < 24)
		y = 24;
	draw_text(sc, &crash_font_title, mx, y, 1, "Restart options",
		  FG_R, FG_G, FG_B);
	y += crash_font_title.line_height + 8;
	y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2,
		      "Choose what to do now. Up and Down select; Enter runs the choice. Esc goes back.",
		      DIM_R, DIM_G, DIM_B, 2);
	y += 14;
	for (int i = 0; i < RESTART_OPTION_COUNT; i++) {
		int row_h = 112;
		int selected = i == choice;
		uint8_t bg_r = selected ? 34 : 18;
		uint8_t bg_g = selected ? 82 : 58;
		uint8_t bg_b = selected ? 170 : 126;
		int tx = mx + 76;
		int ty;

		fill_rect(sc, mx, y, maxw, row_h, bg_r, bg_g, bg_b);
		if (selected) {
			fill_rect(sc, mx, y, maxw, 3, 245, 248, 255);
			fill_rect(sc, mx, y + row_h - 3, maxw, 3,
				  245, 248, 255);
		}
		fill_rect(sc, mx + 16, y + 28, 48, 48,
			  selected ? 242 : 18,
			  selected ? 212 : 58,
			  selected ? 76 : 126);
		{
			char num[8];

			snprintf(num, sizeof(num), "%d", i + 1);
			draw_text(sc, &crash_font_bold, mx + 30, y + 40, 1,
				  num, selected ? BG_R : FG_R,
				  selected ? BG_G : FG_G,
				  selected ? BG_B : FG_B);
		}
		ty = y + 20;
		draw_text(sc, &crash_font_bold, tx, ty, 1,
			  restart_option_title[i], FG_R, FG_G, FG_B);
		ty += crash_font_bold.line_height + 8;
		wrap_text(sc, &crash_font_body, tx, ty, maxw - 100, 1, 2,
			  restart_option_detail[i], DIM_R, DIM_G, DIM_B, 2);
		y += row_h + 14;
	}
	y += 6;
	wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2,
		  "Userspace and kernel restart need the running Celestial system and the restart helper; they are not available from the kernel crash screen.",
		  DIM_R, DIM_G, DIM_B, 3);
	{
		char hint[256];

		snprintf(hint, sizeof(hint),
			 "Up/Down: select  -  Enter: run  -  Esc: back  -  Restarting in %d s",
			 remaining);
		draw_text(sc, &crash_font_body, mx, h - 58, 1, hint, FG_R,
			  FG_G, FG_B);
	}
}

static void render_main(struct screen *sc, struct crash_info *ci,
			int remaining, int timeout, int elapsed)
{
	int w = sc->w, h = sc->h;
	int mx = w / 20;
	int qrbox, maxw, y, qr_y;
	int logow;

	if (mx < 36)
		mx = 36;
	if (mx > 110)
		mx = 110;
	qrbox = h * 11 / 40;
	if (qrbox < 150)
		qrbox = 150;
	if (qrbox > 240)
		qrbox = 240;
	if (qrbox > w / 4 && w / 4 >= 150)
		qrbox = w / 4;
	maxw = w - 2 * mx - qrbox - 28;
	if (maxw < 300)
		maxw = w - 2 * mx;

	fill_rect(sc, 0, 0, w, h, BG_R, BG_G, BG_B);
	y = h / 20;
	if (y < 24)
		y = 24;
	logow = w * 28 / 100;
	if (logow > 320)
		logow = 320;
	if (logow < 200)
		logow = 200;
	{
		int lh = draw_logo(sc, LOGO_PATH, mx, y, logow);

		y += (lh > 0 ? lh : 54) + h / 90;
	}
	draw_text(sc, &crash_font_huge, mx, y, 1, ":(", FG_R, FG_G, FG_B);
	y += crash_font_huge.line_height + h / 90;
	y = wrap_text(sc, &crash_font_title, mx, y, maxw, 1, 4,
		      "Celestial ran into a problem and needs to restart.",
		      FG_R, FG_G, FG_B, 2);
	y += h / 80;
	y = wrap_text(sc, &crash_font_body, mx, y, maxw, 1, 2,
		      "We're just collecting some error info, and then we'll restart for you.",
		      FG_R, FG_G, FG_B, 3);
	y += h / 45;
	{
		char count[128];

		if (remaining == 1)
			snprintf(count, sizeof(count),
				 "Restarting in 1 second");
		else
			snprintf(count, sizeof(count),
				 "Restarting in %d seconds", remaining);
		draw_text(sc, &crash_font_bold, mx, y, 1, count, FG_R,
			  FG_G, FG_B);
		y += crash_font_bold.line_height + 8;
		y = draw_progress(sc, mx, y, maxw < 460 ? maxw : 460,
				  elapsed, timeout);
		y += h / 35;
	}
	{
		char line[256];

		snprintf(line, sizeof(line), "Stop code: %s", ci->stop_code);
		y = wrap_text(sc, &crash_font_bold, mx, y, maxw, 1, 2, line,
			      FG_R, FG_G, FG_B, 2);
	}
	y += h / 50;
	draw_text(sc, &crash_font_body, mx, y, 1,
		  "Space: details   -   O: restart options   -   Enter: restart now",
		  FG_R, FG_G, FG_B);
	y += crash_font_body.line_height + h / 45;
	{
		char qrtext[512];
		char caption[64];

		snprintf(qrtext, sizeof(qrtext),
			 "Celestial Linux crash\nStop code: %s\nKernel: %s\nTask: %s\nTime: %s\nLog: %s",
			 ci->stop_code, ci->kernel, ci->task,
			 ci->timestamp_iso,
			 ci->log_saved ? ci->log_path : "not saved");
		qr_y = h - 52 - 28 - qrbox;
		if (qr_y < y + 8)
			qr_y = y + 8;
		draw_qr(sc, w - mx - qrbox, qr_y, qrbox, qrtext);
		snprintf(caption, sizeof(caption), "Scan for crash details");
		draw_text(sc, &crash_font_mono, w - mx - qrbox, qr_y + qrbox + 6,
			  1, caption, DIM_R, DIM_G, DIM_B);
	}
	/* Log status and version line at the bottom left. */
	{
		char status[512];
		int leftw = w - 2 * mx;

		if (leftw > maxw)
			leftw = maxw;
		if (ci->log_saved)
			snprintf(status, sizeof(status), "Log saved: %s",
				 ci->log_path);
		else
			snprintf(status, sizeof(status),
				 "Log not saved: %s", ci->log_path);
		draw_text(sc, &crash_font_mono, mx, h - 76, 1, status, DIM_R,
			  DIM_G, DIM_B);
		snprintf(status, sizeof(status),
			 "Celestial Linux crash kernel - %s", ci->kernel);
		draw_text(sc, &crash_font_mono, mx, h - 48, 1, status, DIM_R,
			  DIM_G, DIM_B);
	}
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
	int64_t start = now_ms();
	int last = -1;

	csay("no framebuffer; crash details on the serial console");
	csay("stop code: %s", ci->stop_code);
	csay("panic reason: %s", ci->reason);
	csay("task: %s  kernel: %s  time: %s", ci->task, ci->kernel,
	     ci->timestamp_iso);
	csay("log: %s", ci->log_path);
	scan_inputs();
	for (;;) {
		int elapsed = (int)((now_ms() - start) / 1000);
		int remaining = ci->timeout - elapsed;
		int reboot_now = 0;
		int power_off_now = 0;
		int view = VIEW_MAIN;
		int options_choice = 0;

		if (remaining <= 0)
			do_reboot();
		if (remaining != last) {
			csay("restarting in %d s", remaining);
			last = remaining;
		}
		(void)poll_input(&view, &options_choice, &reboot_now,
				 &power_off_now);
		if (reboot_now)
			do_reboot();
		if (power_off_now)
			do_poweroff();
		scan_inputs();
	}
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
	int view = VIEW_MAIN;
	int options_choice = 0;
	int last_remaining = -1;
	int last_view = -1;
	int last_choice = -1;
	int64_t start;
	FILE *mf;
	size_t metalen;
	char *meta;

	memset(&ci, 0, sizeof(ci));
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

	now = time(NULL);
	gmtime_r(&now, &tm);
	strftime(ci.timestamp_iso, sizeof(ci.timestamp_iso),
		 "%Y-%m-%dT%H:%M:%SZ", &tm);
	strftime(ci.timestamp_file, sizeof(ci.timestamp_file), "%Y%m%d-%H%M%S",
		 &tm);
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
	last_remaining = -1;
	last_view = -1;
	last_choice = -1;
	csay("crash screen up, reboot in %d s", ci.timeout);
	for (;;) {
		int elapsed = (int)((now_ms() - start) / 1000);
		int remaining = ci.timeout - elapsed;
		int reboot_now = 0;
		int power_off_now = 0;

		if (remaining <= 0)
			do_reboot();
		if (poll_input(&view, &options_choice, &reboot_now,
			       &power_off_now)) {
			if (view == VIEW_DETAILS)
				csay("details view");
			else if (view == VIEW_OPTIONS)
				csay("restart options view");
			else
				csay("main view");
			last_view = -1;
		}
		if (reboot_now) {
			csay("restart key pressed");
			do_reboot();
		}
		if (power_off_now) {
			csay("power off selected");
			do_poweroff();
		}
		if (remaining != last_remaining || view != last_view ||
		    options_choice != last_choice) {
			if (view == VIEW_DETAILS)
				render_details(&sc, &ci, remaining,
					       ci.timeout);
			else if (view == VIEW_OPTIONS)
				render_options(&sc, remaining,
					       options_choice);
			else
				render_main(&sc, &ci, remaining, ci.timeout,
					    elapsed);
			fb_present(&fb, &sc);
			last_remaining = remaining;
			last_view = view;
			last_choice = options_choice;
		}
		scan_inputs();
	}
}
