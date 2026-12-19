/*
 * ntfsfind — find files on an NTFS volume by name, fast.
 *
 * Instead of walking every folder it reads the volume's master file table
 * (MFT) in one go — the table has one record per file with its name and the
 * record number of its folder — and keeps names and parents in memory. On an
 * NVMe drive a million files are indexed in about a second, and a search is a
 * scan over that memory. This is how "Everything" works on Windows.
 *
 * The volume is opened read-only through libntfs-3g; nothing is written. It
 * may be mounted read-write by the driver at the same time: what is read is
 * what has reached the drive, so files created in the last moment can be
 * missing until the next index.
 *
 * Where the device cannot be read (a drive on Apple's read-only driver, whose
 * device node belongs to root) the same index is built by walking the mounted
 * folder tree instead (--walk), which is slower.
 *
 * Usage:
 *   ntfsfind [--limit N] [--prefix DIR] DEVICE        WORDS…   one search
 *   ntfsfind [--limit N] [--prefix DIR] --walk DIR    WORDS…
 *   ntfsfind --serve DEVICE | --serve --walk DIR                co-process
 *
 * A name matches when it contains every word, ignoring case and accents. A
 * word with * or ? is a pattern for the whole name ("*.jpg", "img_????.*").
 *
 * Co-process protocol (lines, fields separated by tabs, UTF-8):
 *   →  q <id> <limit> <words>          ←  r <id> <matches> <shown>
 *                                          f <d|f> <size> <mtime> <path>   (shown times;
 *                                          size -1 and mtime 0 when not known)
 *                                          end <id>
 *   →  reindex                         ←  ready <items> <milliseconds> <mft|walk>
 *   →  quit
 * While a tree walk is running: progress <items>. If indexing fails: error <text>.
 *
 * This program is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation; either version 2 of the License, or (at your option)
 * any later version.
 */

#include "config.h"

#include <ctype.h>
#include <errno.h>
#include <fts.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <CoreFoundation/CoreFoundation.h>

#include "types.h"
#include "attrib.h"
#include "layout.h"
#include "volume.h"
#include "logging.h"

#define ROOT        5u              /* MFT record of the root folder */
#define FIRST_USER  24u             /* records below this are NTFS's own files */
#define NONE        0xffffffffu
#define MAX_DEPTH   512

#define R_USED      1
#define R_DIR       2
#define VIS_YES     1
#define VIS_NO      2

typedef struct {
	int64_t size;
	int64_t mtime;                  /* seconds since 1970 */
	uint32_t first_ent;             /* a name of this record, for building paths */
	uint8_t flags;
	uint8_t vis;                    /* is this folder (and what is in it) shown? */
} Rec;

typedef struct {
	uint32_t name;                  /* offset into names: as on the drive, UTF-8 */
	uint32_t fold;                  /* offset into folds: for comparing */
	uint32_t rec;
	uint32_t parent;
	uint16_t flen;
	uint8_t shown;
} Ent;

typedef struct {
	char *p;
	size_t len, cap;
} Pool;

static Rec *recs;
static size_t nrecs, caprecs;
static Ent *ents;
static size_t nents, capents;
static Pool names, folds;
static int serving;

static void die(const char *what)
{
	if (serving) {
		printf("error\t%s\n", what);
		fflush(stdout);
	} else
		fprintf(stderr, "ntfsfind: %s\n", what);
	exit(1);
}

static void *grow(void *p, size_t size)
{
	void *q = realloc(p, size);

	if (!q)
		die("out of memory");
	return q;
}

static uint32_t pool_add(Pool *pool, const char *s, size_t len)
{
	size_t at = pool->len;

	if (at + len + 1 > 0xfffffff0u)
		die("too many names");
	if (at + len + 1 > pool->cap) {
		pool->cap = (pool->cap ? pool->cap * 2 : 1 << 20) + len + 1;
		pool->p = grow(pool->p, pool->cap);
	}
	memcpy(pool->p + at, s, len);
	pool->p[at + len] = 0;
	pool->len = at + len + 1;
	return (uint32_t)at;
}

static void need_rec(size_t no)
{
	if (no < nrecs)
		return;
	if (no >= caprecs) {
		size_t cap = caprecs ? caprecs * 2 : 1 << 16;

		while (cap <= no)
			cap *= 2;
		recs = grow(recs, cap * sizeof(Rec));
		caprecs = cap;
	}
	for (size_t i = nrecs; i <= no; i++) {
		memset(&recs[i], 0, sizeof(Rec));
		recs[i].first_ent = NONE;
	}
	nrecs = no + 1;
}

