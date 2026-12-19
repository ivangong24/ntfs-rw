/*
 * Fuzz test for the raw-device layer added to libntfs-3g/unix_io.c
 * (patches/macos-raw-device.patch): sector alignment, read-ahead,
 * write-behind and the block cache. It drives the device operations directly, with the same
 * single-caller pattern ntfs-3g uses, and checks every byte read against an
 * in-memory copy of what the device should hold.
 *
 *   usage: rawio-fuzz /dev/diskN seed rounds      (the device is overwritten!)
 *
 * Run it on a scratch RAM disk only; see tests/rawio-fuzz.sh.
 */
#include "config.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include "types.h"
#include "device.h"

extern int ntfs_unix_io_async;
extern struct ntfs_device_operations ntfs_device_unix_io_ops;

static struct ntfs_device *dev;
static unsigned char *model, *tmp, *pool;
#define POOL (24 << 20)		/* random bytes to write from; generating them per write would be slower than the device */
static s64 size;
static unsigned long long rng;
static long long n_reads, n_writes, n_bytes;

static unsigned long long rnd(void)
{
	rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17;
	return rng;
}
static s64 pick(s64 n) { return n > 0 ? (s64)(rnd() % (unsigned long long)n) : 0; }

static void die(const char *what, s64 off, s64 len)
{
	fprintf(stderr, "FAILED: %s at offset %lld length %lld (errno %d)\n",
			what, (long long)off, (long long)len, errno);
	exit(2);
}

static void fill(unsigned char *p, s64 len)
{
	s64 i;
	for (i = 0; i + 8 <= len; i += 8) { unsigned long long v = rnd(); memcpy(p + i, &v, 8); }
	for (; i < len; i++) p[i] = (unsigned char)rnd();
}

static void clamp(s64 *off, s64 *len)
{
	if (*off < 0) *off = 0;
	if (*off >= size) *off = size - 1;
	if (*off + *len > size) *len = size - *off;
}

static void do_write(s64 off, s64 len)
{
	unsigned char *src;
	clamp(&off, &len);
	src = pool + pick(POOL - len);
	if (dev->d_ops->pwrite(dev, src, len, off) != len) die("write", off, len);
	memcpy(model + off, src, len);
	n_writes++; n_bytes += len;
}

static void do_read(s64 off, s64 len)
{
	s64 i;
	clamp(&off, &len);
	memset(tmp, 0xA5, len);
	if (dev->d_ops->pread(dev, tmp, len, off) != len) die("read", off, len);
	if (memcmp(tmp, model + off, len)) {
		for (i = 0; i < len && tmp[i] == model[off + i]; i++) ;
		die("DATA MISMATCH", off + i, len - i);
	}
	n_reads++; n_bytes += len;
}

static const s64 big[] = { 65536, 131072, 262144, 524288, 1048576, 1000448, 2097152, 4194304, 5242880 };
static const s64 odd[] = { 1, 3, 511, 512, 513, 1000, 1024, 4095, 4096, 4097, 65535, 65537 };
static s64 big_len(void) { return big[pick(sizeof(big) / sizeof(big[0]))]; }
static s64 odd_len(void) { return pick(4) ? odd[pick(sizeof(odd) / sizeof(odd[0]))] : 1 + pick(300000); }
static s64 small_len(void) { return odd[pick(sizeof(odd) / sizeof(odd[0]))]; }
static s64 sector(s64 off) { return off & ~(s64)511; }

/* Something else happening while a stream is running, near the stream. */
static void disturb(s64 around)
{
	s64 off = around + pick(14 << 20) - (2 << 20);
	if (off < 0) off = 0;
	switch (pick(6)) {
	case 0: do_write(sector(off), big_len()); break;       /* queued write ahead */
	case 1: do_write(off, odd_len()); break;               /* unaligned write ahead */
	case 2: do_read(off, odd_len()); break;
	case 3: do_read(sector(off), big_len()); break;
	case 4: if (dev->d_ops->sync(dev)) die("sync", 0, 0); break;
	default: do_write(sector(pick(size)), big_len()); break; /* far away */
	}
}

