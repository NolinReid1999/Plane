import os, sys, struct, plistlib, time

mount_pt = sys.argv[1]
vol_name = sys.argv[2]
bookmark_path = sys.argv[3]
ds_store_path = os.path.join(mount_pt, ".DS_Store")

bg_dir = os.path.join(mount_pt, ".background")
bg_file = os.path.join(bg_dir, "background.tiff")
st_vol = os.stat(mount_pt)
st_dir = os.stat(bg_dir)
st_file = os.stat(bg_file)

# Build Classic Mac Alias v2 record (standard mac_alias format for Finder backgroundImageAlias)
MAC_EPOCH_DELTA = 2082844800  # seconds between 1904-01-01 and 1970-01-01
vol_cdate = int(getattr(st_vol, "st_birthtime", st_vol.st_ctime)) + MAC_EPOCH_DELTA
file_cdate = int(getattr(st_file, "st_birthtime", st_file.st_ctime)) + MAC_EPOCH_DELTA

vol_name_b = vol_name.encode("mac_roman", errors="replace")[:27]
file_name_b = b"background.tiff"[:63]

# Fixed 150-byte Alias v2 header
alias_body = bytearray()
alias_body += struct.pack(">IHH", 0, 0, 2)                 # appinfo, record_size (patched later), version=2
alias_body += struct.pack(">H", 0)                          # kind = 0 (file)
alias_body += struct.pack(">B", len(vol_name_b)) + vol_name_b.ljust(27, b"\x00")
alias_body += struct.pack(">I", vol_cdate & 0xFFFFFFFF)     # volume creation date
alias_body += b"H+"                                         # fsType = HFS+
alias_body += struct.pack(">H", 5)                          # diskType = ejectable/other
alias_body += struct.pack(">I", st_dir.st_ino & 0xFFFFFFFF) # parent CNID (.background)
alias_body += struct.pack(">B", len(file_name_b)) + file_name_b.ljust(63, b"\x00")
alias_body += struct.pack(">I", st_file.st_ino & 0xFFFFFFFF)# target CNID (background.tiff)
alias_body += struct.pack(">I", file_cdate & 0xFFFFFFFF)    # target creation date
alias_body += b"\x00\x00\x00\x00"                           # file type
alias_body += b"\x00\x00\x00\x00"                           # file creator
alias_body += struct.pack(">hh", -1, -1)                    # nlvl_from, nlvl_to
alias_body += struct.pack(">I", 0x00000D02)                 # vol attributes
alias_body += struct.pack(">H", 0)                          # vol fs id
alias_body += b"\x00" * 10                                  # reserved
assert len(alias_body) == 150, f"expected 150, got {len(alias_body)}"

def add_tag(tag_id, payload):
    alias_body.extend(struct.pack(">hH", tag_id, len(payload)))
    alias_body.extend(payload)
    if len(payload) % 2 == 1:
        alias_body.append(0)

# Tag 0: parent folder name (.background)
add_tag(0, b".background")
# Tag 1: parent CNIDs up to root
add_tag(1, struct.pack(">I", st_dir.st_ino & 0xFFFFFFFF))
# Tag 2: Carbon path (vol:.background:background.tiff)
add_tag(2, f"{vol_name}:.background:background.tiff".encode("mac_roman", errors="replace"))
# Tag 14: Unicode target filename
u_file = "background.tiff".encode("utf-16-be")
add_tag(14, struct.pack(">H", len("background.tiff")) + u_file)
# Tag 15: Unicode volume name
u_vol = vol_name.encode("utf-16-be")
add_tag(15, struct.pack(">H", len(vol_name)) + u_vol)
# Tag 18: POSIX relative path from volume root
add_tag(18, b".background/background.tiff")
# Tag 19: Volume mount path
add_tag(19, mount_pt.encode("utf-8"))
# Tag -1: End marker
alias_body.extend(struct.pack(">hH", -1, 0))
# Patch total record size at offset 4..6
struct.pack_into(">H", alias_body, 4, len(alias_body))
alias_bytes = bytes(alias_body)

bookmark_bytes = open(bookmark_path, "rb").read()

# Construct bwsp and icvp binary plists
bwsp_blob = plistlib.dumps({
    "ContainerShowSidebar": False,
    "ShowPathbar": False,
    "ShowSidebar": False,
    "ShowStatusBar": False,
    "ShowTabView": False,
    "ShowToolbar": False,
    "WindowBounds": "{{300, 240}, {640, 428}}",
}, fmt=plistlib.FMT_BINARY)

