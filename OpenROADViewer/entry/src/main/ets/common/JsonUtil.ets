// Small JSON/JSONC reader and writer.  Settings and keybinding files are
// edited by hand and may contain comments or trailing commas, so a tiny
// recursive parser is more useful than the strict JSON runtime API.

export class JsonValue {
  kind: string = 'null'; // null | bool | num | str | arr | obj
  boolValue: boolean = false;
  numValue: number = 0;
  strValue: string = '';
  arr: JsonValue[] = [];
  obj: Map<string, JsonValue> = new Map<string, JsonValue>();
}

export function jsonNull(): JsonValue {
  return new JsonValue();
}

export function jsonBool(v: boolean): JsonValue {
  const j: JsonValue = new JsonValue();
  j.kind = 'bool';
  j.boolValue = v;
  return j;
}

export function jsonNum(v: number): JsonValue {
  const j: JsonValue = new JsonValue();
  j.kind = 'num';
  j.numValue = v;
  return j;
}

export function jsonStr(v: string): JsonValue {
  const j: JsonValue = new JsonValue();
  j.kind = 'str';
  j.strValue = v;
  return j;
}

export function jsonArr(vals: JsonValue[]): JsonValue {
  const j: JsonValue = new JsonValue();
  j.kind = 'arr';
  j.arr = vals;
  return j;
}

export function jsonObj(entries: Map<string, JsonValue>): JsonValue {
  const j: JsonValue = new JsonValue();
  j.kind = 'obj';
  j.obj = entries;
  return j;
}

class JsonParser {
  text: string = '';
  pos: number = 0;
  failed: boolean = false;

  constructor(text: string) {
    this.text = text;
  }

  skipWs(): void {
    while (this.pos < this.text.length) {
      const c: string = this.text.charAt(this.pos);
      if (c === ' ' || c === '\t' || c === '\r' || c === '\n' || c === '\ufeff') {
        this.pos += 1;
        continue;
      }
      if (c === '/' && this.pos + 1 < this.text.length) {
        const n: string = this.text.charAt(this.pos + 1);
        if (n === '/') {
          this.pos += 2;
          while (this.pos < this.text.length && this.text.charAt(this.pos) !== '\n') {
            this.pos += 1;
          }
          continue;
        }
        if (n === '*') {
          this.pos += 2;
          while (this.pos + 1 < this.text.length
              && !(this.text.charAt(this.pos) === '*' && this.text.charAt(this.pos + 1) === '/')) {
            this.pos += 1;
          }
          if (this.pos + 1 < this.text.length) {
            this.pos += 2;
          }
          continue;
        }
      }
      break;
    }
  }

  parseString(): string {
    if (this.pos >= this.text.length || this.text.charAt(this.pos) !== '"') {
      this.failed = true;
      return '';
    }
    this.pos += 1;
    let out: string = '';
    while (this.pos < this.text.length) {
      const c: string = this.text.charAt(this.pos);
      this.pos += 1;
      if (c === '"') {
        return out;
      }
      if (c === '\\') {
        if (this.pos >= this.text.length) {
          break;
        }
        const e: string = this.text.charAt(this.pos);
        this.pos += 1;
        if (e === 'n') out += '\n';
        else if (e === 'r') out += '\r';
        else if (e === 't') out += '\t';
        else if (e === 'b') out += '\b';
        else if (e === 'f') out += '\f';
        else if (e === '"') out += '"';
        else if (e === '\\') out += '\\';
        else if (e === '/') out += '/';
        else if (e === 'u') {
          if (this.pos + 4 <= this.text.length) {
            const hex: string = this.text.substring(this.pos, this.pos + 4);
            const code: number = Number.parseInt(hex, 16);
            this.pos += 4;
            if (!Number.isNaN(code)) {
              out += String.fromCharCode(code);
            }
          }
        } else {
          out += e;
        }
        continue;
      }
      out += c;
    }
    this.failed = true;
    return out;
  }

  parseNumber(): number {
    const start: number = this.pos;
    while (this.pos < this.text.length) {
      const c: string = this.text.charAt(this.pos);
      if ((c >= '0' && c <= '9') || c === '-' || c === '+' || c === '.'
          || c === 'e' || c === 'E') {
        this.pos += 1;
      } else {
        break;
      }
    }
    const raw: string = this.text.substring(start, this.pos);
    const v: number = Number(raw);
    if (Number.isNaN(v)) {
      this.failed = true;
      return 0;
    }
    return v;
  }

