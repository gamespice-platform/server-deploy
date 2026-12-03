// Rewrites one file inside a Godot 4 .pck in place, for the web bench (tools/web_bench.mjs): the bench serves the pinned PROD shell
// with res://client/content.json changed so a locally built, unsigned game pack mounts (see trustUnsigned in local_shell_server.mjs).
// In place means the new bytes must fit the old entry: they are padded with trailing spaces (fine for JSON) and nothing else in the
// pck moves, so embed.html's fileSizes stay right. The entry's md5 is recomputed. Refuses an encrypted directory or file.
//
//   node tools/pck_patch.mjs <in.pck> <out.pck> <res path> <file with new bytes>     (by hand)
//   node tools/pck_patch.mjs --cat <in.pck> <res path>                               (print one file)
import crypto from 'node:crypto';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

const PACK_DIR_ENCRYPTED = 1, PACK_REL_FILEBASE = 2, FILE_ENCRYPTED = 1;

// Godot 4 pck (format 2..4): magic GDPC, u32 format, u32 x3 version, u32 flags, u64 file_base, (format >= 3) u64 dir_offset,
// 16 reserved u32; the directory is u32 count, then per file: u32 path length, path (NUL padded), u64 offset, u64 size, md5[16], u32 flags.
function directory(buf) {
  if (buf.toString('latin1', 0, 4) !== 'GDPC') throw new Error('not a pck (no GDPC magic)');
  const format = buf.readUInt32LE(4), flags = buf.readUInt32LE(20);
  if (format < 2 || format > 4) throw new Error(`pck format ${format} is not one this patcher knows`);
  if (flags & PACK_DIR_ENCRYPTED) throw new Error('pck directory is encrypted');
  const fileBase = Number(buf.readBigUInt64LE(24));
  let at = format >= 3 ? Number(buf.readBigUInt64LE(32)) : 32 + 16 * 4;
  const base = flags & PACK_REL_FILEBASE ? fileBase : 0;
  const count = buf.readUInt32LE(at); at += 4;
  const files = new Map();
  for (let i = 0; i < count; i++) {
    const len = buf.readUInt32LE(at); at += 4;
    const name = buf.toString('utf8', at, at + len).replace(/\0+$/, ''); at += len;
    files.set(name.replace(/^res:\/\//, ''), {
      offset: base + Number(buf.readBigUInt64LE(at)), size: Number(buf.readBigUInt64LE(at + 8)), md5At: at + 16, flags: buf.readUInt32LE(at + 32),
    });
    at += 36;
  }
  return files;
}

function entryOf(buf, resPath) {
  const e = directory(buf).get(resPath.replace(/^res:\/\//, ''));
  if (!e) throw new Error(`${resPath} is not in the pck`);
  if (e.flags & FILE_ENCRYPTED) throw new Error(`${resPath} is encrypted in the pck`);
  return e;
}

export function readPckFile(buf, resPath) {
  const e = entryOf(buf, resPath);
  return buf.subarray(e.offset, e.offset + e.size);
}

// Returns a copy of `buf` with `resPath`'s bytes replaced by `bytes`, padded to the old size with spaces.
export function patchPckFile(buf, resPath, bytes) {
  const e = entryOf(buf, resPath);
  if (bytes.length > e.size) throw new Error(`${resPath}: ${bytes.length} new bytes do not fit the ${e.size} of the old entry`);
  const out = Buffer.from(buf);
  const body = Buffer.alloc(e.size, 0x20);
  bytes.copy(body);
  body.copy(out, e.offset);
  crypto.createHash('md5').update(body).digest().copy(out, e.md5At);
  return out;
}

// The shell's content.json with require_signed_manifests off and its trusted keys kept: an unsigned manifest (a local dry run) mounts,
// and a signed one (every prod pack) is still checked against the keys (GSCloudClient verify's opportunistic check). Compact, so it fits.
export function unsignedContentJson(old) {
  const cfg = JSON.parse(old.toString('utf8'));
  cfg.require_signed_manifests = false;
  return Buffer.from(JSON.stringify(cfg), 'utf8');
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const a = process.argv.slice(2);
  if (a[0] === '--cat' && a.length === 3) process.stdout.write(readPckFile(fs.readFileSync(a[1]), a[2]));
  else if (a.length === 4) fs.writeFileSync(a[1], patchPckFile(fs.readFileSync(a[0]), a[2], fs.readFileSync(a[3])));
  else { console.error('usage: node tools/pck_patch.mjs <in.pck> <out.pck> <res path> <new file> | --cat <in.pck> <res path>'); process.exit(2); }
}
