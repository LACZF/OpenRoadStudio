import { util } from '@kit.ArkTS';
import { readFile } from './LocalFs';

export class HwInstance {
  module: string = '';
  name: string = '';
  line: number = 0;
}

export class GatePort {
  name: string = '';
  dir: string = 'input'; // input | output | inout
}

export class GateNode {
  id: string = '';
  kind: string = 'gate'; // gate | instance
  type: string = ''; // gate type or module/cell type for instances
  label: string = '';
  moduleType: string = '';
  instanceName: string = '';
  inputs: string[] = [];
  outputs: string[] = [];
  portNames: string[] = [];
  portNets: string[] = [];
  line: number = 0;
}

export class GateModule {
  name: string = '';
  file: string = '';
  line: number = 0;
  ports: GatePort[] = [];
  gates: GateNode[] = [];
  aliases: Map<string, string> = new Map<string, string>();
  truncated: boolean = false;
}

export class HwModule {
  name: string = '';
  file: string = '';
  line: number = 0;
  instances: HwInstance[] = [];
  ports: GatePort[] = [];
  detail: GateModule = new GateModule();
}

export class SchematicNode {
  id: string = '';
  name: string = '';
  label: string = '';
  kind: string = 'module'; // module | cell
  file: string = '';
  line: number = 0;
  count: number = 1;
  weight: number = 1;
  color: string = '#4EA1E0';
  parentId: string = '';
  children: SchematicNode[] = [];
}

export class SchematicModel {
  root: SchematicNode = new SchematicNode();
  nodes: Map<string, SchematicNode> = new Map<string, SchematicNode>();
  modules: Map<string, HwModule> = new Map<string, HwModule>();
  moduleCount: number = 0;
  error: string = '';
  sourceLabel: string = '';
}

export class SvgResult {
  svg: string = '';
  width: number = 0;
  height: number = 0;
}

class CellGroup {
  module: string = '';
  count: number = 0;
  file: string = '';
  line: number = 0;
}

const PARSE_KEYWORDS: string[] = [
  'module', 'macromodule', 'endmodule', 'primitive', 'endprimitive',
  'input', 'output', 'inout', 'ref', 'wire', 'tri', 'tri0', 'tri1', 'wand',
  'wor', 'supply0', 'supply1', 'reg', 'logic', 'bit', 'byte', 'shortint',
  'int', 'longint', 'integer', 'time', 'real', 'realtime', 'shortreal',
  'parameter', 'localparam', 'specparam', 'defparam', 'assign', 'alias',
  'always', 'always_comb', 'always_ff', 'always_latch', 'initial', 'final',
  'begin', 'end', 'if', 'else', 'case', 'casex', 'casez', 'endcase',
  'for', 'foreach', 'while', 'repeat', 'forever', 'do', 'return', 'break',
  'continue', 'function', 'endfunction', 'task', 'endtask', 'generate',
  'endgenerate', 'genvar', 'specify', 'endspecify', 'table', 'endtable',
  'timescale', 'include', 'import', 'export', 'typedef', 'struct', 'union',
  'enum', 'packed', 'package', 'endpackage', 'interface', 'endinterface',
  'modport', 'class', 'endclass', 'program', 'endprogram', 'property',
  'endproperty', 'sequence', 'endsequence', 'assert', 'assume', 'cover',
  'restrict', 'let', 'bind', 'clocking', 'endclocking', 'constraint',
  'rand', 'randc', 'static', 'automatic', 'local', 'protected', 'virtual',
  'extends', 'implements', 'new', 'super', 'this', 'null', 'void', 'string',
  'type', 'signed', 'unsigned', 'default', 'disable', 'wait', 'fork', 'join',
  'join_any', 'join_none', 'force', 'release', 'deassign', 'event', 'and',
  'unique', 'priority', 'unique0', 'randcase', 'randsequence', 'checker',
  'endchecker', 'config', 'endconfig', 'var', 'interconnect', 'nettype',
  'soft', 'strong', 'weak', 'implies', 'global', 'or', 'nand', 'nor', 'xor',
  'xnor', 'not', 'buf', 'bufif0', 'bufif1',
  'notif0', 'notif1', 'pullup', 'pulldown', 'nmos', 'pmos', 'cmos',
  'tran', 'tranif0', 'tranif1', 'rtran', 'rtranif0', 'rtranif1'
];

function isKeyword(word: string): boolean {
  const low: string = word.toLowerCase();
  for (const k of PARSE_KEYWORDS) {
    if (k === low) {
      return true;
    }
  }
  return false;
}

function stripComments(text: string): string {
  const out: string[] = [];
  let i: number = 0;
  let state: number = 0; // 0 code, 1 line comment, 2 block comment, 3 string
  while (i < text.length) {
    const c: string = text.charAt(i);
    const n: string = i + 1 < text.length ? text.charAt(i + 1) : '';
    if (state === 1) {
      if (c === '\n') {
        out.push('\n');
        state = 0;
      } else {
        out.push(' ');
      }
      i += 1;
      continue;
    }
    if (state === 2) {
      if (c === '*' && n === '/') {
        out.push('  ');
        i += 2;
        state = 0;
      } else {
        out.push(c === '\n' ? '\n' : ' ');
        i += 1;
      }
      continue;
    }
    if (state === 3) {
      out.push(c);
      if (c === '\\' && i + 1 < text.length) {
        out.push(text.charAt(i + 1));
        i += 2;
        continue;
      }
      if (c === '"') {
        state = 0;
      }
      i += 1;
      continue;
    }
    if (c === '/' && n === '/') {
      out.push('  ');
      i += 2;
      state = 1;
      continue;
    }
    if (c === '/' && n === '*') {
      out.push('  ');
      i += 2;
      state = 2;
      continue;
    }
    if (c === '"') {
      out.push(c);
      i += 1;
      state = 3;
      continue;
    }
    out.push(c);
    i += 1;
  }
  return out.join('');
}

function lineAt(text: string, pos: number): number {
  let line: number = 1;
  for (let i: number = 0; i < pos && i < text.length; i++) {
    if (text.charAt(i) === '\n') {
      line += 1;
    }
  }
  return line;
}

function skipWs(s: string, at: number): number {
  let i: number = at;
  while (i < s.length) {
    const c: string = s.charAt(i);
    if (c === ' ' || c === '\t' || c === '\r' || c === '\n') {
      i += 1;
    } else {
      break;
    }
  }
  return i;
}

function skipBalanced(s: string, at: number): number {
  let i: number = at;
  if (i >= s.length || s.charAt(i) !== '(') {
    return i;
  }
  let depth: number = 0;
  while (i < s.length) {
    const c: string = s.charAt(i);
    if (c === '(') {
      depth += 1;
    } else if (c === ')') {
      depth -= 1;
      if (depth === 0) {
        return i + 1;
      }
    } else if (c === '"') {
      i += 1;
      while (i < s.length) {
        if (s.charAt(i) === '\\') {
          i += 2;
          continue;
        }
        if (s.charAt(i) === '"') {
          break;
        }
        i += 1;
      }
    }
    i += 1;
  }
  return i;
}

function parseStatement(stmt: string, lineNo: number, out: HwInstance[]): void {
  let s: string = stmt.trim();
  while (s.startsWith('(*')) {
    const close: number = s.indexOf('*)');
    if (close < 0) {
      return;
    }
    s = s.substring(close + 2).trim();
  }
  if (s.length < 3 || s.indexOf('(') < 0 || s.indexOf(')') < 0) {
    return;
  }
  const head: RegExpExecArray | null =
    new RegExp('^([A-Za-z_\\\\][A-Za-z0-9_$\\\\:]*)\\s*').exec(s);
  if (head === null) {
    return;
  }
  const modType: string = head[1];
  if (isKeyword(modType)) {
    return;
  }
  let at: number = skipWs(s, head[0].length);
  if (at >= s.length) {
    return;
  }
  if (s.charAt(at) === '#') {
    at = skipWs(s, at + 1);
    if (at >= s.length || s.charAt(at) !== '(') {
      return;
    }
    at = skipWs(s, skipBalanced(s, at));
  }
  const inst: RegExpExecArray | null =
    new RegExp('^([A-Za-z_\\\\][A-Za-z0-9_$\\\\]*)').exec(s.substring(at));
  if (inst === null) {
    return;
  }
  const instName: string = inst[1];
  at = skipWs(s, at + inst[0].length);
  while (at < s.length && s.charAt(at) === '[') {
    const close: number = s.indexOf(']', at);
    if (close < 0) {
      return;
    }
    at = skipWs(s, close + 1);
  }
  if (at >= s.length || s.charAt(at) !== '(') {
    return;
  }
  // Signal statements like "foo = bar(x);" do not have an instance name
  // followed directly by a port list; the caller already filtered assign.
  const i: HwInstance = new HwInstance();
  i.module = modType;
  i.name = instName;
  i.line = lineNo;
  out.push(i);
}

