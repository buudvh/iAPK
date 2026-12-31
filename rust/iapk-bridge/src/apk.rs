//! Fast APK / XAPK / APKS metadata inspector.
//! Parses AndroidManifest.xml (binary AXML) and extracts the highest-resolution PNG launcher icon.
use std::path::Path;
use tinydroid_core::zip::Zip;

pub struct ParsedApk {
    pub package_name: String,
    pub app_label: String,
    pub version_name: String,
    pub icon_png: Vec<u8>,
    pub icon_bg_argb: u32,
}

fn rd16(d: &[u8], o: usize) -> u16 {
    if o + 2 > d.len() {
        return 0;
    }
    u16::from_le_bytes([d[o], d[o + 1]])
}

fn rd32(d: &[u8], o: usize) -> u32 {
    if o + 4 > d.len() {
        return 0;
    }
    u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]])
}

fn parse_string_pool(chunk: &[u8]) -> Vec<String> {
    if chunk.len() < 28 {
        return Vec::new();
    }
    let count = rd32(chunk, 8) as usize;
    let flags = rd32(chunk, 16);
    let strings_start = rd32(chunk, 20) as usize;
    let is_utf8 = (flags & (1 << 8)) != 0;
    let mut out = Vec::with_capacity(count.min(65536));
    let offsets_base = 28usize;

    for i in 0..count {
        let off_pos = offsets_base + i * 4;
        if off_pos + 4 > chunk.len() {
            break;
        }
        let rel = rd32(chunk, off_pos) as usize;
        let mut p = strings_start + rel;
        if p >= chunk.len() {
            out.push(String::new());
            continue;
        }
        if is_utf8 {
            // Skip UTF-16 char length (1 or 2 bytes)
            let b0 = chunk[p];
            p += if b0 & 0x80 != 0 { 2 } else { 1 };
            if p >= chunk.len() {
                out.push(String::new());
                continue;
            }
            let b1 = chunk[p];
            let byte_len = if b1 & 0x80 != 0 {
                if p + 1 >= chunk.len() {
                    out.push(String::new());
                    continue;
                }
                let l = (((b1 & 0x7f) as usize) << 8) | (chunk[p + 1] as usize);
                p += 2;
                l
            } else {
                p += 1;
                b1 as usize
            };
            let end = (p + byte_len).min(chunk.len());
            out.push(String::from_utf8_lossy(&chunk[p..end]).into_owned());
        } else {
            if p + 2 > chunk.len() {
                out.push(String::new());
                continue;
            }
            let first = rd16(chunk, p) as usize;
            let char_len = if first & 0x8000 != 0 {
                let lo = rd16(chunk, p + 2) as usize;
                p += 4;
                ((first & 0x7fff) << 16) | lo
            } else {
                p += 2;
                first
            };
            let mut u16s = Vec::with_capacity(char_len.min(4096));
            for j in 0..char_len {
                if p + j * 2 + 2 > chunk.len() {
                    break;
                }
                u16s.push(rd16(chunk, p + j * 2));
            }
            out.push(String::from_utf16_lossy(&u16s));
        }
    }
    out
}

fn parse_manifest_axml(data: &[u8]) -> (String, String, String, u32, u32) {
    let mut pkg = String::new();
    let mut version = String::new();
    let mut label = String::new();
    let mut label_res = 0u32;
    let mut icon_res = 0u32;

    if data.len() < 8 || rd16(data, 0) != 0x0003 {
        return (pkg, version, label, 0, 0);
    }

    let mut strings: Vec<String> = Vec::new();
    let mut pos = 8usize;

    while pos + 8 <= data.len() {
        let ctype = rd16(data, pos);
        let hlen = rd16(data, pos + 2) as usize;
        let clen = rd32(data, pos + 4) as usize;
        if clen < 8 || pos + clen > data.len() {
            break;
        }
        let chunk = &data[pos..pos + clen];

        match ctype {
            0x0001 => {
                strings = parse_string_pool(chunk);
            }
            0x0102 => {
                // RES_XML_START_ELEMENT_TYPE
                if hlen + 20 <= chunk.len() {
                    let name_idx = rd32(chunk, hlen + 4) as usize;
                    let attr_start = rd16(chunk, hlen + 8) as usize;
                    let attr_size = rd16(chunk, hlen + 10) as usize;
                    let attr_count = rd16(chunk, hlen + 12) as usize;
                    let tag_name = strings.get(name_idx).map(|s| s.as_str()).unwrap_or("");

                    for i in 0..attr_count {
                        let ao = hlen + attr_start + i * attr_size;
                        if ao + 20 > chunk.len() {
                            break;
                        }
                        let aname_idx = rd32(chunk, ao + 4) as usize;
                        let raw_val_idx = rd32(chunk, ao + 8);
                        let val_type = chunk[ao + 15];
                        let val_data = rd32(chunk, ao + 16);
                        let aname = strings.get(aname_idx).map(|s| s.as_str()).unwrap_or("");

                        let str_val = if raw_val_idx != 0xffff_ffff {
                            strings.get(raw_val_idx as usize).cloned()
                        } else if val_type == 0x03 {
                            strings.get(val_data as usize).cloned()
                        } else {
                            None
                        };

                        if tag_name == "manifest" {
                            if aname == "package" {
                                if let Some(v) = str_val {
                                    pkg = v;
                                }
                            } else if aname == "versionName" {
                                if let Some(v) = str_val {
                                    version = v;
                                }
                            }
                        } else if tag_name == "application" && aname == "label" {
                            if val_type == 0x01 {
                                label_res = val_data;
                            } else if let Some(v) = str_val {
                                if !v.is_empty() && !v.starts_with('@') {
                                    label = v;
                                }
                            }
                        } else if tag_name == "application" && aname == "icon" && val_type == 0x01 {
                            icon_res = val_data;
                        }
                    }
                }
            }
            _ => {}
        }

        pos += clen;
    }

    (pkg, version, label, label_res, icon_res)
}