icvp_blob = plistlib.dumps({
    "arrangeBy": "none",
    "backgroundColorBlue": 0.99,
    "backgroundColorGreen": 0.97,
    "backgroundColorRed": 0.96,
    "backgroundImageAlias": alias_bytes,
    "backgroundImageBookmark": bookmark_bytes,
    "backgroundType": 2,
    "gridOffsetX": 0.0,
    "gridOffsetY": 0.0,
    "gridSpacing": 100.0,
    "iconSize": 112.0,
    "labelOnBottom": True,
    "showIconPreview": True,
    "showItemInfo": False,
    "textSize": 13.0,
    "viewOptionsVersion": 1,
}, fmt=plistlib.FMT_BINARY)

def encode_record(filename, code, dtype, val):
    u16 = filename.encode("utf-16-be")
    out = struct.pack(">I", len(filename)) + u16 + code.encode("ascii") + dtype.encode("ascii")
    if dtype == "long":
        out += struct.pack(">I", val)
    elif dtype == "type":
        out += val.encode("ascii")
    elif dtype == "blob":
        out += struct.pack(">I", len(val)) + val
    else:
        raise ValueError(dtype)
    return out

records = [
    (".", "bwsp", "blob", bwsp_blob),
    (".", "icvp", "blob", icvp_blob),
    (".", "vSrn", "long", 1),
    (".", "vstl", "type", "icnv"),
    ("Applications", "Iloc", "blob", struct.pack(">IIHH4s", 464, 206, 0xFFFF, 0xFFFF, b"\x00\x00\x00\x00")),
    ("LiteView.app", "Iloc", "blob", struct.pack(">IIHH4s", 176, 206, 0xFFFF, 0xFFFF, b"\x00\x00\x00\x00")),
]
# Sort strictly by (filename.lower(), code) as required by Finder B-tree
records.sort(key=lambda r: (r[0].lower(), r[1]))

# Build leaf B-tree node (block 2, 4096 bytes)
leaf = bytearray()
leaf += struct.pack(">II", 0, len(records))  # next_id=0 (leaf), record count
for fn, code, dtype, val in records:
    leaf += encode_record(fn, code, dtype, val)
assert len(leaf) <= 4096, f"leaf overflow: {len(leaf)}"
leaf_padded = bytes(leaf).ljust(4096, b"\x00")

# Build DSDB superblock (block 1, 32 bytes)
dsdb = struct.pack(">IIIII", 2, 0, len(records), 1, 4096).ljust(32, b"\x00")

# Build Buddy root block (block 0, 2048 bytes at offset 8192)
root_blk = bytearray()
root_blk += struct.pack(">II", 3, 0)  # num_offsets=3, unknown=0
# Block addresses (offset | log2(size))
root_blk += struct.pack(">III", 8192 | 11, 64 | 5, 4096 | 12)
# Pad offset table to 256 entries (1024 bytes total after 8-byte header)
root_blk += b"\x00" * ((256 - 3) * 4)
# TOC: 1 entry ('DSDB' -> block 1)
root_blk += struct.pack(">I", 1)
root_blk += struct.pack(">B", 4) + b"DSDB" + struct.pack(">I", 1)
# 32 buddy freelists matching exact macOS 27.3 layout for blocks at (0..31 header, 64..95 blk1, 4096..8191 blk2, 8192..10239 blk0)
freelists = {
    5: [32, 96],
    7: [128],
    8: [256],
    9: [512],
    10: [1024],
    11: [2048, 10240],
    12: [12288],
}
for k in range(14, 31):
    freelists[k] = [1 << k]
for k in range(32):
    lst = freelists.get(k, [])
    root_blk += struct.pack(">I", len(lst))
    for addr in lst:
        root_blk += struct.pack(">I", addr)
assert len(root_blk) <= 2048
root_padded = bytes(root_blk).ljust(2048, b"\x00")

# Assemble exact 10244-byte file (4-byte alignment prefix + 10240-byte buddy space)
buf = bytearray(10244)
struct.pack_into(">I4sIII", buf, 0, 1, b"Bud1", 8192, 2048, 8192)
buf[4 + 64 : 4 + 64 + 32] = dsdb
buf[4 + 4096 : 4 + 4096 + 4096] = leaf_padded
buf[4 + 8192 : 4 + 8192 + 2048] = root_padded

with open(ds_store_path, "wb") as f:
    f.write(buf)
print(f"Wrote {ds_store_path} ({len(buf)} bytes, leaf used {len(leaf)}/4096 bytes)")