function parseModuleBody(body: string, baseLine: number, out: HwInstance[]): void {
  let start: number = 0;
  let depthParen: number = 0;
  let inString: boolean = false;
  for (let i: number = 0; i <= body.length; i++) {
    const c: string = i < body.length ? body.charAt(i) : ';';
    if (inString) {
      if (c === '\\') {
        i += 1;
        continue;
      }
      if (c === '"') {
        inString = false;
      }
      continue;
    }
    if (c === '"') {
      inString = true;
      continue;
    }
    if (c === '(') {
      depthParen += 1;
    } else if (c === ')') {
      if (depthParen > 0) {
        depthParen -= 1;
      }
    }
    if (c === ';' && depthParen === 0) {
      const stmt: string = body.substring(start, i);
      if (stmt.trim().length > 0) {
        let lead: number = 0;
        while (lead < stmt.length && (stmt.charAt(lead) === ' ' || stmt.charAt(lead) === '\t'
          || stmt.charAt(lead) === '\r' || stmt.charAt(lead) === '\n')) {
          lead += 1;
        }
        const lineNo: number = baseLine + lineAt(stmt, lead) - 1;
        parseStatement(stmt, lineNo, out);
      }
      start = i + 1;
    }
  }
}

const MAX_GATES_PER_MODULE: number = 800;

function normNet(expr: string): string {
  let s: string = expr.trim();
  while (s.length >= 2 && s.charAt(0) === '(' && s.charAt(s.length - 1) === ')') {
    let d: number = 0;
    let ok: boolean = true;
    for (let i: number = 0; i < s.length; i++) {
      const c: string = s.charAt(i);
      if (c === '(') {
        d += 1;
      } else if (c === ')') {
        d -= 1;
        if (d === 0 && i < s.length - 1) {
          ok = false;
          break;
        }
      }
    }
    if (!ok) {
      break;
    }
    s = s.substring(1, s.length - 1).trim();
  }
  while (s.endsWith(']')) {
    const open: number = s.lastIndexOf('[');
    if (open <= 0) {
      break;
    }
    s = s.substring(0, open).trim();
  }
  if (s.length > 0 && (s.charAt(0) === '{' || s.charAt(0) === '\'')) {
    return s;
  }
  // Keep a simple identifier (including escaped / hierarchical names).
  const m: RegExpExecArray | null = new RegExp('^[A-Za-z_\\\\][A-Za-z0-9_$\\\\:.]*$').exec(s);
  if (m !== null) {
    return s;
  }
  // A compound expression used as a port connection gets a readable name.
  return s.replace(/\s+/g, ' ');
}

function isConstantNet(s: string): boolean {
  const t: string = s.trim();
  if (t.length === 0) {
    return false;
  }
  if (/^[0-9]+'[bBoOdDhH][0-9a-fA-FxXzZ_]+$/.test(t)
      || /^'[bBoOdDhH][0-9a-fA-FxXzZ_]+$/.test(t)
      || /^[0-9]+$/.test(t)) {
    return true;
  }
  return false;
}

function parsePortDecls(body: string, ports: GatePort[]): void {
  const re: RegExp = new RegExp(
    '\\b(input|output|inout)\\b\\s*((?:(?!\\b(?:input|output|inout|assign|always|always_comb|always_ff|always_latch|initial|generate|parameter|localparam|endmodule|function|task)\\b)[\\s\\S])*?)'
    + '(?=\\b(?:input|output|inout|assign|always|always_comb|always_ff|always_latch|initial|generate|parameter|localparam|endmodule|function|task)\\b|[;)])', 'g');
  const seen: Set<string> = new Set<string>();
  let m: RegExpExecArray | null = re.exec(body);
  while (m !== null) {
    const dir: string = m[1];
    const clause: string = m[2];
    for (const rawPart of clause.split(',')) {
      let part: string = rawPart.trim();
      if (part.length === 0) {
        continue;
      }
      // Strip packed ranges, default values and direction/type qualifiers.
      part = part.replace(/\[[^\]]*\]/g, ' ');
      const eq: number = part.indexOf('=');
      if (eq >= 0) {
        part = part.substring(0, eq);
      }
      const toks: string[] = part.split(/\s+/);
      let name: string = '';
      for (const tok of toks) {
        const clean: string = tok.trim();
        if (clean.length === 0) {
          continue;
        }
        if (!/^[A-Za-z_\\\\][A-Za-z0-9_$\\\\]*$/.test(clean)) {
          continue;
        }
        const low: string = clean.toLowerCase();
        if (low === 'wire' || low === 'reg' || low === 'logic' || low === 'signed'
            || low === 'unsigned' || low === 'var' || low === 'bit' || low === 'int'
            || low === 'input' || low === 'output' || low === 'inout'
            || low === 'tri' || low === 'supply0' || low === 'supply1'
            || low === 'wand' || low === 'wor' || low === 'uarray' || low === 'unpacked') {
          continue;
        }
        name = clean;
      }
      if (name.length > 0 && !seen.has(name)) {
        seen.add(name);
        const p: GatePort = new GatePort();
        p.name = name;
        p.dir = dir;
        ports.push(p);
      }
    }
    if (m.index === re.lastIndex) {
      re.lastIndex += 1;
    }
    m = re.exec(body);
  }
}

let gGateSeq: number = 1;

function newAutoNet(): string {
  gGateSeq += 1;
  return '__t' + gGateSeq.toString();
}

class ExprParser {
  detail: GateModule;
  tokens: string[] = [];
  pos: number = 0;

  constructor(detail: GateModule, text: string) {
    this.detail = detail;
    this.tokens = tokenizeExpr(text);
  }

  addGate(type: string, label: string, inputs: string[], output: string): string {
    const g: GateNode = new GateNode();
    g.id = 'g' + gGateSeq.toString();
    gGateSeq += 1;
    g.kind = 'gate';
    g.type = type;
    g.label = label.length > 0 ? label : type;
    g.inputs = inputs;
    g.outputs = [output];
    this.detail.gates.push(g);
    return output;
  }

  peek(): string {
    return this.pos < this.tokens.length ? this.tokens[this.pos] : '';
  }

  next(): string {
    if (this.pos >= this.tokens.length) {
      return '';
    }
    const t: string = this.tokens[this.pos];
    this.pos += 1;
    return t;
  }

  parse(text: string): string {
    if (this.tokens.length === 0) {
      return normNet(text);
    }
    const out: string = this.parseTernary();
    if (out.length === 0) {
      return normNet(text);
    }
    return out;
  }

  parseTernary(): string {
    const cond: string = this.parseOr();
    if (this.peek() === '?') {
      this.next();
      const a: string = this.parseTernary();
      if (this.peek() === ':') {
        this.next();
      }
      const b: string = this.parseTernary();
      const out: string = newAutoNet();
      this.addGate('MUX', '?:', [cond, a, b], out);
      return out;
    }
    return cond;
  }

  parseOr(): string {
    let left: string = this.parseAnd();
    while (this.peek() === '|' || this.peek() === '||') {
      this.next();
      const right: string = this.parseAnd();
      const out: string = newAutoNet();
      left = this.addGate('OR', 'OR', [left, right], out);
    }
    return left;
  }

  parseAnd(): string {
    let left: string = this.parseXor();
    while (this.peek() === '&' || this.peek() === '&&') {
      this.next();
      const right: string = this.parseXor();
      const out: string = newAutoNet();
      left = this.addGate('AND', 'AND', [left, right], out);
    }
    return left;
  }

  parseXor(): string {
    let left: string = this.parseCmp();
    while (this.peek() === '^' || this.peek() === '~^' || this.peek() === '^~') {
      this.next();
      const right: string = this.parseCmp();
      const out: string = newAutoNet();
      left = this.addGate('XOR', 'XOR', [left, right], out);
    }
    return left;
  }

  parseCmp(): string {
    let left: string = this.parseAdd();
    while (this.peek() === '==' || this.peek() === '!=' || this.peek() === '<'
        || this.peek() === '>' || this.peek() === '<=' || this.peek() === '>=') {
      const op: string = this.next();
      const right: string = this.parseAdd();
      const out: string = newAutoNet();
      left = this.addGate('CMP', op, [left, right], out);
    }
    return left;
  }

  parseAdd(): string {
    let left: string = this.parseMul();
    while (this.peek() === '+' || this.peek() === '-') {
      const op: string = this.next();
      const right: string = this.parseMul();
      const out: string = newAutoNet();
      left = this.addGate('ARITH', op, [left, right], out);
    }
    return left;
  }

  parseMul(): string {
    let left: string = this.parseUnary();
    while (this.peek() === '*' || this.peek() === '/' || this.peek() === '%') {
      const op: string = this.next();
      const right: string = this.parseUnary();
      const out: string = newAutoNet();
      left = this.addGate('ARITH', op, [left, right], out);
    }
    return left;
  }

  parseUnary(): string {
    const t: string = this.peek();
    if (t === '~' || t === '!' || t === 'not') {
      this.next();
      const inner: string = this.parseUnary();
      const out: string = newAutoNet();
      return this.addGate('NOT', 'NOT', [inner], out);
    }
    return this.parsePrimary();
  }

