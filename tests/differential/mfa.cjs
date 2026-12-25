// The parts of two-factor sign-in against upstream's libraries: QR modules
// against `qrcode`, base32 against otplib's decoder, Ed25519 against Node, and
// WebAuthn registrations and sign-ins (the W3C test vectors, an authenticator
// made here, and damaged copies of both) against @simplewebauthn/server, called
// as upstream's routes call it.
//
//   node tests/differential/mfa.cjs build/cryptool ../zipline

'use strict';

const { spawnSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { createRequire } = require('module');

const TOOL = path.resolve(process.argv[2]);
const UPSTREAM = path.resolve(process.argv[3]);
const upstream = createRequire(path.join(UPSTREAM, 'package.json'));
const QRCode = upstream('qrcode');
const webauthn = upstream('@simplewebauthn/server');

let checks = 0;
const failures = [];
const check = (name, ours, theirs) => {
  checks++;
  if (ours !== theirs) failures.push(`${name}: got ${String(ours).slice(0, 80)}, expected ${String(theirs).slice(0, 80)}`);
};

function tool(op, ...fields) {
  const parts = [Buffer.from(op)];
  for (const field of fields) {
    const data = Buffer.from(field);
    const length = Buffer.alloc(4);
    length.writeUInt32LE(data.length);
    parts.push(length, data);
  }
  const result = spawnSync(TOOL, [], { input: Buffer.concat(parts), maxBuffer: 1 << 22 });
  if (result.status === null) throw new Error(`cryptool died with ${result.signal} on ${op} ${fields.map(String)}`);
  return result.status === 0 ? result.stdout : null;
}

// a repeatable stream of "random" numbers
let seed = 20261225;
const random = (below) => {
  seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
  return (seed >>> 8) % below;
};
const randomBytes = (n) => Buffer.from({ length: n }, () => random(256));

// ------------------------------------------------------------------- QR ----

function qr() {
  const lengths = [1, 2, 14, 15, 26, 27, 42, 43, 62, 84, 106, 122, 152, 180, 213, 251, 287, 331, 362, 412, 450, 504,
    560, 624, 666, 711, 779, 857, 911, 997, 1059, 1125, 1190, 1264, 1370, 1452, 1538, 1628, 1722, 1809, 1911, 1989,
    2099, 2213, 2331];
  for (let i = 0; i < 40; i++) lengths.push(1 + random(700));
  for (const length of lengths) {
    // printable text, as the addresses it encodes are
    const text = Buffer.from({ length }, () => 33 + random(94));
    const theirs = QRCode.create([{ data: text, mode: 'byte' }], { errorCorrectionLevel: 'M' });
    const ours = tool('q', text);
    if (!ours) {
      check(`qr ${length}`, 'refused', 'encoded');
      continue;
    }
    check(`qr ${length} size`, ours[0], theirs.modules.size);
    check(`qr ${length} mask`, ours[1], theirs.maskPattern);
    check(`qr ${length} modules`, ours.subarray(2).toString('hex'), Buffer.from(theirs.modules.data).toString('hex'));
  }
  check('qr too long', tool('q', Buffer.alloc(2332, 'a')), null);
}

// --------------------------------------------------------------- base32 ----

async function base32() {
  // otplib's own plugin, found where pnpm keeps it
  const store = path.join(UPSTREAM, 'node_modules', '.pnpm');
  const directory = fs.readdirSync(store).find((name) => name.startsWith('@otplib+plugin-base32-scure@'));
  const plugin = createRequire(path.join(store, directory, 'node_modules', 'x.js'));
  const { ScureBase32Plugin } = await import(plugin.resolve('@otplib/plugin-base32-scure'));
  const theirs = new ScureBase32Plugin();
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  const decode = (text) => {
    try {
      const out = Buffer.from(theirs.decode(text));
      return out.length > 64 ? null : out.toString('hex');
    } catch {
      return null;
    }
  };
  for (let n = 0; n < 40; n++) {
    const data = randomBytes(n);
    const encoded = tool('G', data).toString();
    check(`base32 encode ${n}`, encoded, theirs.encode(data));
    check(`base32 decode ${n}`, tool('g', encoded)?.toString('hex') ?? null, decode(encoded));
  }
  for (let i = 0; i < 600; i++) {
    let text = Array.from({ length: random(30) }, () => alphabet[random(32)]).join('');
    if (random(3) === 0) text = text.toLowerCase();
    if (random(2) === 0) text += '='.repeat(random(10));
    if (random(8) === 0) text = text.replace(/./, ' !01=89-'[random(8)]);
    check(`base32 decode ${JSON.stringify(text)}`, tool('g', text)?.toString('hex') ?? null, decode(text));
  }
}

// -------------------------------------------------------------- Ed25519 ----

function ed25519() {
  for (let i = 0; i < 150; i++) {
    const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
    const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url');
    const message = randomBytes(random(300));
    let signature = crypto.sign(null, message, privateKey);
    let text = message;
    let key = raw;
    if (i % 3 === 1) {
      signature = Buffer.from(signature);
      signature[random(64)] ^= 1 << random(8);
    } else if (i % 3 === 2) {
      if (i % 2) text = Buffer.concat([message, Buffer.from([0])]);
      else (key = Buffer.from(raw))[random(32)] ^= 1 << random(8);
    }
    let theirs;
    try {
      theirs = crypto.verify(null, text, crypto.createPublicKey({
        key: { kty: 'OKP', crv: 'Ed25519', x: key.toString('base64url') }, format: 'jwk' }), signature);
    } catch {
      theirs = false;
    }
    check(`ed25519 ${i}`, tool('Z', key, signature, text) !== null, theirs);
  }
}

// ------------------------------------------------------ otpauth address ----

function uris() {
  const otp = upstream('otplib');
  const secret = 'JBSWY3DPEHPK3PXPJBSWY3DPEH';
  const awkward = "a b@c:d&e=f?g#h/i!'()*~é€😀%+,;$\\\"<>[]{}|^`";
  for (const issuer of ['Zipline', '', 'My App: x/y', awkward, '::'])
    for (const label of ['bob', '', awkward, 'a:b', ':']) {
      check(`uri ${JSON.stringify([issuer, label])}`, tool('U', issuer, label, secret).toString(),
        otp.generateURI({ secret, issuer, label }));
    }
}

// ------------------------------------------------------------- WebAuthn ----

const b64u = (data) => Buffer.from(data).toString('base64url');

async function theirsRegistration(response, expected) {
  try {
    const result = await webauthn.verifyRegistrationResponse({
      response, expectedChallenge: expected.challenge, expectedRPID: expected.rpId, expectedOrigin: expected.origin,
    });
    if (!result.verified) return { outcome: '2' };
    const { credential, credentialDeviceType, credentialBackedUp } = result.registrationInfo;
    return {
      outcome: '1', id: credential.id, publicKey: b64u(credential.publicKey), counter: credential.counter,
      multi: credentialDeviceType === 'multiDevice' ? 1 : 0, backed: credentialBackedUp ? 1 : 0,
    };
  } catch {
    return { outcome: '0' };
  }
}

function oursRegistration(response, expected) {
  const out = tool('W', 'r', JSON.stringify(response), expected.challenge, expected.rpId, expected.origin, '', '0');
  if (!out) throw new Error('cryptool refused a registration request');
  const [first, id, publicKey, counter, multi, backed] = out.toString().split('\n');
  return first[0] === '1'
    ? { outcome: '1', id, publicKey, counter: +counter, multi: +multi, backed: +backed }
    : { outcome: first[0] };
}

async function theirsAuthentication(response, expected, key, counter) {
  try {
    const result = await webauthn.verifyAuthenticationResponse({
      response, expectedChallenge: expected.challenge, expectedRPID: expected.rpId, expectedOrigin: expected.origin,
      credential: { id: response.id, publicKey: new Uint8Array(key), counter },
    });
    return result.verified ? `1:${result.authenticationInfo.newCounter}` : '2';
  } catch {
    return '0';
  }
}

function oursAuthentication(response, expected, key, counter) {
  const out = tool('W', 'a', JSON.stringify(response), expected.challenge, expected.rpId, expected.origin, key,
    String(counter));
  if (!out) throw new Error('cryptool refused an authentication request');
  const lines = out.toString().split('\n');
  return lines[0][0] === '1' ? `1:${lines[1]}` : lines[0][0];
}

const compareRegistration = async (name, response, expected) => {
  const theirs = await theirsRegistration(response, expected);
  check(name, JSON.stringify(oursRegistration(response, expected)), JSON.stringify(theirs));
  return theirs;
};
const compareAuthentication = async (name, response, expected, key, counter) => {
  const theirs = await theirsAuthentication(response, expected, key, counter);
  check(name, oursAuthentication(response, expected, key, counter), theirs);
  return theirs;
};

// a small CBOR writer
function cbor(value) {
  const head = (major, n) => {
    if (n < 24) return Buffer.from([(major << 5) | n]);
    if (n < 256) return Buffer.from([(major << 5) | 24, n]);
    if (n < 65536) return Buffer.from([(major << 5) | 25, n >> 8, n & 255]);
    const out = Buffer.from([(major << 5) | 26, 0, 0, 0, 0]);
    out.writeUInt32BE(n, 1);
    return out;
  };
  if (typeof value === 'number') return value >= 0 ? head(0, value) : head(1, -1 - value);
  if (Buffer.isBuffer(value)) return Buffer.concat([head(2, value.length), value]);
  if (typeof value === 'string') return Buffer.concat([head(3, Buffer.byteLength(value)), Buffer.from(value)]);
  if (Array.isArray(value)) return Buffer.concat([head(4, value.length), ...value.map(cbor)]);
  return Buffer.concat([head(5, value.size), ...[...value].flatMap(([k, v]) => [cbor(k), cbor(v)])]);
}

const HASH = { [-7]: 'sha256', [-35]: 'sha384', [-8]: null, [-257]: 'sha256' };

function keyPair(alg) {
  const pair =
    alg === -8 ? crypto.generateKeyPairSync('ed25519')
    : alg === -257 ? crypto.generateKeyPairSync('rsa', { modulusLength: 2048 })
    : crypto.generateKeyPairSync('ec', { namedCurve: alg === -7 ? 'P-256' : 'P-384' });
  const jwk = pair.publicKey.export({ format: 'jwk' });
  const bytes = (name) => Buffer.from(jwk[name], 'base64url');
  const cose =
    alg === -8 ? new Map([[1, 1], [3, -8], [-1, 6], [-2, bytes('x')]])
    : alg === -257 ? new Map([[1, 3], [3, -257], [-1, bytes('n')], [-2, bytes('e')]])
    : new Map([[1, 2], [3, alg], [-1, alg === -7 ? 1 : 2], [-2, bytes('x')], [-3, bytes('y')]]);
  return { alg, cose: cbor(cose), privateKey: pair.privateKey };
}

const sign = (key, data) => crypto.sign(HASH[key.alg], data, key.privateKey);

// One ceremony, with any part replaced by `change`.
function ceremony(type, key, change = {}) {
  const expected = { challenge: b64u(randomBytes(32)), rpId: 'localhost', origin: 'http://localhost:3000' };
  const client = {
    type: type === 'register' ? 'webauthn.create' : 'webauthn.get',
    challenge: expected.challenge, origin: expected.origin, crossOrigin: false, ...change.client,
  };
  const clientDataJSON = Buffer.from(change.clientText ?? JSON.stringify(client));
  const id = change.credentialId ?? randomBytes(16 + random(40));
  const counter = Buffer.alloc(4);
  counter.writeUInt32BE(change.counter ?? 5);
  let flags = change.flags ?? (type === 'register' ? 0x45 : 0x05);
  const parts = [crypto.createHash('sha256').update(change.rpId ?? expected.rpId).digest()];
  const tail = [];
  if (type === 'register') {
    const length = Buffer.alloc(2);
    length.writeUInt16BE(id.length);
    tail.push(Buffer.alloc(16, change.aaguid ?? 0), length, id, change.cose ?? key.cose);
  }
  if (change.extensions) {
    flags |= 0x80;
    tail.push(change.extensions);
  }
  if (change.extra) tail.push(change.extra);
  const authData = Buffer.concat([...parts, Buffer.from([flags]), counter, ...tail]);
  const hash = crypto.createHash('sha256').update(clientDataJSON).digest();
  const signed = Buffer.concat([authData, hash]);
  let signature = sign(change.signWith ?? key, signed);
  if (change.signature) signature = change.signature(signature);
  const response = { clientDataJSON: b64u(clientDataJSON) };
  if (type === 'register') {
    const statement =
      change.statement ??
      (change.fmt === 'packed'
        ? new Map([['alg', change.alg ?? key.alg], ['sig', signature]])
        : new Map());
    const object = new Map([['fmt', change.fmt ?? 'none'], ['attStmt', statement], ['authData', change.authData ?? authData]]);
    response.attestationObject = b64u(cbor(object));
    response.transports = ['internal', 'usb'];
  } else {
    response.authenticatorData = b64u(change.authData ?? authData);
    response.signature = b64u(signature);
    response.userHandle = change.userHandle ?? b64u('someone');
  }
  const credential = {
    id: b64u(id), rawId: b64u(id), type: 'public-key', response, clientExtensionResults: {}, ...change.top,
  };
  return { credential, expected };
}

async function authenticator() {
  const keys = [-7, -35, -8, -257].map(keyPair);
  const other = keyPair(-7);
  const good = { register: {}, authenticate: {} };
  for (const key of keys) {
    for (const fmt of ['none', 'packed']) {
      const { credential, expected } = ceremony('register', key, { fmt });
      const theirs = await compareRegistration(`register ${key.alg} ${fmt}`, credential, expected);
      check(`register ${key.alg} ${fmt} accepted`, theirs.outcome, '1');
    }
    const { credential, expected } = ceremony('authenticate', key);
    const theirs = await compareAuthentication(`authenticate ${key.alg}`, credential, expected, key.cose, 4);
    check(`authenticate ${key.alg} accepted`, theirs, '1:5');
    good.authenticate[key.alg] = { credential, expected };
  }

  const flip = (s) => {
    const out = Buffer.from(s);
    out[out.length - 3] ^= 4;
    return out;
  };
  const faults = {
    'wrong challenge': { client: { challenge: 'AAAA' } },
    'wrong origin': { client: { origin: 'http://localhost:3001' } },
    'origin with a slash': { client: { origin: 'http://localhost:3000/' } },
    'wrong type': { client: { type: 'webauthn.other' } },
    'no type': { client: { type: undefined } },
    'cross origin': { client: { crossOrigin: true } },
    'cross origin with a top': { client: { crossOrigin: true, topOrigin: 'http://localhost:3000' } },
    'top origin alone': { client: { topOrigin: 'x' } },
    'empty top origin': { client: { topOrigin: '' } },
    'token binding present': { client: { tokenBinding: { status: 'present' } } },
    'token binding supported': { client: { tokenBinding: { status: 'supported' } } },
    'token binding not-supported': { client: { tokenBinding: { status: 'not-supported' } } },
    'token binding notSupported': { client: { tokenBinding: { status: 'notSupported' } } },
    'token binding bad': { client: { tokenBinding: { status: 'bad' } } },
    'token binding text': { client: { tokenBinding: 'x' } },
    'token binding null': { client: { tokenBinding: null } },
    'client data not json': { clientText: 'nope' },
    'client data a number': { clientText: '7' },
    'another rp id': { rpId: 'example.com' },
    'no user presence': { flags: 0x44 },
    'no user verification': { flags: 0x41 },
    'no attested data': { flags: 0x05 },
    'backed up, single device': { flags: 0x55 },
    'backup eligible': { flags: 0x4d },
    'backed up': { flags: 0x5d },
    'extensions': { extensions: cbor(new Map([['credProtect', 2]])) },
    'trailing bytes': { extra: Buffer.from([0]) },
    'wrong signature': { signature: flip },
    'empty signature': { signature: () => Buffer.alloc(0) },
    'short signature': { signature: (s) => s.subarray(0, s.length - 1) },
    'another key signs': { signWith: other },
    'id is not rawId': { top: { rawId: 'AAAA' } },
    'no id': { top: { id: '' } },
    'wrong credential type': { top: { type: 'password' } },
    'no response': { top: { response: undefined } },
    'user handle a number': { userHandle: 7 },
    'counter zero': { counter: 0 },
    'counter behind': { counter: 3 },
    'counter equal': { counter: 4 },
    'short authData': { authData: Buffer.alloc(36) },
  };
  for (const [name, change] of Object.entries(faults)) {
    for (const key of [keys[0], keys[2], keys[3]]) {
      const reg = ceremony('register', key, { fmt: 'packed', ...change });
      await compareRegistration(`register ${key.alg}: ${name}`, reg.credential, reg.expected);
      // the flags of a sign-in have no attested data
      const flags = change.flags === undefined ? undefined : change.flags & ~0x40;
      const auth = ceremony('authenticate', key, { ...change, ...(flags === undefined ? {} : { flags }) });
      await compareAuthentication(`authenticate ${key.alg}: ${name}`, auth.credential, auth.expected, key.cose, 4);
    }
  }

  const key = keys[0];
  const registration = {
    'unknown format': { fmt: 'bogus' },
    'none with a statement': { fmt: 'none', statement: new Map([['x', 1]]) },
    'packed with no signature': { fmt: 'packed', statement: new Map([['alg', -7]]) },
    'packed with no algorithm': { fmt: 'packed', statement: new Map([['sig', Buffer.alloc(70)]]) },
    'packed with an unknown algorithm': { fmt: 'packed', alg: -999 },
    'packed with another algorithm': { fmt: 'packed', alg: -35 },
    'packed with an empty x5c': { fmt: 'packed', statement: new Map([['alg', -7], ['sig', Buffer.alloc(70)], ['x5c', []]]) },
    'an empty credential id': { credentialId: Buffer.alloc(0) },
    'a key of an unsupported algorithm': { cose: cbor(new Map([[1, 2], [3, -36], [-1, 3]])) },
    'a key that is not a map': { cose: cbor([1, 2]) },
    'a key without an algorithm': { cose: cbor(new Map([[1, 2]])) },
  };
  for (const [name, change] of Object.entries(registration)) {
    const { credential, expected } = ceremony('register', key, change);
    await compareRegistration(`register: ${name}`, credential, expected);
  }
  const stored = {
    'not CBOR': Buffer.from('nope'),
    'empty': Buffer.alloc(0),
    'another key': other.cose,
    'a point off the curve': cbor(new Map([[1, 2], [3, -7], [-1, 1], [-2, Buffer.alloc(32, 1)], [-3, Buffer.alloc(32, 2)]])),
    'no key type': cbor(new Map([[3, -7]])),
  };
  for (const [name, cose] of Object.entries(stored)) {
    const { credential, expected } = ceremony('authenticate', key);
    const theirs = await theirsAuthentication(credential, expected, cose, 0);
    const ours = oursAuthentication(credential, expected, cose, 0);
    // a key no library can use: refused one way or the other
    check(`authenticate with a stored key that is ${name}`, ours[0] === '1', theirs[0] === '1');
  }
  return keys;
}

async function vectors() {
  const file = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'data', 'webauthn-vectors.json'), 'utf8'));
  const accepted = [];
  for (const vector of file.vectors) {
    const hex = (text) => b64u(Buffer.from(text, 'hex'));
    const id = hex(vector.registration.credential_id);
    const credential = (response) => ({ id, rawId: id, type: 'public-key', response, clientExtensionResults: {} });
    const expected = (part) => ({ challenge: hex(part.challenge), rpId: file.rpId, origin: file.origin });
    const reg = vector.registration;
    const registration = credential({ clientDataJSON: hex(reg.clientDataJSON), attestationObject: hex(reg.attestationObject) });
    const theirs = await compareRegistration(`vector ${vector.section} registration`, registration, expected(reg));
    if (theirs.outcome !== '1') continue;
    accepted.push(vector.section);
    const auth = vector.authentication;
    const assertion = credential({
      clientDataJSON: hex(auth.clientDataJSON), authenticatorData: hex(auth.authenticatorData), signature: hex(auth.signature),
    });
    await compareAuthentication(`vector ${vector.section} authentication`, assertion, expected(auth),
      Buffer.from(theirs.publicKey, 'base64url'), theirs.counter);
  }
  // what the vectors are for: some of them have to verify
  check('vectors upstream accepts', accepted.length >= 4, true);
  return file;
}

