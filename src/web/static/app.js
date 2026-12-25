// Conveniences only: every page works without this file.
'use strict';

document.addEventListener('submit', (event) => {
  const message = (event.submitter && event.submitter.dataset.confirm) || event.target.dataset.confirm;
  if (message && !window.confirm(message)) event.preventDefault();
});

document.addEventListener('click', async (event) => {
  const button = event.target.closest('[data-copy]');
  if (!button) return;
  const text = new URL(button.dataset.copy, location.href).href;
  await navigator.clipboard.writeText(button.dataset.raw ? button.dataset.copy : text);
  button.textContent = '✓ ' + button.textContent.replace(/^✓ /, '');
});

const drop = document.querySelector('.drop');
if (drop) {
  const input = drop.querySelector('input[type=file]');
  const take = (files) => {
    if (files.length) input.files = files;
  };
  drop.addEventListener('dragover', (event) => {
    event.preventDefault();
    drop.classList.add('over');
  });
  drop.addEventListener('dragleave', () => drop.classList.remove('over'));
  drop.addEventListener('drop', (event) => {
    event.preventDefault();
    drop.classList.remove('over');
    take(event.dataTransfer.files);
  });
  document.addEventListener('paste', (event) => take(event.clipboardData.files));
}

// A picture is sent as a data URL in an ordinary field.
const avatar = document.querySelector('form[data-avatar]');
if (avatar) {
  const save = avatar.querySelector('button[value=avatar]');
  avatar.querySelector('input[type=file]').addEventListener('change', (event) => {
    const file = event.target.files[0];
    save.disabled = true;
    if (!file) return;
    const reader = new FileReader();
    reader.addEventListener('load', () => {
      avatar.elements.avatar.value = reader.result;
      save.disabled = false;
    });
    reader.readAsDataURL(file);
  });
}

// An export of another server is JSON, too large for a form field.
const importing = document.querySelector('form[data-import]');
if (importing) {
  const shown = importing.querySelector('[data-import-result]');
  importing.addEventListener('submit', async (event) => {
    event.preventDefault();
    const { version, merge, export: chosen } = importing.elements;
    if (!window.confirm('Import ' + chosen.files[0].name + '?')) return;
    shown.textContent = '…';
    try {
      const data = JSON.parse(await chosen.files[0].text());
      const body =
        version.value === '4'
          ? { export4: data, config: { mergeCurrentUser: merge.value || null } }
          : { export3: data, ...(merge.value && { importFromUser: merge.value }) };
      const response = await fetch('/api/server/import/v' + version.value, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(body),
      });
      shown.textContent = JSON.stringify(await response.json(), null, 2);
    } catch (error) {
      shown.textContent = String(error);
    }
  });
}

// Files at or over the server's chunk threshold are sent in pieces.
const sizeOf = (text) => {
  const [, number, unit] = /^\s*([\d.]+)\s*([kmgt]?)b?\s*$/i.exec(text) || [];
  return Math.floor(Number(number) * 1024 ** ' kmgt'.indexOf(unit.toLowerCase() || ' '));
};

