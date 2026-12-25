// The renderers of the file pages, against the libraries upstream renders with:
// LaTeX against KaTeX's MathML, Markdown against markdown-to-jsx, the
// highlighter's comments and strings against shiki, and the HTML sanitizer
// against DOMPurify.
//
//     node tests/differential/render.cjs build/cryptool ../zipline
'use strict';

const { execFileSync, spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const { createRequire } = require('module');

const TOOL = path.resolve(process.argv[2]);
const UPSTREAM = path.resolve(process.argv[3]);
const req = createRequire(path.join(UPSTREAM, 'package.json'));
const DATA = path.join(__dirname, '..', 'data', 'render');

let checks = 0;
const failures = [];

function fail(label, ours, theirs) {
  failures.push(`${label}\n  ours:     ${ours}\n  upstream: ${theirs}`);
}

// the tool: an operation byte, then length-prefixed fields
function tool(op, ...fields) {
  const parts = [Buffer.from(op)];
  for (const field of fields) {
    const bytes = Buffer.from(field, 'utf8');
    const length = Buffer.alloc(4);
    length.writeUInt32LE(bytes.length);
    parts.push(length, bytes);
  }
  const run = spawnSync(TOOL, { input: Buffer.concat(parts), maxBuffer: 1 << 26, timeout: 20000 });
  if (run.status !== 0 && run.status !== 1) {
    throw new Error(`cryptool ${op} died (${run.status ?? run.signal}) on ${JSON.stringify(fields).slice(0, 300)}`);
  }
  return { ok: run.status === 0, text: run.stdout.toString('utf8') };
}

// ---------------------------------------------------------------- markup ----

const VOID = new Set(['br', 'hr', 'img', 'input', 'link', 'meta']);
const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', copy: '\u00a9', mdash: '\u2014' };

function decode(text) {
  return text.replace(/&(#x[0-9a-fA-F]+|#\d+|\w+);/g, (all, name) => {
    if (name[0] === '#') return String.fromCodePoint(Number(name[1] === 'x' ? '0' + name.slice(1) : name.slice(1)));
    return ENTITIES[name] ?? all;
  });
}

// a small parser for the well-formed markup both sides write; throws otherwise
function parse(markup) {
  const root = { tag: '#root', attrs: {}, children: [] };
  const stack = [root];
  const token = /<!--[\s\S]*?-->|<\/([\w:-]+)\s*>|<([\w:-]+)((?:\s+[\w:-]+(?:="[^"]*")?)*)\s*(\/?)>|([^<]+)|(<)/g;
  let m;
  while ((m = token.exec(markup))) {
    const top = stack[stack.length - 1];
    if (m[1]) {
      if (top.tag !== m[1]) throw new Error(`</${m[1]}> closes <${top.tag}>: ${markup.slice(0, 200)}`);
      stack.pop();
    } else if (m[2]) {
      const attrs = {};
      for (const a of m[3].matchAll(/([\w:-]+)(?:="([^"]*)")?/g)) attrs[a[1].toLowerCase()] = decode(a[2] ?? '');
      const node = { tag: m[2].toLowerCase(), attrs, children: [] };
      top.children.push(node);
      if (!m[4] && !VOID.has(node.tag)) stack.push(node);
    } else if (m[5]) {
      const last = top.children[top.children.length - 1];
      if (typeof last === 'string') top.children[top.children.length - 1] = last + decode(m[5]);
      else top.children.push(decode(m[5]));
    } else if (m[6]) {
      throw new Error(`stray "<": ${markup.slice(0, 200)}`);
    }
  }
  if (stack.length !== 1) throw new Error(`unclosed <${stack[stack.length - 1].tag}>: ${markup.slice(0, 200)}`);
  return root.children;
}

function show(node) {
  if (typeof node === 'string') return JSON.stringify(node);
  const attrs = Object.keys(node.attrs)
    .sort()
    .map((k) => ` ${k}=${node.attrs[k]}`)
    .join('');
  return `${node.tag}${attrs}(${node.children.map(show).join(' ')})`;
}

// ----------------------------------------------------------------- LaTeX ----

const katex = req('katex');

// KaTeX wraps some things in groups and classes that change nothing, sets
// spacing hints this leaves to the browser, and draws \vdots with a filler box
function simplify(node) {
  if (typeof node === 'string') return node;
  const children = node.children.filter((c) => c.tag !== 'mpadded').map(simplify);
  delete node.attrs.lspace;
  delete node.attrs.rspace;
  if (node.tag === 'mo' && children.some((c) => typeof c !== 'string')) node = { ...node, tag: 'mrow' };
  const only = children.length === 1 && typeof children[0] !== 'string' ? children[0] : null;
  if (only && ['mrow', 'mo', 'mi'].includes(node.tag) && !Object.keys(node.attrs).length) return only;
  return { ...node, children };
}

function math(markup) {
  const found = /<math[^>]*><semantics>([\s\S]*)<annotation encoding="application\/x-tex">([\s\S]*?)<\/annotation><\/semantics><\/math>/.exec(markup);
  if (!found) throw new Error(`no <math>: ${markup.slice(0, 200)}`);
  return { tree: parse(found[1]).map(simplify).map(show).join(' '), source: decode(found[2]) };
}

function latex() {
  const corpus = fs.readFileSync(path.join(DATA, 'math.txt'), 'utf8').split('\n%%\n');
  corpus.push(fs.readFileSync(path.join(DATA, 'sample.tex'), 'utf8').replace(/\r/g, ''));
  for (const source of corpus.map((s) => s.replace(/\n$/, '')).filter(Boolean)) {
    checks++;
    let theirs = null;
    try {
      theirs = math(katex.renderToString(source, { output: 'mathml', throwOnError: true, strict: 'ignore' }));
    } catch {
      /* an error */
    }
    const run = tool('t', source);
    if (!theirs || !run.ok) {
      if (!!theirs !== run.ok) {
        fail(`tex ${JSON.stringify(source)}`, run.ok ? 'renders' : `error: ${run.text}`, theirs ? 'renders' : 'error');
      }
      continue;
    }
    const ours = math(run.text);
    if (ours.tree !== theirs.tree) fail(`tex ${JSON.stringify(source)}`, ours.tree, theirs.tree);
    else if (ours.source !== source) fail(`tex annotation ${JSON.stringify(source)}`, ours.source, source);
  }
  // damaged input must be refused or rendered as well-formed markup, never crash
  let random = 12345;
  const next = (n) => {
    random = (random * 1103515245 + 12345) % 2147483648;
    return Math.floor((random / 2147483648) * n);
  };
  const pieces = ['{', '}', '\\', '^', '_', '&', '$', "'", '%', '\n', ' ', 'x', '1', '.', '[', ']', '<', '>', '"', 'é',
    '\\frac', '\\sqrt', '\\left', '\\right', '\\begin', '\\end', '{matrix}', '{array}', '{aligned}', '\\\\', '\\text',
    '\\sum', '\\limits', '\\mathbf', '\\operatorname', '\\color', '\\big', '\\over', '\\hline', '\\not', '\\sin',
    '\\middle', '\\displaystyle', '\\substack', '\\overset', '\\boxed', '(', ')', '|', '.'];
  for (let i = 0; i < 1500; i++) {
    let source = '';
    for (let n = 1 + next(14); n; n--) source += pieces[next(pieces.length)];
    checks++;
    const run = tool('t', source);
    if (run.ok) {
      try {
        math(run.text);
      } catch (error) {
        fail(`tex damaged ${JSON.stringify(source)}`, String(error.message), 'well-formed');
      }
    }
  }
  for (const source of ['{'.repeat(5000), '\\sqrt'.repeat(3000) + 'x', 'x^'.repeat(3000), 'x'.repeat(200000)]) {
    checks++;
    tool('t', source);
  }
}

// -------------------------------------------------------------- Markdown ----

const React = req('react');
const { renderToStaticMarkup } = req('react-dom/server');
const Markdown = req('markdown-to-jsx/react').default;
const { RuleType } = req('markdown-to-jsx/react');

// upstream's options (components/render/Markdown.tsx), its highlighter left out
const OPTIONS = {
  forceBlock: true,
  wrapper: null,
  disableParsingRawHTML: true,
  disableFrontmatter: true,
  overrides: { a: { props: { target: '_blank' } }, input: { props: { disabled: true } } },
  renderRule(next, node, _, state) {
    if (node.type !== RuleType.codeBlock) return next();
    return React.createElement('pre', { 'data-lang': node.lang || 'text', key: state.key }, node.text);
  },
};

const text = (node) => (typeof node === 'string' ? node : node.children.map(text).join(''));

// our code blocks are a box with line spans; React preloads images
function tidy(nodes) {
  const out = [];
  for (const node of nodes) {
    if (typeof node === 'string') {
      if (typeof out[out.length - 1] === 'string') out[out.length - 1] += node;
      else out.push(node);
    } else if (node.tag === 'div' && /^code\b/.test(node.attrs.class ?? '')) {
      const code = node.children.find((c) => c.tag === 'pre').children[0];
      const lines = code.children.filter((c) => c.tag === 'span').map(text);
      out.push({ tag: 'pre', attrs: { 'data-lang': node.attrs['data-lang'] }, children: lines.join('\n') ? [lines.join('\n')] : [] });
    } else if (node.tag !== 'link') {
      delete node.attrs.readonly;
      out.push({ ...node, children: tidy(node.children) });
    }
  }
  return out;
}

const markup = (html) => tidy(parse(html)).map(show).join(' ');

// nothing but these may come out, whatever goes in
const TAGS = new Set(('a blockquote br button code del div em footer h1 h2 h3 h4 h5 h6 header hr img input label li mark ol p pre span ' +
  'strong sup table tbody td th thead tr ul').split(' '));
const ATTRS = new Set('alt checked class data-lang disabled href id src start style target title type'.split(' '));

function safe(nodes) {
  for (const node of nodes) {
    if (typeof node === 'string') continue;
    if (!TAGS.has(node.tag)) throw new Error(`<${node.tag}>`);
    for (const [name, value] of Object.entries(node.attrs)) {
      if (!ATTRS.has(name)) throw new Error(`${node.tag} ${name}=`);
      if ((name === 'href' || name === 'src') && /^[\x00-\x20]*(javascript|vbscript|data(?!:image\/))/i.test(value)) {
        throw new Error(`${name}=${value}`);
      }
    }
    safe(node.children);
  }
}

function markdown() {
  const corpus = fs.readFileSync(path.join(DATA, 'markdown.txt'), 'utf8').split('\n%%\n');
  corpus.push(fs.readFileSync(path.join(DATA, 'sample.md'), 'utf8'));
  for (const source of corpus.map((s) => s.replace(/\n$/, '')).filter(Boolean)) {
    checks++;
    const theirs = markup(renderToStaticMarkup(React.createElement(Markdown, { options: OPTIONS }, source)));
    const run = tool('m', source);
    let ours;
    try {
      if (!run.ok) throw new Error('did not render');
      ours = markup(run.text);
      safe(parse(run.text));
    } catch (error) {
      ours = String(error.message);
    }
    if (ours !== theirs) fail(`markdown ${JSON.stringify(source.slice(0, 120))}`, ours.slice(0, 900), theirs.slice(0, 900));
  }
  let random = 777;
  const next = (n) => {
    random = (random * 1103515245 + 12345) % 2147483648;
    return Math.floor((random / 2147483648) * n);
  };
  const pieces = ['*', '**', '_', '~~', '==', '`', '```', '[', ']', '(', ')', '!', '<', '>', '"', "'", '&', '#', '-', '+', '=', '|',
    ':', '.', '1.', ' ', '  ', '    ', '\t', '\n', '\n\n', 'a', 'b c', 'é', '\\', '^', '[^1]', '[r]', ': ', 'http://', 'www.',
    '@', 'x.com', 'javascript:', 'data:', '<script>', '"onerror=', '&#106;', '---', '> ', '- [ ] ', '[!NOTE]'];
  for (let i = 0; i < 4000; i++) {
    let source = '';
    for (let n = 1 + next(30); n; n--) source += pieces[next(pieces.length)];
    checks++;
    const run = tool('m', source);
    try {
      if (!run.ok) throw new Error('did not render');
      safe(parse(run.text));
    } catch (error) {
      fail(`markdown damaged ${JSON.stringify(source)}`, String(error.message).slice(0, 300), 'safe, well-formed');
    }
  }
  // long and deep inputs must finish
  for (const source of ['> '.repeat(5000) + 'x', '- '.repeat(5000) + 'x', '*a '.repeat(40000), '['.repeat(60000), '`'.repeat(50000),
    '**a'.repeat(30000), '|a\n|-\n'.repeat(5000), '<'.repeat(100000), '# a\n'.repeat(30000), '[a]: b\n'.repeat(5000)]) {
    checks++;
    const run = tool('m', source);
    if (!run.ok) fail(`markdown long ${JSON.stringify(source.slice(0, 20))}`, 'did not render', 'renders');
  }
}

// ----------------------------------------------------------- highlighting ----

const SAMPLES = {
  py: 'python', js: 'javascript', c: 'c', rs: 'rust', go: 'go', sh: 'bash', sql: 'sql', html: 'html', css: 'css',
  yaml: 'yaml', json: 'json', rb: 'ruby', java: 'java', toml: 'toml', lua: 'lua', php: 'php',
};
// shiki's github-light colours for what is compared
const COMMENT = '#6A737D';
const STRING = '#032F62';

// the class of every character that is not white space
function ourClasses(html) {
  const code = parse(html)[0].children.find((c) => c.tag === 'pre').children[0];
  const lines = code.children.filter((c) => c.tag === 'span');
  let source = '';
  const classes = [];
  lines.forEach((line, i) => {
    if (i) {
      source += '\n';
      classes.push('');
    }
    for (const child of line.children) {
      const value = text(child);
      const kind = typeof child === 'string' ? '' : child.attrs.class;
      source += value;
      for (let n = 0; n < value.length; n++) classes.push(kind);
    }
  });
  return { source, classes };
}

// the characters either calls so: how many both do
function agree(extension, source, what, ours, theirs, least) {
  let either = 0;
  let both = 0;
  const apart = [];
  for (let i = 0; i < source.length; i++) {
    if (/\s/.test(source[i])) continue;
    if (ours[i] || theirs[i]) either++;
    if (ours[i] && theirs[i]) both++;
    else if (ours[i] || theirs[i]) apart.push(`${JSON.stringify(source.slice(i, i + 12))} ${ours[i] ? 'ours' : 'theirs'}`);
  }
  checks++;
  if (either && both / either < least) {
    fail(`highlight ${extension} ${what}: ${both} of ${either} agree`, apart.slice(0, 8).join(', '), '');
  }
}

async function highlight() {
  const shiki = await import(req.resolve('shiki'));
  for (const [extension, language] of Object.entries(SAMPLES)) {
    const source = fs.readFileSync(path.join(DATA, `sample.${extension}`), 'utf8');
    const { tokens } = await shiki.codeToTokens(source, { lang: language, theme: 'github-light' });
    const theirs = [];
    tokens.forEach((line, i) => {
      if (i) theirs.push('');
      for (const token of line) {
        const colour = (token.color || '').toUpperCase();
        for (let n = 0; n < token.content.length; n++) theirs.push(colour === COMMENT ? 'c' : colour === STRING ? 's' : '');
      }
    });
    checks++;
    const run = tool('n', source, extension);
    if (!run.ok) {
      fail(`highlight ${extension}`, 'did not render', 'renders');
      continue;
    }
    const ours = ourClasses(run.text);
    if (ours.source !== source) {
      fail(`highlight ${extension} changes the text`, JSON.stringify(ours.source.slice(0, 200)), JSON.stringify(source.slice(0, 200)));
      continue;
    }
    // comments: the same characters
    agree(extension, source, 'comments', [...source].map((_, i) => ours.classes[i] === 'c'), theirs.map((k) => k === 'c'), 0.97);
    // strings: what shiki calls one is one here; here the whole of a string is,
    // where shiki shades escapes and ${..} inside it differently. The bare words
    // of yaml and of a shell are strings to shiki, so those are not looked for.
    if (extension === 'yaml') continue;
    checks++;
    const missed = [];
    let strings = 0;
    for (let i = 0; i < source.length; i++) {
      if (extension === 'sh' || theirs[i] !== 's' || /\s/.test(source[i])) continue;
      strings++;
      if (ours.classes[i] !== 's') missed.push(i);
    }
    if (strings && missed.length / strings > 0.07) {
      fail(`highlight ${extension} strings: ${missed.length} of ${strings} missed`,
        missed.slice(0, 8).map((i) => JSON.stringify(source.slice(i, i + 12))).join(', '), '');
    }
    // and our strings begin where shiki's do
    checks++;
    let spans = 0;
    const wrong = [];
    for (let i = 0; i < source.length; i++) {
      if (ours.classes[i] !== 's' || ours.classes[i - 1] === 's') continue;
      spans++;
      if (theirs[i] !== 's') wrong.push(i);
    }
    if (spans && wrong.length / spans > 0.3) {
      fail(`highlight ${extension} strings: ${wrong.length} of ${spans} are not shiki's`,
        wrong.slice(0, 8).map((i) => JSON.stringify(source.slice(i, i + 12))).join(', '), '');
    }
  }
  // any bytes, any language: the text comes back unchanged in well-formed markup
  let random = 99;
  const next = (n) => {
    random = (random * 1103515245 + 12345) % 2147483648;
    return Math.floor((random / 2147483648) * n);
  };
  const pieces = ['"', "'", '`', '/*', '*/', '//', '#', '--', '<', '>', '<!--', '-->', '&', '=', '{', '}', '$', '@', '\\', '\n', ' ',
    'a', 'if', '1', '.', ':', ';', '+', '-', 'é', '"""', 'rem ', '=begin'];
  const languages = [...Object.keys(SAMPLES), 'tex', 'clj', 'lisp', 'bat', 'vim', 'diff', 'pas', 'scss', 'xml', 'txt', 'nope', ''];
  for (let i = 0; i < 1500; i++) {
    let source = '';
    for (let n = 1 + next(30); n; n--) source += pieces[next(pieces.length)];
    const language = languages[next(languages.length)];
    checks++;
    const run = tool('n', source, language);
    try {
      if (!run.ok) throw new Error('did not render');
      safe(parse(run.text));
      const got = ourClasses(run.text).source;
      if (got !== source) throw new Error(`text ${JSON.stringify(got)}`);
    } catch (error) {
      fail(`highlight ${language} damaged ${JSON.stringify(source)}`, String(error.message).slice(0, 300), 'the same text');
    }
  }
}

// -------------------------------------------------------------- sanitizer ----

const DOMPurify = req('isomorphic-dompurify');
const { JSDOM } = createRequire(req.resolve('isomorphic-dompurify'))('jsdom');
const dom = new JSDOM('<!doctype html><body>').window.document;

// the elements a browser finds, as one string; white space between them aside
function tree(markup) {
  const box = dom.createElement('div');
  box.innerHTML = markup;
  const walk = (node) => {
    if (node.nodeType === 3) return node.data.trim() ? JSON.stringify(node.data.replace(/\s+/g, ' ').trim()) : '';
    if (node.nodeType !== 1) return '';
    const attrs = [...node.attributes]
      .map((a) => ` ${a.name}=${a.value}`)
      .sort()
      .join('');
    const inside = node.localName === 'template' ? node.content : node;
    return `${node.localName}${attrs}(${[...inside.childNodes].map(walk).filter(Boolean).join(' ')})`;
  };
  return [...box.childNodes].map(walk).filter(Boolean).join(' ');
}

const purify = (source, code, extra = {}) =>
  DOMPurify.sanitize(source, { USE_PROFILES: { html: true }, FORBID_TAGS: code ? ['style', 'script'] : ['script'], ...extra });

const ALLOWED = new Set(
  ('a abbr acronym address area article aside audio b bdi bdo big blink blockquote br button canvas caption center ' +
    'cite code col colgroup data datalist dd del details dfn dialog dir div dl dt em fieldset figcaption figure font ' +
    'footer form h1 h2 h3 h4 h5 h6 header hgroup hr i img input ins kbd label legend li main map mark marquee menu ' +
    'meter nav nobr ol optgroup option output p picture pre progress q rp rt ruby s samp search section select small ' +
    'source span strike strong style sub summary sup table tbody td textarea tfoot th thead time tr track tt u ul var video wbr').split(' '),
);

// nothing a browser finds in the output can run or load a script
function harmless(markup) {
  const page = dom.createElement('div');
  page.innerHTML = `<div id="w">${markup}</div><p id="after">x</p>`;
  const box = page.firstElementChild;
  if (page.lastElementChild?.id !== 'after' || page.children.length !== 2) throw new Error('left its container');
  for (const node of box.querySelectorAll('*')) {
    if (!ALLOWED.has(node.localName) || node.namespaceURI !== 'http://www.w3.org/1999/xhtml') {
      throw new Error(`element <${node.localName}>`);
    }
    for (const { name, value } of node.attributes) {
      if (/^on|^formaction$|^srcdoc$|^is$/.test(name)) throw new Error(`attribute ${name}`);
      if (/^(href|src|action|cite|poster|background|srcset)$/.test(name)) {
        const url = value.replace(/[\u0000-\u0020]/g, '');
        const scheme = /^([a-zA-Z][a-zA-Z0-9+.-]*):/.exec(url)?.[1].toLowerCase();
        const data = scheme === 'data' && name === 'src' && /^(img|video|audio|source|track)$/.test(node.localName);
        if (scheme && !data && !/^(https?|mailto|tel|ftps?|callto|sms|cid|xmpp|matrix)$/.test(scheme)) {
          throw new Error(`${name}="${value}"`);
        }
      }
    }
  }
}

function sanitizer() {
  const corpus = fs.readFileSync(path.join(DATA, 'html.txt'), 'utf8').replace(/\r\n/g, '\n').split('\n%%\n');
  for (const source of corpus) {
    for (const code of [false, true]) {
      checks++;
      const run = tool('y', code ? '1' : '0', source);
      if (!run.ok) {
        fail(`sanitize ${JSON.stringify(source)}`, 'did not run', '');
        continue;
      }
      const ours = tree(run.text);
      const theirs = tree(purify(source, code));
      if (ours !== theirs) fail(`sanitize${code ? ' (code)' : ''} ${JSON.stringify(source)}`, ours, theirs);
      try {
        harmless(run.text);
      } catch (error) {
        fail(`sanitize unsafe ${JSON.stringify(source)}`, run.text, error.message);
      }
    }
  }

  const pieces = [
    '<', '>', '/', '"', "'", '=', ' ', '\n', '&', '#', ';', 'a', 'x', '!', '-', '--', '?', '\0', '\u00a0',
    '<a', ' href=', 'javascript:', 'JaVa\tScRiPt:', 'data:text/html,', 'https://x/', '&#106;', '&#x3a;', '&colon;', '&Tab;',
    '<script>', '</script>', '<style>', '</style>', '<svg>', '</svg>', '<math>', '</math>', '<textarea>', '</textarea>',
    '<select>', '</select>', '<template>', '</template>', '<table>', '<tr>', '<td>', '</table>', '<form>', '</form>',
    '<img src=x', ' onerror=alert(1)', '<iframe', '<noscript>', '<xmp>', '<plaintext>', '<title>', '</title>',
    '<!--', '-->', '<![CDATA[', ']]>', '<p>', '</p>', '<div>', '</div>', '</br>', '<button formaction=', '<mtext>',
  ];
  let seed = 12345;
  const random = (n) => (seed = (Math.imul(seed, 1103515245) + 12345) >>> 0) % (n || 1);
  for (let i = 0; i < 6000; i++) {
    let source = i % 2 ? '<p>' : '';
    const length = 1 + (random(1 << 30) >>> 7) % 24;
    for (let j = 0; j < length; j++) source += pieces[(random(1 << 30) >>> 9) % pieces.length];
    checks++;
    const run = tool('y', '0', source);
    try {
      if (!run.ok) throw new Error('did not run');
      harmless(run.text);
    } catch (error) {
      fail(`sanitize damaged ${JSON.stringify(source)}`, JSON.stringify(run.text), error.message);
    }
  }
}

// ------------------------------------------------------------------------------

const sections = { latex, markdown, highlight, sanitizer };
const only = process.argv[4];
async function main() {
  for (const [name, run] of Object.entries(sections)) {
    if (!only || only === name) await run();
  }
  for (const failure of failures.slice(0, Number(process.env.SHOW ?? 25))) console.log(failure);
  console.log(`render comparison: ${checks} checks, ${failures.length} differ`);
  process.exit(failures.length ? 1 : 0);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
