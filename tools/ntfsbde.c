/*
 * ntfsbde — tell whether a volume is BitLocker-encrypted, and whether a given
 * password or recovery key unlocks it. Built on the open-source dislocker
 * library; it is how `ntfsrw` decides to prompt for a password and checks the
 * one it was given before mounting through the driver's BitLocker path.
 *
 * The volume is only ever read, never written, and nothing is printed from the
 * key material.
 *
 *   ntfsbde sig    <device> [offset]         exit 0 if the first sector is that of
 *                                            a BitLocker volume, 1 if not (quick;
 *                                            works on a raw device, also while
 *                                            macOS has the volume mounted)
 *   ntfsbde probe  <device> [offset]         exit 0 if BitLocker, 1 if not
 *   ntfsbde unlock <device> [offset]         exit 0 if the key unlocks it,
 *                                            2 if the key is wrong, 1 otherwise
 *
 * `unlock` reads the key as one line from the file descriptor named in
 * NTFS3G_BDE_KEYFD (ntfsrw hands it over on a pipe): a user password, or a
 * 48-digit recovery key when NTFS3G_BDE_KIND is "recovery". The key is never
 * taken from the command line or the environment, where other programs could
 * read it.
 *
 * Every dislocker call runs in a forked child: dislocker can abort() or corrupt
 * its heap on data it does not like (a volume that is not BitLocker, or a wrong
 * key on some volumes), and a child contains that — the parent reads only the
 * child's exit status, so ntfsbde itself never crashes. A quick look at the
 * first sector also lets an ordinary NTFS volume (the common case here) be
 * answered without forking at all.
 *
 * This program is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation; either version 2 of the License, or (at your option)
 * any later version.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/wait.h>

#include <dislocker/dislocker.h>
#include <dislocker/config.h>
#include <dislocker/return_values.h>
#include <dislocker/common.h>
#include <dislocker/metadata/metadata.h>
#include <dislocker/metadata/metadata_config.h>
#include <dislocker/xstd/xstdio.h>

enum { EX_OK = 0, EX_NOT_BDE = 1, EX_WRONG_KEY = 2, EX_USAGE = 64 };

static char key[512];
static size_t key_len;

/* Read the key from the descriptor in NTFS3G_BDE_KEYFD. Returns 0 if there is none. */
static int read_key(void)
{
	const char *s = getenv("NTFS3G_BDE_KEYFD");
	int fd = (s && *s) ? atoi(s) : -1;

	if (fd < 0)
		return 0;
	while (key_len < sizeof key - 1) {
		ssize_t n = read(fd, key + key_len, sizeof key - 1 - key_len);

		if (n <= 0)
			break;
		key_len += (size_t) n;
	}
	close(fd);
	while (key_len && (key[key_len - 1] == '\n' || key[key_len - 1] == '\r'))
		key_len--;
	key[key_len] = 0;
	return key_len > 0;
}

/*
 * Cheap check of the first sector. A BitLocker volume carries, where NTFS has
 * its name ("NTFS    ", exFAT "EXFAT   ", FAT "MSDOS5.0" …):
 *   "-FVE-FS-"   a fixed drive (Windows Vista and later);
 *   "MSWIN4.1"   BitLocker To Go (a removable drive): it poses as a small FAT
 *                volume, and carries BitLocker's identifier at byte 424.
 * Returns 1 if it is one of these, 0 if not, -1 if the sector cannot be read.
 * A whole 4 KB is read so that this also works on a raw device with 4 KB
 * sectors. (libexec/ntfsrw-grant has the same check, for root.)
 */
static int signature(const char *dev, off_t offset)
{
	static const unsigned char guid[16] = { 0x3b, 0xd6, 0x67, 0x49, 0x29, 0x2e,
		0xd8, 0x4a, 0x83, 0x99, 0xf6, 0xa3, 0x39, 0xe3, 0xd0, 0x01 };
	unsigned char *sec;
	int fd = open(dev, O_RDONLY), yes = 0;
	ssize_t n;

	if (fd < 0)
		return -1;
	if (posix_memalign((void **) &sec, 16384, 4096)) {
		close(fd);
		return -1;
	}
	n = pread(fd, sec, 4096, offset);
	close(fd);
	if (n < 512) {
		free(sec);
		return -1;
	}
	if (!memcmp(sec + 3, "-FVE-FS-", 8))
		yes = 1;
	else if (!memcmp(sec + 3, "MSWIN4.1", 8) && !memcmp(sec + 424, guid, 16))
		yes = 1;
	free(sec);
	return yes;
}

/* ---- the two dislocker operations, each run in its own child ------------- */

