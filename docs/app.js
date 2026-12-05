// Buckshot Roulette NX + Tachyon's Laboratory - browser builder.
// Runs 100% locally in the browser; nothing is uploaded.
"use strict";

const MAGIC = 0x43504447; // "GDPC"
const PACK_DIR_ENCRYPTED = 1;
const PACK_REL_FILEBASE = 2;
const HEADER_SIZE = 4 + 16 + 12 + 64;
const ALIGN = 16;
const OUT_DIR = "switch/buckshot_roulette/";

const $ = (id) => document.getElementById(id);
const pad = (n, a) => (a - (n % a)) % a;
const MB = (n) => Math.round(n / 1048576).toLocaleString("en") + " MB";

async function readBytes(blob, start, length) {
  return new Uint8Array(await blob.slice(start, start + length).arrayBuffer());
}

async function findPack(file) {
  if (file.size < 16) throw new Error("File is too small. Pick Buckshot Roulette.exe or tachyon_lab.pck.");
  const head = await readBytes(file, 0, 4);
  if (new DataView(head.buffer).getUint32(0, true) === MAGIC) return 0;
  const tail = await readBytes(file, file.size - 12, 12);
  const dv = new DataView(tail.buffer);
  if (dv.getUint32(8, true) !== MAGIC) throw new Error("No Godot pack found inside this file.");
  const size = Number(dv.getBigUint64(0, true));
  const start = file.size - 12 - size;
  const check = await readBytes(file, start, 4);
  if (new DataView(check.buffer).getUint32(0, true) !== MAGIC) throw new Error("Embedded Godot pack header is damaged.");
  return start;
}

async function readPack(file) {
  const start = await findPack(file);
  let dirBytes = 1 << 20;
  for (;;) {
    const buf = await readBytes(file, start, Math.min(dirBytes, file.size - start));
    const dv = new DataView(buf.buffer);
    let o = 4;
    const version = [dv.getUint32(o, true), dv.getUint32(o + 4, true), dv.getUint32(o + 8, true), dv.getUint32(o + 12, true)];
    o += 16;
    let flags = 0, fileBase = 0;
    if (version[0] >= 2) {
      flags = dv.getUint32(o, true);
      fileBase = Number(dv.getBigUint64(o + 4, true));
      o += 12;
    }
    o += 64;
    if (flags & PACK_DIR_ENCRYPTED) throw new Error("Encrypted pack is not supported.");
    if (flags & PACK_REL_FILEBASE) fileBase += start;
    const count = dv.getUint32(o, true);
    o += 4;
    const entries = [];
    const dec = new TextDecoder();
    let complete = true;
    for (let i = 0; i < count; i++) {
      if (o + 4 > buf.length) { complete = false; break; }
      const plen = dv.getUint32(o, true);
      o += 4;
      if (o + plen + 36 > buf.length) { complete = false; break; }
      const path = dec.decode(buf.subarray(o, o + plen)).replace(/\0+$/, "");
      o += plen;
      const off = Number(dv.getBigUint64(o, true));
      const size = Number(dv.getBigUint64(o + 8, true));
      const md5 = buf.slice(o + 16, o + 32);
      o += 32;
      if (version[0] >= 2) o += 4;
      entries.push({ path, offset: fileBase + off, size, md5, src: file });
    }
    if (complete) return { version, entries };
    if (dirBytes >= file.size - start) throw new Error("Pack directory is damaged.");
    dirBytes *= 4;
  }
}

const MD5_S = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  6, 10, 15, 21];
const MD5_K = Array.from({ length: 64 }, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32) >>> 0);