/* Lower case, no accents, composed: "É", "é" and "e" + combining acute all compare equal to "e". */
static size_t fold_text(const char *s, size_t len, char *out, size_t outcap)
{
	size_t i;
	int ascii = 1;

	for (i = 0; i < len; i++)
		if ((unsigned char)s[i] >= 0x80) {
			ascii = 0;
			break;
		}
	if (ascii) {
		if (len >= outcap)
			len = outcap - 1;
		for (i = 0; i < len; i++)
			out[i] = (char)tolower((unsigned char)s[i]);
		out[len] = 0;
		return len;
	}
	CFStringRef in = CFStringCreateWithBytes(NULL, (const UInt8 *)s, (CFIndex)len, kCFStringEncodingUTF8, false);
	CFIndex used = 0;

	if (in) {
		CFMutableStringRef m = CFStringCreateMutableCopy(NULL, 0, in);

		CFStringNormalize(m, kCFStringNormalizationFormC);
		CFStringFold(m, kCFCompareCaseInsensitive | kCFCompareDiacriticInsensitive | kCFCompareWidthInsensitive, NULL);
		CFStringGetBytes(m, CFRangeMake(0, CFStringGetLength(m)), kCFStringEncodingUTF8, '?', false,
				 (UInt8 *)out, (CFIndex)outcap - 1, &used);
		CFRelease(m);
		CFRelease(in);
	} else {                        /* not valid UTF-8: compare the bytes as they are */
		used = (CFIndex)(len < outcap - 1 ? len : outcap - 1);
		memcpy(out, s, (size_t)used);
	}
	out[used] = 0;
	return (size_t)used;
}

static void add_name(uint32_t rec, uint32_t parent, const char *utf8, size_t len)
{
	char fold[1024 * 3 + 8];
	size_t flen;
	Ent *e;

	if (!len || len > 1024)
		return;
	for (size_t i = 0; i < len; i++)
		if ((unsigned char)utf8[i] < 0x20)
			return;         /* would break the line protocol; Windows cannot create these */
	flen = fold_text(utf8, len, fold, sizeof(fold));
	if (nents == capents) {
		capents = capents ? capents * 2 : 1 << 16;
		ents = grow(ents, capents * sizeof(Ent));
	}
	if (nents >= NONE - 1)
		die("too many files");
	e = &ents[nents];
	e->name = pool_add(&names, utf8, len);
	e->fold = pool_add(&folds, fold, flen);
	e->flen = (uint16_t)flen;
	e->rec = rec;
	e->parent = parent;
	e->shown = 0;
	if (recs[rec].first_ent == NONE)
		recs[rec].first_ent = (uint32_t)nents;
	nents++;
}

/* ---- reading the master file table ---- */

static size_t utf16le_to_utf8(const uint8_t *in, unsigned count, char *out)
{
	size_t n = 0;

	for (unsigned i = 0; i < count; i++) {
		uint32_t c = in[2 * i] | (uint32_t)in[2 * i + 1] << 8;

		if (c >= 0xd800 && c < 0xdc00 && i + 1 < count) {
			uint32_t d = in[2 * i + 2] | (uint32_t)in[2 * i + 3] << 8;

			if (d >= 0xdc00 && d < 0xe000) {
				c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
				i++;
			}
		}
		if (c >= 0xd800 && c < 0xe000)
			c = 0xfffd;     /* a lone surrogate */
		if (c == '/')
			c = ':';        /* what Finder shows for it */
		if (c < 0x80)
			out[n++] = (char)c;
		else if (c < 0x800) {
			out[n++] = (char)(0xc0 | c >> 6);
			out[n++] = (char)(0x80 | (c & 0x3f));
		} else if (c < 0x10000) {
			out[n++] = (char)(0xe0 | c >> 12);
			out[n++] = (char)(0x80 | ((c >> 6) & 0x3f));
			out[n++] = (char)(0x80 | (c & 0x3f));
		} else {
			out[n++] = (char)(0xf0 | c >> 18);
			out[n++] = (char)(0x80 | ((c >> 12) & 0x3f));
			out[n++] = (char)(0x80 | ((c >> 6) & 0x3f));
			out[n++] = (char)(0x80 | (c & 0x3f));
		}
	}
	return n;
}