  parsePrimary(): string {
    const t: string = this.next();
    if (t.length === 0) {
      return '';
    }
    if (t === '(') {
      const v: string = this.parseTernary();
      if (this.peek() === ')') {
        this.next();
      }
      return v;
    }
    if (t === '{') {
      let depth: number = 1;
      const parts: string[] = [];
      while (this.pos < this.tokens.length && depth > 0) {
        const x: string = this.next();
        if (x === '{') {
          depth += 1;
        } else if (x === '}') {
          depth -= 1;
          if (depth === 0) {
            break;
          }
        }
        parts.push(x);
      }
      return '{' + parts.join(' ') + '}';
    }
    if (t === '}' || t === ')' || t === ':' || t === '?') {
      return '';
    }
    if (isConstantNet(t)) {
      return t;
    }
    return normNet(t);
  }
}

function tokenizeExpr(text: string): string[] {
  const out: string[] = [];
  const re: RegExp = new RegExp(
    '~\\^|\\^~|&&|\\|\\||==|!=|<=|>=|'
    + '\\$?[A-Za-z_\\\\][A-Za-z0-9_$\\\\:.]*(?:\\s*\\[[^\\]]*\\])?|'
    + '[0-9]*\'[bBoOdDhH][0-9a-fA-FxXzZ_]+|'
    + '[0-9]+|'
    + '[~!&|^?:+\\-*/%<>(){}\\[\\],]', 'g');
  let m: RegExpExecArray | null = re.exec(text);
  while (m !== null) {
    out.push(m[0].trim());
    if (m.index === re.lastIndex) {
      re.lastIndex += 1;
    }
    m = re.exec(text);
  }
  return out;
}

function parseExprInto(expr: string, target: string, detail: GateModule): string {
  const before: number = detail.gates.length;
  const parser: ExprParser = new ExprParser(detail, expr);
  let res: string = parser.parse(expr);
  if (target.length > 0 && detail.gates.length > before && res !== target) {
    for (let i: number = detail.gates.length - 1; i >= before; i--) {
      const g: GateNode = detail.gates[i];
      if (g.outputs.length > 0 && g.outputs[0] === res) {
        g.outputs[0] = target;
        res = target;
        break;
      }
    }
  }
  return res;
}

class AssignExpr {
  lhs: string = '';
  rhs: string = '';
}

function extractAssignment(stmt: string): AssignExpr | null {
  let paren: number = 0;
  let bracket: number = 0;
  let brace: number = 0;
  let pos: number = -1;
  let oplen: number = 1;
  for (let i: number = 0; i < stmt.length; i++) {
    const c: string = stmt.charAt(i);
    const prev: string = i > 0 ? stmt.charAt(i - 1) : '';
    const next: string = i + 1 < stmt.length ? stmt.charAt(i + 1) : '';
    if (c === '(') {
      paren += 1;
      continue;
    }
    if (c === ')') {
      if (paren > 0) {
        paren -= 1;
      }
      continue;
    }
    if (c === '[') {
      bracket += 1;
      continue;
    }
    if (c === ']') {
      if (bracket > 0) {
        bracket -= 1;
      }
      continue;
    }
    if (c === '{') {
      brace += 1;
      continue;
    }
    if (c === '}') {
      if (brace > 0) {
        brace -= 1;
      }
      continue;
    }
    if (paren !== 0 || bracket !== 0 || brace !== 0) {
      continue;
    }
    if (c === '<' && next === '=') {
      if (prev !== '<' && prev !== '>' && prev !== '=' && prev !== '!') {
        pos = i;
        oplen = 2;
      }
      i += 1;
      continue;
    }
    if (c === '=') {
      if (prev === '=' || prev === '!' || prev === '<' || prev === '>'
          || next === '=' || next === '>') {
        continue;
      }
      pos = i;
      oplen = 1;
    }
  }
  if (pos < 0) {
    return null;
  }
  let li: number = pos - 1;
  while (li >= 0 && (stmt.charAt(li) === ' ' || stmt.charAt(li) === '\t')) {
    li -= 1;
  }
  let lhs: string = '';
  if (li >= 0 && stmt.charAt(li) === ']') {
    const open: number = stmt.lastIndexOf('[', li);
    if (open < 0) {
      return null;
    }
    lhs = stmt.substring(open, li + 1).trim();
    li = open - 1;
    while (li >= 0 && (stmt.charAt(li) === ' ' || stmt.charAt(li) === '\t')) {
      li -= 1;
    }
  }
  let end: number = li + 1;
  while (li >= 0 && /[A-Za-z0-9_$\\]/.test(stmt.charAt(li))) {
    li -= 1;
  }
  const base: string = stmt.substring(li + 1, end);
  if (base.length === 0) {
    return null;
  }
  if (lhs.length === 0) {
    lhs = base;
  } else {
    lhs = base + lhs;
  }
  const rhs: string = stmt.substring(pos + oplen).trim();
  if (rhs.length === 0) {
    return null;
  }
  const a: AssignExpr = new AssignExpr();
  a.lhs = normNet(lhs);
  a.rhs = rhs;
  return a;
}

const DETAIL_SKIP_HEADS: string[] = [
  'module', 'macromodule', 'endmodule', 'primitive', 'endprimitive',
  'input', 'output', 'inout', 'ref', 'wire', 'tri', 'tri0', 'tri1', 'wand',
  'wor', 'supply0', 'supply1', 'reg', 'logic', 'bit', 'byte', 'shortint',
  'int', 'longint', 'integer', 'time', 'real', 'realtime', 'shortreal',
  'parameter', 'localparam', 'specparam', 'defparam', 'genvar', 'typedef',
  'struct', 'union', 'enum', 'packed', 'package', 'endpackage', 'interface',
  'endinterface', 'modport', 'class', 'endclass', 'program', 'endprogram',
  'function', 'endfunction', 'task', 'endtask', 'specify', 'endspecify',
  'table', 'endtable', 'timescale', 'include', 'import', 'export', 'property',
  'endproperty', 'sequence', 'endsequence', 'clocking', 'endclocking',
  'bind', 'let', 'unique', 'priority', 'unique0', 'randcase',
  'for', 'foreach', 'while', 'repeat', 'forever', 'genvar'
];

const PRIMITIVE_GATES: string[] = [
  'and', 'nand', 'or', 'nor', 'xor', 'xnor', 'not', 'buf',
  'bufif0', 'bufif1', 'notif0', 'notif1', 'pullup', 'pulldown'
];

function primitiveGateType(w: string): string {
  const low: string = w.toLowerCase();
  if (low === 'nand') return 'NAND';
  if (low === 'nor') return 'NOR';
  if (low === 'xor') return 'XOR';
  if (low === 'xnor') return 'XNOR';
  if (low === 'not' || low === 'notif0' || low === 'notif1') return 'NOT';
  if (low === 'buf' || low === 'bufif0' || low === 'bufif1'
      || low === 'pullup' || low === 'pulldown') return 'BUF';
  return 'AND';
}

function splitTopLevel(s: string, sep: string): string[] {
  const out: string[] = [];
  let start: number = 0;
  let paren: number = 0;
  let bracket: number = 0;
  let brace: number = 0;
  let inStr: boolean = false;
  for (let i: number = 0; i <= s.length; i++) {
    const c: string = i < s.length ? s.charAt(i) : sep.charAt(0);
    if (inStr) {
      if (c === '\\') {
        i += 1;
        continue;
      }
      if (c === '"') {
        inStr = false;
      }
      continue;
    }
    if (c === '"') {
      inStr = true;
      continue;
    }
    if (c === '(') {
      paren += 1;
    } else if (c === ')') {
      if (paren > 0) paren -= 1;
    } else if (c === '[') {
      bracket += 1;
    } else if (c === ']') {
      if (bracket > 0) bracket -= 1;
    } else if (c === '{') {
      brace += 1;
    } else if (c === '}') {
      if (brace > 0) brace -= 1;
    }
    if (c === sep.charAt(0) && paren === 0 && bracket === 0 && brace === 0 && !inStr) {
      out.push(s.substring(start, i));
      start = i + 1;
    }
  }
  return out;
}

function connectionNet(expr: string, detail: GateModule): string {
  let e: string = expr.trim();
  if (e.length === 0) {
    return '';
  }
  if (e.startsWith('~') || e.startsWith('!')) {
    const rest: string = normNet(e.substring(1));
    if (rest.length > 0) {
      const out: string = newAutoNet();
      const g: GateNode = new GateNode();
      g.id = 'g' + gGateSeq.toString();
      gGateSeq += 1;
      g.kind = 'gate';
      g.type = 'NOT';
      g.label = 'NOT';
      g.inputs = [rest];
      g.outputs = [out];
      detail.gates.push(g);
      return out;
    }
  }
  const simple: RegExpExecArray | null = new RegExp(
    '^[A-Za-z_\\\\][A-Za-z0-9_$\\\\:]*(?:\\s*\\[[^\\]]*\\])?$').exec(e);
  if (simple !== null) {
    return normNet(e);
  }
  if (isConstantNet(e)) {
    return e;
  }
  if (e.charAt(0) === '{') {
    return normNet(e);
  }
  return normNet(parseExprInto(e, '', detail));
}

