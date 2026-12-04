#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# 20261121 (c) William Fonkou Tambe

function usage {
	cat << __EOF__
usage: $(basename "${0}") [options] <image>

	Utility that creates a standard BIOS partition table on <image>
	writing it with boot-code, data in the gap before the first
	partition and up to four primary partitions.

	Each partition is written in the slot of its option: when a slot is
	not specified but a later one is, it gets a one-sector placeholder
	of type 0x00. Partitions start on 1 MiB boundaries, the first one
	after the gap given by -s, and the size of one written from a file
	is rounded up to 1 MiB.

	A partition file can be prefixed with its MBR partition type in hex
	followed by a colon (e.g. -4 0x83:rootfs.ext2); otherwise the default
	type of its slot is used. A file whose name starts like such a prefix
	can be given as ./<file>.

options:

-0 <file>
	boot-code to write in <image> first 440 bytes; it may be up to
	512 bytes, but bytes 440-511 are replaced by the MBR disk signature
	and partition table.
	If not specified, nothing is used.

-g <file>
	data to write in <image> gap, right after the MBR sector; it may
	be up to <gap> MiB less that sector, <gap> given by -s.
	If not specified, nothing is used.

-1 [<type>:]<file>
	data to write in <image> first partition; default type 0x0c.
	If not specified, an empty FAT32 filesystem of the size given by -s
	is used, 33 MiB by default.

-2 [<type>:]<file>
	data to write in <image> second partition; default type 0xf8.
	If not specified, nothing is used.

-3 [<type>:]<file>
	data to write in <image> third partition; default type 0x8a.
	If not specified, nothing is used.

-4 [<type>:]<file>
	data to write in <image> fourth partition; default type 0x83.
	If not specified, nothing is used.

-s <gap>[,<fat>]
	comma-separated sizes in MiB, whole numbers above 0; a size left
	empty or missing keeps its default (e.g. -s ,64 only sets <fat>).
	<gap> is the gap between the MBR sector and the first partition,
	less that sector: the first partition starts at <gap> MiB, and the
	file of -g must fit in the gap; default 1.
	<fat> is the size of the empty FAT32 filesystem used in the first
	partition when -1 is not specified, at least 33: a FAT32 holds at
	least 65525 clusters; default 33.

-h
	Show this help.
__EOF__
}

