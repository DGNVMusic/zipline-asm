// Compares the assembly crypto with Node's and with upstream's argon2 package.
'use strict';
const crypto = require('crypto');
const path = require('path');
const { spawnSync } = require('child_process');

const [tool, upstream] = process.argv.slice(2);
const argon2 = require(path.join(upstream, 'node_modules', 'argon2'));

let checks = 0;
const failures = [];

function u32(n) {
  const b = Buffer.alloc(4);
  b.writeUInt32LE(n);
  return b;
}

// run one operation; null means the tool reported an error
function run(op, ...fields) {
  const input = [Buffer.from(op)];
  for (const f of fields) {
    const b = typeof f === 'number' ? u32(f) : Buffer.from(f);
    input.push(u32(b.length), b);
  }
  const r = spawnSync(tool, [], { input: Buffer.concat(input), maxBuffer: 1 << 22 });
  if (r.signal) throw new Error(`cryptool died with ${r.signal} on op ${op}`);
  return r.status === 0 ? r.stdout : null;
}

function check(name, actual, expected) {
  checks++;
  const same = Buffer.isBuffer(expected)
    ? actual !== null && expected.equals(actual)
    : actual === expected;
  if (!same) failures.push(name);
}

// a throw from the reference side is a failed check, not the end of the run
function attempt(f) {
  try {
    return f();
  } catch (e) {
    return `threw: ${e.message}`;
  }
}

const text = (b) => (b === null ? null : b.toString());

// upstream src/lib/crypto.ts
const keyOf = (secret) => crypto.createHash('sha256').update(secret, 'utf8').digest();
function encrypt(value, secret) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', keyOf(secret), iv);
  const enc = Buffer.concat([c.update(value), c.final()]);
  return [iv, enc, c.getAuthTag()].map((b) => b.toString('hex')).join('.');
}
function decrypt(value, secret) {
  const [iv, enc, tag] = value.split('.').map((h) => Buffer.from(h, 'hex'));
  const d = crypto.createDecipheriv('aes-256-gcm', keyOf(secret), iv, { authTagLength: 16 });
  d.setAuthTag(tag);
  return Buffer.concat([d.update(enc), d.final()]);
}
const b64 = (s) => Buffer.from(s).toString('base64');