static int64_t ntfs_to_unix(int64_t t)
{
	return t / 10000000 - 11644473600LL;
}

/* One record of the table, already checked and repaired ("fixed up") by the library. */
static void parse_record(uint64_t no, const uint8_t *b, uint32_t size)
{
	const MFT_RECORD *m = (const MFT_RECORD *)b;
	uint32_t used, off;
	uint64_t base, target;

	if (!ntfs_is_file_record(m->magic) || !(m->flags & MFT_RECORD_IN_USE))
		return;
	used = le32_to_cpu(m->bytes_in_use);
	if (used > size)
		return;
	/* A file with many names or pieces continues in other records that point back at the first. */
	base = MREF_LE(m->base_mft_record);
	target = base ? base : no;
	if (target >= nrecs)
		return;
	if (!base) {
		recs[target].flags |= R_USED;
		if (m->flags & MFT_RECORD_IS_DIRECTORY)
			recs[target].flags |= R_DIR;
	}
	off = le16_to_cpu(m->attrs_offset);
	while ((uint64_t)off + 24 <= used) {
		const ATTR_RECORD *a = (const ATTR_RECORD *)(b + off);
		uint32_t len;

		if (a->type == AT_END)
			break;
		len = le32_to_cpu(a->length);
		if (len < 24 || (len & 7) || (uint64_t)off + len > used)
			break;
		if (!a->non_resident) {
			uint32_t vlen = le32_to_cpu(a->value_length);
			uint32_t voff = le16_to_cpu(a->value_offset);
			const uint8_t *v = (const uint8_t *)a + voff;

			if ((uint64_t)voff + vlen > len) {
				off += len;
				continue;
			}
			if (a->type == AT_STANDARD_INFORMATION && vlen >= 48) {
				const STANDARD_INFORMATION *si = (const STANDARD_INFORMATION *)v;

				recs[target].mtime = ntfs_to_unix(sle64_to_cpu(si->last_data_change_time));
			} else if (a->type == AT_FILE_NAME && vlen >= 66) {
				const FILE_NAME_ATTR *fn = (const FILE_NAME_ATTR *)v;
				unsigned count = fn->file_name_length;
				uint64_t parent = MREF_LE(fn->parent_directory);
				char name[255 * 3 + 1];

				/* the short 8.3 alias of a long name is not something to search for */
				if (66 + 2 * count <= vlen && fn->file_name_type != FILE_NAME_DOS && parent < nrecs) {
					size_t n = utf16le_to_utf8((const uint8_t *)fn->file_name, count, name);

					add_name((uint32_t)target, (uint32_t)parent, name, n);
				}
			} else if (a->type == AT_DATA && !a->name_length)
				recs[target].size = vlen;
		} else if (a->type == AT_DATA && !a->name_length && len >= 64 && !a->lowest_vcn)
			recs[target].size = sle64_to_cpu(a->data_size);
		off += len;
	}
}

static int index_mft(const char *device)
{
	ntfs_volume *vol;
	uint32_t size;
	int64_t total, first, got = 0;
	const int64_t chunk = 4096;
	uint8_t *buf;

	vol = ntfs_mount(device, NTFS_MNT_RDONLY | NTFS_MNT_FORENSIC);
	if (!vol)
		return -1;
	NVolSetNoFixupWarn(vol);        /* records that were never used are not errors */
	size = vol->mft_record_size;
	total = vol->mft_na->initialized_size / size;
	if (total <= ROOT || total >= NONE) {
		ntfs_umount(vol, FALSE);
		return -1;
	}
	need_rec((size_t)total - 1);
	buf = grow(NULL, (size_t)(chunk * size));
	for (first = 0; first < total; first += got) {
		int64_t want = total - first < chunk ? total - first : chunk;

		got = ntfs_attr_mst_pread(vol->mft_na, first * size, want, size, buf);
		if (got <= 0)
			break;
		for (int64_t i = 0; i < got; i++)
			parse_record((uint64_t)(first + i), buf + i * size, size);
	}
	free(buf);
	ntfs_umount(vol, FALSE);
	return first >= total ? 0 : -1;
}

/* ---- or walking the mounted folder tree ---- */

static int hidden_top(const char *name)
{
	return !strcasecmp(name, "$RECYCLE.BIN") || !strcasecmp(name, "System Volume Information")
	    || !strcasecmp(name, "$Extend") || !strcasecmp(name, "RECYCLER")
	    || !strcmp(name, ".Trashes") || !strcmp(name, ".fseventsd") || !strcmp(name, ".Spotlight-V100")
	    || !strcmp(name, ".DocumentRevisions-V100") || !strcmp(name, ".TemporaryItems");
}