  parseValue(depth: number): JsonValue {
    this.skipWs();
    if (depth > 64 || this.pos >= this.text.length) {
      this.failed = true;
      return jsonNull();
    }
    const c: string = this.text.charAt(this.pos);
    if (c === '{') {
      this.pos += 1;
      const map: Map<string, JsonValue> = new Map<string, JsonValue>();
      this.skipWs();
      if (this.pos < this.text.length && this.text.charAt(this.pos) === '}') {
        this.pos += 1;
        return jsonObj(map);
      }
      while (this.pos < this.text.length && !this.failed) {
        this.skipWs();
        if (this.pos < this.text.length && this.text.charAt(this.pos) === '}') {
          this.pos += 1;
          break;
        }
        const key: string = this.parseString();
        if (this.failed) {
          break;
        }
        this.skipWs();
        if (this.pos >= this.text.length || this.text.charAt(this.pos) !== ':') {
          this.failed = true;
          break;
        }
        this.pos += 1;
        const val: JsonValue = this.parseValue(depth + 1);
        map.set(key, val);
        this.skipWs();
        if (this.pos < this.text.length && this.text.charAt(this.pos) === ',') {
          this.pos += 1;
          this.skipWs();
          continue;
        }
        if (this.pos < this.text.length && this.text.charAt(this.pos) === '}') {
          this.pos += 1;
          break;
        }
        this.failed = true;
      }
      return jsonObj(map);
    }
    if (c === '[') {
      this.pos += 1;
      const arr: JsonValue[] = [];
      this.skipWs();
      if (this.pos < this.text.length && this.text.charAt(this.pos) === ']') {
        this.pos += 1;
        return jsonArr(arr);
      }
      while (this.pos < this.text.length && !this.failed) {
        this.skipWs();
        if (this.pos < this.text.length && this.text.charAt(this.pos) === ']') {
          this.pos += 1;
          break;
        }
        arr.push(this.parseValue(depth + 1));
        this.skipWs();
        if (this.pos < this.text.length && this.text.charAt(this.pos) === ',') {
          this.pos += 1;
          this.skipWs();
          continue;
        }
        if (this.pos < this.text.length && this.text.charAt(this.pos) === ']') {
          this.pos += 1;
          break;
        }
        this.failed = true;
      }
      return jsonArr(arr);
    }
    if (c === '"') {
      return jsonStr(this.parseString());
    }
    if (c === 't' && this.text.substring(this.pos, this.pos + 4) === 'true') {
      this.pos += 4;
      return jsonBool(true);
    }
    if (c === 'f' && this.text.substring(this.pos, this.pos + 5) === 'false') {
      this.pos += 5;
      return jsonBool(false);
    }
    if (c === 'n' && this.text.substring(this.pos, this.pos + 4) === 'null') {
      this.pos += 4;
      return jsonNull();
    }
    if ((c >= '0' && c <= '9') || c === '-') {
      return jsonNum(this.parseNumber());
    }
    this.failed = true;
    return jsonNull();
  }
}

export function parseJsonValue(text: string): JsonValue | null {
  const p: JsonParser = new JsonParser(text);
  p.skipWs();
  if (p.pos >= p.text.length) {
    return null;
  }
  const v: JsonValue = p.parseValue(0);
  if (p.failed) {
    return null;
  }
  return v;
}

function escapeJsonString(s: string): string {
  let out: string = '';
  for (let i: number = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    const code: number = s.charCodeAt(i);
    if (c === '"') out += '\\"';
    else if (c === '\\') out += '\\\\';
    else if (c === '\n') out += '\\n';
    else if (c === '\r') out += '\\r';
    else if (c === '\t') out += '\\t';
    else if (c === '\b') out += '\\b';
    else if (c === '\f') out += '\\f';
    else if (code < 0x20) out += '\\u' + code.toString(16).padStart(4, '0');
    else out += c;
  }
  return out;
}

function stringifyInto(v: JsonValue, indent: string, out: string[]): void {
  if (v.kind === 'str') {
    out.push('"' + escapeJsonString(v.strValue) + '"');
    return;
  }
  if (v.kind === 'num') {
    out.push(v.numValue.toString());
    return;
  }
  if (v.kind === 'bool') {
    out.push(v.boolValue ? 'true' : 'false');
    return;
  }
  if (v.kind === 'arr') {
    if (v.arr.length === 0) {
      out.push('[]');
      return;
    }
    out.push('[\n');
    const next: string = indent + '  ';
    for (let i: number = 0; i < v.arr.length; i++) {
      out.push(next);
      stringifyInto(v.arr[i], next, out);
      if (i + 1 < v.arr.length) {
        out.push(',');
      }
      out.push('\n');
    }
    out.push(indent + ']');
    return;
  }
  if (v.kind === 'obj') {
    if (v.obj.size === 0) {
      out.push('{}');
      return;
    }
    out.push('{\n');
    const next: string = indent + '  ';
    const keys: string[] = [];
    for (const k of v.obj.keys()) {
      keys.push(k);
    }
    for (let i: number = 0; i < keys.length; i++) {
      const k: string = keys[i];
      out.push(next + '"' + escapeJsonString(k) + '": ');
      const child: JsonValue | undefined = v.obj.get(k);
      if (child !== undefined) {
        stringifyInto(child, next, out);
      } else {
        out.push('null');
      }
      if (i + 1 < keys.length) {
        out.push(',');
      }
      out.push('\n');
    }
    out.push(indent + '}');
    return;
  }
  out.push('null');
}

export function stringifyJson(v: JsonValue): string {
  const out: string[] = [];
  stringifyInto(v, '', out);
  out.push('\n');
  return out.join('');
}