async function main() {
  const algorithms = { 1: 'sha1', 2: 'sha256', 3: 'sha384', 5: 'sha512' };
  const lengths = [0, 1, 3, 55, 56, 57, 63, 64, 65, 111, 112, 113, 127, 128, 129, 255, 1000, 65537];
  for (const [id, name] of Object.entries(algorithms)) {
    for (const n of lengths) {
      const data = crypto.randomBytes(n);
      check(`${name} of ${n}`, run('H', id, data), crypto.createHash(name).update(data).digest());
    }
    for (const n of [0, 20, 63, 64, 65, 127, 128, 129, 300]) {
      const key = crypto.randomBytes(n);
      const data = crypto.randomBytes(2 * n + 7);
      const want = crypto.createHmac(name, key).update(data).digest();
      check(`hmac-${name} key ${n}`, run('M', id, key, data), want);
    }
    for (const [iter, outlen] of [[1, 20], [2, 32], [3, 64], [1000, 100], [4096, 32]]) {
      const pass = crypto.randomBytes(17);
      const salt = crypto.randomBytes(16);
      const want = crypto.pbkdf2Sync(pass, salt, iter, outlen, name);
      check(`pbkdf2-${name} ${iter}/${outlen}`, run('P', id, pass, salt, iter, outlen), want);
    }
  }

  for (let n = 0; n <= 70; n++) {
    const data = crypto.randomBytes(n);
    check(`base64 encode ${n}`, text(run('6', 0, data)), data.toString('base64'));
    check(`base64url encode ${n}`, text(run('6', 3, data)), data.toString('base64url'));
    check(`base64 decode ${n}`, run('7', data.toString('base64')), data);
    check(`base64url decode ${n}`, run('7', data.toString('base64url')), data);
  }

  const secret = 'a-core-secret-that-is-long-enough-000000';
  for (const n of [1, 2, 15, 16, 17, 31, 32, 33, 64, 100, 1000, 4096]) {
    const value = crypto.randomBytes(n);
    const ours = text(run('E', secret, value));
    check(`our ciphertext ${n}`, attempt(() => decrypt(ours, secret).toString('hex')), value.toString('hex'));
    const theirs = encrypt(value, secret);
    check(`their ciphertext ${n}`, run('D', secret, theirs), value);
  }

  const good = encrypt('hello, world', secret);
  const [iv, enc, tag] = good.split('.');
  const flip = (s, i) => s.slice(0, i) + (s[i] === '0' ? '1' : '0') + s.slice(i + 1);
  const forgeries = {
    'flipped iv': flip(good, 3),
    'flipped ciphertext': flip(good, 27),
    'flipped tag': flip(good, good.length - 1),
    'tag cut to 4 bytes': `${iv}.${enc}.${tag.slice(0, 8)}`,
    'tag cut to 15 bytes': `${iv}.${enc}.${tag.slice(0, 30)}`,
    'empty ciphertext': `${iv}..${tag}`,
    'no dots': good.replaceAll('.', 'a'),
    empty: '',
  };
  for (const [name, forged] of Object.entries(forgeries)) {
    check(`rejects ${name}`, run('D', secret, forged), null);
  }
  check('rejects wrong secret', run('D', secret + 'x', good), null);

  // passwords, with upstream's own library on the other side
  for (const password of ['password', '', 'pässwörd 🔑', 'x'.repeat(300)]) {
    const ours = text(run('h', password));
    check('our hash format', /^\$argon2id\$v=19\$m=65536,t=3,p=4\$[\w+/]{22}\$[\w+/]{43}$/.test(ours), true);
    check('upstream verifies our hash', await argon2.verify(ours, password), true);
    const theirs = await argon2.hash(password);
    check('we verify their hash', text(run('v', password, theirs)), '1');
    check('we reject a wrong password', text(run('v', password + '!', theirs)), '0');
  }
  for (const [memoryCost, timeCost, parallelism, hashLength] of [
    [8, 1, 1, 4], [32, 3, 4, 32], [64, 2, 8, 64], [100, 2, 3, 65], [1024, 1, 1, 100],
    [4096, 4, 2, 1024], [515, 3, 1, 33],
  ]) {
    const salt = crypto.randomBytes(16);
    const secretKey = crypto.randomBytes(8);
    const ad = crypto.randomBytes(12);
    const options = { memoryCost, timeCost, parallelism, hashLength, salt, raw: true };
    const name = `argon2id m=${memoryCost} t=${timeCost} p=${parallelism} len=${hashLength}`;
    check(
      name,
      run('A', timeCost, memoryCost, parallelism, 'pw', salt, hashLength, '', ''),
      await argon2.hash('pw', options),
    );
    check(
      `${name} with secret and data`,
      run('A', timeCost, memoryCost, parallelism, 'pw', salt, hashLength, secretKey, ad),
      await argon2.hash('pw', { ...options, secret: secretKey, associatedData: ad }),
    );
  }

  // API tokens
  const before = Date.now();
  const token = text(run('T'));
  const [date64, random64] = token.split('.');
  const made = Number(Buffer.from(date64, 'base64').toString());
  check('token date', made >= before && made <= Date.now(), true);
  check('token random part', /^[A-Za-z0-9]{32}$/.test(Buffer.from(random64, 'base64').toString()), true);

  const oursEncrypted = text(run('e', secret, token));
  const [d64, e64] = oursEncrypted.split('.');
  check('encrypted token date', Number(Buffer.from(d64, 'base64')) >= before, true);
  check('upstream opens our token', attempt(() => decrypt(Buffer.from(e64, 'base64').toString(), secret).toString()), token);
  const theirsEncrypted = `${b64('1735000000000')}.${b64(encrypt(token, secret))}`;
  check('we open their token', text(run('d', secret, theirsEncrypted)), `1735000000000\n${token}`);

  // damaged input must be refused or understood, never crash (run() throws on a signal)
  const phc = await argon2.hash('pw', { memoryCost: 32, timeCost: 1, parallelism: 2 });
  for (let i = 0; i < 600; i++) {
    const mutate = (s) => {
      const at = crypto.randomInt(s.length);
      if (i % 3 === 0) return s.slice(0, at);
      return s.slice(0, at) + String.fromCharCode(crypto.randomInt(33, 127)) + s.slice(at + 1);
    };
    run('v', 'pw', mutate(phc));
    run('d', secret, mutate(theirsEncrypted));
    run('D', secret, mutate(good));
  }

  if (failures.length) {
    console.error(failures.slice(0, 20).map((f) => `FAIL ${f}`).join('\n'));
    console.error(`differential tests: ${failures.length} of ${checks} checks FAILED`);
    process.exit(1);
  }
  console.log(`differential tests passed (${checks} checks)`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
