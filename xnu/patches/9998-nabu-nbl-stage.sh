#!/bin/bash
# Stage nabu_backlight (nablight) into the SWEET hosted XNU tree.
# dxb runs patches/*.sh from the XNU source root BEFORE applying *.patch,
# so the hosted channel (bsd/kern/linux64_host.c) does not exist yet here.
set -euo pipefail

[[ "${MACHINE_CONFIG:-}" == SWEET ]] || exit 0
[[ "${HOSTED:-}" == "true" ]] || exit 0
[[ -f bsd/dev/sweet_ufs.c && -f bsd/kern/bsd_init.c && -f bsd/conf/files ]] || {
	echo "nbl: unexpected tree layout; skip" >&2; exit 1;
}
[[ -f bsd/dev/nabu_backlight.c ]] && { echo "nbl: already staged"; exit 0; }

cat > bsd/dev/nabu_backlight.c <<'EOF'
/*
 * nabu_backlight: send the iOS-side brightness to the host service process
 * (backlightd), which writes the Linux backlight sysfs brightness.
 * The request uses the linux64_hostcall() message channel, same as XnuDrm.
 */
#include <sys/types.h>
#include <sys/systm.h>
#include <sys/kernel.h>
#include <pexpert/pexpert.h>

struct nbl_req {
	uint32_t magic;   /* 'NBL1' */
	int32_t  level;   /* 0..100 percent */
	int32_t  max;     /* reserved, 0 */
	uint32_t pad;
};
struct nbl_rep {
	int32_t rc;
	uint32_t pad;
};

#define NBL_MAGIC 0x314C424EU /* 'NBL1' */

extern long linux64_hostcall(const void *req, unsigned long len, void *reply, unsigned long max);

long
nbl_set(int level)
{
	struct nbl_req req = { .magic = NBL_MAGIC, .level = level, .max = 0, .pad = 0 };
	struct nbl_rep rep = { .rc = -1, .pad = 0 };
	long r;

	printf("nablight: set %d%%\n", level);
	r = linux64_hostcall(&req, sizeof(req), &rep, sizeof(rep));
	if (r != (long)sizeof(rep)) {
		printf("nablight: hostcall failed (%ld)\n", r);
		return r < 0 ? r : -1;
	}
	printf("nablight: host reply rc=%d\n", rep.rc);
	return rep.rc;
}

void
nbl_start(void)
{
	int level = 80;

	if (PE_parse_boot_argn("nablight", &level, sizeof(level)) == FALSE) {
		level = 80;
	}
	if (level < 0)   level = 0;
	if (level > 100) level = 100;
	nbl_set(level);
}
EOF

python3 - <<'PY'
from pathlib import Path

f = Path('bsd/conf/files')
s = f.read_text()
if 'nabu_backlight.c' not in s:
    anchor = 'bsd/dev/sweet_ufs.c\t\t\tstandard\n'
    assert s.count(anchor) == 1, 'files anchor count %d' % s.count(anchor)
    f.write_text(s.replace(anchor, anchor + 'bsd/dev/nabu_backlight.c\t\t\tstandard\n', 1))

b = Path('bsd/kern/bsd_init.c')
s = b.read_text()
if 'nbl_start()' not in s:
    anchor = '\tbsd_init_kprintf("calling bsd_utaskbootstrap\\n");\n\tbsd_utaskbootstrap();'
    assert s.count(anchor) == 1, 'bsd_init anchor count %d' % s.count(anchor)
    ins = ('#if defined(ARM64_BOARD_CONFIG_SWEET)\n'
           '\t/* nabu: push the iOS brightness to the host backlight service */\n'
           '\textern void nbl_start(void);\n'
           '\tnbl_start();\n'
           '#endif\n\n')
    b.write_text(s.replace(anchor, ins + anchor, 1))
print('nbl stage ok')
PY