int main(int argc, char **argv)
{
	s64 off, len;
	long round, rounds;
	int fd, k, n;
	char rawpath[256];

	if (argc != 4) { fprintf(stderr, "usage: %s /dev/diskN seed rounds\n", argv[0]); return 64; }
	rng = strtoull(argv[2], 0, 10) * 0x9E3779B97F4A7C15ULL + 1;
	rounds = atol(argv[3]);
	setenv("NTFS3G_RAW_DEVICE", "1", 1);
	ntfs_unix_io_async = 1;

	dev = ntfs_device_alloc(argv[1], 0, &ntfs_device_unix_io_ops, NULL);
	if (!dev || dev->d_ops->open(dev, O_RDWR)) die("open", 0, 0);
	size = dev->d_ops->seek(dev, 0, SEEK_END);
	if (size < (32 << 20)) die("device too small or not opened raw", size, 0);
	model = malloc(size); tmp = malloc(8 << 20); pool = malloc(POOL);
	fill(pool, POOL);

	/* Fill the device front to back, then read it back as one stream. */
	for (off = 0; off < size; off += len) { len = big_len(); if (off + len > size) len = size - off; do_write(off, len); }
	for (off = 0; off < size; off += len) { len = 1048576; if (off + len > size) len = size - off; do_read(off, len); }

	for (round = 0; round < rounds; round++) {
		switch (pick(8)) {
		case 7:		/* the same blocks rewritten in quick succession: the last write must win */
			{ s64 x = pick(size - (1 << 20)) & ~(s64)4095;
			  for (k = 0; k < 40; k++) {
				do_write(x, 4096); do_write(x, 4096); do_write(x, 8192); do_write(x + 4096, 4096);
				if (pick(2)) do_write(x, 131072);
				do_write(x + 4096 * pick(8), 4096);
				do_read(x, 131072);
			  } }
			break;
		case 6:		/* small (cached) traffic against large writes over the same place */
			{ s64 x = sector(pick(size - (8 << 20)));
			  for (k = 0; k < 6; k++) {
				do_read(x + pick(200000), small_len());
				if (pick(2)) do_write(x + pick(200000), small_len());
				if (pick(2)) do_write(x + 512 * pick(16), big_len());
				do_read(x + pick(200000), small_len());
				do_write(x + pick(200000), small_len());
				if (pick(2)) do_read(x + 512 * pick(16), big_len());
				do_read(x + pick(200000), small_len());
			  } }
			break;
		case 5:		/* keep the writer busy elsewhere, then race it */
			{ s64 far = sector(pick(size - (30 << 20))), x, w;
			  n = 20 + (int)pick(9);
			  for (k = 0; k < n; k++) do_write(far + (s64)k * 1048576, 1048576);
			  x = (4 << 20) + sector(pick(size - (24 << 20)));
			  if (pick(2)) {
				/* a queued write, then a reader streaming straight into it */
				n = 2 + (int)pick(5);
				for (k = 0; k < n; k++) do_write(x + (s64)k * 1048576, 1048576);
				w = x - (3 << 20) - (pick(2) ? 0 : 524288);
				for (k = 0; k < 10; k++) { do_read(w, 1048576); w += 1048576; }
			  } else {
				/* a queued write, then small writes into the same place */
				do_write(x, big_len());
				for (k = 0; k < 4; k++) do_write(x + pick(60000), odd[pick(sizeof(odd) / sizeof(odd[0]))]);
				do_read(x, 131072);
			  } }
			break;
		case 0:		/* streaming read with disturbances */
			off = pick(8) ? sector(pick(size)) : pick(size);
			len = big_len(); n = 3 + (int)pick(40);
			for (k = 0; k < n && off < size; k++) {
				do_read(off, len); off += len;
				if (!pick(3)) disturb(off);
				if (!pick(10)) len = big_len();
			}
			break;
		case 1:		/* streaming write, reading back what was just written */
			off = sector(pick(size)); n = 3 + (int)pick(40);
			for (k = 0; k < n && off < size; k++) {
				len = big_len(); do_write(off, len); off += len;
				if (!pick(3)) { s64 back = off - pick(3 << 20) - 1; do_read(back > 0 ? back : 0, odd_len()); }
				if (!pick(4)) disturb(off);
			}
			break;
		case 2:		/* copy within the device: stream read here, stream write there */
			off = sector(pick(size)); len = 1048576; n = 4 + (int)pick(30);
			{ s64 dst = pick(3) ? sector(pick(size)) : off + (2 << 20) + sector(pick(8 << 20));
			  for (k = 0; k < n && off < size && dst < size; k++) { do_read(off, len); off += len; do_write(dst, len); dst += len; } }
			break;
		case 3:		/* small scattered traffic, as metadata would be */
			for (k = 0; k < 30; k++) { if (pick(2)) do_write(pick(size), odd_len()); else do_read(pick(size), odd_len()); }
			break;
		default:	/* seek + read/write through the file position */
			off = pick(size - 70000); len = odd_len(); if (len > 65537) len = 65537;
			if (dev->d_ops->seek(dev, off, SEEK_SET) != off) die("seek", off, 0);
			fill(tmp, len);
			if (dev->d_ops->write(dev, tmp, len) != len) die("write at position", off, len);
			memcpy(model + off, tmp, len);
			if (dev->d_ops->seek(dev, -len, SEEK_CUR) != off) die("seek back", off, 0);
			if (dev->d_ops->read(dev, tmp + (1 << 20), len) != len || memcmp(tmp + (1 << 20), model + off, len)) die("read at position", off, len);
			break;
		}
	}

	/* Close (which must drain the queue), then compare the whole device, read plainly. */
	if (pick(2)) {
		if (dev->d_ops->sync(dev)) die("sync", 0, 0);
	} else {
		off = sector(pick(size - (40 << 20)));
		for (k = 0; k < 32; k++) { do_write(off, 1048576); off += 1048576; }
	}
	if (dev->d_ops->close(dev)) die("close", 0, 0);
	snprintf(rawpath, sizeof(rawpath), "/dev/r%s", argv[1] + 5);
	fd = open(rawpath, O_RDONLY);
	if (fd < 0) die("reopen", 0, 0);
	for (off = 0; off < size; off += len) {
		len = 4 << 20; if (off + len > size) len = size - off;
		if (pread(fd, tmp, len, off) != len) die("final read", off, len);
		if (memcmp(tmp, model + off, len)) die("FINAL DATA MISMATCH", off, len);
	}
	close(fd);
	printf("ok  seed %-4s %lld reads, %lld writes, %lld MB moved, device identical to model\n",
			argv[2], n_reads, n_writes, n_bytes >> 20);
	return 0;
}