function md5(data) {
  const len = data.length;
  const total = (((len + 8) >> 6) + 1) * 64;
  const buf = new Uint8Array(total);
  buf.set(data);
  buf[len] = 0x80;
  const dv = new DataView(buf.buffer);
  dv.setUint32(total - 8, (len * 8) >>> 0, true);
  dv.setUint32(total - 4, Math.floor(len / 0x20000000), true);
  let a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  const M = new Uint32Array(16);
  for (let off = 0; off < total; off += 64) {
    for (let i = 0; i < 16; i++) M[i] = dv.getUint32(off + i * 4, true);
    let a = a0, b = b0, c = c0, d = d0;
    for (let i = 0; i < 64; i++) {
      let f, g;
      if (i < 16) { f = (b & c) | (~b & d); g = i; }
      else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
      else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
      else { f = c ^ (b | ~d); g = (7 * i) % 16; }
      const t = d; d = c; c = b;
      const x = (a + f + MD5_K[i] + M[g]) >>> 0;
      b = (b + ((x << MD5_S[i]) | (x >>> (32 - MD5_S[i])))) >>> 0;
      a = t;
    }
    a0 = (a0 + a) >>> 0; b0 = (b0 + b) >>> 0; c0 = (c0 + c) >>> 0; d0 = (d0 + d) >>> 0;
  }
  const out = new Uint8Array(16);
  const o = new DataView(out.buffer);
  [a0, b0, c0, d0].forEach((v, i) => o.setUint32(i * 4, v, true));
  return out;
}

function buildPack(version, items) {
  const enc = new TextEncoder();
  const names = items.map((it) => {
    const b = enc.encode(it.path);
    const n = new Uint8Array(b.length + pad(b.length, 4));
    n.set(b);
    return n;
  });
  const dirSize = 4 + names.reduce((s, n) => s + 4 + n.length + 16 + 16 + 4, 0);
  let fileBase = HEADER_SIZE + dirSize;
  fileBase += pad(fileBase, ALIGN);
  const offsets = [];
  let cur = 0;
  for (const it of items) {
    offsets.push(cur);
    cur += it.size + pad(it.size, ALIGN);
  }
  const head = new Uint8Array(fileBase);
  const dv = new DataView(head.buffer);
  dv.setUint32(0, MAGIC, true);
  dv.setUint32(4, 2, true);
  dv.setUint32(8, version[1], true);
  dv.setUint32(12, version[2], true);
  dv.setUint32(16, version[3], true);
  dv.setUint32(20, 0, true);
  dv.setBigUint64(24, BigInt(fileBase), true);
  let o = HEADER_SIZE;
  dv.setUint32(o, items.length, true);
  o += 4;
  items.forEach((it, i) => {
    dv.setUint32(o, names[i].length, true);
    o += 4;
    head.set(names[i], o);
    o += names[i].length;
    dv.setBigUint64(o, BigInt(offsets[i]), true);
    dv.setBigUint64(o + 8, BigInt(it.size), true);
    if (it.md5) head.set(it.md5, o + 16);
    o += 32;
    dv.setUint32(o, 0, true);
    o += 4;
  });
  const parts = [head];
  for (const it of items) {
    parts.push(it.data instanceof Uint8Array ? it.data : it.src.slice(it.data.offset, it.data.offset + it.size));
    const p = pad(it.size, ALIGN);
    if (p) parts.push(new Uint8Array(p));
  }
  return new Blob(parts);
}

async function iconJpeg(png) {
  const bmp = await createImageBitmap(new Blob([png], { type: "image/png" }));
  const c = document.createElement("canvas");
  c.width = c.height = 256;
  const g = c.getContext("2d");
  g.fillStyle = "#000";
  g.fillRect(0, 0, 256, 256);
  g.imageSmoothingEnabled = true;
  g.imageSmoothingQuality = "high";
  g.drawImage(bmp, 0, 0, 256, 256);
  const jpeg = await new Promise((res) => c.toBlob(res, "image/jpeg", 0.92));
  return { jpeg: new Uint8Array(await jpeg.arrayBuffer()), url: c.toDataURL("image/png") };
}