function parseDetailStatement(stmt: string, lineNo: number, detail: GateModule): void {
  if (detail.gates.length >= MAX_GATES_PER_MODULE) {
    detail.truncated = true;
    return;
  }
  let s: string = stmt.trim();
  while (s.startsWith('(*')) {
    const close: number = s.indexOf('*)');
    if (close < 0) {
      return;
    }
    s = s.substring(close + 2).trim();
  }
  if (s.length < 2) {
    return;
  }
  const headM: RegExpExecArray | null =
    new RegExp('^([A-Za-z_\\\\][A-Za-z0-9_$\\\\:]*)\\s*').exec(s);
  const head: string = headM === null ? '' : headM[1];
  const lowHead: string = head.toLowerCase();
  if (head.length === 0) {
    return;
  }
  // Continuous assignment.
  if (lowHead === 'assign') {
    const rest: string = s.substring(headM![0].length).trim();
    const parts: string[] = splitTopLevel(rest, ',');
    for (const part of parts) {
      const a: AssignExpr | null = extractAssignment(part);
      if (a === null) {
        continue;
      }
      const before: number = detail.gates.length;
      const res: string = parseExprInto(a.rhs, a.lhs, detail);
      if (detail.gates.length === before) {
        if (res.length > 0 && res !== a.lhs && !detail.aliases.has(a.lhs)) {
          detail.aliases.set(a.lhs, res);
        }
      }
    }
    return;
  }
  // Verilog gate primitives: and g1(y, a, b);
  if (PRIMITIVE_GATES.indexOf(lowHead) >= 0) {
    let at: number = skipWs(s, headM![0].length);
    if (at < s.length && s.charAt(at) === '#') {
      at = skipWs(s, at + 1);
      if (at < s.length && s.charAt(at) === '(') {
        at = skipWs(s, skipBalanced(s, at));
      }
    }
    let instName: string = '';
    if (at < s.length && s.charAt(at) !== '(') {
      const nm: RegExpExecArray | null = new RegExp('^([A-Za-z_\\\\][A-Za-z0-9_$\\\\]*)').exec(s.substring(at));
      if (nm !== null) {
        instName = nm[1];
        at = skipWs(s, at + nm[0].length);
      }
    }
    if (at >= s.length || s.charAt(at) !== '(') {
      return;
    }
    const endParen: number = skipBalanced(s, at);
    const argsText: string = s.substring(at + 1, Math.max(at + 1, endParen - 1));
    const args: string[] = splitTopLevel(argsText, ',');
    if (args.length < 2) {
      return;
    }
    const g: GateNode = new GateNode();
    g.id = 'g' + gGateSeq.toString();
    gGateSeq += 1;
    g.kind = 'gate';
    g.type = primitiveGateType(lowHead);
    g.label = instName.length > 0 ? instName : g.type;
    g.line = lineNo;
    g.outputs = [connectionNet(args[0], detail)];
    const ins: string[] = [];
    for (let i: number = 1; i < args.length; i++) {
      const n: string = connectionNet(args[i], detail);
      if (n.length > 0) {
        ins.push(n);
      }
    }
    g.inputs = ins;
    detail.gates.push(g);
    return;
  }
  // Skip declarations.
  if (DETAIL_SKIP_HEADS.indexOf(lowHead) >= 0) {
    return;
  }
  // Module / cell instantiation: mod [#(...)] inst ( .P(net), ... );
  if (!isKeyword(head) && s.indexOf('(') >= 0) {
    let at: number = skipWs(s, headM![0].length);
    let parsedInst: boolean = false;
    let instName: string = '';
    if (at < s.length && s.charAt(at) === '#') {
      at = skipWs(s, at + 1);
      if (at < s.length && s.charAt(at) === '(') {
        at = skipWs(s, skipBalanced(s, at));
      }
    }
    const nm: RegExpExecArray | null = new RegExp('^([A-Za-z_\\\\][A-Za-z0-9_$\\\\]*)').exec(s.substring(at));
    if (nm !== null) {
      instName = nm[1];
      at = skipWs(s, at + nm[0].length);
      while (at < s.length && s.charAt(at) === '[') {
        const close: number = s.indexOf(']', at);
        if (close < 0) {
          return;
        }
        at = skipWs(s, close + 1);
      }
      if (at < s.length && s.charAt(at) === '(') {
        parsedInst = true;
      }
    }
    if (parsedInst) {
      const endParen: number = skipBalanced(s, at);
      const argsText: string = s.substring(at + 1, Math.max(at + 1, endParen - 1));
      const args: string[] = splitTopLevel(argsText, ',');
      const g: GateNode = new GateNode();
      g.id = 'g' + gGateSeq.toString();
      gGateSeq += 1;
      g.kind = 'instance';
      g.type = head;
      g.moduleType = head;
      g.instanceName = instName;
      g.label = head + (instName.length > 0 ? ' ' + instName : '');
      g.line = lineNo;
      let posIdx: number = 0;
      for (const rawArg of args) {
        const arg: string = rawArg.trim();
        if (arg.length === 0) {
          continue;
        }
        if (arg.charAt(0) === '.') {
          const lp: number = arg.indexOf('(');
          if (lp < 0) {
            continue;
          }
          const portName: string = arg.substring(1, lp).trim();
          const rp: number = arg.lastIndexOf(')');
          const netText: string = rp > lp ? arg.substring(lp + 1, rp) : '';
          g.portNames.push(portName);
          g.portNets.push(connectionNet(netText, detail));
        } else {
          g.portNames.push('p' + posIdx.toString());
          g.portNets.push(connectionNet(arg, detail));
          posIdx += 1;
        }
      }
      detail.gates.push(g);
      return;
    }
  }
  // Procedural assignment inside always/if/case blocks.
  if (/[=]/.test(s)) {
    const a: AssignExpr | null = extractAssignment(s);
    if (a === null) {
      return;
    }
    if (detail.aliases.has(a.lhs)) {
      return;
    }
    let alreadyDriven: boolean = false;
    for (const g of detail.gates) {
      if (g.outputs.indexOf(a.lhs) >= 0) {
        alreadyDriven = true;
        break;
      }
    }
    if (alreadyDriven) {
      return;
    }
    const before: number = detail.gates.length;
    const res: string = parseExprInto(a.rhs, a.lhs, detail);
    if (detail.gates.length === before && res.length > 0 && res !== a.lhs) {
      detail.aliases.set(a.lhs, res);
    }
  }
}

function parseDetailBody(body: string, baseLine: number, detail: GateModule): void {
  let start: number = 0;
  let depthParen: number = 0;
  let inString: boolean = false;
  for (let i: number = 0; i <= body.length; i++) {
    const c: string = i < body.length ? body.charAt(i) : ';';
    if (inString) {
      if (c === '\\') {
        i += 1;
        continue;
      }
      if (c === '"') {
        inString = false;
      }
      continue;
    }
    if (c === '"') {
      inString = true;
      continue;
    }
    if (c === '(') {
      depthParen += 1;
    } else if (c === ')') {
      if (depthParen > 0) {
        depthParen -= 1;
      }
    }
    if (c === ';' && depthParen === 0) {
      const stmt: string = body.substring(start, i);
      if (stmt.trim().length > 0) {
        let lead: number = 0;
        while (lead < stmt.length && (stmt.charAt(lead) === ' ' || stmt.charAt(lead) === '\t'
          || stmt.charAt(lead) === '\r' || stmt.charAt(lead) === '\n')) {
          lead += 1;
        }
        parseDetailStatement(stmt, baseLine + lineAt(stmt, lead) - 1, detail);
      }
      start = i + 1;
    }
  }
}

function parseModuleFile(path: string, modules: Map<string, HwModule>): void {
  let text: string = '';
  try {
    const r = readFile(path, 4 * 1024 * 1024);
    const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    text = dec.decodeToString(r.data);
  } catch (e) {
    return;
  }
  if (text.length === 0) {
    return;
  }
  const clean: string = stripComments(text);
  const moduleRe: RegExp = new RegExp(
    '\\b(?:macro)?module\\s+(?:automatic\\s+|static\\s+)?([A-Za-z_\\\\][A-Za-z0-9_$\\\\:]*)', 'g');
  let m: RegExpExecArray | null = moduleRe.exec(clean);
  while (m !== null) {
    const name: string = m[1];
    const bodyStart: number = m.index + m[0].length;
    const endRe: RegExp = new RegExp('\\bendmodule\\b', 'g');
    endRe.lastIndex = bodyStart;
    const endMatch: RegExpExecArray | null = endRe.exec(clean);
    const bodyEnd: number = endMatch === null ? clean.length : endMatch.index;
    const body: string = clean.substring(bodyStart, bodyEnd);
    const defLine: number = lineAt(clean, m.index);
    const mod: HwModule = new HwModule();
    mod.name = name;
    mod.file = path;
    mod.line = defLine;
    parseModuleBody(body, defLine, mod.instances);
    parsePortDecls(body, mod.ports);
    mod.detail.name = name;
    mod.detail.file = path;
    mod.detail.line = defLine;
    mod.detail.ports = mod.ports;
    parseDetailBody(body, defLine, mod.detail);
    if (!modules.has(name)) {
      modules.set(name, mod);
    }
    if (endMatch === null) {
      break;
    }
    moduleRe.lastIndex = endMatch.index + endMatch[0].length;
    m = moduleRe.exec(clean);
  }
}

