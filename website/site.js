{
  // publish.sh fills these in. A part with no link says "Coming soon".
  const LINKS = {
    mac: 'download/Dowse-1.1.1.dmg',
    iphone: 'https://testflight.apple.com/join/DQCvDeXc',
    android: 'download/Dowse-1.0.0.apk'
  };

  for (const card of document.querySelectorAll('[data-link]')) {
    const link = LINKS[card.dataset.link];
    if (!link) continue;
    const a = card.querySelector('a');
    a.href = link;
    a.hidden = false;
    card.querySelector('.soon').remove();
  }
  if (LINKS.mac) {
    // The installer is no use on a phone, so there the button leads to the list of apps.
    const onPhone = /iPhone|iPad|Android/.test(navigator.userAgent) || (/Mac/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
    document.querySelectorAll('[data-get]').forEach(a => {
      a.href = onPhone ? '#get' : LINKS.mac;
      a.querySelector('span').textContent = onPhone ? 'Get Dowse' : 'Download for Mac';
      a.querySelector('use').setAttribute('href', '#i-download');
    });
    document.querySelectorAll('[data-note]').forEach(n => { n.textContent = 'Free. For Apple chip and Intel Macs with macOS 15 or later.'; });
  }

  // Made-up files for the search box. "also" holds related words, as the app's own search does.
  const files = [
    { name: 'Car insurance 2026.pdf', text: 'This policy is valid until midnight on 29 December 2026', also: 'motor vehicle cover expire end renew', date: '2 days ago', color: '#3f8cff', answer: 'Your car insurance ends on 29 December 2026.' },
    { name: 'Health cover 2026.pdf', text: 'Group health insurance for a family of three', also: 'medical hospital', date: '4 Apr', color: '#35b96b' },
    { name: 'scan_0043.pdf', text: 'Rent receipt for November 2026, Lake View, flat 12', also: 'house flat landlord payment paid proof', date: '1 Nov', color: '#ef8b2c' },
    { name: 'Passport.pdf', text: 'Date of expiry 18 May 2027', also: 'travel identity id proof kyc expire end renew', date: '12 Jan', color: '#8a63e8', answer: 'Your passport ends on 18 May 2027.' },
    { name: 'IMG_2231.heic', text: 'Wi-Fi name LakeView5G, password on the back of the router', also: 'wifi internet photo network', date: '8 Aug', color: '#2ab3b0' },
    { name: 'Statement (3).pdf', text: 'Bank statement, 1 October 2026 to 31 October 2026', also: 'money account finance proof', date: '3 Nov', color: '#3f8cff' },
    { name: 'Boarding pass.pdf', text: 'Seat 14A, gate closes at 06:40, Goa', also: 'flight travel ticket trip plane', date: 'Yesterday', color: '#3f8cff', answer: 'The gate closes at 06:40.' },
    { name: 'Electricity bill.pdf', text: 'Please pay 48.20 by 3 January 2027', also: 'power utility due payment', date: '20 Dec', color: '#e3b52f', answer: 'Your electricity bill is due by 3 January 2027.' }
  ];
  const tries = ['insurance', 'When does my passport end?', 'wifi password', 'rent receipt', 'flight'];
  const skip = new Set('a an the my is are was do does did when what where which who how much of on in for to it i need find show me'.split(' '));

  const box = document.getElementById('q'), out = document.getElementById('res'), chips = document.getElementById('chips');
  const calm = matchMedia('(prefers-reduced-motion:reduce)');
  const ease = 'cubic-bezier(.2,.8,.2,1)';
  const appear = (e, delay = 0) => {
    if (!calm.matches) e.animate([{ opacity: 0, filter: 'blur(4px)', transform: 'translateY(6px)' }, {}], { duration: 260, delay, easing: ease, fill: 'backwards' });
  };
  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; };
  const icon = name => {
    const ns = 'http://www.w3.org/2000/svg', s = document.createElementNS(ns, 'svg'), u = document.createElementNS(ns, 'use');
    s.setAttribute('class', 'i');
    s.setAttribute('aria-hidden', 'true');
    u.setAttribute('href', '#i-' + name);
    s.append(u);
    return s;
  };
  const wordsOf = s => s.toLowerCase().replace(/wi-fi/g, 'wifi').match(/[\p{L}\p{N}]+/gu) || [];

  const marked = (tag, text, words) => {
    const e = el(tag);
    text.split(/([\p{L}\p{N}-]+)/u).forEach(part => {
      const w = part.toLowerCase().replace(/-/g, '');
      e.append(w && words.some(q => w.startsWith(q)) ? el('mark', '', part) : part);
    });
    return e;
  };

  const show = () => {
    for (const b of chips.children) b.setAttribute('aria-pressed', b.textContent === box.value);
    const all = wordsOf(box.value), words = all.filter(w => !skip.has(w));
    const isQuestion = /^(when|what|where|which|who|how|does|do|is)\b/i.test(box.value.trim());
    out.replaceChildren();
    const found = files.map(f => {
      const name = wordsOf(f.name), text = wordsOf(f.text), also = wordsOf(f.also);
      let score = 0;
      for (const q of words) {
        const s = name.some(w => w.startsWith(q)) ? 3 : text.some(w => w.startsWith(q)) ? 2 : also.some(w => w.startsWith(q)) ? 1 : 0;
        if (!s) return { f, score: 0 };
        score += s;
      }
      return { f, score: score || (all.length ? 0 : 1) };
    }).filter(x => x.score).sort((a, b) => b.score - a.score).slice(0, 3);

    if (!found.length) {
      out.append(el('p', 'none', words.length ? 'Nothing in these eight files matches that. Try “passport” or “flight”.' : 'Keep typing, or pick one below.'));
      return;
    }
    if (isQuestion && found[0].f.answer) out.append(el('p', 'ans', found[0].f.answer));
    found.forEach(({ f }, i) => {
      const row = el('div', i ? 'row' : 'row on'), page = el('i', 'pg'), mid = el('span');
      page.style.setProperty('--c', f.color);
      mid.append(marked('b', f.name, words), marked('q', f.text, words));
      row.append(page, mid, el('time', '', f.date));
      out.append(row);
    });
  };

  tries.forEach(t => {
    const b = el('button');
    b.append(icon('search'), t);
    b.type = 'button';
    b.onclick = () => {
      if (box.value === t) return;
      box.value = t;
      show();
      [...out.children].forEach((e, i) => appear(e, i * 40));
      b.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    };
    chips.append(b);
  });
  box.addEventListener('input', show);
  // Press / to search, as on many sites.
  addEventListener('keydown', e => {
    if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey || e.target.closest('input,textarea')) return;
    e.preventDefault();
    box.focus();
    box.select();
  });
  show();

  // Downloads card: press to move, press again to undo.
  const card = document.getElementById('moves'), go = card.querySelector('button');
  const places = [...card.querySelectorAll('q')].map(q => ({ q, before: q.textContent, after: q.dataset.new }));
  go.onclick = () => {
    const done = card.classList.toggle('done');
    places.forEach((p, i) => { p.q.textContent = done ? p.after : p.before; appear(p.q, i * 60); });
    go.querySelector('span').textContent = done ? 'Undo' : 'Move 2 files';
    go.querySelector('use').setAttribute('href', done ? '#i-undo-2' : '#i-folder-check');
  };

  // Pictures of the app, one at a time.
  const tabs = [...document.querySelectorAll('[role=tab]')], view = document.getElementById('view'), pic = view.querySelector('img');
  const bar = tabs[0].parentElement;
  const slide = () => {
    const t = tabs.find(x => x.getAttribute('aria-selected') === 'true');
    bar.style.setProperty('--x', t.offsetLeft + 'px');
    bar.style.setProperty('--w', t.offsetWidth + 'px');
  };
  new ResizeObserver(slide).observe(bar);
  const pick = t => {
    if (t.getAttribute('aria-selected') === 'true') return;
    // The old picture stays on top and fades, so the change never flashes.
    view.querySelector('img+img')?.remove();
    if (!calm.matches) {
      const old = pic.cloneNode();
      old.alt = '';
      view.append(old);
      const next = new Image();
      next.src = t.dataset.src;
      const fade = () => { old.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 240, easing: 'ease-out', fill: 'forwards' }).onfinish = () => old.remove(); };
      next.decode().then(fade, fade);
    }
    tabs.forEach(x => { x.setAttribute('aria-selected', x === t); x.tabIndex = x === t ? 0 : -1; });
    slide();
    pic.src = t.dataset.src;
    pic.alt = t.dataset.alt;
    view.setAttribute('aria-labelledby', t.id);
    document.getElementById('viewtext').textContent = t.dataset.text;
  };
  tabs.forEach((t, i) => {
    t.onclick = () => pick(t);
    t.onpointerenter = () => { new Image().src = t.dataset.src; };
    t.onkeydown = e => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
      if (!step) return;
      const next = tabs[(i + step + tabs.length) % tabs.length];
      next.focus();
      pick(next);
    };
  });

  // Show in the menu which part of the page you are in.
  const links = [...document.querySelectorAll('.nav nav a')];
  const spy = new IntersectionObserver(seen => {
    for (const s of seen) {
      const a = links.find(l => l.hash === '#' + s.target.id);
      if (s.isIntersecting) a.setAttribute('aria-current', 'true');
      else a.removeAttribute('aria-current');
    }
  }, { rootMargin: '-45% 0px -54% 0px' });
  links.forEach(l => spy.observe(document.querySelector(l.hash)));

  // On a phone the row of phones scrolls sideways. Start on the middle one.
  const row = document.querySelector('.phones'), middle = row.children[1];
  row.scrollLeft = middle.offsetLeft - (row.clientWidth - middle.offsetWidth) / 2;

  // Sparks rising from the gold. They stop when out of sight, and never start if motion is turned off.
  const cv = document.getElementById('embers'), g = cv.getContext('2d');
  if (!calm.matches) {
    let w = 0, h = 0, on = false, last = 0;
    const rnd = (a, b) => a + Math.random() * (b - a);
    const fresh = (s, anywhere) => Object.assign(s, { x: rnd(0, 1), y: anywhere ? rnd(.45, 1) : rnd(.8, 1.02), r: rnd(.6, 2), v: rnd(.012, .035), p: rnd(0, 6) });
    const sparks = Array.from({ length: 36 }, () => fresh({}, true));
    const size = () => { const d = Math.min(devicePixelRatio, 2); w = cv.clientWidth; h = cv.clientHeight; cv.width = w * d; cv.height = h * d; g.setTransform(d, 0, 0, d, 0, 0); };
    const draw = now => {
      if (!on) return;
      const dt = Math.min((now - last) / 1000, .05);
      last = now;
      g.clearRect(0, 0, w, h);
      for (const s of sparks) {
        s.y -= s.v * dt;
        if (s.y < .42) fresh(s);
        g.globalAlpha = Math.max(0, Math.min(1, (s.y - .42) * 3)) * (.45 + .35 * Math.sin(now / 700 + s.p));
        g.fillStyle = '#ffc35c';
        g.beginPath();
        g.arc(s.x * w + Math.sin(now / 2400 + s.p) * 14, s.y * h, s.r, 0, 7);
        g.fill();
      }
      requestAnimationFrame(draw);
    };
    new ResizeObserver(size).observe(cv);
    new IntersectionObserver(([e]) => {
      const start = e.isIntersecting && !on;
      on = e.isIntersecting;
      if (start) { last = performance.now(); requestAnimationFrame(draw); }
    }).observe(cv);
  }
}