static int index_walk(const char *root)
{
	char *paths[2] = { (char *)root, NULL };
	/*
	 * Names only: asking for size and date costs a round trip to the file
	 * system per file, which is what makes a walk slow.
	 */
	FTS *f = fts_open(paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOSTAT, NULL);
	FTSENT *e;
	uint32_t next = FIRST_USER;

	if (!f)
		return -1;
	need_rec(ROOT);
	recs[ROOT].flags = R_USED | R_DIR;
	while ((e = fts_read(f))) {
		uint32_t id;

		switch (e->fts_info) {
		case FTS_D: case FTS_F: case FTS_SL: case FTS_SLNONE: case FTS_DEFAULT: case FTS_NSOK:
			break;
		default:
			continue;       /* leaving a folder, or something that cannot be read */
		}
		if (e->fts_level == 0) {
			e->fts_number = ROOT;
			continue;
		}
		if (e->fts_level == 1 && hidden_top(e->fts_name)) {
			fts_set(f, e, FTS_SKIP);
			continue;
		}
		if (next >= NONE - 1)
			break;
		id = next++;
		e->fts_number = id;
		need_rec(id);
		recs[id].flags = R_USED | (e->fts_info == FTS_D ? R_DIR : 0);
		recs[id].size = -1;     /* not known */
		add_name(id, (uint32_t)e->fts_parent->fts_number, e->fts_name, e->fts_namelen);
		if (serving && !(nents % 20000)) {
			printf("progress\t%zu\n", nents);
			fflush(stdout);
		}
	}
	fts_close(f);
	return 0;
}

/* ---- which entries are shown, and their paths ---- */

/* Is this folder reachable from the top without passing through the recycle bin or NTFS's own folders? */
static int folder_shown(uint32_t rec)
{
	uint32_t stack[MAX_DEPTH];
	int depth = 0, res;
	uint32_t cur = rec;

	for (;;) {
		Ent *e;

		if (cur == ROOT) {
			res = VIS_YES;
			break;
		}
		if (cur >= nrecs || cur < FIRST_USER || !(recs[cur].flags & R_USED)
		    || recs[cur].first_ent == NONE || depth == MAX_DEPTH) {
			res = VIS_NO;
			break;
		}
		if (recs[cur].vis) {
			res = recs[cur].vis;
			break;
		}
		stack[depth++] = cur;
		e = &ents[recs[cur].first_ent];
		if (e->parent == ROOT && hidden_top(names.p + e->name)) {
			res = VIS_NO;
			break;
		}
		cur = e->parent;
	}
	while (depth)
		recs[stack[--depth]].vis = (uint8_t)res;
	return res == VIS_YES;
}

static void mark_shown(void)
{
	for (size_t i = 0; i < nents; i++) {
		Ent *e = &ents[i];

		if (e->rec < FIRST_USER || !(recs[e->rec].flags & R_USED))
			continue;
		if (e->parent == ROOT)
			e->shown = !hidden_top(names.p + e->name);
		else
			e->shown = (uint8_t)folder_shown(e->parent);
	}
}

static size_t shown_count(void)
{
	size_t n = 0;

	for (size_t i = 0; i < nents; i++)
		n += ents[i].shown;
	return n;
}

/* The path below the top of the volume, e.g. "Photos/2024/a.jpg". */
static const char *path_of(const Ent *e)
{
	static char buf[32768];
	char *at = buf + sizeof(buf) - 1;
	int depth = 0;

	*at = 0;
	for (;;) {
		const char *name = names.p + e->name;
		size_t len = strlen(name);

		if ((size_t)(at - buf) < len + 2)
			return NULL;
		at -= len;
		memcpy(at, name, len);
		if (e->parent == ROOT)
			return at;
		if (e->parent >= nrecs || recs[e->parent].first_ent == NONE || ++depth > MAX_DEPTH)
			return NULL;
		*--at = '/';
		e = &ents[recs[e->parent].first_ent];
	}
}

/* ---- searching ---- */

typedef struct {
	char *text;
	size_t len;
	int pattern;
} Term;

