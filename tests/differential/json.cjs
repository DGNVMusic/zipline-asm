// Compares the assembly JSON parser and writer with JSON.parse.
'use strict';
const assert = require('assert');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const tool = process.argv[2];
let checks = 0;
const failures = [];

function run(bytes) {
  const size = Buffer.alloc(4);
  size.writeUInt32LE(bytes.length);
  const r = spawnSync(tool, [], { input: Buffer.concat([Buffer.from('j'), size, bytes]), maxBuffer: 1 << 24 });
  if (r.signal) throw new Error(`dbtool died with ${r.signal} on ${JSON.stringify(bytes.toString('latin1'))}`);
  return r.status === 0 ? r.stdout : null;
}

// the parser stores UTF-8, so a lone surrogate comes back as U+FFFD
const scrub = (v) => {
  if (typeof v === 'string') return v.toWellFormed();
  if (Array.isArray(v)) return v.map(scrub);
  if (v && typeof v === 'object') {
    return Object.fromEntries(Object.entries(v).map(([k, x]) => [k.toWellFormed(), scrub(x)]));
  }
  return v;
};

function depth(v) {
  if (!v || typeof v !== 'object') return 0;
  return 1 + Math.max(0, ...Object.values(v).map(depth));
}

function compare(bytes) {
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
  } catch {
    text = null; // not UTF-8: must be refused
  }
  let expected;
  let valid = text !== null;
  if (valid) {
    try {
      expected = JSON.parse(text);
    } catch {
      valid = false;
    }
  }
  if (valid && depth(expected) > 64) valid = false;

  checks++;
  const out = run(bytes);
  if ((out !== null) !== valid) {
    failures.push(`${valid ? 'refused' : 'accepted'} ${JSON.stringify(bytes.toString('latin1').slice(0, 80))}`);
    return;
  }
  if (!valid) return;
  try {
    assert.deepStrictEqual(scrub(JSON.parse(out.toString())), scrub(expected));
  } catch {
    failures.push(`changed ${JSON.stringify(text.slice(0, 80))} into ${JSON.stringify(out.toString().slice(0, 80))}`);
  }
}

const fixed = [
  'null', 'true', 'false', '0', '-0', '1.5e+10', '1E-2', '""', '[]', '{}', ' [ 1 , 2 ] ', '{"a":{"b":[null]}}',
  '{"a":1,"a":2}', '"\\u0041\\u00e9\\u20ac\\ud83d\\ude00"', '"\\ud800"', '"\\udc00x"', '"\\ud800\\u0041"',
  '"\\ud800\\ud83d\\ude00"', '"\\"\\\\\\/\\b\\f\\n\\r\\t"', '"é€😀"', '"\\u0000"', '{"":""}',
  '', ' ', 'nul', 'truex', '01', '1.', '.5', '+1', '-', '1e', '1e+', '[1,]', '{"a":1,}', '[1 2]', '{a:1}',
  '{"a" 1}', '{"a":}', '[', ']', '{', '"', '"\\', '"\\x"', '"\\u12"', '"\\u12g4"', '"a\tb"', '1 1', "'a'",
  '\ufeff1', 'NaN', 'Infinity', '[1]]', '{"a":1}{',
  '['.repeat(64) + ']'.repeat(64), '['.repeat(65) + ']'.repeat(65), '['.repeat(100000),
  '{"a":'.repeat(64) + '1' + '}'.repeat(64),
];
for (const text of fixed) compare(Buffer.from(text));
for (const bytes of [[0xc0, 0x80], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xe2, 0x82], [0x80], [0xff]]) {
  compare(Buffer.from([0x22, ...bytes, 0x22]));
}

function random(level) {
  const pick = crypto.randomInt(level > 4 ? 4 : 6);
  if (pick === 0) return [null, true, false][crypto.randomInt(3)];
  if (pick === 1) return (crypto.randomInt(2 ** 40) - 2 ** 39) / [1, 7, 1e9][crypto.randomInt(3)];
  if (pick === 2 || pick === 3) {
    const points = Array.from({ length: crypto.randomInt(12) }, () =>
      crypto.randomInt([32, 128, 0x800, 0x10000, 0x110000][crypto.randomInt(5)]),
    );
    return String.fromCodePoint(...points).toWellFormed();
  }
  const items = Array.from({ length: crypto.randomInt(5) }, () => random(level + 1));
  return pick === 4 ? items : Object.fromEntries(items.map((v, i) => [`k${i}"\n`, v]));
}

for (let i = 0; i < 1500; i++) {
  let bytes = Buffer.from(JSON.stringify(random(0), null, i % 3));
  if (i % 2) {
    // damage it: change, cut or insert a byte
    const at = crypto.randomInt(bytes.length);
    const byte = Buffer.from([crypto.randomInt(256)]);
    const rest = bytes.subarray(at + 1);
    bytes = [
      Buffer.concat([bytes.subarray(0, at), byte, rest]),
      bytes.subarray(0, at),
      Buffer.concat([bytes.subarray(0, at), byte, bytes.subarray(at)]),
    ][crypto.randomInt(3)];
  }
  compare(bytes);
}

if (failures.length) {
  console.error(failures.slice(0, 20).map((f) => `FAIL ${f}`).join('\n'));
  console.error(`JSON differential tests: ${failures.length} of ${checks} checks FAILED`);
  process.exit(1);
}
console.log(`JSON differential tests passed (${checks} checks)`);