function colorFor(name: string): string {
  let h: number = 0;
  for (let i: number = 0; i < name.length; i++) {
    h = (h * 31 + name.charCodeAt(i)) % 360;
  }
  return 'hsl(' + h.toString() + ',48%,52%)';
}

let gNodeSeq: number = 0;

function makeNode(name: string, kind: string, parentId: string): SchematicNode {
  const n: SchematicNode = new SchematicNode();
  gNodeSeq += 1;
  n.id = 'n' + gNodeSeq.toString();
  n.name = name;
  n.label = name;
  n.kind = kind;
  n.parentId = parentId;
  n.color = colorFor(name);
  return n;
}

function addChildren(node: SchematicNode, modules: Map<string, HwModule>,
                     stack: string[], model: SchematicModel, depth: number): void {
  const mod: HwModule | undefined = modules.get(node.name);
  if (mod === undefined || depth > 14 || stack.indexOf(node.name) >= 0) {
    node.weight = 1;
    return;
  }
  node.file = mod.file;
  node.line = mod.line;
  const cellGroups: Map<string, CellGroup> = new Map<string, CellGroup>();
  const cellOrder: string[] = [];
  for (const inst of mod.instances) {
    if (modules.has(inst.module)) {
      const child: SchematicNode = makeNode(inst.module, 'module', node.id);
      child.file = modules.get(inst.module)!.file;
      child.line = modules.get(inst.module)!.line;
      const label: string = inst.name.length > 0 && inst.name !== inst.module
        ? inst.module + '  ' + inst.name : inst.module;
      child.label = label;
      model.nodes.set(child.id, child);
      node.children.push(child);
      stack.push(node.name);
      addChildren(child, modules, stack, model, depth + 1);
      stack.pop();
    } else {
      let g: CellGroup | undefined = cellGroups.get(inst.module);
      if (g === undefined) {
        g = new CellGroup();
        g.module = inst.module;
        g.count = 0;
        g.line = inst.line;
        cellGroups.set(inst.module, g);
        cellOrder.push(inst.module);
      }
      g.count += 1;
    }
  }
  for (const key of cellOrder) {
    const g: CellGroup | undefined = cellGroups.get(key);
    if (g === undefined) {
      continue;
    }
    const cell: SchematicNode = makeNode(g.module, 'cell', node.id);
    cell.count = g.count;
    cell.weight = g.count;
    cell.label = g.count > 1 ? g.module + ' ×' + g.count.toString() : g.module;
    cell.file = mod.file;
    cell.line = g.line;
    model.nodes.set(cell.id, cell);
    node.children.push(cell);
  }
  let total: number = 0;
  for (const c of node.children) {
    total += c.weight;
  }
  node.weight = total > 0 ? total : 1;
}

export function buildSchematic(files: string[], projectRoot: string, topName: string,
                               sourceLabel: string): SchematicModel {
  const model: SchematicModel = new SchematicModel();
  model.sourceLabel = sourceLabel;
  const modules: Map<string, HwModule> = new Map<string, HwModule>();
  for (const f of files) {
    parseModuleFile(f, modules);
  }
  model.modules = modules;
  model.moduleCount = modules.size;
  if (modules.size === 0) {
    model.error = 'No Verilog/SystemVerilog modules found';
    return model;
  }
  let top: string = '';
  if (topName.length > 0 && modules.has(topName)) {
    top = topName;
  }
  if (top.length === 0) {
    const referenced: Set<string> = new Set<string>();
    for (const mod of modules.values()) {
      for (const inst of mod.instances) {
        if (modules.has(inst.module)) {
          referenced.add(inst.module);
        }
      }
    }
    let bestCount: number = -1;
    for (const mod of modules.values()) {
      if (!referenced.has(mod.name)) {
        if (mod.instances.length > bestCount) {
          bestCount = mod.instances.length;
          top = mod.name;
        }
      }
    }
    if (top.length === 0) {
      for (const mod of modules.values()) {
        if (mod.instances.length > bestCount) {
          bestCount = mod.instances.length;
          top = mod.name;
        }
      }
    }
  }
  const root: SchematicNode = makeNode(top, 'module', '');
  model.nodes.set(root.id, root);
  const stack: string[] = [];
  addChildren(root, modules, stack, model, 0);
  model.root = root;
  // Normalize relative paths in tooltips.
  const base: string = projectRoot.endsWith('/') ? projectRoot : projectRoot + '/';
  for (const n of model.nodes.values()) {
    if (n.file.startsWith(base)) {
      n.file = n.file.substring(base.length);
    }
  }
  return model;
}