function setNroIcon(nro, jpeg) {
  const dv = new DataView(nro.buffer, nro.byteOffset, nro.byteLength);
  if (dv.getUint32(0x10, true) !== 0x304f524e) throw new Error("Invalid NRO file.");
  const end = dv.getUint32(0x18, true);
  let nacp = new Uint8Array(0), romfs = new Uint8Array(0);
  if (dv.getUint32(end, true) === 0x54455341) {
    const num = (o) => Number(dv.getBigUint64(end + o, true));
    nacp = nro.subarray(end + num(24), end + num(24) + num(32));
    romfs = nro.subarray(end + num(40), end + num(40) + num(48));
  }
  const hdr = new Uint8Array(0x38);
  const h = new DataView(hdr.buffer);
  h.setUint32(0, 0x54455341, true);
  h.setUint32(4, 0, true);
  h.setBigUint64(8, 0x38n, true);
  h.setBigUint64(16, BigInt(jpeg.length), true);
  h.setBigUint64(24, BigInt(0x38 + jpeg.length), true);
  h.setBigUint64(32, BigInt(nacp.length), true);
  h.setBigUint64(40, romfs.length ? BigInt(0x38 + jpeg.length + nacp.length) : 0n, true);
  h.setBigUint64(48, BigInt(romfs.length), true);
  return new Blob([nro.subarray(0, end), hdr, jpeg, nacp, romfs]);
}

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