const uploading = document.querySelector('form[data-upload]');
if (uploading) {
  let chunks = null;
  fetch('/api/server/public')
    .then((response) => response.json())
    .then(({ chunks: told }) => {
      if (told.enabled) chunks = { max: sizeOf(told.max), size: sizeOf(told.size) };
    })
    .catch(() => {}); // the plain form still works

  const input = uploading.querySelector('input[type=file]');
  const progress = uploading.querySelector('[data-progress]');
  const uploaded = document.querySelector('[data-uploaded]');

  const send = async (path, headers, file) => {
    const body = new FormData();
    body.append('file', file.part, file.name);
    const response = await fetch(path, { method: 'POST', headers, body });
    const reply = await response.json();
    if (!response.ok) throw new Error(reply.error);
    return reply;
  };

  const sendInPieces = async (options, file) => {
    let token;
    let reply;
    for (let start = 0; start < file.size; start += chunks.size) {
      const end = Math.min(start + chunks.size, file.size);
      progress.textContent = `${file.name}: ${Math.floor((start / file.size) * 100)}%`;
      reply = await send(
        '/api/upload/partial',
        {
          ...options,
          ...(token && { 'x-zipline-p-token': token }),
          'x-zipline-p-filename': encodeURIComponent(file.name),
          'x-zipline-p-content-type': file.type || 'application/octet-stream',
          'x-zipline-p-content-length': String(file.size),
          'x-zipline-p-lastchunk': String(end === file.size),
          'content-range': `bytes ${start}-${end - 1}/${file.size}`,
        },
        { part: file.slice(start, end), name: file.name },
      );
      token = reply.partialToken;
    }
    return reply;
  };

  uploading.addEventListener('submit', async (event) => {
    const files = [...input.files];
    if (!chunks || !files.some((file) => file.size >= chunks.max)) return;
    event.preventDefault();

    const options = {};
    for (const [name, value] of new FormData(uploading)) {
      if (name !== 'file' && value) options[name] = value;
    }
    const button = uploading.querySelector('button');
    button.disabled = true;
    uploaded.hidden = false;
    try {
      for (const file of files) {
        const reply =
          file.size >= chunks.max
            ? await sendInPieces(options, file)
            : await send('/api/upload', options, { part: file, name: file.name });
        for (const { url } of reply.files) {
          const link = Object.assign(document.createElement('a'), { href: url, textContent: url });
          const row = document.createElement('p');
          row.append(link);
          uploaded.append(row);
        }
      }
      progress.textContent = '';
      input.value = '';
    } catch (error) {
      progress.textContent = error.message;
    }
    button.disabled = false;
  });
}

// Passkeys (WebAuthn). The server speaks base64url, the browser ArrayBuffers.
const unbase64 = (text) =>
  Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
const base64url = (buffer) =>
  btoa(String.fromCharCode(...new Uint8Array(buffer)))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '');

const call = async (path, body) => {
  const response = await fetch(path, body && {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  const reply = await response.json();
  if (!response.ok) throw new Error(reply.error || reply.message);
  return reply;
};

// What the browser made, as the server reads it.
const credentialJSON = (credential) => {
  const { response } = credential;
  const members = ['clientDataJSON', 'attestationObject', 'authenticatorData', 'signature', 'userHandle'];
  return {
    id: credential.id,
    rawId: base64url(credential.rawId),
    type: credential.type,
    clientExtensionResults: credential.getClientExtensionResults(),
    authenticatorAttachment: credential.authenticatorAttachment || undefined,
    response: {
      ...Object.fromEntries(
        members.filter((name) => response[name]).map((name) => [name, base64url(response[name])]),
      ),
      ...(response.getTransports && { transports: response.getTransports() }),
    },
  };
};

const createPasskey = async (options) =>
  credentialJSON(
    await navigator.credentials.create({
      publicKey: {
        ...options,
        challenge: unbase64(options.challenge),
        user: { ...options.user, id: unbase64(options.user.id) },
        excludeCredentials: options.excludeCredentials.map((c) => ({ ...c, id: unbase64(c.id) })),
      },
    }),
  );

const getPasskey = async (options) =>
  credentialJSON(
    await navigator.credentials.get({
      publicKey: { ...options, challenge: unbase64(options.challenge) },
    }),
  );

const passkeyError = document.querySelector('[data-passkey-error]');
const failed = (error) => {
  if (error.message) passkeyError.textContent = error.message;
  passkeyError.hidden = false;
};

const signIn = document.querySelector('[data-passkey-login]');
if (signIn && window.PublicKeyCredential) {
  signIn.hidden = false;
  signIn.addEventListener('click', async () => {
    passkeyError.hidden = true;
    try {
      const { options } = await call('/api/auth/webauthn/options');
      await call('/api/auth/webauthn', { response: await getPasskey(options) });
      location.assign('/dashboard');
    } catch (error) {
      failed(error);
    }
  });
}

const adding = document.querySelector('form[data-passkey-add]');
if (adding && window.PublicKeyCredential) {
  adding.hidden = false;
  adding.addEventListener('submit', async (event) => {
    event.preventDefault();
    passkeyError.hidden = true;
    try {
      const options = await call('/api/user/mfa/passkey/options');
      const response = await createPasskey(options);
      await call('/api/user/mfa/passkey', { response, name: adding.elements.name.value });
      location.assign('/dashboard/settings/mfa?ok=1');
    } catch (error) {
      failed(error);
    }
  });
}