/// Resolve a resource id in resources.arsc to its string value (app label)
/// or file path (icon). Picks the default/vi/en config; for file paths the
/// highest-density variant wins. Adaptive-icon XML resolves to its
/// foreground drawable when possible.
fn resolve_arsc(arsc: &[u8], res_id: u32, want_file: bool) -> Option<String> {
    if arsc.len() < 12 || rd16(arsc, 0) != 0x0002 {
        return None;
    }
    let pkg_id = (res_id >> 24) as u8;
    let type_id = ((res_id >> 16) & 0xff) as u8;
    let entry_id = (res_id & 0xffff) as usize;
    let mut global: Vec<String> = Vec::new();
    let mut best: Option<(i32, String)> = None;
    let mut pos = rd16(arsc, 2) as usize;
    while pos + 8 <= arsc.len() {
        let ctype = rd16(arsc, pos);
        let clen = rd32(arsc, pos + 4) as usize;
        if clen < 8 || pos + clen > arsc.len() {
            break;
        }
        let chunk = &arsc[pos..pos + clen];
        match ctype {
            0x0001 => global = parse_string_pool(chunk),
            0x0200 => {
                // package: id at +8, then nested type/spec chunks
                if chunk.len() > 12 && rd32(chunk, 8) as u8 == pkg_id {
                    let mut p = rd16(chunk, 2) as usize;
                    while p + 8 <= chunk.len() {
                        let t = rd16(chunk, p);
                        let l = rd32(chunk, p + 4) as usize;
                        if l < 8 || p + l > chunk.len() {
                            break;
                        }
                        if t == 0x0201 {
                            // ResTable_type: id, flags, entryCount, entriesStart, config...
                            let tc = &chunk[p..p + l];
                            if tc.len() >= 20 && tc[8] == type_id {
                                let count = rd32(tc, 12) as usize;
                                let entries_start = rd32(tc, 16) as usize;
                                let header = rd16(tc, 2) as usize;
                                // config: size, mcc, mnc, language[2], country[2], ... density at +14
                                let (lang, density) = if header >= 36 {
                                    // config starts right after the fixed 20-byte type header
                                    let lang = [tc[28], tc[29]];
                                    let density = rd16(tc, 20 + 14) as i32;
                                    (lang, density)
                                } else {
                                    ([0u8, 0], 0)
                                };
                                let lang_score = match &lang {
                                    [0, 0] => 2,
                                    b"vi" => 3,
                                    b"en" => 1,
                                    _ => 0,
                                };
                                if entry_id < count {
                                    let off_pos = header + entry_id * 4;
                                    if off_pos + 4 <= tc.len() {
                                        let rel = rd32(tc, off_pos);
                                        if rel != 0xffff_ffff {
                                            let e = entries_start + rel as usize;
                                            // ResTable_entry: size, flags, key; complex flag 0x0001
                                            if e + 16 <= tc.len() && rd16(tc, e + 2) & 1 == 0 {
                                                let vtype = tc[e + 11];
                                                let vdata = rd32(tc, e + 12);
                                                if vtype == 0x03 {
                                                    if let Some(v) = global.get(vdata as usize) {
                                                        if !v.is_empty() {
                                                            // anydpi density is 65534 and usually points at
                                                            // adaptive-icon XML; a real raster at a normal
                                                            // density is what we want for an icon file.
                                                            let file_score = if want_file {
                                                                let raster = if v.ends_with(".png") || v.ends_with(".webp") { 100_000 } else { 0 };
                                                                let d = if density >= 10000 { 0 } else { density };
                                                                raster + d
                                                            } else { 0 };
                                                            let score = lang_score * 10000 + file_score;
                                                            if best.as_ref().map_or(true, |(bs, _)| score > *bs) {
                                                                best = Some((score, v.clone()));
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        p += l;
                    }
                }
            }
            _ => {}
        }
        pos += clen;
    }
    best.map(|(_, v)| v)
}


/// Adaptive icon XML (binary AXML): the <foreground android:drawable="@...">
/// resource id, if present.
fn adaptive_layer_res(data: &[u8], want_tag: &str) -> u32 {
    if data.len() < 8 || rd16(data, 0) != 0x0003 {
        return 0;
    }
    let mut strings: Vec<String> = Vec::new();
    let mut pos = 8usize;
    while pos + 8 <= data.len() {
        let ctype = rd16(data, pos);
        let hlen = rd16(data, pos + 2) as usize;
        let clen = rd32(data, pos + 4) as usize;
        if clen < 8 || pos + clen > data.len() {
            break;
        }
        let chunk = &data[pos..pos + clen];
        if ctype == 0x0001 {
            strings = parse_string_pool(chunk);
        } else if ctype == 0x0102 && hlen + 20 <= chunk.len() {
            let name_idx = rd32(chunk, hlen + 4) as usize;
            let tag = strings.get(name_idx).map(|s| s.as_str()).unwrap_or("");
            if tag == want_tag {
                let attr_start = rd16(chunk, hlen + 8) as usize;
                let attr_size = rd16(chunk, hlen + 10) as usize;
                let attr_count = rd16(chunk, hlen + 12) as usize;
                for i in 0..attr_count {
                    let ao = hlen + attr_start + i * attr_size;
                    if ao + 20 > chunk.len() {
                        break;
                    }
                    if chunk[ao + 15] == 0x01 {
                        return rd32(chunk, ao + 16);
                    }
                }
            }
        }
        pos += clen;
    }
    0
}


/// Resolve a color resource id to ARGB, if it is a plain color value.
fn resolve_arsc_color(arsc: &[u8], res_id: u32) -> u32 {
    // Walk like resolve_arsc but accept color value types 0x1c..=0x1f.
    if arsc.len() < 12 || rd16(arsc, 0) != 0x0002 {
        return 0;
    }
    let pkg_id = (res_id >> 24) as u8;
    let type_id = ((res_id >> 16) & 0xff) as u8;
    let entry_id = (res_id & 0xffff) as usize;
    let mut pos = rd16(arsc, 2) as usize;
    while pos + 8 <= arsc.len() {
        let ctype = rd16(arsc, pos);
        let clen = rd32(arsc, pos + 4) as usize;
        if clen < 8 || pos + clen > arsc.len() {
            break;
        }
        let chunk = &arsc[pos..pos + clen];
        if ctype == 0x0200 && chunk.len() > 12 && rd32(chunk, 8) as u8 == pkg_id {
            let mut p = rd16(chunk, 2) as usize;
            while p + 8 <= chunk.len() {
                let t = rd16(chunk, p);
                let l = rd32(chunk, p + 4) as usize;
                if l < 8 || p + l > chunk.len() {
                    break;
                }
                if t == 0x0201 {
                    let tc = &chunk[p..p + l];
                    if tc.len() >= 20 && tc[8] == type_id {
                        let count = rd32(tc, 12) as usize;
                        let entries_start = rd32(tc, 16) as usize;
                        let header = rd16(tc, 2) as usize;
                        if entry_id < count {
                            let off_pos = header + entry_id * 4;
                            if off_pos + 4 <= tc.len() {
                                let rel = rd32(tc, off_pos);
                                if rel != 0xffff_ffff {
                                    let e = entries_start + rel as usize;
                                    if e + 16 <= tc.len() && rd16(tc, e + 2) & 1 == 0 {
                                        let vtype = tc[e + 11];
                                        if (0x1c..=0x1f).contains(&vtype) {
                                            return rd32(tc, e + 12);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                p += l;
            }
        }
        pos += clen;
    }
    0
}

fn score_icon_path(name: &str) -> i32 {
    if !(name.ends_with(".png") || name.ends_with(".webp")) {
        return -1;
    }
    if !(name.starts_with("res/") || name.contains("icon") || name.contains("launcher")) {
        return -1;
    }
    let lower = name.to_ascii_lowercase();
    let mut score = 0;
    if lower.contains("ic_launcher") {
        score += 100;
    } else if lower.contains("app_icon") || lower.contains("icon") {
        score += 40;
    } else if lower.contains("mipmap") {
        score += 20;
    } else {
        return -1;
    }
    if lower.contains("round") {
        score += 10;
    }
    if lower.contains("foreground") || lower.contains("background") || lower.contains("monochrome") {
        score -= 30;
    }
    if lower.contains("xxxhdpi") {
        score += 50;
    } else if lower.contains("xxhdpi") {
        score += 40;
    } else if lower.contains("xhdpi") {
        score += 30;
    } else if lower.contains("hdpi") {
        score += 20;
    } else if lower.contains("mdpi") {
        score += 10;
    }
    score
}

fn inspect_apk_bytes(bytes: &[u8], fallback_name: &str) -> Option<ParsedApk> {
    // Leak temporarily? No — use a leaked box only? Even simpler: Zip::parse requires &'static [u8],
    // so we copy bytes into a Box and safely reclaim it after Zip is dropped.
    let boxed: Box<[u8]> = bytes.to_vec().into_boxed_slice();
    let ptr = Box::into_raw(boxed);
    let result = {
        let static_slice: &'static [u8] = unsafe { &*ptr };
        let zip = Zip::parse(static_slice, fallback_name);
        zip.and_then(|z| {
            // Check if this is an XAPK / APKS bundle containing base.apk or nested *.apk
            if z.entry("AndroidManifest.xml").is_none() {
                for i in 0..z.count {
                    let e = tinydroid_core::zip::Entry::at(z.nth(i));
                    let name = std::str::from_utf8(e.name).unwrap_or("");
                    if name == "base.apk" || (name.ends_with(".apk") && !name.contains("config.")) {
                        if let Some(nested) = z.read(name) {
                            return inspect_apk_bytes(&nested, fallback_name);
                        }
                    }
                }
                return None;
            }

            let manifest = z.read("AndroidManifest.xml")?;
            let (pkg, version, mut label, label_res, icon_res) = parse_manifest_axml(&manifest);
            let arsc = z.read("resources.arsc").map(|c| c.into_owned());
            if label.is_empty() && label_res != 0 {
                if let Some(a) = &arsc {
                    if let Some(v) = resolve_arsc(a, label_res, false) {
                        label = v;
                    }
                }
            }

            let mut best_icon_name: Option<String> = None;
            let mut best_score = 0i32;
            for i in 0..z.count {
                let e = tinydroid_core::zip::Entry::at(z.nth(i));
                if let Ok(name) = std::str::from_utf8(e.name) {
                    let s = score_icon_path(name);
                    if s > best_score {
                        best_score = s;
                        best_icon_name = Some(name.to_string());
                    }
                }
            }

            // Prefer the manifest icon resource (exact file via arsc);
            // fall back to the best-scoring launcher PNG in the zip.
            let mut icon_png = Vec::new();
            let mut icon_bg_argb = 0u32;
            if icon_res != 0 {
                if let Some(a) = &arsc {
                    if let Some(path) = resolve_arsc(a, icon_res, true) {
                        if path.ends_with(".png") || path.ends_with(".webp") {
                            icon_png = z.read(&path).map(|c| c.into_owned()).unwrap_or_default();
                        } else if path.ends_with(".xml") {
                            // adaptive icon: follow <foreground> drawable
                            if let Some(xml) = z.read(&path) {
                                let fg = adaptive_layer_res(&xml, "foreground");
                                let bg = adaptive_layer_res(&xml, "background");
                                if bg != 0 {
                                    icon_bg_argb = resolve_arsc_color(a, bg);
                                }
                                if fg != 0 {
                                    if let Some(fg_path) = resolve_arsc(a, fg, true) {
                                        if fg_path.ends_with(".png") || fg_path.ends_with(".webp") {
                                            icon_png = z.read(&fg_path)
                                                .map(|c| c.into_owned())
                                                .unwrap_or_default();
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if icon_png.is_empty() {
                icon_png = best_icon_name
                    .and_then(|n| z.read(&n).map(|c| c.into_owned()))
                    .unwrap_or_default();
            }

            if label.is_empty() {
                label = if !pkg.is_empty() {
                    let tail = pkg.rsplit('.').next().unwrap_or(fallback_name);
                    let mut chars = tail.chars();
                    match chars.next() {
                        Some(first) => first.to_uppercase().to_string() + chars.as_str(),
                        None => fallback_name.to_string(),
                    }
                } else {
                    fallback_name.to_string()
                };
            }

            Some(ParsedApk {
                package_name: if pkg.is_empty() {
                    format!("local.{}", fallback_name.to_ascii_lowercase())
                } else {
                    pkg
                },
                app_label: label,
                version_name: if version.is_empty() {
                    "1.0".to_string()
                } else {
                    version
                },
                icon_png,
                icon_bg_argb,
            })
        })
    };
    unsafe {
        drop(Box::from_raw(ptr));
    }
    result
}

pub fn inspect_host_apk(path: &Path) -> Option<ParsedApk> {
    let bytes = std::fs::read(path).ok()?;
    let fallback = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("AndroidApp");
    inspect_apk_bytes(&bytes, fallback)
}