// Flip bytes of good messages: nothing upstream refuses may pass here.
async function damaged(file, keys) {
  const damage = (text) => {
    const data = Buffer.from(text, 'base64url');
    for (let n = 1 + random(2); n > 0; n--) data[random(data.length)] ^= 1 << random(8);
    return b64u(data);
  };
  let looser = 0;
  let stricter = 0;
  const run = async (name, ours, theirs, credential, expected) => {
    if (process.env.MFA_DUMP && ours[0] === '1' && theirs[0] !== '1') {
      try {
        await webauthn.verifyRegistrationResponse({ response: credential, expectedChallenge: expected.challenge,
          expectedRPID: expected.rpId, expectedOrigin: expected.origin });
        console.log(name, 'upstream returned unverified');
      } catch (e) {
        console.log(name, e.message, Buffer.from(credential.response.attestationObject, 'base64url').toString('hex'));
      }
    }
    checks++;
    if (ours[0] === '1' && theirs[0] !== '1') {
      looser++;
      failures.push(`${name}: accepted what upstream refuses`);
    } else if (ours[0] !== '1' && theirs[0] === '1') stricter++;
  };
  for (let i = 0; i < 400; i++) {
    const key = keys[i % keys.length];
    const fmt = i % 8 < 4 ? 'packed' : 'none';
    const { credential, expected } = ceremony('register', key, { fmt });
    credential.response.attestationObject = damage(credential.response.attestationObject);
    const theirs = await theirsRegistration(credential, expected);
    const ours = oursRegistration(credential, expected);
    await run(`damaged registration ${i}`, ours.outcome, theirs.outcome, credential, expected);
  }
  for (let i = 0; i < 300; i++) {
    const key = keys[i % keys.length];
    const { credential, expected } = ceremony('authenticate', key);
    const part = ['authenticatorData', 'signature', 'clientDataJSON'][i % 3];
    credential.response[part] = damage(credential.response[part]);
    const theirs = await theirsAuthentication(credential, expected, key.cose, 4);
    await run(`damaged authentication ${i}`, oursAuthentication(credential, expected, key.cose, 4), theirs);
  }
  for (const vector of file.vectors) {
    for (let i = 0; i < 20; i++) {
      const hex = (text) => b64u(Buffer.from(text, 'hex'));
      const id = hex(vector.registration.credential_id);
      const reg = vector.registration;
      const response = { clientDataJSON: hex(reg.clientDataJSON), attestationObject: damage(hex(reg.attestationObject)) };
      const credential = { id, rawId: id, type: 'public-key', response, clientExtensionResults: {} };
      const expected = { challenge: hex(reg.challenge), rpId: file.rpId, origin: file.origin };
      const theirs = await theirsRegistration(credential, expected);
      await run(`damaged vector ${vector.section} #${i}`, oursRegistration(credential, expected).outcome, theirs.outcome, credential,
        expected);
    }
  }
  // damage that upstream's lenient readers overlook may be refused here
  console.log(`damaged messages: ${stricter} refused here but accepted upstream, ${looser} the other way`);
}

(async () => {
  qr();
  await base32();
  ed25519();
  uris();
  const file = await vectors();
  const keys = await authenticator();
  const quiet = console.error;
  console.error = () => {};
  await damaged(file, keys);
  console.error = quiet;
  if (failures.length) {
    for (const failure of failures.slice(0, 40)) console.log('FAIL', failure);
    console.log(`MFA differential tests FAILED (${failures.length} of ${checks} checks)`);
    process.exit(1);
  }
  console.log(`MFA differential tests passed (${checks} checks)`);
})();