# Print error $1 and exit; with a second argument, also print the usage.
function die {
	echo "error: $1" >&2
	[ $# -lt 2 ] || usage >&2
	exit 1
}

imgfile=""
# Files given with -0 to -4: slot 0 is the boot-code, 1 to 4 the partitions.
slot=("" "" "" "" "")
# File given with -g, written right after the MBR sector, in the gap
# before the first partition.
gapfile=""
# Default partition type of slots 1 to 4, and the type used for each slot.
deftype=("" 0x0c 0xf8 0x8a 0x83)
slottype=("${deftype[@]}")
# Partition type prefix of a file: 0x, hex digits and a colon.
typere='^0[xX]([0-9a-fA-F]+):(.*)$'
# Default sizes in MiB of -s, and the sizes used: the gap between the MBR
# sector and the first partition, then the FAT32 filesystem of the first
# partition when -1 is not specified.
defsize=(1 33)
size=("${defsize[@]}")
# Smallest size in MiB of that FAT32. A FAT32 holds at least 65525
# clusters, else FatFs takes it for a FAT16 and does not mount it, whereas
# mkfs.fat makes it with a mere warning. Up to 260 MiB, mkfs.fat makes
# clusters of 512 bytes, the smallest: 32 MiB holds 64496 of them, and
# 33 MiB 66512.
minfat=33
# Argument of -s: up to two comma-separated sizes, each of which may be empty.
sizesre='^([^,]*)(,([^,]*))?$'

while [ $# -gt 0 ]; do
	case "$1" in
		-[0-4])
			[ -n "$2" ] || die "option $1 requires an argument" usage
			n="${1#-}"
			f="$2"
			slottype[n]="${deftype[n]}"
			if [[ ${f} =~ ${typere} ]]; then
				(( n > 0 )) || die "option -0 takes no partition type: ${f}"
				(( ${#BASH_REMATCH[1]} <= 2 )) || die "invalid partition type: 0x${BASH_REMATCH[1]}"
				slottype[n]="$(printf '0x%02x' "$(( 16#${BASH_REMATCH[1]} ))")"
				f="${BASH_REMATCH[2]}"
				[ -n "${f}" ] || die "option $1 is missing a file after its partition type" usage
			fi
			slot[n]="${f}"
			shift
			;;
		-g)
			[ -n "$2" ] || die "option $1 requires an argument" usage
			gapfile="$2"
			shift
			;;
		-s)
			[ -n "$2" ] || die "option $1 requires an argument" usage
			[[ $2 =~ ${sizesre} ]] || die "option $1 takes up to two sizes: $2"
			size=("${BASH_REMATCH[1]:-${defsize[0]}}" "${BASH_REMATCH[3]:-${defsize[1]}}")
			# Whole MiB above 0: genimage reads a leading zero
			# as octal, and the gap holds at least the MBR sector.
			for s in "${size[@]}"; do
				[[ ${s} =~ ^[1-9][0-9]*$ ]] ||
					die "option $1 takes whole numbers of MiB above 0, without leading zero: ${s}"
			done
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		-*)
			die "invalid option: $1" usage
			;;
		*)
			[ -z "${imgfile}" ] || die "invalid extra argument: $1" usage
			imgfile="$1"
			;;
	esac
	shift
done

[ -n "${imgfile}" ] || die "image file missing" usage

for n in 0 1 2 3 4; do
	f="${slot[n]}"
	[ -z "${f}" ] || { [ -f "${f}" ] && [ -r "${f}" ] && [ -s "${f}" ]; } ||
		die "-${n} file missing, unreadable or empty: ${f}"
done
[ -z "${gapfile}" ] || { [ -f "${gapfile}" ] && [ -r "${gapfile}" ] && [ -s "${gapfile}" ]; } ||
	die "-g file missing, unreadable or empty: ${gapfile}"

# The boot-code must fit in the MBR sector; a bigger file is most likely
# the wrong one (e.g. an ELF file instead of the raw binary).
if [ -n "${slot[0]}" ] && (( $(wc -c < "${slot[0]}") > 512 )); then
	die "-0 file larger than 512 bytes: ${slot[0]}"
fi

# The -g file must fit in the gap less the MBR sector; genimage would
# otherwise refuse it as overlapping the first partition.
if [ -n "${gapfile}" ]; then
	gapmax=$(( size[0] * 1048576 - 512 ))
	gaplen="$(wc -c < "${gapfile}")"
	(( gaplen <= gapmax )) ||
		die "-g file of ${gaplen} bytes larger than the gap of ${gapmax} bytes given by -s: ${gapfile}"
fi

# Without -1, the first partition holds a FAT32 of at least minfat MiB.
if [ -z "${slot[1]}" ] && (( size[1] < minfat )); then
	die "option -s takes a FAT32 size of at least ${minfat} MiB: ${size[1]}"
fi

# Last partition slot to write; slot 1 is always written.
last=1
for n in 2 3 4; do
	[ -n "${slot[n]}" ] && last="${n}"
done

tmpdir="$(mktemp -d)" || die "mktemp failed"
trap 'rm -rf "${tmpdir}"' EXIT
mkdir -p "${tmpdir}/tmp"

# Print $1 as a genimage config string: \ " and $ are escaped, otherwise
# genimage (libconfuse) would e.g. expand ${HOME} found in a file name.
function cfgstr {
	printf '"%s"' "$(printf '%s' "$1" | sed -e 's/[\\"$]/\\&/g')"
}

# Print partition $1 of type $2 holding image $3, at offset $4 if given;
# without an image, print a one-sector placeholder of type 0x00 that only
# holds the slot.
function cfgpart {
	if [ -n "$3" ]; then
		cat << __EOF__

  partition $1 {
    partition-type = $2${4:+
    offset = $4}
    image = $(cfgstr "$3")
  }
__EOF__
	else
		cat << __EOF__

  partition $1 {
    partition-type = 0x00
    size = 512
  }
__EOF__
	fi
}

{
	if [ -z "${slot[1]}" ]; then
		cat << __EOF__
image fatpart.img {
  vfat { extraargs = "-F 32" }
  empty = true
  temporary = true
  size = ${size[1]}M
}

__EOF__
	fi

	# Align partitions on 1 MiB, as fdisk does: genimage's default of 512
	# bytes puts each one right after the one before, and leaves the blocks
	# of a file system straddling the pages of an SD card.
	cat << __EOF__
image $(cfgstr "$(basename -- "${imgfile}")") {
  hdimage {
    partition-table-type = "mbr"
    fill = true
    align = 1M
  }
__EOF__

	if [ -n "${slot[0]}" ]; then
		cat << __EOF__

  partition bootcode {
    in-partition-table = false
    offset = 0
    image = $(cfgstr "$(realpath -- "${slot[0]}")")
    holes = {"(440; 512)"}
  }
__EOF__
	fi

	# The -g file starts right after the MBR sector.
	if [ -n "${gapfile}" ]; then
		cat << __EOF__

  partition gap {
    in-partition-table = false
    offset = 512
    image = $(cfgstr "$(realpath -- "${gapfile}")")
  }
__EOF__
	fi

	# The first partition starts at the end of the gap given by -s, and
	# genimage places the others after it.
	f=fatpart.img
	[ -z "${slot[1]}" ] || f="$(realpath -- "${slot[1]}")"
	cfgpart part1 "${slottype[1]}" "${f}" "${size[0]}M"
	for (( n = 2; n <= last; n++ )); do
		if [ -n "${slot[n]}" ]; then
			cfgpart "part${n}" "${slottype[n]}" "$(realpath -- "${slot[n]}")"
		else
			cfgpart "part${n}"
		fi
	done

	echo "}"
} > "${tmpdir}/genimage.cfg"

# Show the generated configuration, then trace the genimage command.
echo "# genimage.cfg" >&2
cat "${tmpdir}/genimage.cfg" >&2

set -x
genimage --loglevel 9 --tmppath "${tmpdir}/tmp" --outputpath "$(dirname -- "${imgfile}")" --config "${tmpdir}/genimage.cfg" ||
	die "genimage failed"

exit 0
