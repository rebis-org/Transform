// GENERATED from src/common/pipeline/sources/vocabulary/formats.pkl.
// Do not edit by hand.

#include "tables.h"

static const char *const aliases_zip[] = { "zip", "xpi", "cbz", "jar", "apk",
					   "aar", "ear", "war", "ipa", NULL };
static const char *const aliases_tar[] = { "tar", NULL };
static const char *const aliases_tgz[] = { "tgz", "tar.gz", NULL };
static const char *const aliases_tbz2[] = { "tbz2", "tar.bz2", NULL };
static const char *const aliases_txz[] = { "txz", "tar.xz", NULL };
static const char *const aliases_tzst[] = { "tzst", "tar.zst", NULL };
static const char *const aliases_gzip[] = { "gz", "gzip", NULL };
static const char *const aliases_zlib[] = { "zlib", "zz", NULL };
static const char *const aliases_xz[] = { "xz", NULL };
static const char *const aliases_zstd[] = { "zst", "zstd", NULL };
static const char *const aliases_lzma[] = { "lzma", NULL };
static const char *const aliases_lzma2[] = { "lzma2", NULL };
static const char *const aliases_seven_zip[] = { "7z", "cb7", NULL };
static const char *const aliases_rar[] = { "rar", "cbr", NULL };
static const char *const aliases_bzip2[] = { "bz2", "bzip2", NULL };
static const char *const aliases_lz4[] = { "lz4", NULL };
static const char *const aliases_deflate[] = { "deflate", "raw", NULL };
static const char *const aliases_brotli[] = { "br", "brotli", NULL };
static const char *const aliases_lzo[] = { "lzo", NULL };
static const char *const aliases_ppmd[] = { "ppmd", NULL };
static const char *const aliases_delta[] = { "delta", NULL };
static const char *const aliases_bcj[] = { "bcj", NULL };
static const char *const aliases_bcj2[] = { "bcj2", NULL };
static const char *const aliases_cpio[] = { "cpio", NULL };
static const char *const aliases_xar[] = { "xar", NULL };
static const char *const aliases_pkg[] = { "pkg", NULL };
static const char *const aliases_xip[] = { "xip", NULL };
static const char *const aliases_wim[] = { "wim", "swm", NULL };
static const char *const aliases_squashfs[] = { "squashfs", "sqfs", NULL };
static const char *const aliases_iso[] = { "iso", NULL };
static const char *const aliases_dwarfs[] = { "dwarfs", NULL };
static const char *const aliases_apfs[] = { "apfs", NULL };

const struct kernel_kind_row kernel_kind_table[] = {
	{ "zip", aliases_zip },
	{ "tar", aliases_tar },
	{ "tgz", aliases_tgz },
	{ "tbz2", aliases_tbz2 },
	{ "txz", aliases_txz },
	{ "tzst", aliases_tzst },
	{ "gzip", aliases_gzip },
	{ "zlib", aliases_zlib },
	{ "xz", aliases_xz },
	{ "zstd", aliases_zstd },
	{ "lzma", aliases_lzma },
	{ "lzma2", aliases_lzma2 },
	{ "sevenZip", aliases_seven_zip },
	{ "rar", aliases_rar },
	{ "bzip2", aliases_bzip2 },
	{ "lz4", aliases_lz4 },
	{ "deflate", aliases_deflate },
	{ "brotli", aliases_brotli },
	{ "lzo", aliases_lzo },
	{ "ppmd", aliases_ppmd },
	{ "delta", aliases_delta },
	{ "bcj", aliases_bcj },
	{ "bcj2", aliases_bcj2 },
	{ "cpio", aliases_cpio },
	{ "xar", aliases_xar },
	{ "pkg", aliases_pkg },
	{ "xip", aliases_xip },
	{ "wim", aliases_wim },
	{ "squashfs", aliases_squashfs },
	{ "iso", aliases_iso },
	{ "dwarfs", aliases_dwarfs },
	{ "apfs", aliases_apfs },
};
const size_t kernel_kind_count = 32;

const struct kernel_kind_compound kernel_kind_compounds[] = {
	{ ".tar.gz", 3 },  { ".tar.bz2", 4 }, { ".tar.xz", 5 },
	{ ".tar.zst", 6 }, { ".tgz", 3 },     { ".tbz2", 4 },
	{ ".txz", 5 },	   { ".tzst", 6 },
};
const size_t kernel_kind_compound_count = 8;

const struct kernel_volume_scheme kernel_volume_schemes[] = {
	{ KERNEL_FORMAT_ZIP, ".z", "", ".zip", 2, 2, 1, false, false },
	{ KERNEL_FORMAT_RAR, ".part", ".rar", NULL, 1, 1, 2, false, false },
	{ KERNEL_FORMAT_SEVENZIP, ".", "", NULL, 3, 3, 2, false, true },
	{ KERNEL_FORMAT_TAR, ".part", "", NULL, 1, 1, 2, false, false },
	{ KERNEL_FORMAT_WIM, "", ".swm", NULL, 1, 0, 2, true, false },
	{ KERNEL_FORMAT_WIM, "", ".wim", NULL, 1, 0, 2, true, false },
};
const size_t kernel_volume_scheme_count = 6;

const struct kernel_volume_base kernel_volume_bases[] = {
	{ "7z", KERNEL_FORMAT_SEVENZIP },
	{ "tar", KERNEL_FORMAT_TAR },
	{ "zip", KERNEL_FORMAT_ZIP },
};
const size_t kernel_volume_base_count = 3;