async function crc32(blob, onProgress) {
  let crc = 0xffffffff;
  const CHUNK = 8 << 20;
  for (let pos = 0; pos < blob.size; pos += CHUNK) {
    const b = new Uint8Array(await blob.slice(pos, pos + CHUNK).arrayBuffer());
    for (let i = 0; i < b.length; i++) crc = CRC_TABLE[(crc ^ b[i]) & 0xff] ^ (crc >>> 8);
    onProgress(Math.min(1, (pos + CHUNK) / blob.size));
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function zip(entries) {
  const enc = new TextEncoder();
  const parts = [], central = [];
  let offset = 0;
  for (const e of entries) {
    const name = enc.encode(e.name);
    const lh = new Uint8Array(30 + name.length);
    const l = new DataView(lh.buffer);
    l.setUint32(0, 0x04034b50, true); l.setUint16(4, 20, true); l.setUint16(6, 0x0800, true);
    l.setUint16(8, 0, true); l.setUint32(14, e.crc, true); l.setUint32(18, e.blob.size, true);
    l.setUint32(22, e.blob.size, true); l.setUint16(26, name.length, true); lh.set(name, 30);
    parts.push(lh, e.blob);
    const ch = new Uint8Array(46 + name.length);
    const c = new DataView(ch.buffer);
    c.setUint32(0, 0x02014b50, true); c.setUint16(4, 20, true); c.setUint16(6, 20, true);
    c.setUint16(8, 0x0800, true); c.setUint32(16, e.crc, true); c.setUint32(20, e.blob.size, true);
    c.setUint32(24, e.blob.size, true); c.setUint16(28, name.length, true); c.setUint32(42, offset, true);
    ch.set(name, 46);
    central.push(ch);
    offset += lh.length + e.blob.size;
  }
  const cdSize = central.reduce((s, c) => s + c.length, 0);
  const end = new Uint8Array(22);
  const d = new DataView(end.buffer);
  d.setUint32(0, 0x06054b50, true); d.setUint16(8, entries.length, true);
  d.setUint16(10, entries.length, true); d.setUint32(12, cdSize, true); d.setUint32(16, offset, true);
  return new Blob([...parts, ...central, end], { type: "application/zip" });
}

// ---------------------------------------------------------------- state & UI

let manifest = null;
let pickedGame = null;
let pickedMod = null;
let pickedNro = null;
let lastOut = null;

function refreshSteps(built = false) {
  const stepIdx = built ? 3 : !pickedGame ? 0 : !pickedMod ? 1 : 2;
  ["step1", "step2", "step3", "step4"].forEach((id, i) => {
    const s = $(id);
    s.classList.toggle("active", i === stepIdx);
    s.classList.toggle("finished", i < stepIdx || (built && i === 3));
    s.classList.toggle("locked", i > stepIdx);
  });
  const count = (pickedGame ? 1 : 0) + (pickedMod ? 1 : 0) + (built ? 2 : 0);
  ["s1", "s2", "s3", "s4"].forEach((id, i) => $(id).classList.toggle("done", i < count));
  $("rackText").textContent = count + " of 4 ready";
  $("pickMod").disabled = !pickedGame;
  $("pickNro").disabled = !(pickedGame && pickedMod);
  $("build").disabled = !(pickedGame && pickedMod);
}

function showError(where, err) {
  const el = $(where);
  el.textContent = err ? (err.message || String(err)) : "";
  el.hidden = !err;
}

function logStep(key, state, note = "") {
  const li = document.querySelector(`#log li[data-k="${key}"]`);
  li.className = state;
  li.querySelector(".m").textContent = state === "ok" ? "✓" : state === "doing" ? "›" : state === "bad" ? "✗" : "·";
  li.querySelector(".n").textContent = note;
}

async function loadManifest() {
  if (manifest) return manifest;
  const r = await fetch("manifest.json", { cache: "no-cache" });
  if (!r.ok) throw new Error("Missing manifest.json on site.");
  manifest = await r.json();
  if (manifest.port_version) $("portVersion").textContent = manifest.port_version;
  return manifest;
}

async function pickGameFile(file) {
  showError("err1", null);
  $("pickedGame").hidden = true;
  pickedGame = null;
  refreshSteps(false);
  try {
    const m = await loadManifest();
    const { version, entries } = await readPack(file);
    const byPath = new Map(entries.map((e) => [e.path, e]));
    if (!byPath.has(m.check)) throw new Error("This is not Buckshot Roulette's game data.");
    let gameVersion = "unknown";
    const gv = byPath.get("res://scripts/GlobalVariables.gd");
    if (gv) {
      const code = new TextDecoder().decode(await readBytes(file, gv.offset, gv.size));
      const nr = code.match(/currentVersion_nr\s*=\s*"([^"]+)"/);
      const hf = code.match(/currentVersion_hotfix\s*=\s*(\d+)/);
      if (nr) gameVersion = nr[1] + (hf ? "." + hf[1] : "");
    }
    let icon = null;
    const ie = byPath.get(m.icon);
    if (ie) { try { icon = await iconJpeg(await readBytes(file, ie.offset, ie.size)); } catch (_) {} }
    pickedGame = { file, version, entries, gameVersion, icon };
    $("pFile").textContent = file.name;
    $("pGame").textContent = gameVersion;
    $("pSize").textContent = MB(file.size);
    const iconBox = $("gameIcon");
    iconBox.textContent = "";
    if (icon) {
      const img = new Image(); img.src = icon.url; img.alt = "Icon"; iconBox.appendChild(img);
    } else iconBox.textContent = "no icon";
    $("pickedGame").hidden = false;
    $("drop1").hidden = true;
    $("repickGameRow").hidden = false;
    refreshSteps(false);
  } catch (err) {
    showError("err1", err);
  }
}

async function pickModFiles(fileList) {
  showError("err2", null);
  $("pickedMod").hidden = true;
  pickedMod = null;
  refreshSteps(false);
  try {
    const files = Array.from(fileList || []);
    if (!files.length) return;
    let pckFile = null, loaderFile = null, overrideFile = null;
    for (const f of files) {
      const rel = (f.webkitRelativePath || f.name).replace(/\\/g, "/");
      if (rel.endsWith("/tachyon_lab.pck") || rel === "tachyon_lab.pck") pckFile = f;
      else if (rel.endsWith("/tachyon_lab/loader.gd") || rel === "tachyon_lab/loader.gd") loaderFile = f;
      else if (rel.endsWith("/override.cfg") || rel === "override.cfg") overrideFile = f;
    }
    if (!pckFile) throw new Error("Could not find tachyon_lab/tachyon_lab.pck in the selected folder.");
    const { entries } = await readPack(pckFile);
    if (!entries.some((e) => e.path === "res://tlab/core/mod.gd")) {
      throw new Error("tachyon_lab.pck does not look like Tachyon's Laboratory.");
    }
    pickedMod = { pckFile, entries, loaderFile, overrideFile };
    $("mPack").textContent = pckFile.name + " (" + MB(pckFile.size) + ")";
    $("mCount").textContent = entries.length + " files";
    $("mLoader").textContent = loaderFile ? "loader.gd + override.cfg found" : "tachyon_lab.pck only";
    $("pickedMod").hidden = false;
    $("drop2").hidden = true;
    $("repickModRow").hidden = false;
    refreshSteps(false);
  } catch (err) {
    showError("err2", err);
  }
}

function patchModText(path, code) {
  if (path === "res://tlab/shaders/catalyst_swirl.gdshader") {
    return code.replace("float hl = exp(-pow((l.x - 0.3) / 0.06, 2.0));", "float hl_x = (l.x - 0.3) / 0.06;\n\tfloat hl = exp(-(hl_x * hl_x));");
  }
  if (path === "res://tlab/scenes/env_patch.gd") {
    return code
      .replace(/\t\t\t\tvar light := _make_light\(L\)(\r?\n)/, '\t\t\t\tvar light := _make_light(L)$1\t\t\t\tlight.set_meta("tlab_area", area)$1')
      .replace('\tlight.shadow_enabled = bool(L.get("shadow", false))', "\tlight.shadow_enabled = false # Switch perf");
  }
  if (path === "res://tlab/scenes/env_ambient.gd") {
    return code
      .replace(/var viewblocker: ColorRect(\r?\n)/, 'var viewblocker: ColorRect$1var _nx_last_area := ""$1var _nx_lights: Node$1')
      .replace(/\tvar area: String = env_patch\.area_at\(cam\.global_position\.x\)(\r?\n)/,
        '\tvar area: String = env_patch.area_at(cam.global_position.x)$1' +
        '\tif area != _nx_last_area:$1\t\t_nx_last_area = area$1' +
        '\t\tif _nx_lights == null:$1\t\t\t_nx_lights = env_patch.root.get_node_or_null("TLabLights")$1' +
        '\t\tif _nx_lights:$1\t\t\tfor l in _nx_lights.get_children():$1\t\t\t\tif l is Light3D and l.has_meta("tlab_area"):$1\t\t\t\t\tl.visible = (l.get_meta("tlab_area") == area)$1');
  }
  if (path === "res://tlab/actors/uma_rig.gd") {
    return code.replace("\t\t\t\tif outline_px > 0.0:", "\t\t\t\tif false and outline_px > 0.0: # Switch perf");
  }
  if (path === "res://tlab/actors/cafe_kick.gd") {
    return code.replace("\tmat.next_pass = ol", "\t# Switch perf: skip outline pass");
  }
  if (path === "res://tlab/core/grade.gd") {
    return code.replace("\tvar cr = root.get_node_or_null(POSTER)", "\tvar cr = null # Switch perf: let NxCompat merge filters");
  }
  if (path === "res://tlab/actors/uma_springs.gd") {
    return code.replace(/\tvar first_frame := not initialized(\r?\n)\tinitialized = true(\r?\n)/,
      "\tvar first_frame := not initialized$1\tinitialized = true$2\tif not first_frame:$1\t\treturn # Switch perf$2");
  }
  if (path === "res://tlab/scenes/main_patch.gd") {
    return code.replace("\tkey.shadow_enabled = true", "\tkey.shadow_enabled = false # Switch perf");
  }
  if (path === "res://tlab/scenes/ending_dawn.gd") {
    return code.replace("\tsun.shadow_enabled = true", "\tsun.shadow_enabled = false # Switch perf");
  }
  if (path === "res://tlab/scenes/menu_patch.gd") {
    return code.replace('version.set_meta("tlab_suffix", "   |   TACHYON\'S LABORATORY " + mod.VERSION)',
      'version.set_meta("tlab_suffix", "   |   TACHYON\'S LABORATORY " + mod.VERSION + "   |   mod switch port v1.1 basti128")');
  }
  return code;
}

const MOD_PATCH_PATHS = new Set([
  "res://tlab/shaders/catalyst_swirl.gdshader", "res://tlab/scenes/env_patch.gd", "res://tlab/scenes/env_ambient.gd",
  "res://tlab/actors/uma_rig.gd", "res://tlab/actors/cafe_kick.gd", "res://tlab/core/grade.gd",
  "res://tlab/actors/uma_springs.gd", "res://tlab/scenes/main_patch.gd", "res://tlab/scenes/ending_dawn.gd",
  "res://tlab/scenes/menu_patch.gd",
]);

async function build() {
  const { file, version, entries, icon } = pickedGame;
  const m = await loadManifest();
  const enc = new TextEncoder(), dec = new TextDecoder();
  const bar = $("bar");

  logStep("read", "doing");
  const extra = new Map();
  for (const [path, url] of Object.entries(m.extra)) {
    const r = await fetch(url, { cache: "no-cache" });
    if (!r.ok) throw new Error("Failed to load " + url);
    extra.set(path, new Uint8Array(await r.arrayBuffer()));
  }

  const all = m.edit_all;
  for (const e of entries) {
    const specific = m.edits[e.path];
    const general = all && e.path.endsWith(all.suffix) && all.prefixes.some((p) => e.path.startsWith(p));
    if (!specific && !general) continue;
    const before = dec.decode(await readBytes(file, e.offset, e.size));
    let code = before;
    for (const [a, b] of specific || []) {
      if (!code.includes(a)) throw new Error("Unsupported game version: " + e.path + " changed.");
      code = code.split(a).join(b);
    }
    if (general) for (const [a, b] of all.pairs) code = code.split(a).join(b);
    if (code !== before) extra.set(e.path, enc.encode(code));
  }
  logStep("read", "ok", entries.length + " base files");
  bar.value = 0.1;

  logStep("mod", "doing");
  const modItems = [];
  for (const e of pickedMod.entries) {
    if (MOD_PATCH_PATHS.has(e.path)) {
      const before = dec.decode(await readBytes(e.src, e.offset, e.size));
      const after = patchModText(e.path, before);
      extra.set(e.path, enc.encode(after));
    } else {
      modItems.push(e);
    }
  }
  if (pickedMod.loaderFile) {
    let loaderTxt = await pickedMod.loaderFile.text();
    const norm = loaderTxt.replace(/\r\n/g, "\n");
    const oldBlk = '\tif not FileAccess.file_exists(pack):\n\t\t_notice("Tachyon\'s Laboratory: \'%s\' is missing.\\nExtract the whole mod ZIP into the game folder." % PACK_FILE)\n\t\treturn\n\tif not ProjectSettings.load_resource_pack(pack, false):\n\t\t_notice("Tachyon\'s Laboratory: the content pack could not be loaded.\\nRe-extract the mod ZIP.")\n\t\treturn';
    const newBlk = '\tif not FileAccess.file_exists("res://tlab/core/mod.gd"):\n\t\tif not FileAccess.file_exists(pack):\n\t\t\t_notice("Tachyon\'s Laboratory: \'%s\' is missing.\\nExtract the whole mod ZIP into the game folder." % PACK_FILE)\n\t\t\treturn\n\t\tif not ProjectSettings.load_resource_pack(pack, false):\n\t\t\t_notice("Tachyon\'s Laboratory: the content pack could not be loaded.\\nRe-extract the mod ZIP.")\n\t\t\treturn';
    if (norm.includes(oldBlk)) loaderTxt = norm.replace(oldBlk, newBlk);
    extra.set("res://tachyon_lab/loader.gd", enc.encode(loaderTxt));
    let cfg = dec.decode(extra.get("res://override.cfg"));
    cfg = cfg.replace("[rendering]", 'TachyonLabLoader="res://tachyon_lab/loader.gd"\n\n[rendering]');
    extra.set("res://override.cfg", enc.encode(cfg));
  }
  logStep("mod", "ok", pickedMod.entries.length + " mod files patched");
  bar.value = 0.25;

  logStep("pack", "doing");
  const items = [];
  for (const e of entries) {
    if (!extra.has(e.path)) items.push({ path: e.path, size: e.size, md5: e.md5, src: e.src, data: { offset: e.offset } });
  }
  for (const e of modItems) {
    if (!extra.has(e.path)) items.push({ path: e.path, size: e.size, md5: e.md5, src: e.src, data: { offset: e.offset } });
  }
  for (const [path, data] of extra) items.push({ path, size: data.length, md5: md5(data), data });
  const pck = buildPack(version, items);
  logStep("pack", "ok", items.length + " total files");
  bar.value = 0.35;

  logStep("out", "doing", "0%");
  if (pickedNro) {
    const nroBytes = new Uint8Array(await pickedNro.arrayBuffer());
    const nroBlob = icon ? setNroIcon(nroBytes, icon.jpeg) : new Blob([nroBytes]);
    const pckCrc = await crc32(pck, (f) => { bar.value = 0.35 + f * 0.6; logStep("out", "doing", Math.round(f * 100) + "%"); });
    const nroCrc = await crc32(nroBlob, () => {});
    const outZip = zip([
      { name: OUT_DIR + "buckshot_roulette.nro", blob: nroBlob, crc: nroCrc },
      { name: OUT_DIR + "buckshot_roulette.pck", blob: pck, crc: pckCrc },
    ]);
    bar.value = 1;
    logStep("out", "ok", MB(outZip.size));
    return { blob: outZip, filename: "BuckshotRoulette-TachyonNX.zip" };
  } else {
    bar.value = 1;
    logStep("out", "ok", MB(pck.size));
    return { blob: pck, filename: "buckshot_roulette.pck" };
  }
}

function save(blob, filename) {
  if (lastOut) URL.revokeObjectURL(lastOut);
  lastOut = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = lastOut;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  const again = $("again");
  again.href = lastOut;
  again.download = filename;
  again.hidden = false;
}

window.addEventListener("DOMContentLoaded", () => {
  const gInput = $("game");
  $("pickGame").addEventListener("click", () => gInput.click());
  $("repickGame").addEventListener("click", () => gInput.click());
  gInput.addEventListener("change", () => { if (gInput.files?.[0]) pickGameFile(gInput.files[0]); gInput.value = ""; });

  const drop1 = $("drop1");
  ["dragenter", "dragover"].forEach((t) => drop1.addEventListener(t, (ev) => { ev.preventDefault(); drop1.classList.add("over"); }));
  ["dragleave", "drop"].forEach((t) => drop1.addEventListener(t, (ev) => {
    ev.preventDefault(); drop1.classList.remove("over");
    if (t === "drop" && ev.dataTransfer.files.length) pickGameFile(ev.dataTransfer.files[0]);
  }));

  const mInput = $("modFolder");
  $("pickMod").addEventListener("click", () => mInput.click());
  $("repickMod").addEventListener("click", () => mInput.click());
  mInput.addEventListener("change", () => { if (mInput.files?.length) pickModFiles(mInput.files); mInput.value = ""; });

  const nInput = $("nroFile");
  $("pickNro").addEventListener("click", () => nInput.click());
  nInput.addEventListener("change", () => {
    pickedNro = nInput.files?.[0] || null;
    $("nroName").textContent = pickedNro ? pickedNro.name + " (" + MB(pickedNro.size) + ")" : "No NRO selected (will download .pck only)";
  });

  $("build").addEventListener("click", async () => {
    if (!pickedGame || !pickedMod) return;
    $("build").disabled = true;
    showError("err3", null);
    $("saveText").textContent = "Keep this tab open.";
    try {
      const { blob, filename } = await build();
      save(blob, filename);
      $("saveText").textContent = "Saved " + filename + " (" + MB(blob.size) + ").";
      refreshSteps(true);
    } catch (err) {
      const doing = document.querySelector("#log li.doing");
      if (doing) logStep(doing.dataset.k, "bad");
      $("saveText").textContent = "";
      showError("err3", err);
    } finally {
      $("build").disabled = false;
    }
  });

  refreshSteps(false);
  loadManifest().catch(() => {});
});