/* Read just the metadata — no key needed. Success means it is BitLocker. The
 * child exits straight after, so dislocker's own cleanup is skipped on purpose
 * (it is the fragile part); the kernel reclaims everything. */
static void child_probe(const char *dev, off_t offset)
{
	int fd = dis_open(dev, O_RDONLY);
	dis_metadata_config_t cfg;
	dis_metadata_t meta;

	if (fd < 0)
		_exit(EX_NOT_BDE);
	cfg = dis_metadata_config_new();
	if (!cfg)
		_exit(EX_NOT_BDE);
	cfg->fve_fd = fd;
	cfg->offset = offset;
	cfg->readonly = 1;
	meta = dis_metadata_new(cfg);
	if (meta && dis_metadata_initialize(meta) == DIS_RET_SUCCESS)
		_exit(EX_OK);
	_exit(EX_NOT_BDE);
}

static void child_unlock(const char *dev, off_t offset)
{
	const char *kind = getenv("NTFS3G_BDE_KIND");
	dis_context_t ctx = dis_new();
	DIS_LOGS quiet = L_QUIET;
	int one = 1, ro = 1;

	if (!ctx)
		_exit(EX_WRONG_KEY);
	dis_setopt(ctx, DIS_OPT_VERBOSITY, &quiet);
	dis_setopt(ctx, DIS_OPT_LOG_FILE_PATH, "/dev/null");
	dis_setopt(ctx, DIS_OPT_VOLUME_PATH, dev);
	dis_setopt(ctx, DIS_OPT_VOLUME_OFFSET, &offset);
	dis_setopt(ctx, DIS_OPT_READ_ONLY, &ro);
	if (kind && !strcmp(kind, "recovery")) {
		dis_setopt(ctx, DIS_OPT_USE_RECOVERY_PASSWORD, &one);
		dis_setopt(ctx, DIS_OPT_SET_RECOVERY_PASSWORD, key);
	} else {
		dis_setopt(ctx, DIS_OPT_USE_USER_PASSWORD, &one);
		dis_setopt(ctx, DIS_OPT_SET_USER_PASSWORD, key);
	}
	_exit(dis_initialize(ctx) == DIS_RET_SUCCESS ? EX_OK : EX_WRONG_KEY);
}

/* Run one of the children. Returns its exit code; a crash (abort/segv) in the
 * child maps to `on_signal`, since dislocker giving up that way means it could
 * not make sense of the volume or the key. */
static int run_isolated(void (*fn)(const char *, off_t), const char *dev,
		off_t offset, int on_signal)
{
	pid_t pid = fork();
	int status;

	if (pid < 0)
		return on_signal;
	if (pid == 0) {
		dis_stdio_init(L_QUIET, "/dev/null");
		fn(dev, offset);
		_exit(EX_NOT_BDE);		/* not reached */
	}
	if (waitpid(pid, &status, 0) < 0)
		return on_signal;
	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	return on_signal;			/* killed by a signal */
}

int main(int argc, char **argv)
{
	const char *cmd, *dev;
	off_t offset = 0;

	if (argc < 3) {
		fprintf(stderr, "usage: ntfsbde sig|probe|unlock <device> [offset]\n");
		return EX_USAGE;
	}
	cmd = argv[1];
	dev = argv[2];
	if (argc > 3)
		offset = (off_t) strtoll(argv[3], NULL, 10);

	if (!strcmp(cmd, "sig"))
		return signature(dev, offset) == 1 ? EX_OK : EX_NOT_BDE;

	/* Plainly not BitLocker (an ordinary NTFS volume, the common case here):
	 * answer without invoking dislocker. If the sector cannot be read, let
	 * dislocker report that. */
	if (signature(dev, offset) == 0)
		return EX_NOT_BDE;

	if (!strcmp(cmd, "probe")) {
		/* A crash while reading metadata means "not BitLocker". */
		if (run_isolated(child_probe, dev, offset, EX_NOT_BDE) == EX_OK) {
			printf("bitlocker\n");
			return EX_OK;
		}
		return EX_NOT_BDE;
	}

	if (!strcmp(cmd, "unlock")) {
		if (!read_key()) {
			fprintf(stderr, "ntfsbde: no key given (NTFS3G_BDE_KEYFD)\n");
			return EX_USAGE;
		}
		/* Report a non-BitLocker volume as such, not as a wrong key. */
		if (run_isolated(child_probe, dev, offset, EX_NOT_BDE) != EX_OK)
			return EX_NOT_BDE;
		/* A crash while trying the key means the key did not work. */
		return run_isolated(child_unlock, dev, offset, EX_WRONG_KEY);
	}

	fprintf(stderr, "ntfsbde: unknown command '%s'\n", cmd);
	return EX_USAGE;
}
