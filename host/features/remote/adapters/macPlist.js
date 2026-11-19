// Small tolerant parser for XML property lists (`hdiutil info -plist`). `plutil -convert json` refuses the whole document
// as soon as ONE <data> or <date> value appears anywhere in it (any attached image on the machine), so it cannot be
// used to read the list of images. Here unknown value types are kept as opaque text and unknown elements are skipped.
// Result: dict -> object without prototype, array -> array, string -> string, integer/real -> number, true/false -> boolean,
// date/data -> their text.
const TOKEN = /<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<!\[CDATA\[([\s\S]*?)\]\]>|<!DOCTYPE(?:[^>[]|\[[\s\S]*?\])*>|<(\/?)([A-Za-z][A-Za-z0-9]*)((?:\s[^<>]*?)?)(\/?)>|([^<]+)/g;
const MAX_DEPTH = 64;
const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'" };

const decode = (text) => text.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/g, (whole, body) => {
  if (body[0] === "#") {
    const code = body[1] === "x" ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
    return Number.isInteger(code) && code >= 0 && code <= 0x10ffff ? String.fromCodePoint(code) : whole;
  }
  return Object.hasOwn(ENTITIES, body) ? ENTITIES[body] : whole;
});

function tokenize(xml) {
  const tokens = [];
  for (const m of xml.matchAll(TOKEN)) {
    if (m[1] !== undefined) tokens.push({ text: m[1] });
    else if (m[3] !== undefined) tokens.push({ name: m[3], close: m[2] === "/", self: m[5] === "/" });
    else if (m[6] !== undefined) tokens.push({ text: decode(m[6]) });
  }
  return tokens;
}

export function parsePlist(xml) {
  if (typeof xml !== "string") throw new TypeError("plist must be a string");
  const tokens = tokenize(xml);
  let i = 0;

  const peekTag = () => {
    while (i < tokens.length && tokens[i].text !== undefined && tokens[i].text.trim() === "") i += 1;
    return tokens[i];
  };

  // Text up to the matching close tag of `name` (the open tag was consumed already).
  const readText = (name) => {
    let text = "";
    while (i < tokens.length) {
      const t = tokens[i++];
      if (t.text !== undefined) text += t.text;
      else if (t.close && t.name === name) return text;
      else throw new Error(`unexpected <${t.name}> inside <${name}>`);
    }
    throw new Error(`unterminated <${name}>`);
  };

  const skipElement = (name) => {
    let depth = 1;
    while (i < tokens.length) {
      const t = tokens[i++];
      if (t.text !== undefined || t.self) continue;
      depth += t.close ? -1 : 1;
      if (depth === 0) return;
    }
    throw new Error(`unterminated <${name}>`);
  };

  function readValue(depth) {
    if (depth > MAX_DEPTH) throw new Error("plist nested too deeply");
    const open = peekTag();
    if (!open || open.text !== undefined || open.close) throw new Error("value expected");
    i += 1;
    const { name } = open;
    if (open.self) {
      if (name === "true") return true;
      if (name === "false") return false;
      if (name === "dict") return Object.create(null);
      if (name === "array") return [];
      return name === "string" ? "" : null;
    }
    switch (name) {
      case "dict": {
        const obj = Object.create(null);
        for (;;) {
          const t = peekTag();
          if (!t || t.text !== undefined) throw new Error("unterminated <dict>");
          if (t.close) {
            if (t.name !== "dict") throw new Error(`unexpected </${t.name}> in <dict>`);
            i += 1;
            return obj;
          }
          if (t.name !== "key" || t.self) throw new Error("key expected in <dict>");
          i += 1;
          const key = readText("key");
          obj[key] = readValue(depth + 1);
        }
      }
      case "array": {
        const list = [];
        for (;;) {
          const t = peekTag();
          if (!t || t.text !== undefined) throw new Error("unterminated <array>");
          if (t.close) {
            if (t.name !== "array") throw new Error(`unexpected </${t.name}> in <array>`);
            i += 1;
            return list;
          }
          list.push(readValue(depth + 1));
        }
      }
      case "string": return readText(name);
      case "integer": case "real": {
        const n = Number(readText(name).trim());
        return Number.isFinite(n) ? n : null;
      }
      case "true": case "false": readText(name); return name === "true";
      case "date": case "data": return readText(name).trim();
      default: skipElement(name); return null;
    }
  }

  // Skip <plist ...> and whatever precedes it.
  const first = peekTag();
  if (first && first.name === "plist" && !first.close) i += 1;
  const value = readValue(0);
  return value;
}