/* p with * (anything) and ? (one character) against the whole of s; both are folded UTF-8. */
static int pattern_match(const char *p, const char *s)
{
	const char *star = NULL, *back = NULL;

	while (*s) {
		if (*p == '*') {
			star = ++p;
			back = s;
		} else if (*p == '?') {
			p++;
			s++;
			while (((unsigned char)*s & 0xc0) == 0x80)
				s++;
		} else if (*p && *p == *s) {
			p++;
			s++;
		} else if (star) {
			p = star;
			s = ++back;
		} else
			return 0;
	}
	while (*p == '*')
		p++;
	return !*p;
}

static int by_name(const void *a, const void *b)
{
	const Ent *x = &ents[*(const uint32_t *)a], *y = &ents[*(const uint32_t *)b];
	int c;

	if (x->flen != y->flen)
		return x->flen < y->flen ? -1 : 1;      /* the shortest names are the closest matches */
	c = strcmp(folds.p + x->fold, folds.p + y->fold);
	return c ? c : strcmp(names.p + x->name, names.p + y->name);
}

/*
 * Results in three ranks: the name is the query, the name starts with the
 * first word, anything else. `emit` is called for at most `limit` of them.
 */
static size_t search(const char *query, size_t limit, void (*emit)(const Ent *, const char *, void *), void *arg,
		     size_t *shown)
{
	char whole[4096], *words, *save, *w;
	Term terms[32];
	int nterms = 0;
	size_t total = 0, kept[3] = { 0, 0, 0 }, wlen;
	uint32_t *bucket[3];

	*shown = 0;
	wlen = fold_text(query, strlen(query), whole, sizeof(whole));
	while (wlen && whole[wlen - 1] == ' ')
		whole[--wlen] = 0;
	words = strdup(whole);
	for (w = strtok_r(words, " ", &save); w && nterms < 32; w = strtok_r(NULL, " ", &save)) {
		terms[nterms].text = w;
		terms[nterms].len = strlen(w);
		terms[nterms].pattern = strpbrk(w, "*?") != NULL;
		nterms++;
	}
	if (!nterms || !limit) {
		free(words);
		return 0;
	}
	for (int r = 0; r < 3; r++)
		bucket[r] = grow(NULL, limit * sizeof(uint32_t));
	for (size_t i = 0; i < nents; i++) {
		const Ent *e = &ents[i];
		const char *name = folds.p + e->fold;
		int t, rank;

		if (!e->shown)
			continue;
		for (t = 0; t < nterms; t++) {
			if (terms[t].pattern ? !pattern_match(terms[t].text, name)
					     : !memmem(name, e->flen, terms[t].text, terms[t].len))
				break;
		}
		if (t < nterms)
			continue;
		total++;
		if (e->flen == wlen && !memcmp(name, whole, wlen))
			rank = 0;
		else if (!terms[0].pattern && e->flen >= terms[0].len && !memcmp(name, terms[0].text, terms[0].len))
			rank = 1;
		else
			rank = 2;
		if (kept[rank] < limit)
			bucket[rank][kept[rank]++] = (uint32_t)i;
	}
	for (int r = 0; r < 3 && *shown < limit; r++) {
		qsort(bucket[r], kept[r], sizeof(uint32_t), by_name);
		for (size_t k = 0; k < kept[r] && *shown < limit; k++) {
			const Ent *e = &ents[bucket[r][k]];
			const char *path = path_of(e);

			if (path) {
				emit(e, path, arg);
				(*shown)++;
			}
		}
	}
	for (int r = 0; r < 3; r++)
		free(bucket[r]);
	free(words);
	return total;
}

/* ---- front ends ---- */

