/*
 * ntfsbde — tell whether a volume is BitLocker-encrypted, and whether a given
 * password or recovery key unlocks it. Built on the open-source dislocker
 * library; it is how `ntfsrw` decides to prompt for a password and checks the
 * one it was given before mounting through the driver's BitLocker path.
 *
 * The volume is only ever read, never written, and nothing is printed from the
 * key material.
 *
 *   ntfsbde probe  <device> [offset]         exit 0 if BitLocker, 1 if not
 *   ntfsbde unlock <device> [offset]         exit 0 if the key unlocks it,
 *                                            2 if the key is wrong, 1 otherwise
 *
 * `unlock` reads the key from the environment: NTFS3G_BDE_PASSWORD for a user
 * password, or NTFS3G_BDE_RECOVERY for a 48-digit recovery key.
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

/*
 * Cheap pre-check: is this plainly NOT a BitLocker volume? A BitLocker volume's
 * first sector carries the OEM id "-FVE-FS-" (Windows 7 and later) or, for the
 * Vista layout, "MSWIN4.1" with the BitLocker metadata that follows. An
 * ordinary NTFS volume says "NTFS    ", exFAT "EXFAT   ", FAT "mkfs"/"MSDOS" —
 * none of which is BitLocker. Returns 1 when the volume is definitely not
 * BitLocker, so the caller can answer without invoking dislocker.
 */
static int definitely_not_bitlocker(const char *dev, off_t offset)
{
	unsigned char sec[512];
	int fd = open(dev, O_RDONLY);
	ssize_t n;

	if (fd < 0)
		return 0;			/* let dislocker report the error */
	n = pread(fd, sec, sizeof sec, offset);
	close(fd);
	if (n < (ssize_t) sizeof sec)
		return 0;
	if (!memcmp(sec + 3, "-FVE-FS-", 8))
		return 0;			/* BitLocker (Win7+) */
	if (!memcmp(sec + 3, "MSWIN4.1", 8))
		return 0;			/* could be the Vista BitLocker layout */
	return 1;				/* NTFS, exFAT, FAT, empty … */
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
	const char *pw = getenv("NTFS3G_BDE_PASSWORD");
	const char *rp = getenv("NTFS3G_BDE_RECOVERY");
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
	if (rp && *rp) {
		dis_setopt(ctx, DIS_OPT_USE_RECOVERY_PASSWORD, &one);
		dis_setopt(ctx, DIS_OPT_SET_RECOVERY_PASSWORD, rp);
	} else {
		dis_setopt(ctx, DIS_OPT_USE_USER_PASSWORD, &one);
		dis_setopt(ctx, DIS_OPT_SET_USER_PASSWORD, pw);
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
		fprintf(stderr, "usage: ntfsbde probe|unlock <device> [offset]\n");
		return EX_USAGE;
	}
	cmd = argv[1];
	dev = argv[2];
	if (argc > 3)
		offset = (off_t) strtoll(argv[3], NULL, 10);

	if (definitely_not_bitlocker(dev, offset))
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
		if (!getenv("NTFS3G_BDE_PASSWORD") && !getenv("NTFS3G_BDE_RECOVERY")) {
			fprintf(stderr, "ntfsbde: no key given\n");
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