function esc(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function truncateLabel(label: string, width: number): string {
  const maxChars: number = Math.floor((width - 10) / 6.8);
  if (maxChars <= 0) {
    return '';
  }
  if (label.length <= maxChars) {
    return label;
  }
  if (maxChars <= 1) {
    return '';
  }
  return label.substring(0, maxChars - 1) + '…';
}

class DrawBlock {
  node: SchematicNode = new SchematicNode();
  x: number = 0;
  width: number = 0;
  depth: number = 0;
}

function collectBlocks(node: SchematicNode, x: number, width: number, depth: number,
                       out: DrawBlock[], maxDepth: number[]): void {
  const b: DrawBlock = new DrawBlock();
  b.node = node;
  b.x = x;
  b.width = width;
  b.depth = depth;
  out.push(b);
  if (depth > maxDepth[0]) {
    maxDepth[0] = depth;
  }
  if (node.children.length === 0) {
    return;
  }
  let total: number = 0;
  for (const c of node.children) {
    total += c.weight;
  }
  if (total <= 0) {
    total = node.children.length;
  }
  let cursor: number = x;
  let used: number = 0;
  for (let i: number = 0; i < node.children.length; i++) {
    const c: SchematicNode = node.children[i];
    const wgt: number = c.weight > 0 ? c.weight : 1;
    used += wgt;
    const end: number = i === node.children.length - 1
      ? x + width
      : x + Math.floor(width * used / total);
    const cw: number = Math.max(1, end - cursor);
    collectBlocks(c, cursor, cw, depth + 1, out, maxDepth);
    cursor += cw;
  }
}

export function renderSchematicSvg(model: SchematicModel, currentId: string,
                                   width: number): SvgResult {
  const res: SvgResult = new SvgResult();
  const cur: SchematicNode | undefined = model.nodes.get(currentId);
  const start: SchematicNode = cur === undefined ? model.root : cur;
  const w: number = Math.max(480, Math.floor(width));
  const blocks: DrawBlock[] = [];
  const maxDepth: number[] = [0];
  collectBlocks(start, 16, w - 32, 0, blocks, maxDepth);
  const levelH: number = 34;
  const blockH: number = 28;
  const topPad: number = 12;
  const bottomPad: number = 12;
  const h: number = topPad + bottomPad + (maxDepth[0] + 1) * levelH;
  const parts: string[] = [];
  parts.push('<svg xmlns="http://www.w3.org/2000/svg" width="' + w.toString()
    + '" height="' + h.toString() + '" viewBox="0 0 ' + w.toString() + ' ' + h.toString()
    + '" font-family="HarmonyOS Sans, sans-serif">');
  parts.push('<rect x="0" y="0" width="' + w.toString() + '" height="' + h.toString()
    + '" fill="#1e1e1e"/>');
  parts.push('<style>.mb{cursor:pointer}.mb rect{stroke:#0f1115;stroke-width:1;rx:3}'
    + '.mb:hover rect{stroke:#ffffff;stroke-width:1.5}'
    + '.mbl{fill:#ffffff;font-size:12px;pointer-events:none;font-weight:500}'
    + '.mbs{fill:#f0f0f0;font-size:10px;pointer-events:none;opacity:.9}</style>');
  for (const b of blocks) {
    const n: SchematicNode = b.node;
    const y: number = h - bottomPad - blockH - b.depth * levelH;
    const tip: string = n.name + (n.kind === 'cell' ? ' ×' + n.count.toString() : '')
      + (n.file.length > 0 ? '\n' + n.file + ':' + n.line.toString() : '');
    parts.push('<g class="mb" data-node="' + esc(n.id) + '">');
    parts.push('<rect x="' + b.x.toString() + '" y="' + y.toString() + '" width="'
      + b.width.toString() + '" height="' + blockH.toString() + '" fill="' + esc(n.color) + '"/>');
    parts.push('<title>' + esc(tip) + '</title>');
    const label: string = truncateLabel(n.label, b.width);
    if (label.length > 0) {
      parts.push('<text class="mbl" x="' + (b.x + 6).toString() + '" y="'
        + (y + 18).toString() + '">' + esc(label) + '</text>');
    }
    parts.push('</g>');
  }
  parts.push('</svg>');
  res.svg = parts.join('');
  res.width = w;
  res.height = h;
  return res;
}

export function schematicNodePath(model: SchematicModel, id: string): string {
  const out: string[] = [];
  let cur: SchematicNode | undefined = model.nodes.get(id);
  let guard: number = 0;
  while (cur !== undefined && guard < 64) {
    guard += 1;
    out.push(cur.name);
    if (cur.parentId.length === 0) {
      break;
    }
    cur = model.nodes.get(cur.parentId);
  }
  const rev: string[] = [];
  for (let i: number = out.length - 1; i >= 0; i--) {
    rev.push(out[i]);
  }
  return rev.join(' › ');
}

class CircuitPin {
  net: string = '';
  label: string = '';
  x: number = 0;
  y: number = 0;
}

class CircuitNode {
  id: string = '';
  kind: string = 'gate'; // input | output | gate | sub
  gateType: string = '';
  label: string = '';
  moduleName: string = '';
  file: string = '';
  line: number = 0;
  x: number = 0;
  y: number = 0;
  w: number = 56;
  h: number = 42;
  col: number = 0;
  inputs: CircuitPin[] = [];
  outputs: CircuitPin[] = [];
}

function shortCellName(type: string): string {
  let s: string = type;
  if (s.startsWith('sky130_fd_sc_hd__')) {
    s = s.substring('sky130_fd_sc_hd__'.length);
  } else if (s.startsWith('sky130_fd_sc_hs__')) {
    s = s.substring('sky130_fd_sc_hs__'.length);
  } else if (s.startsWith('$_')) {
    s = s.substring(1);
  }
  s = s.replace(/_[0-9]+$/, '');
  return s;
}

function isPowerPin(name: string): boolean {
  const up: string = name.toUpperCase();
  return up === 'VPWR' || up === 'VGND' || up === 'VPB' || up === 'VNB'
    || up === 'VDD' || up === 'VSS' || up === 'GND' || up === 'PWR';
}

function isOutputPinName(name: string): boolean {
  const up: string = name.toUpperCase();
  return up === 'X' || up === 'Y' || up === 'Q' || up === 'Q_N' || up === 'QN'
    || up === 'COUT' || up === 'SUM' || up === 'X_N' || up === 'Y_N'
    || up === 'OUT' || up === 'Z' || up === 'ZN' || up === 'O' || up === 'LO'
    || up === 'HI';
}

function skipCellType(type: string): boolean {
  const low: string = type.toLowerCase();
  return low.indexOf('filler') >= 0 || low.indexOf('decap') >= 0
    || low.indexOf('tap') >= 0 || low.indexOf('diode') >= 0
    || low.indexOf('antenna') >= 0 || low.indexOf('endcap') >= 0
    || low.indexOf('metalfill') >= 0 || low.indexOf('viafill') >= 0;
}

function cellGateType(type: string): string {
  const low: string = type.toLowerCase();
  if (low.indexOf('tiehi') >= 0 || low.indexOf('tielo') >= 0
      || low.indexOf('conb') >= 0 || low.indexOf('constant') >= 0) {
    return 'CONST';
  }
  if (low.indexOf('nand') >= 0) return 'NAND';
  if (low.indexOf('nor') >= 0) return 'NOR';
  if (low.indexOf('xnor') >= 0) return 'XNOR';
  if (low.indexOf('xor') >= 0) return 'XOR';
  if (low.indexOf('dfxtp') >= 0 || low.indexOf('dff') >= 0 || low.indexOf('dfrtp') >= 0
      || low.indexOf('dfstp') >= 0 || low.indexOf('dfrbp') >= 0 || low.indexOf('dfbbp') >= 0
      || low.indexOf('edfxtp') >= 0 || low.indexOf('sdfxtp') >= 0) {
    return 'DFF';
  }
  if (low.indexOf('dlxtp') >= 0 || low.indexOf('dlrtp') >= 0 || low.indexOf('dlstp') >= 0
      || low.indexOf('dlclkp') >= 0 || low.indexOf('latch') >= 0 || low.indexOf('lat') >= 0) {
    return 'LATCH';
  }
  if (low.indexOf('mux') >= 0 || low.indexOf('pmux') >= 0) return 'MUX';
  if (low.indexOf('inv') >= 0 || low.indexOf('not') >= 0) return 'NOT';
  if (low.indexOf('buf') >= 0 || low.indexOf('probe') >= 0) return 'BUF';
  if (low.indexOf('a21') >= 0 || low.indexOf('a22') >= 0 || low.indexOf('a211') >= 0
      || low.indexOf('a221') >= 0 || low.indexOf('a222') >= 0 || low.indexOf('aoi') >= 0
      || low.indexOf('o21') >= 0 || low.indexOf('o22') >= 0 || low.indexOf('o211') >= 0
      || low.indexOf('o221') >= 0 || low.indexOf('o222') >= 0 || low.indexOf('oai') >= 0) {
    return 'CELL';
  }
  if (low.indexOf('and') >= 0) return 'AND';
  if (low.indexOf('or') >= 0) return 'OR';
  if (low.indexOf('__fa_') >= 0 || low.indexOf('__ha_') >= 0
      || low.indexOf('$fa') >= 0 || low.indexOf('$ha') >= 0
      || low.indexOf('add') >= 0) return 'ADD';
  return 'CELL';
}

function resolveNet(detail: GateModule, net: string): string {
  let n: string = net;
  let guard: number = 0;
  while (guard < 16) {
    guard += 1;
    const next: string | undefined = detail.aliases.get(n);
    if (next === undefined || next === n || next.length === 0) {
      break;
    }
    n = next;
  }
  return n;
}

function gateColor(t: string): string {
  if (t === 'AND') return '#2f6b4f';
  if (t === 'OR') return '#2f5b7a';
  if (t === 'NOT' || t === 'BUF') return '#5a5f7a';
  if (t === 'NAND' || t === 'NOR' || t === 'XNOR' || t === 'XOR') return '#3f5a86';
  if (t === 'MUX') return '#6b4a73';
  if (t === 'DFF' || t === 'LATCH') return '#7a4a58';
  if (t === 'ADD' || t === 'ARITH' || t === 'CMP') return '#7a633a';
  if (t === 'CONST') return '#3c4a3c';
  return '#4a4f5e';
}

function addGateNode(nodes: CircuitNode[], gate: GateNode, detail: GateModule,
                     modules: Map<string, HwModule>, projectRoot: string): void {
  const n: CircuitNode = new CircuitNode();
  n.id = gate.id;
  n.file = detail.file;
  n.line = gate.line;
  if (gate.kind === 'instance') {
    const target: HwModule | undefined = modules.get(gate.moduleType);
    if (target !== undefined) {
      n.kind = 'sub';
      n.gateType = 'SUB';
      n.moduleName = gate.moduleType;
      n.label = gate.moduleType;
      n.w = 142;
      let posIdx: number = 0;
      for (let i: number = 0; i < gate.portNames.length; i++) {
        let pname: string = gate.portNames[i];
        let idx: number = posIdx;
        if (pname.startsWith('p') && /^p[0-9]+$/.test(pname)) {
          idx = Number.parseInt(pname.substring(1), 10);
        }
        let dir: string = '';
        if (pname.startsWith('p') && idx < target.ports.length) {
          pname = target.ports[idx].name;
        }
        for (const p of target.ports) {
          if (p.name === pname) {
            dir = p.dir;
            break;
          }
        }
        if (dir.length === 0) {
          dir = isOutputPinName(pname) ? 'output' : 'input';
        }
        const pin: CircuitPin = new CircuitPin();
        pin.net = resolveNet(detail, gate.portNets[i]);
        pin.label = pname;
        if (dir === 'output' || dir === 'inout') {
          n.outputs.push(pin);
        }
        if (dir === 'input' || dir === 'inout') {
          n.inputs.push(pin);
        }
        posIdx += 1;
      }
      n.h = Math.max(42, Math.max(n.inputs.length, n.outputs.length) * 16 + 16);
    } else {
      if (skipCellType(gate.moduleType)) {
        return;
      }
      const gt: string = cellGateType(gate.moduleType);
      n.kind = 'gate';
      n.gateType = gt;
      n.label = gt === 'CELL' || gt === 'ADD' ? shortCellName(gate.moduleType)
        : (gt === 'MUX' || gt === 'DFF' || gt === 'LATCH' ? gt : gate.instanceName);
      n.w = gt === 'CELL' || gt === 'ADD' || gt === 'DFF' || gt === 'LATCH'
        || gt === 'MUX' ? 78 : 58;
      n.h = gt === 'CELL' || gt === 'ADD' || gt === 'DFF' || gt === 'LATCH' ? 46 : 42;
      let outIndices: number[] = [];
      let lastValid: number = -1;
      for (let i: number = 0; i < gate.portNames.length; i++) {
        const pn: string = gate.portNames[i];
        if (isPowerPin(pn)) {
          continue;
        }
        lastValid = i;
        if (isOutputPinName(pn)) {
          outIndices.push(i);
        }
      }
      if (outIndices.length === 0 && lastValid >= 0) {
        outIndices.push(lastValid);
      }
      for (let i: number = 0; i < gate.portNames.length; i++) {
        const pn: string = gate.portNames[i];
        if (isPowerPin(pn)) {
          continue;
        }
        const pin: CircuitPin = new CircuitPin();
        pin.net = resolveNet(detail, gate.portNets[i]);
        pin.label = pn;
        if (outIndices.indexOf(i) >= 0) {
          n.outputs.push(pin);
        } else {
          n.inputs.push(pin);
        }
      }
    }
  } else {
    n.kind = 'gate';
    n.gateType = gate.type;
    n.label = gate.label;
    n.w = gate.type === 'MUX' || gate.type === 'CMP' || gate.type === 'ARITH'
      || gate.type === 'ADD' ? 78 : 58;
    n.h = 42;
    for (const net of gate.inputs) {
      const pin: CircuitPin = new CircuitPin();
      pin.net = resolveNet(detail, net);
      pin.label = '';
      n.inputs.push(pin);
    }
    for (const net of gate.outputs) {
      const pin: CircuitPin = new CircuitPin();
      pin.net = resolveNet(detail, net);
      pin.label = '';
      n.outputs.push(pin);
    }
  }
  nodes.push(n);
}

export function renderGateSvg(detail: GateModule, modules: Map<string, HwModule>,
                              projectRoot: string, width: number): SvgResult {
  const res: SvgResult = new SvgResult();
  const nodes: CircuitNode[] = [];
  if (detail.ports.length === 0) {
    // Fall back to inferred port directions from net usage.
    for (const g of detail.gates) {
      if (g.kind === 'gate') {
        for (const out of g.outputs) {
          const p: GatePort = new GatePort();
          p.name = resolveNet(detail, out);
          p.dir = 'output';
          detail.ports.push(p);
        }
      }
    }
  }
  for (const gate of detail.gates) {
    addGateNode(nodes, gate, detail, modules, projectRoot);
  }
  // Primary input/output port nodes.
  const inNodes: CircuitNode[] = [];
  const outNodes: CircuitNode[] = [];
  for (const p of detail.ports) {
    if (p.dir === 'input' || p.dir === 'inout') {
      const n: CircuitNode = new CircuitNode();
      n.id = 'in_' + p.name;
      n.kind = 'input';
      n.label = p.name;
      n.w = 98;
      n.h = 26;
      const pin: CircuitPin = new CircuitPin();
      pin.net = resolveNet(detail, p.name);
      pin.label = p.name;
      n.outputs.push(pin);
      inNodes.push(n);
    }
    if (p.dir === 'output' || p.dir === 'inout') {
      const n: CircuitNode = new CircuitNode();
      n.id = 'out_' + p.name;
      n.kind = 'output';
      n.label = p.name;
      n.w = 98;
      n.h = 26;
      const pin: CircuitPin = new CircuitPin();
      pin.net = resolveNet(detail, p.name);
      pin.label = p.name;
      n.inputs.push(pin);
      outNodes.push(n);
    }
  }
  // Driver map keyed by resolved net.
  const driver: Map<string, number> = new Map<string, number>();
  for (let i: number = 0; i < nodes.length; i++) {
    for (const pin of nodes[i].outputs) {
      if (pin.net.length > 0 && !driver.has(pin.net)) {
        driver.set(pin.net, i);
      }
    }
  }
  // Level (column) computation via DFS with cycle protection.
  const levelMemo: number[] = [];
  const visiting: boolean[] = [];
  for (let i: number = 0; i < nodes.length; i++) {
    levelMemo.push(-1);
    visiting.push(false);
  }
  const levelOf = (idx: number): number => {
    if (idx < 0 || idx >= nodes.length) {
      return 0;
    }
    if (levelMemo[idx] >= 0) {
      return levelMemo[idx];
    }
    if (visiting[idx]) {
      return 0;
    }
    visiting[idx] = true;
    let lvl: number = 0;
    const n: CircuitNode = nodes[idx];
    for (const pin of n.inputs) {
      const dr: number | undefined = driver.get(pin.net);
      if (dr !== undefined && dr !== idx) {
        const dl: number = levelOf(dr);
        if (dl + 1 > lvl) {
          lvl = dl + 1;
        }
      } else if (pin.net.length > 0 && !isConstantNet(pin.net)) {
        if (lvl < 1) {
          lvl = 1;
        }
      }
    }
    levelMemo[idx] = lvl;
    visiting[idx] = false;
    return lvl;
  };
  let maxGateCol: number = 1;
  for (let i: number = 0; i < nodes.length; i++) {
    let c: number = levelOf(i);
    if (c < 1) {
      c = 1;
    }
    nodes[i].col = c;
    if (c > maxGateCol) {
      maxGateCol = c;
    }
  }
  const outCol: number = maxGateCol + 1;
  for (const n of inNodes) {
    n.col = 0;
  }
  for (const n of outNodes) {
    n.col = outCol;
  }
  const allNodes: CircuitNode[] = [];
  for (const n of inNodes) allNodes.push(n);
  for (const n of nodes) allNodes.push(n);
  for (const n of outNodes) allNodes.push(n);
  // Assign columns and vertical positions.
  const cols: CircuitNode[][] = [];
  for (let i: number = 0; i <= outCol; i++) {
    cols.push([]);
  }
  for (const n of allNodes) {
    cols[n.col].push(n);
  }
  const colW: number = 196;
  const leftPad: number = 24;
  const topPad: number = 46;
  let maxBottom: number = topPad;
  for (let c: number = 0; c <= outCol; c++) {
    const arr: CircuitNode[] = cols[c];
    arr.sort((a: CircuitNode, b: CircuitNode): number => {
      if (a.kind !== b.kind) {
        return a.kind < b.kind ? -1 : 1;
      }
      if (a.label < b.label) return -1;
      return a.label > b.label ? 1 : 0;
    });
    let y: number = topPad;
    for (const n of arr) {
      n.x = leftPad + c * colW;
      n.y = y;
      y += n.h + 22;
    }
    if (y > maxBottom) {
      maxBottom = y;
    }
  }
  // Pin positions.
  for (const n of allNodes) {
    if (n.kind === 'input') {
      n.outputs[0].x = n.x + n.w;
      n.outputs[0].y = n.y + n.h / 2;
    } else if (n.kind === 'output') {
      n.inputs[0].x = n.x;
      n.inputs[0].y = n.y + n.h / 2;
    } else {
      const inCount: number = Math.max(1, n.inputs.length);
      for (let i: number = 0; i < n.inputs.length; i++) {
        n.inputs[i].x = n.x;
        n.inputs[i].y = n.y + n.h * (i + 1) / (inCount + 1);
      }
      const outCount: number = Math.max(1, n.outputs.length);
      for (let i: number = 0; i < n.outputs.length; i++) {
        n.outputs[i].x = n.x + n.w;
        n.outputs[i].y = n.y + n.h * (i + 1) / (outCount + 1);
      }
    }
  }
  // Output pin lookup by net.
  class PinRef {
    x: number = 0;
    y: number = 0;
  }
  const srcPins: Map<string, PinRef> = new Map<string, PinRef>();
  for (const n of allNodes) {
    for (const pin of n.outputs) {
      if (pin.net.length > 0 && !srcPins.has(pin.net)) {
        const pr: PinRef = new PinRef();
        pr.x = pin.x;
        pr.y = pin.y;
        srcPins.set(pin.net, pr);
      }
    }
  }
  const w: number = Math.max(520, leftPad * 2 + (outCol + 1) * colW);
  const h: number = maxBottom + 22;
  const parts: string[] = [];
  parts.push('<svg xmlns="http://www.w3.org/2000/svg" width="' + w.toString()
    + '" height="' + h.toString() + '" viewBox="0 0 ' + w.toString() + ' ' + h.toString()
    + '" font-family="HarmonyOS Sans, sans-serif">');
  parts.push('<rect x="0" y="0" width="' + w.toString() + '" height="' + h.toString()
    + '" fill="#1e1e1e"/>');
  parts.push('<style>'
    + '.wire{fill:none;stroke:#8ea0b0;stroke-width:1.15}'
    + '.wl{fill:#aab4bc;font-size:8px;pointer-events:none}'
    + '.gl{fill:#d8dee6;font-size:8px;pointer-events:none}'
    + '.plt{fill:#e6edf3;font-size:9px;pointer-events:none}'
    + '.sb{cursor:pointer}.sb:hover rect{stroke:#ffffff;stroke-width:1.8}'
    + '.sub-box{fill:#343a52;stroke:#c586c0;stroke-width:1.4}'
    + '.gate-box{fill:#434a5c;stroke:#b8c0cc;stroke-width:1.2}'
    + '.gtxt{fill:#ffffff;font-size:10px;font-weight:600;pointer-events:none}'
    + '</style>');
  parts.push('<text x="12" y="20" fill="#cfd6de" font-size="12" font-weight="600">'
    + esc(detail.name) + ' — gate level</text>');
  // Wires first.
  for (const n of allNodes) {
    for (const pin of n.inputs) {
      const src: PinRef | undefined = srcPins.get(pin.net);
      if (src === undefined) {
        continue;
      }
      const sx: number = src.x;
      const sy: number = src.y;
      const ex: number = pin.x;
      const ey: number = pin.y;
      const dx: number = Math.max(26, Math.abs(ex - sx) * 0.45);
      const c1x: number = sx + dx;
      const c2x: number = ex - dx;
      parts.push('<path class="wire" d="M ' + sx.toString() + ' ' + sy.toString()
        + ' C ' + c1x.toString() + ' ' + sy.toString() + ', '
        + c2x.toString() + ' ' + ey.toString() + ', '
        + ex.toString() + ' ' + ey.toString() + '"/>');
      const label: string = pin.net;
      if (label.length > 0 && !label.startsWith('__') && !isConstantNet(label)
          && label.length <= 32) {
        const mx: number = (sx + ex) / 2;
        const my: number = (sy + ey) / 2 - 3;
        parts.push('<text class="wl" x="' + mx.toFixed(1) + '" y="' + my.toFixed(1)
          + '" text-anchor="middle">' + esc(label) + '</text>');
      }
    }
  }
  // Nodes.
  for (const n of allNodes) {
    if (n.kind === 'input' || n.kind === 'output') {
      parts.push('<g class="io">');
      parts.push('<rect x="' + n.x.toString() + '" y="' + n.y.toString() + '" width="'
        + n.w.toString() + '" height="' + n.h.toString()
        + '" rx="4" fill="#1f3b2d" stroke="#73c991" stroke-width="1.2"/>');
      parts.push('<text class="plt" x="' + (n.x + 8).toString() + '" y="'
        + (n.y + 17).toString() + '">' + esc(truncateLabel(n.label, n.w)) + '</text>');
      parts.push('</g>');
      continue;
    }
    if (n.kind === 'sub') {
      const tip: string = 'Open gate schematic of ' + n.moduleName
        + (n.file.length > 0 ? '\n' + n.file + ':' + n.line.toString() : '');
      parts.push('<g class="sb" data-module="' + esc(n.moduleName) + '">');
      parts.push('<rect class="sub-box" x="' + n.x.toString() + '" y="' + n.y.toString()
        + '" width="' + n.w.toString() + '" height="' + n.h.toString() + '" rx="4"/>');
      parts.push('<text class="gtxt" x="' + (n.x + 8).toString() + '" y="'
        + (n.y + 16).toString() + '">' + esc(truncateLabel(n.moduleName, n.w - 12)) + '</text>');
      for (let i: number = 0; i < n.inputs.length; i++) {
        parts.push('<text class="plt" x="' + (n.x + 5).toString() + '" y="'
          + (n.inputs[i].y + 3).toString() + '">'
          + esc(truncateLabel(n.inputs[i].label, 34)) + '</text>');
      }
      for (let i: number = 0; i < n.outputs.length; i++) {
        const pin: CircuitPin = n.outputs[i];
        parts.push('<text class="plt" x="' + (n.x + n.w - 5).toString() + '" y="'
          + (pin.y + 3).toString() + '" text-anchor="end">'
          + esc(truncateLabel(pin.label, 34)) + '</text>');
      }
      parts.push('<title>' + esc(tip) + '</title>');
      parts.push('</g>');
      continue;
    }
    // Logic gate or cell block.
    parts.push('<g class="gate">');
    const x: number = n.x;
    const y: number = n.y;
    const gw: number = n.w;
    const gh: number = n.h;
    const ty: string = n.gateType;
    if (ty === 'AND' || ty === 'NAND' || ty === 'OR' || ty === 'NOR'
        || ty === 'XOR' || ty === 'XNOR') {
      const bubble: boolean = ty === 'NAND' || ty === 'NOR' || ty === 'XNOR';
      const xor: boolean = ty === 'XOR' || ty === 'XNOR';
      parts.push('<path d="' + (ty === 'AND' || ty === 'NAND'
        ? andShape(x + 2, y + 4, 38, 34)
        : orShape(x + 4, y + 4, 38, 34)) + '" fill="' + gateColor(ty)
        + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      if (xor) {
        parts.push('<path d="M ' + (x + 0).toString() + ' ' + (y + 4).toString()
          + ' Q ' + (x + 13).toString() + ' ' + (y + 21).toString() + ' '
          + (x + 0).toString() + ' ' + (y + 38).toString()
          + '" fill="none" stroke="#aeb8c6" stroke-width="1.2"/>');
      }
      if (bubble) {
        parts.push('<circle cx="' + (x + 46).toString() + '" cy="' + (y + 21).toString()
          + '" r="3.5" fill="' + gateColor(ty) + '" stroke="#aeb8c6" stroke-width="1.1"/>');
      }
      parts.push('<line x1="' + (x + (bubble ? 49 : 42)).toString() + '" y1="'
        + (y + 21).toString() + '" x2="' + (x + gw).toString() + '" y2="'
        + (y + 21).toString() + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      for (const pin of n.inputs) {
        parts.push('<line x1="' + x.toString() + '" y1="' + pin.y.toString()
          + '" x2="' + (x + 5).toString() + '" y2="' + pin.y.toString()
          + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      }
    } else if (ty === 'NOT' || ty === 'BUF') {
      parts.push('<path d="M ' + (x + 5).toString() + ' ' + (y + 4).toString()
        + ' L ' + (x + 40).toString() + ' ' + (y + 21).toString()
        + ' L ' + (x + 5).toString() + ' ' + (y + 38).toString()
        + ' Z" fill="' + gateColor(ty) + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      if (ty === 'NOT') {
        parts.push('<circle cx="' + (x + 45).toString() + '" cy="' + (y + 21).toString()
          + '" r="3.5" fill="' + gateColor(ty) + '" stroke="#aeb8c6" stroke-width="1.1"/>');
      }
      parts.push('<line x1="' + (x + (ty === 'NOT' ? 48 : 41)).toString() + '" y1="'
        + (y + 21).toString() + '" x2="' + (x + gw).toString() + '" y2="'
        + (y + 21).toString() + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      for (const pin of n.inputs) {
        parts.push('<line x1="' + x.toString() + '" y1="' + pin.y.toString()
          + '" x2="' + (x + 6).toString() + '" y2="' + pin.y.toString()
          + '" stroke="#aeb8c6" stroke-width="1.2"/>');
      }
    } else {
      parts.push('<rect class="gate-box" x="' + x.toString() + '" y="' + y.toString()
        + '" width="' + gw.toString() + '" height="' + gh.toString()
        + '" rx="4" fill="' + gateColor(ty) + '"/>');
      const title: string = n.label.length > 0 ? n.label : ty;
      parts.push('<text class="gtxt" x="' + (x + gw / 2).toString() + '" y="'
        + (y + gh / 2 + 4).toString() + '" text-anchor="middle">'
        + esc(truncateLabel(title, gw - 8)) + '</text>');
    }
    // Small gate label underneath (gate type or instance name).
    const cap: string = n.label.length > 0 ? n.label : ty;
    parts.push('<text class="gl" x="' + (x + gw / 2).toString() + '" y="'
      + (y + gh + 10).toString() + '" text-anchor="middle">'
      + esc(truncateLabel(cap, gw + 8)) + '</text>');
    parts.push('<title>' + esc(n.gateType + ' ' + n.label + (n.file.length > 0
      ? '\n' + n.file + ':' + n.line.toString() : '')) + '</title>');
    parts.push('</g>');
  }
  parts.push('</svg>');
  res.svg = parts.join('');
  res.width = w;
  res.height = h;
  return res;
}

function andShape(x: number, y: number, w: number, h: number): string {
  const r: number = h / 2;
  return 'M ' + x.toString() + ' ' + y.toString()
    + ' H ' + (x + w - r).toString()
    + ' A ' + r.toString() + ' ' + r.toString() + ' 0 0 1 '
    + (x + w - r).toString() + ' ' + (y + h).toString()
    + ' H ' + x.toString() + ' Z';
}

function orShape(x: number, y: number, w: number, h: number): string {
  return 'M ' + x.toString() + ' ' + y.toString()
    + ' Q ' + (x + w * 0.45).toString() + ' ' + (y + h / 2).toString() + ' '
    + x.toString() + ' ' + (y + h).toString()
    + ' Q ' + (x + w * 0.95).toString() + ' ' + (y + h).toString() + ' '
    + (x + w).toString() + ' ' + (y + h / 2).toString()
    + ' Q ' + (x + w * 0.95).toString() + ' ' + y.toString() + ' '
    + x.toString() + ' ' + y.toString() + ' Z';
}