static double now_ms(void)
{
	struct timeval tv;

	gettimeofday(&tv, NULL);
	return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

static const char *build_index(const char *device, const char *walk, double *ms)
{
	double start = now_ms();
	const char *how = NULL;

	free(recs); free(ents); free(names.p); free(folds.p);
	recs = NULL; ents = NULL; nrecs = caprecs = nents = capents = 0;
	memset(&names, 0, sizeof(names));
	memset(&folds, 0, sizeof(folds));
	if (device && !index_mft(device))
		how = "mft";
	else if (walk) {
		nrecs = nents = 0;      /* whatever a failed table read left behind */
		names.len = folds.len = 0;
		if (!index_walk(walk))
			how = "walk";
	}
	if (how)
		mark_shown();
	*ms = now_ms() - start;
	return how;
}

static void emit_line(const Ent *e, const char *path, void *arg)
{
	const Rec *r = &recs[e->rec];

	fprintf(arg, "f\t%c\t%lld\t%lld\t%s\n", r->flags & R_DIR ? 'd' : 'f', (long long)r->size,
		(long long)r->mtime, path);
}

static void emit_path(const Ent *e, const char *path, void *arg)
{
	const char *prefix = arg;

	(void)e;
	if (prefix && *prefix)
		printf("%s/%s\n", prefix, path);
	else
		printf("%s\n", path);
}

static void serve(const char *device, const char *walk)
{
	char *line = NULL;
	size_t cap = 0;
	ssize_t n;
	double ms;
	const char *how;

	how = build_index(device, walk, &ms);
	if (!how)
		die("The drive could not be read.");
	printf("ready\t%zu\t%.0f\t%s\n", shown_count(), ms, how);
	fflush(stdout);
	while ((n = getline(&line, &cap, stdin)) > 0) {
		while (n && (line[n - 1] == '\n' || line[n - 1] == '\r'))
			line[--n] = 0;
		if (!strcmp(line, "quit"))
			break;
		if (!strcmp(line, "reindex")) {
			how = build_index(device, walk, &ms);
			if (!how)
				die("The drive could not be read.");
			printf("ready\t%zu\t%.0f\t%s\n", shown_count(), ms, how);
		} else if (!strncmp(line, "q\t", 2)) {
			char *id = line + 2, *lim, *query;
			size_t total, shown, limit;

			if (!(lim = strchr(id, '\t')) || !(query = strchr(lim + 1, '\t')))
				continue;
			*lim++ = 0;
			*query++ = 0;
			limit = (size_t)strtoul(lim, NULL, 10);
			if (limit > 100000)
				limit = 100000;
			/* the count comes first, so the lines are collected before they are printed */
			{
				char *out = NULL;
				size_t outlen = 0;
				FILE *mem = open_memstream(&out, &outlen);

				if (!mem)
					die("out of memory");
				total = search(query, limit, emit_line, mem, &shown);
				fclose(mem);
				printf("r\t%s\t%zu\t%zu\n", id, total, shown);
				fwrite(out, 1, outlen, stdout);
				free(out);
			}
			printf("end\t%s\n", id);
		}
		fflush(stdout);
	}
	free(line);
}

int main(int argc, char **argv)
{
	const char *device = NULL, *walk = NULL, *prefix = NULL;
	size_t limit = 200;
	char query[4096] = "";
	int i;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--serve"))
			serving = 1;
		else if (!strcmp(argv[i], "--walk") && i + 1 < argc)
			walk = argv[++i];
		else if (!strcmp(argv[i], "--device") && i + 1 < argc)
			device = argv[++i];
		else if (!strcmp(argv[i], "--limit") && i + 1 < argc)
			limit = (size_t)strtoul(argv[++i], NULL, 10);
		else if (!strcmp(argv[i], "--prefix") && i + 1 < argc)
			prefix = argv[++i];
		else if (!strcmp(argv[i], "--"))  {
			i++;
			break;
		} else
			break;
	}
	if (!device && !walk && i < argc)
		device = argv[i++];
	if (!device && !walk) {
		fprintf(stderr, "usage: ntfsfind [--limit N] [--prefix DIR] (DEVICE | --walk DIR) WORDS…\n"
				"       ntfsfind --serve (DEVICE | --walk DIR | --device DEVICE --walk DIR)\n");
		return 64;
	}
	ntfs_log_set_handler(ntfs_log_handler_stderr);
	if (serving) {
		/* a table that cannot be read falls back to the walk, without the library's remarks on the way */
		if (walk)
			ntfs_log_set_handler(ntfs_log_handler_null);
		serve(device, walk);
		return 0;
	}
	for (; i < argc; i++) {
		if (*query)
			strlcat(query, " ", sizeof(query));
		strlcat(query, argv[i], sizeof(query));
	}
	{
		double ms;
		size_t total, shown;
		const char *how;

		if (walk && device)
			ntfs_log_set_handler(ntfs_log_handler_null);
		how = build_index(device, walk, &ms);
		if (!how)
			die("the drive could not be read");
		total = search(query, limit, emit_path, (void *)prefix, &shown);
		fflush(stdout);
		fprintf(stderr, "%zu found%s — %zu items indexed in %.1f s%s\n", total,
			shown < total ? " (not all shown)" : "", shown_count(), ms / 1000.0,
			strcmp(how, "walk") ? "" : " by walking the folders");
		return total ? 0 : 1;
	}
}
