#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "base.h"
#include "kernel.h"

struct fs_identity {
	bool exists;
	dev_t device;
	ino_t inode;
	off_t size;
	time_t modified;
};

static bool fs_stat(const char *path, struct fs_identity *out)
{
	struct stat st;
	if (stat(path, &st) != 0) {
		out->exists = false;
		return false;
	}
	*out = (struct fs_identity){
		.exists = true,
		.device = st.st_dev,
		.inode = st.st_ino,
		.size = st.st_size,
		.modified = st.st_mtime,
	};
	return true;
}

static bool fs_same(const struct fs_identity *left,
		    const struct fs_identity *right)
{
	return (left->exists == right->exists &&
		left->device == right->device && left->inode == right->inode &&
		left->size == right->size &&
		left->modified == right->modified) != 0;
}

static bool fs_backup_path(const char *target, size_t length,
			   char out[KERNEL_PATH_LIMIT])
{
	static const char suffix[] = ".emission";
	if (length > KERNEL_PATH_LIMIT - sizeof(suffix)) {
		return false;
	}
	memcpy(out, target, length);
	memcpy(out + length, suffix, sizeof(suffix));
	return true;
}

kernel_status kernel_fs_recover(const char *target_path, bool *out_recovered)
{
	if (target_path == nullptr || out_recovered == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_recovered = false;
	char backup[KERNEL_PATH_LIMIT];
	if (!fs_backup_path(target_path, strlen(target_path), backup)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	struct fs_identity target = { .exists = false };
	errno = 0;
	if (fs_stat(target_path, &target)) {
		struct fs_identity residue = { .exists = false };
		errno = 0;
		if (!fs_stat(backup, &residue)) {
			return errno == ENOENT ? KERNEL_STATUS_OK :
						 KERNEL_STATUS_IO_FAILURE;
		}
		return remove(backup) == 0 ? KERNEL_STATUS_OK :
					     KERNEL_STATUS_IO_FAILURE;
	}
	if (errno != ENOENT) {
		return KERNEL_STATUS_IO_FAILURE;
	}
	struct fs_identity residual = { .exists = false };
	errno = 0;
	if (!fs_stat(backup, &residual)) {
		return errno == ENOENT ? KERNEL_STATUS_OK :
					 KERNEL_STATUS_IO_FAILURE;
	}
	if (rename(backup, target_path) != 0) {
		return KERNEL_STATUS_IO_FAILURE;
	}
	*out_recovered = true;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_fs_commit(const char *staging_path,
			       const char *target_path,
			       bool *out_rollback_failed)
{
	if (staging_path == nullptr || target_path == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (out_rollback_failed != nullptr) {
		*out_rollback_failed = false;
	}
	bool recovered = false;
	kernel_status status = kernel_fs_recover(target_path, &recovered);
	(void)recovered;
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	char backup[KERNEL_PATH_LIMIT];
	struct fs_identity baseline = { .exists = false };
	bool moved_aside = false;
	bool other_writer = false;
	if (!fs_backup_path(target_path, strlen(target_path), backup)) {
		status = KERNEL_STATUS_INVALID_CALL;
		goto fail;
	}
	errno = 0;
	if (!fs_stat(target_path, &baseline) && errno != ENOENT) {
		status = KERNEL_STATUS_IO_FAILURE;
		goto fail;
	}
	moved_aside = rename(target_path, backup) == 0;
	if (!moved_aside && errno != ENOENT) {
		status = KERNEL_STATUS_IO_FAILURE;
		goto fail;
	}
	if (moved_aside) {
		struct fs_identity moved = { .exists = false };
		if (!fs_stat(backup, &moved)) {
			status = KERNEL_STATUS_IO_FAILURE;
			goto fail;
		}
		if (!fs_same(&baseline, &moved)) {
			status = KERNEL_STATUS_CONFLICT;
			goto fail;
		}
	}
	struct fs_identity slot = { .exists = false };
	if (fs_stat(target_path, &slot)) {
		other_writer = true;
		status = KERNEL_STATUS_CONFLICT;
		goto fail;
	}
	if (rename(staging_path, target_path) != 0) {
		status = KERNEL_STATUS_IO_FAILURE;
		goto fail;
	}

	if (moved_aside) {
		(void)remove(backup);
	}
	return KERNEL_STATUS_OK;
fail:
	if (moved_aside) {
		if (other_writer) {
			if (out_rollback_failed != nullptr) {
				*out_rollback_failed = true;
			}
		} else if (rename(backup, target_path) != 0 &&
			   out_rollback_failed != nullptr) {
			*out_rollback_failed = true;
		}
	}
	(void)remove(staging_path);
	return status;
}

kernel_status kernel_fs_discard(const char *staging_path)
{
	if (staging_path == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (remove(staging_path) != 0 && errno != ENOENT) {
		return KERNEL_STATUS_IO_FAILURE;
	}
	return KERNEL_STATUS_OK;
}
