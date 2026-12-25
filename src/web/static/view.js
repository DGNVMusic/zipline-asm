// /view/:id: the copy buttons, and a small terminal player for asciicast files.
'use strict';

(() => {
  // ---------------------------------------------------------------- copy ----

  async function copyText(text) {
    if (navigator.clipboard) return navigator.clipboard.writeText(text);
    const box = document.createElement('textarea');
    box.value = text;
    document.body.append(box);
    box.select();
    document.execCommand('copy');
    box.remove();
  }

  for (const button of document.querySelectorAll('.code > button.copy')) {
    button.addEventListener('click', async () => {
      const code = button.parentElement.querySelector('code');
      try {
        await copyText(code.textContent);
        button.textContent = 'Copied';
      } catch {
        button.textContent = 'Not copied';
      }
      setTimeout(() => (button.textContent = 'Copy'), 2000);
    });
  }

  // ------------------------------------------------------------ terminal ----

  const BASE = [
    '#000000', '#cd3131', '#0dbc79', '#e5e510', '#2472c8', '#bc3fbc', '#11a8cd', '#cccccc',
    '#666666', '#f14c4c', '#23d18b', '#f5f543', '#3b8eea', '#d670d6', '#29b8db', '#ffffff',
  ];
  const BOLD = 1, DIM = 2, ITALIC = 4, UNDER = 8, INVERSE = 16, STRIKE = 32, HIDDEN = 64;

  function color256(n) {
    if (n < 16) return BASE[n];
    if (n < 232) {
      const level = (v) => (v ? 55 + v * 40 : 0);
      n -= 16;
      return `rgb(${level((n / 36) | 0)},${level(((n / 6) | 0) % 6)},${level(n % 6)})`;
    }
    const grey = 8 + (n - 232) * 10;
    return `rgb(${grey},${grey},${grey})`;
  }

  // two cells: East Asian wide characters and emoji
  function wide(c) {
    return (
      c >= 0x1100 &&
      (c <= 0x115f || (c >= 0x2e80 && c <= 0xa4cf) || (c >= 0xac00 && c <= 0xd7a3) ||
        (c >= 0xf900 && c <= 0xfaff) || (c >= 0xfe30 && c <= 0xfe4f) || (c >= 0xff00 && c <= 0xff60) ||
        (c >= 0xffe0 && c <= 0xffe6) || (c >= 0x1f300 && c <= 0x1faff) || (c >= 0x20000 && c <= 0x3fffd))
    );
  }

  // the VT100/xterm sequences recordings of a shell use
  class Terminal {
    constructor(cols, rows) {
      this.cols = cols;
      this.rows = rows;
      this.reset();
    }

    reset() {
      this.pen = { fg: null, bg: null, flags: 0 };
      this.screen = this.blankScreen();
      this.other = null;
      this.x = this.y = 0;
      this.top = 0;
      this.bottom = this.rows - 1;
      this.saved = { x: 0, y: 0, pen: { ...this.pen } };
      this.state = 'ground';
      this.params = '';
      this.wrapNext = false;
      this.cursor = true;
      this.autowrap = true;
      this.graphics = false;
      this.last = ' ';
    }

    blank() {
      return { ch: ' ', fg: null, bg: this.pen ? this.pen.bg : null, flags: 0 };
    }

    blankRow() {
      return Array.from({ length: this.cols }, () => this.blank());
    }

    blankScreen() {
      return Array.from({ length: this.rows }, () => this.blankRow());
    }

    resize(cols, rows) {
      for (const screen of [this.screen, this.other]) {
        if (!screen) continue;
        while (screen.length > rows) screen.shift();
        for (const row of screen) {
          row.length = Math.min(row.length, cols);
          while (row.length < cols) row.push({ ch: ' ', fg: null, bg: null, flags: 0 });
        }
        while (screen.length < rows) {
          screen.push(Array.from({ length: cols }, () => ({ ch: ' ', fg: null, bg: null, flags: 0 })));
        }
      }
      this.cols = cols;
      this.rows = rows;
      this.top = 0;
      this.bottom = rows - 1;
      this.x = Math.min(this.x, cols - 1);
      this.y = Math.min(this.y, rows - 1);
    }

    write(data) {
      for (const ch of data) this.feed(ch);
    }

    feed(ch) {
      const c = ch.codePointAt(0);
      if (this.state === 'string') {
        // OSC and friends: ignored up to BEL or ESC \
        if (c === 7) this.state = 'ground';
        else if (c === 27) this.state = 'escape';
        return;
      }
      if (c < 32 || c === 127) return this.control(c);
      switch (this.state) {
        case 'escape':
          return this.escape(ch);
        case 'csi':
          if (c >= 0x40 && c <= 0x7e) {
            this.state = 'ground';
            return this.csi(ch);
          }
          this.params += ch;
          return;
        case 'charset':
          this.graphics = ch === '0';
          this.state = 'ground';
          return;
        case 'skip':
          this.state = 'ground';
          return;
        default:
          return this.print(ch, c);
      }
    }

    control(c) {
      if (c === 27) this.state = 'escape';
      else if (c === 13) {
        this.x = 0;
        this.wrapNext = false;
      } else if (c === 10 || c === 11 || c === 12) this.lineFeed();
      else if (c === 8) {
        if (this.x > 0) this.x--;
        this.wrapNext = false;
      } else if (c === 9) this.x = Math.min(this.cols - 1, (this.x | 7) + 1);
      else if (c === 24 || c === 26) this.state = 'ground';
    }

    escape(ch) {
      this.state = 'ground';
      if (ch === '[') {
        this.state = 'csi';
        this.params = '';
      } else if (ch === ']' || ch === 'P' || ch === '_' || ch === '^') this.state = 'string';
      else if (ch === '(') this.state = 'charset';
      else if (ch === ')' || ch === '#' || ch === '%') this.state = 'skip';
      else if (ch === '7') this.save();
      else if (ch === '8') this.restore();
      else if (ch === 'D') this.lineFeed();
      else if (ch === 'E') {
        this.x = 0;
        this.lineFeed();
      } else if (ch === 'M') {
        if (this.y === this.top) this.scroll(-1);
        else if (this.y > 0) this.y--;
      } else if (ch === 'c') this.reset();
    }

    save() {
      this.saved = { x: this.x, y: this.y, pen: { ...this.pen } };
    }

    restore() {
      this.x = Math.min(this.saved.x, this.cols - 1);
      this.y = Math.min(this.saved.y, this.rows - 1);
      this.pen = { ...this.saved.pen };
      this.wrapNext = false;
    }

    lineFeed() {
      this.wrapNext = false;
      if (this.y === this.bottom) this.scroll(1);
      else if (this.y < this.rows - 1) this.y++;
    }

    // moves the rows of the scroll region up (n > 0) or down
    scroll(n, top = this.top) {
      const count = Math.min(Math.abs(n), this.bottom - top + 1);
      for (let i = 0; i < count; i++) {
        if (n > 0) {
          this.screen.splice(top, 1);
          this.screen.splice(this.bottom, 0, this.blankRow());
        } else {
          this.screen.splice(this.bottom, 1);
          this.screen.splice(top, 0, this.blankRow());
        }
      }
    }

    print(ch, c) {
      if (c >= 0x300 && (c <= 0x36f || (c >= 0x200b && c <= 0x200f) || (c >= 0xfe00 && c <= 0xfe0f))) {
        const x = this.wrapNext ? this.x : this.x - 1;
        if (x >= 0) this.screen[this.y][x].ch += ch;
        return;
      }
      if (this.graphics && c >= 0x60 && c <= 0x7e) {
        ch = '◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·'[c - 0x60];
      }
      const width = wide(c) ? 2 : 1;
      if (this.wrapNext || this.x + width > this.cols) {
        if (this.autowrap) {
          this.x = 0;
          this.lineFeed();
        } else this.x = this.cols - width;
        this.wrapNext = false;
      }
      const row = this.screen[this.y];
      row[this.x] = { ch, ...this.pen };
      if (width === 2 && this.x + 1 < this.cols) row[this.x + 1] = { ...this.pen, ch: '' };
      this.last = ch;
      if (this.x + width >= this.cols) {
        this.x = this.cols - 1;
        this.wrapNext = true;
      } else this.x += width;
    }

    erase(y, from, to) {
      for (let x = from; x < to && x < this.cols; x++) this.screen[y][x] = this.blank();
    }

    csi(final) {
      const mark = /^[<=>?]/.test(this.params) ? this.params[0] : '';
      const numbers = this.params.slice(mark.length).split(/[;:]/).map((v) => parseInt(v, 10) || 0);
      const n = Math.min(numbers[0] || 1, 10000);
      const move = (x, y) => {
        this.x = Math.max(0, Math.min(this.cols - 1, x));
        this.y = Math.max(0, Math.min(this.rows - 1, y));
        this.wrapNext = false;
      };
      if (mark === '?') {
        if (final !== 'h' && final !== 'l') return;
        const on = final === 'h';
        for (const mode of numbers) {
          if (mode === 25) this.cursor = on;
          else if (mode === 7) this.autowrap = on;
          else if (mode === 1048) on ? this.save() : this.restore();
          else if (mode === 47 || mode === 1047 || mode === 1049) {
            if (on && !this.other) {
              if (mode === 1049) this.save();
              this.other = this.screen;
              this.screen = this.blankScreen();
            } else if (!on && this.other) {
              this.screen = this.other;
              this.other = null;
              if (mode === 1049) this.restore();
            }
          }
        }
        return;
      }
      if (mark) return;
      switch (final) {
        case 'A': return move(this.x, this.y - n);
        case 'B': case 'e': return move(this.x, this.y + n);
        case 'C': case 'a': return move(this.x + n, this.y);
        case 'D': return move(this.x - n, this.y);
        case 'E': return move(0, this.y + n);
        case 'F': return move(0, this.y - n);
        case 'G': case '`': return move(n - 1, this.y);
        case 'd': return move(this.x, n - 1);
        case 'H': case 'f': return move((numbers[1] || 1) - 1, n - 1);
        case 'J':
          if (numbers[0] === 0) {
            this.erase(this.y, this.x, this.cols);
            for (let y = this.y + 1; y < this.rows; y++) this.erase(y, 0, this.cols);
          } else if (numbers[0] === 1) {
            for (let y = 0; y < this.y; y++) this.erase(y, 0, this.cols);
            this.erase(this.y, 0, this.x + 1);
          } else {
            for (let y = 0; y < this.rows; y++) this.erase(y, 0, this.cols);
          }
          return;
        case 'K':
          if (numbers[0] === 0) this.erase(this.y, this.x, this.cols);
          else if (numbers[0] === 1) this.erase(this.y, 0, this.x + 1);
          else this.erase(this.y, 0, this.cols);
          return;
        case 'X': return this.erase(this.y, this.x, this.x + n);
        case 'P': {
          const row = this.screen[this.y];
          row.splice(this.x, n);
          while (row.length < this.cols) row.push(this.blank());
          return;
        }
        case '@': {
          const row = this.screen[this.y];
          for (let i = 0; i < n && i < this.cols; i++) row.splice(this.x, 0, this.blank());
          row.length = this.cols;
          return;
        }
        case 'L': case 'M':
          if (this.y >= this.top && this.y <= this.bottom) this.scroll(final === 'M' ? n : -n, this.y);
          this.x = 0;
          return;
        case 'S': return this.scroll(n);
        case 'T': return this.scroll(-n);
        case 'b':
          for (let i = 0; i < n; i++) this.print(this.last, this.last.codePointAt(0));
          return;
        case 'r': {
          const top = (numbers[0] || 1) - 1;
          const bottom = Math.min(numbers[1] || this.rows, this.rows) - 1;
          if (top < bottom) {
            this.top = top;
            this.bottom = bottom;
            move(0, 0);
          }
          return;
        }
        case 's': return this.save();
        case 'u': return this.restore();
        case 'm': return this.sgr(numbers);
        default:
      }
    }

    sgr(numbers) {
      const pen = this.pen;
      for (let i = 0; i < numbers.length; i++) {
        const n = numbers[i];
        const extended = () => {
          if (numbers[i + 1] === 5) {
            i += 2;
            return color256(numbers[i] & 255);
          }
          if (numbers[i + 1] === 2) {
            i += 4;
            return `rgb(${numbers[i - 2] & 255},${numbers[i - 1] & 255},${numbers[i] & 255})`;
          }
          return null;
        };
        if (n === 0) Object.assign(pen, { fg: null, bg: null, flags: 0 });
        else if (n === 1) pen.flags |= BOLD;
        else if (n === 2) pen.flags |= DIM;
        else if (n === 3) pen.flags |= ITALIC;
        else if (n === 4) pen.flags |= UNDER;
        else if (n === 7) pen.flags |= INVERSE;
        else if (n === 8) pen.flags |= HIDDEN;
        else if (n === 9) pen.flags |= STRIKE;
        else if (n === 22) pen.flags &= ~(BOLD | DIM);
        else if (n === 23) pen.flags &= ~ITALIC;
        else if (n === 24) pen.flags &= ~UNDER;
        else if (n === 27) pen.flags &= ~INVERSE;
        else if (n === 28) pen.flags &= ~HIDDEN;
        else if (n === 29) pen.flags &= ~STRIKE;
        else if (n >= 30 && n <= 37) pen.fg = BASE[n - 30];
        else if (n === 38) pen.fg = extended();
        else if (n === 39) pen.fg = null;
        else if (n >= 40 && n <= 47) pen.bg = BASE[n - 40];
        else if (n === 48) pen.bg = extended();
        else if (n === 49) pen.bg = null;
        else if (n >= 90 && n <= 97) pen.fg = BASE[n - 82];
        else if (n >= 100 && n <= 107) pen.bg = BASE[n - 92];
      }
    }

    draw(target) {
      const out = document.createDocumentFragment();
      this.screen.forEach((row, y) => {
        let text = '';
        let style = '';
        const flush = () => {
          if (!text) return;
          if (style) {
            const span = document.createElement('span');
            span.style.cssText = style;
            span.textContent = text;
            out.append(span);
          } else out.append(text);
          text = '';
        };
        row.forEach((cell, x) => {
          let { fg, bg, flags } = cell;
          const at = this.cursor && x === this.x && y === this.y;
          if (!!(flags & INVERSE) !== at) [fg, bg] = [bg || '#121314', fg || '#cccccc'];
          let next = '';
          if (fg) next += `color:${fg};`;
          if (bg) next += `background:${bg};`;
          if (flags & BOLD) next += 'font-weight:700;';
          if (flags & DIM) next += 'opacity:.6;';
          if (flags & ITALIC) next += 'font-style:italic;';
          if (flags & (UNDER | STRIKE)) {
            next += `text-decoration:${flags & UNDER ? 'underline ' : ''}${flags & STRIKE ? 'line-through' : ''};`;
          }
          if (flags & HIDDEN) next += 'visibility:hidden;';
          if (next !== style) {
            flush();
            style = next;
          }
          text += cell.ch;
        });
        flush();
        out.append('\n');
      });
      target.replaceChildren(out);
    }
  }

  // ------------------------------------------------------------ recording ----

  // asciicast 1, 2 and 3: { cols, rows, events: [time, code, data] }
  function parseCast(text) {
    let header;
    let lines = [];
    try {
      header = JSON.parse(text);
    } catch {
      lines = text.split('\n').filter((line) => line.trim() && line[0] !== '#');
      header = JSON.parse(lines.shift());
    }
    const version = header.version;
    const size = (value, fallback) => Math.max(1, Math.min(1000, value | 0 || fallback));
    const cols = size(version === 3 ? header.term?.cols : header.width, 80);
    const rows = size(version === 3 ? header.term?.rows : header.height, 24);
    const idle = header.idle_time_limit > 0 ? header.idle_time_limit : Infinity;
    const raw = version === 1 ? (header.stdout || []).map(([delay, data]) => [delay, 'o', data]) : lines.map((l) => JSON.parse(l));
    if (![1, 2, 3].includes(version)) throw new Error('not an asciicast file');

    const events = [];
    let time = 0;
    let before = 0;
    for (const [t, code, data] of raw) {
      const gap = version === 2 ? t - before : t; // 1 and 3 record intervals
      before = t;
      time += Math.max(0, Math.min(gap, idle));
      events.push([time, code, data]);
    }
    return { cols, rows, events };
  }

  const clock = (s) => `${(s / 60) | 0}:${String((s | 0) % 60).padStart(2, '0')}`;

  async function play(box) {
    const screen = document.createElement('pre');
    screen.className = 'screen';
    const bar = document.createElement('div');
    bar.className = 'bar';
    const button = document.createElement('button');
    button.type = 'button';
    const range = document.createElement('input');
    range.type = 'range';
    range.setAttribute('aria-label', 'Position');
    const time = document.createElement('span');
    time.className = 'time';
    bar.append(button, range, time);

    let cast;
    try {
      const response = await fetch(box.dataset.src);
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      cast = parseCast(await response.text());
    } catch (error) {
      box.textContent = `The recording could not be loaded: ${error.message}`;
      return;
    }
    box.replaceChildren(screen, bar);

    const total = cast.events.length ? cast.events[cast.events.length - 1][0] : 0;
    range.min = 0;
    range.max = Math.ceil(total * 100);

    let terminal;
    let next = 0;
    let position = 0;
    let playing = false;
    let started = 0;

    const rewind = () => {
      terminal = new Terminal(cast.cols, cast.rows);
      next = 0;
    };
    const advance = (to) => {
      if (next && cast.events[next - 1][0] > to) rewind();
      while (next < cast.events.length && cast.events[next][0] <= to) {
        const [, code, data] = cast.events[next++];
        if (code === 'o') terminal.write(data);
        else if (code === 'r') {
          const [cols, rows] = String(data).split('x').map((v) => Math.max(1, Math.min(1000, v | 0)));
          terminal.resize(cols, rows);
        }
      }
      position = to;
    };
    const show = () => {
      terminal.draw(screen);
      range.value = Math.round(position * 100);
      time.textContent = `${clock(position)} / ${clock(total)}`;
      button.textContent = playing ? 'Pause' : 'Play';
      box.dataset.position = position.toFixed(2);
    };
    const frame = () => {
      if (!playing) return;
      const to = Math.min(total, (performance.now() - started) / 1000);
      advance(to);
      if (to >= total) playing = false;
      show();
      if (playing) requestAnimationFrame(frame);
    };
    const toggle = () => {
      playing = !playing;
      if (playing) {
        if (position >= total) advance(0);
        started = performance.now() - position * 1000;
        requestAnimationFrame(frame);
      }
      show();
    };

    button.addEventListener('click', toggle);
    screen.addEventListener('click', toggle);
    range.addEventListener('input', () => {
      advance(range.value >= Number(range.max) ? total : range.value / 100);
      started = performance.now() - position * 1000;
      show();
    });

    rewind();
    advance(0);
    show();
    box.dataset.ready = '';
  }

  for (const box of document.querySelectorAll('.preview > .cast[data-src]')) play(box);
})();
