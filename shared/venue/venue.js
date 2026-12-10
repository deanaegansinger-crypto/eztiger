/* EZTiger venue branding — shared by EZTiger Pro Karaoke, Music Bingo and EZTiger Games.
   Served by each app at /venue/venue.js (master copy: EZtiger\shared\venue).

   EZVenue.get()                  → Promise<venue|null>  (the venue to show, or null when branding is off)
   EZVenue.watch(fn, ms)          → calls fn(venue|null) now and whenever it changes (polls the app)
   EZVenue.applyScreen(opts)      → brands a public screen: venue logo + name badge, photo backdrop for
                                    welcome scenes, and the "Powered by EZTiger Entertainments" line.
                                    Elements marked class="ez-brand" are hidden while a venue is on.
   EZVenue.badgeHtml(v, cls)      → logo + name HTML for cards, sheets and phone pages
   EZVenue.panel(el)              → the host's "Venue branding" manager (laptop only)
*/
(function () {
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  let last = undefined;

  async function get() {
    try {
      const r = await fetch('/venue/active.json', { cache: 'no-store' });
      return (await r.json()).venue || null;
    } catch (e) { return null; }
  }

  function watch(fn, ms = 8000) {
    let prev = '§';
    const tick = async () => {
      const v = await get();
      const key = JSON.stringify(v);
      if (key !== prev) { prev = key; last = v; try { fn(v); } catch (e) { console.error(e); } }
    };
    tick();
    return setInterval(tick, ms);
  }

  function badgeHtml(v, cls = '') {
    if (!v) return '';
    return `<span class="ezv-badge ${cls}">${v.logoUrl ? `<img src="${esc(v.logoUrl)}" alt="">` : ''}<span>${esc(v.name)}</span></span>`;
  }

  // ---------------------------------------------------------------- public screens
  const SCREEN_CSS = `
  body.venue-on .ez-brand{display:none!important}
  .ezv-corner{position:fixed;top:2.2vh;left:2vw;z-index:40;display:flex;align-items:center;gap:1.1vw;pointer-events:none;
    font:700 clamp(14px,2.2vw,34px)/1.1 var(--ezv-font, "Segoe UI", system-ui, sans-serif);color:#fff;text-shadow:0 2px 10px rgba(0,0,0,.6)}
  .ezv-corner img{height:clamp(40px,7.5vh,96px);width:auto;max-width:18vw;object-fit:contain;filter:drop-shadow(0 3px 10px rgba(0,0,0,.5))}
  .ezv-corner.right{left:auto;right:2vw}
  .ezv-powered{position:fixed;right:1.6vw;bottom:1.2vh;z-index:40;pointer-events:none;
    font:600 clamp(10px,1vw,15px)/1 "Segoe UI",system-ui,sans-serif;color:rgba(255,255,255,.72);letter-spacing:.02em;text-shadow:0 1px 4px rgba(0,0,0,.7)}
  .ezv-backdrop{position:fixed;inset:0;z-index:0;pointer-events:none;opacity:0;transition:opacity 1.2s}
  .ezv-backdrop.show{opacity:1}
  .ezv-backdrop div{position:absolute;inset:0;background-size:cover;background-position:center;opacity:0;transition:opacity 2s}
  .ezv-backdrop div.on{opacity:1}
  .ezv-backdrop::after{content:"";position:absolute;inset:0;background:linear-gradient(180deg,rgba(0,0,0,.35),rgba(0,0,0,.25) 40%,rgba(0,0,0,.78))}
  .ezv-welcome{position:fixed;left:0;right:0;top:12vh;z-index:39;text-align:center;pointer-events:none;color:#fff;
    font:800 clamp(28px,5.5vw,92px)/1.05 var(--ezv-font, "Segoe UI", system-ui, sans-serif);text-shadow:0 4px 24px rgba(0,0,0,.6)}
  .ezv-welcome small{display:block;font-size:.32em;font-weight:600;letter-spacing:.24em;text-transform:uppercase;opacity:.85;margin-bottom:.6em}
  .ezv-welcome em{display:block;font-style:normal;font-size:.36em;font-weight:600;margin-top:.5em;opacity:.9}
  .ezv-badge{display:inline-flex;align-items:center;gap:.45em;font-weight:700}
  .ezv-badge img{height:1.6em;width:auto;max-width:5em;object-fit:contain}
  `;
  function css(id, text) {
    if (document.getElementById(id)) return;
    const s = document.createElement('style'); s.id = id; s.textContent = text; document.head.appendChild(s);
  }

  /* opts: { corner: 'left'|'right'|false, powered: true, font: css font-family,
             welcome: () => boolean   — true while the screen is on a welcome / lobby scene,
             backdropAfter: element   — place the photo backdrop just after this element (default: first in body),
             welcomeText: false       — don't add the big "Welcome to …" title (the app shows its own) } */
  function applyScreen(opts = {}) {
    css('ezv-screen-css', SCREEN_CSS);
    if (opts.font) document.documentElement.style.setProperty('--ezv-font', opts.font);
    let corner, powered, backdrop, welcome, slide = 0, slideTimer = null, venue = null;

    function build(v) {
      venue = v;
      [corner, powered, backdrop, welcome].forEach(e => e && e.remove());
      corner = powered = backdrop = welcome = null;
      clearInterval(slideTimer);
      document.body.classList.toggle('venue-on', !!v);
      if (!v) return;
      document.documentElement.style.setProperty('--venue-colour', v.colour);
      if (opts.corner !== false) {
        corner = document.createElement('div');
        corner.className = 'ezv-corner' + (opts.corner === 'right' ? ' right' : '');
        corner.innerHTML = (v.logoUrl ? `<img src="${esc(v.logoUrl)}" alt="">` : '') + `<span>${esc(v.name)}</span>`;
        document.body.appendChild(corner);
      }
      if (opts.powered !== false) {
        powered = document.createElement('div');
        powered.className = 'ezv-powered';
        powered.textContent = v.poweredBy || 'Powered by EZTiger Entertainments';
        document.body.appendChild(powered);
      }
      if (v.photoUrls.length && opts.welcome) {
        backdrop = document.createElement('div');
        backdrop.className = 'ezv-backdrop';
        backdrop.innerHTML = v.photoUrls.map(u => `<div style="background-image:url('${esc(u)}')"></div>`).join('');
        if (opts.backdropAfter) opts.backdropAfter.after(backdrop);       // e.g. on top of the app's own backgrounds
        else document.body.insertBefore(backdrop, document.body.firstChild);
        const slides = backdrop.children;
        slides[0].classList.add('on');
        if (slides.length > 1) slideTimer = setInterval(() => {
          slides[slide].classList.remove('on'); slide = (slide + 1) % slides.length; slides[slide].classList.add('on');
        }, 9000);
      }
      if (opts.welcome && opts.welcomeText !== false) {
        welcome = document.createElement('div');
        welcome.className = 'ezv-welcome';
        welcome.innerHTML = `<small>Welcome to</small>${esc(v.name)}${v.tagline ? `<em>${esc(v.tagline)}</em>` : ''}`;
        document.body.appendChild(welcome);
      }
      sync();
    }
    function sync() {
      const on = !!(venue && opts.welcome && opts.welcome());
      if (backdrop) backdrop.classList.toggle('show', on);
      if (welcome) welcome.style.display = on ? '' : 'none';
      if (corner && opts.welcome) corner.style.display = on && welcome ? 'none' : '';
    }
    watch(build);
    if (opts.welcome) setInterval(sync, 500);
    return { sync, get venue() { return venue; } };
  }

  /* Swap an app's own brand block (logo + title + "EZTiger …" line) for the venue's logo and name.
     el: the block; label: the app's title to keep (e.g. "QUIZ NIGHT"). Restores the original when off. */
  function brand(el, label, v) {
    if (!el) return;
    if (el.dataset.ezvOrig === undefined) el.dataset.ezvOrig = el.innerHTML;
    if (!v) { el.innerHTML = el.dataset.ezvOrig; el.classList.remove('ezv-branded'); return; }
    const logo = v.logoUrl || (el.querySelector('img') || {}).getAttribute?.('src') || '';
    el.innerHTML = `${logo ? `<img src="${esc(logo)}" alt="" style="object-fit:contain">` : ''}<div><b>${esc(v.name)}</b><small>${esc(label)}</small>`
      + `<small class="ezv-pow" style="display:block;opacity:.6;text-transform:none;letter-spacing:0">${esc(v.poweredBy || 'Powered by EZTiger Entertainments')}</small></div>`;
    el.classList.add('ezv-branded');
  }

  // ---------------------------------------------------------------- host manager
  const PANEL_CSS = `
  .ezv-panel{display:grid;grid-template-columns:minmax(0,1fr);gap:14px;font:inherit;color:inherit}
  .ezv-panel > *, .ezv-panel .ezv-row > *{min-width:0}
  .ezv-panel .ezv-row{display:flex;flex-wrap:wrap;gap:10px;align-items:center}
  .ezv-panel label{display:grid;gap:4px;font-size:.9em;opacity:.85;min-width:0}
  .ezv-panel input[type=text],.ezv-panel select{font:inherit;color:inherit;background:rgba(0,0,0,.25);border:1px solid rgba(255,255,255,.18);border-radius:8px;padding:8px 10px;min-width:0;width:100%;box-sizing:border-box}
  .ezv-panel .ezv-row > label{flex:1 1 200px}
  .ezv-panel .ezv-preview{max-width:min(420px,100%)}
  .ezv-panel input[type=color]{width:44px;height:36px;border:0;background:none;padding:0}
  .ezv-panel button{font:inherit;cursor:pointer;color:inherit;background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.2);border-radius:999px;padding:7px 14px}
  .ezv-panel button.main{background:#f57c1f;color:#1a0d02;border-color:#f57c1f;font-weight:700}
  .ezv-panel button.danger{border-color:rgba(255,90,90,.5);color:#ff9b9b}
  .ezv-panel .ezv-pics{display:flex;flex-wrap:wrap;gap:10px}
  .ezv-panel .ezv-pic{position:relative;width:132px;display:grid;gap:4px;font-size:.8em}
  .ezv-panel .ezv-pic .img{height:84px;border-radius:8px;background:#0006 center/cover no-repeat;border:1px solid rgba(255,255,255,.15)}
  .ezv-panel .ezv-pic.logo .img{background-size:contain}
  .ezv-panel .ezv-pic .acts{display:flex;gap:4px}
  .ezv-panel .ezv-pic .acts button{padding:2px 8px;font-size:.9em}
  .ezv-panel .ezv-add{width:132px;height:84px;border-radius:8px;border:1px dashed rgba(255,255,255,.35);display:grid;place-items:center;cursor:pointer;text-align:center;font-size:.85em;opacity:.85}
  .ezv-panel .ezv-msg{font-size:.9em;color:#ffb36b;min-height:1.2em}
  .ezv-panel .ezv-preview{border-radius:10px;overflow:hidden;aspect-ratio:16/9;max-width:420px;position:relative;background:#111 center/cover;border:1px solid rgba(255,255,255,.15)}
  .ezv-panel .ezv-preview .pv-shade{position:absolute;inset:0;background:linear-gradient(180deg,rgba(0,0,0,.3),rgba(0,0,0,.75))}
  .ezv-panel .ezv-preview .pv-name{position:absolute;left:0;right:0;top:22%;text-align:center;color:#fff;font-weight:800;font-size:1.5em;text-shadow:0 2px 10px #000}
  .ezv-panel .ezv-preview .pv-name small{display:block;font-size:.45em;letter-spacing:.2em;text-transform:uppercase;opacity:.85}
  .ezv-panel .ezv-preview .pv-logo{position:absolute;left:4%;top:5%;height:16%}
  .ezv-panel .ezv-preview .pv-pow{position:absolute;right:3%;bottom:3%;font-size:.62em;color:#fffb}
  .ezv-panel .ezv-switch{display:flex;align-items:center;gap:10px;font-weight:700}
  .ezv-panel .ezv-switch input{width:20px;height:20px;accent-color:#f57c1f}
  .ezv-panel .ezv-note{font-size:.85em;opacity:.7}
  `;

  async function post(path, body, query) {
    const url = path + (query ? '?' + new URLSearchParams(query) : '');
    const r = await fetch(url, { method: 'POST', body: body instanceof Blob ? body : JSON.stringify(body || {}) });
    return r.json();
  }

  /* The EZTiger apps on this PC sharing the venues (each says so in apps.json when it opens). */
  const APP_NAMES = { karaoke: 'EZTiger Pro Karaoke', bingo: 'EZTiger Music Bingo', quiz: 'EZTiger Games' };
  function appsHtml(apps) {
    const found = Object.fromEntries(apps.map(a => [a.key, a]));
    const when = s => {
      const t = Date.parse(s || '');
      if (!t) return '';
      const d = Math.floor((Date.now() - t) / 864e5);
      return d <= 0 ? ' (used today)' : d === 1 ? ' (used yesterday)' : ` (used ${d} days ago)`;
    };
    const rows = Object.entries(APP_NAMES).map(([k, n]) => found[k]
      ? `<li data-app="${k}">✅ ${esc(n)}: on this PC, sharing these venues${esc(when(found[k].seen))}</li>`
      : `<li data-app="${k}" style="opacity:.6">➖ ${esc(n)}: not on this PC. It picks these venues up by itself if added later.</li>`).join('');
    return `<div class="ezv-note ezv-apps"><b>EZTiger apps on this PC</b><ul style="margin:4px 0 0;padding-left:18px">${rows}</ul></div>`;
  }

  function panel(root) {
    css('ezv-panel-css', PANEL_CSS);
    root.classList.add('ezv-panel');
    let st = null, cur = null, msg = '';
    const say = t => { msg = t || ''; const m = root.querySelector('.ezv-msg'); if (m) m.textContent = msg; };

    async function load(selectId) {
      st = await (await fetch('/venue/state.json', { cache: 'no-store' })).json();
      const want = selectId ?? (cur && cur.id) ?? st.active.venue;
      cur = st.venues.find(v => v.id === want) || st.venues[0] || null;
      render();
    }
    const img = (v, f) => `/venue/img/${encodeURIComponent(v.id)}/${encodeURIComponent(f)}?t=${Date.now()}`;

    function render() {
      const a = st.active;
      const opts = st.venues.map(v => `<option value="${esc(v.id)}" ${cur && v.id === cur.id ? 'selected' : ''}>${esc(v.name)}</option>`).join('');
      root.innerHTML = `
        <label class="ezv-switch"><input type="checkbox" id="ezv-on" ${a.on ? 'checked' : ''} ${st.venues.length ? '' : 'disabled'}>
          Show venue branding on screens, phones and printouts</label>
        <div class="ezv-row">
          <label style="flex:1 1 220px">Venue
            <select id="ezv-pick">${opts || '<option value="">No venues yet</option>'}</select></label>
          <button type="button" id="ezv-new">＋ New venue</button>
        </div>
        ${a.on && a.venue ? `<p class="ezv-note">Showing <b>${esc((st.venues.find(v => v.id === a.venue) || {}).name || a.venue)}</b> in every EZTiger app on this laptop.</p>` : ''}
        ${cur ? editor(cur) : `<p class="ezv-note">Add a venue to put its name, logo and photos on the audience screen, phone pages and printouts.</p>`}
        <p class="ezv-msg">${esc(msg)}</p>
        <p class="ezv-note">Venues are kept in ${esc(st.folder)}. EZTiger Pro Karaoke, Music Bingo and EZTiger Games all use them.</p>
        ${appsHtml(st.apps || [])}`;
      wire();
    }

    function editor(v) {
      const photo = v.photos[0] ? img(v, v.photos[0]) : '';
      return `
        <div class="ezv-row">
          <label style="flex:2 1 220px">Venue name <input type="text" id="ezv-name" maxlength="60" value="${esc(v.name)}"></label>
          <label style="flex:3 1 260px">Line under the name (optional) <input type="text" id="ezv-tag" maxlength="90" value="${esc(v.tagline)}" placeholder="e.g. Poolside Bar · every night from 8.30pm"></label>
          <label>Colour <input type="color" id="ezv-col" value="${esc(v.colour)}"></label>
          <button type="button" class="main" id="ezv-save">Save</button>
        </div>
        <div class="ezv-row" style="align-items:flex-start">
          <div style="display:grid;gap:6px"><b>Logo</b>
            <div class="ezv-pics">${v.logo
              ? `<div class="ezv-pic logo"><div class="img" style="background-image:url('${img(v, v.logo)}')"></div><div class="acts"><button type="button" data-rm="${esc(v.logo)}">Remove</button></div></div>`
              : `<label class="ezv-add">＋ Add logo<input type="file" accept="image/*" data-up="logo" hidden></label>`}</div></div>
          <div style="display:grid;gap:6px"><b>Photos (up to 3)</b>
            <div class="ezv-pics">${v.photos.map((p, i) => `
              <div class="ezv-pic"><div class="img" style="background-image:url('${img(v, p)}')"></div>
                <div class="acts">${i ? `<button type="button" data-mv="${esc(p)}" data-step="-1" title="Show earlier">◀</button>` : ''}${i < v.photos.length - 1 ? `<button type="button" data-mv="${esc(p)}" data-step="1" title="Show later">▶</button>` : ''}<button type="button" data-rm="${esc(p)}">Remove</button></div></div>`).join('')}
              ${v.photos.length < 3 ? `<label class="ezv-add">＋ Add photo<input type="file" accept="image/*" data-up="photo" multiple hidden></label>` : ''}</div></div>
        </div>
        <div style="display:grid;gap:6px"><b>Preview of the welcome screen</b>
          <div class="ezv-preview" style="${photo ? `background-image:url('${photo}')` : `background:${esc(v.colour)}`}">
            <div class="pv-shade"></div>
            ${v.logo ? `<img class="pv-logo" src="${img(v, v.logo)}" alt="">` : ''}
            <div class="pv-name"><small>Welcome to</small>${esc(v.name)}</div>
            <div class="pv-pow">Powered by EZTiger Entertainments</div>
          </div></div>
        <div class="ezv-row"><button type="button" class="danger" id="ezv-del">Delete this venue</button></div>`;
    }

    function wire() {
      const $ = s => root.querySelector(s);
      $('#ezv-pick').onchange = e => { cur = st.venues.find(v => v.id === e.target.value) || null; say(''); render();
        if (st.active.on) post('/venue/activate', { id: cur.id, on: true }).then(() => load(cur.id)); };
      $('#ezv-on').onchange = async e => {
        const res = await post('/venue/activate', { id: cur ? cur.id : '', on: e.target.checked });
        say(res.ok ? (e.target.checked ? 'Venue branding is on.' : 'Venue branding is off. Screens show EZTiger again.') : res.error);
        load();
      };
      $('#ezv-new').onclick = async () => {
        let n = 1, name;
        do { name = 'New venue' + (n > 1 ? ' ' + n : ''); n++; } while (st.venues.some(v => v.id === name));
        const res = await post('/venue/save', { name, colour: '#0c6f8a' });
        if (!res.ok) return say(res.error);
        say('Type the venue name, then Save. Add a logo and up to three photos.');
        await load(res.venue.id);
        root.querySelector('#ezv-name')?.select();
      };
      if (!cur) return;
      $('#ezv-save').onclick = async () => {
        const res = await post('/venue/save', { id: cur.id, name: $('#ezv-name').value, tagline: $('#ezv-tag').value, colour: $('#ezv-col').value });
        say(res.ok ? 'Saved.' : res.error);
        if (res.ok) load(res.venue.id);
      };
      $('#ezv-del').onclick = async e => {
        if (e.target.dataset.sure !== '1') { e.target.dataset.sure = '1'; e.target.textContent = `Click again to delete ${cur.name} and its pictures`; return; }
        await post('/venue/delete', { id: cur.id }); cur = null; say('Venue deleted.'); load('');
      };
      root.querySelectorAll('[data-up]').forEach(inp => inp.onchange = async () => {
        for (const f of [...inp.files].slice(0, 3)) {
          say(`Adding ${f.name}…`);
          const res = await post('/venue/upload', f, { id: cur.id, kind: inp.dataset.up, name: f.name });
          if (!res.ok) { say(res.error); break; }
          say('Added.');
        }
        load(cur.id);
      });
      root.querySelectorAll('[data-rm]').forEach(b => b.onclick = async () => { await post('/venue/remove-image', { id: cur.id, file: b.dataset.rm }); say('Removed.'); load(cur.id); });
      root.querySelectorAll('[data-mv]').forEach(b => b.onclick = async () => { await post('/venue/move-photo', { id: cur.id, file: b.dataset.mv, step: +b.dataset.step }); load(cur.id); });
    }

    load().catch(e => { root.textContent = 'Venue branding is not available: ' + e.message; });
  }

  // ---------------------------------------------------------------- promos between acts
  /* Food, drink and activity slides shown on the public screen between acts. Text slides are drawn here (so the
     words are always crisp); picture slides are the venue's own posters and photos. Slides are designed on a
     1920×1080 stage that is scaled to fit any screen. */
  const PROMO_THEMES = {
    cocktails: { name: 'Cocktails & drinks', bg: 'radial-gradient(80% 90% at 30% 20%,#ff5fa2,#7b2cbf 60%,#240046)' },
    food:      { name: 'Food',               bg: 'radial-gradient(80% 90% at 70% 20%,#ffb347,#e2521d 55%,#5a1a07)' },
    activity:  { name: 'Activities',         bg: 'radial-gradient(80% 90% at 30% 20%,#55e6ff,#0077b6 55%,#03045e)' },
    pints:     { name: 'Beer & pints',       bg: 'radial-gradient(80% 90% at 60% 30%,#ffd166,#d48b00 55%,#3d2600)' },
    tiger:     { name: 'EZTiger night',      bg: 'radial-gradient(80% 90% at 50% 25%,#ff9a3d,#c4560b 45%,#1a0d02)' },
  };
  const PROMO_CSS = `
  .ezp-stage{position:absolute;left:0;top:0;width:1920px;height:1080px;transform-origin:0 0;overflow:hidden;background:#000}
  .ezp-text{position:absolute;inset:0;display:grid;place-content:center;justify-items:center;text-align:center;gap:22px;padding:80px 120px;color:#fff;
    font-family:"Segoe UI",system-ui,sans-serif}
  .ezp-text i{font:italic 400 110px/1 "Brush Script MT","Segoe Script",cursive;color:#ffe08a;text-shadow:0 4px 20px rgba(0,0,0,.35)}
  .ezp-text b{font:italic 900 150px/1.02 "Segoe UI Black","Segoe UI",system-ui,sans-serif;letter-spacing:-.01em;text-shadow:0 8px 34px rgba(0,0,0,.35);max-width:1700px}
  .ezp-text span{font:700 54px/1.2 "Segoe UI",system-ui,sans-serif;letter-spacing:.08em;text-transform:uppercase;opacity:.95}
  .ezp-img{position:absolute;inset:0}
  .ezp-img .blur{position:absolute;inset:-40px;background:center/cover;filter:blur(36px) brightness(.55)}
  .ezp-img img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain}
  .ezp-overlay{position:fixed;inset:0;z-index:39;background:#000;opacity:0;pointer-events:none;transition:opacity .8s}
  .ezp-overlay.show{opacity:1}
  .ezp-overlay .ezp-slide{position:absolute;inset:0;opacity:0;transition:opacity .9s}
  .ezp-overlay .ezp-slide.on{opacity:1}
  `;
  function promoSlideHtml(s) {
    if (s.kind === 'image') return `<div class="ezp-img"><div class="blur" style="background-image:url('${esc(s.url)}')"></div><img src="${esc(s.url)}" alt=""></div>`;
    const th = PROMO_THEMES[s.theme] || PROMO_THEMES.cocktails;
    return `<div class="ezp-text" style="background:${th.bg}">${s.top ? `<i>${esc(s.top)}</i>` : ''}${s.main ? `<b>${esc(s.main)}</b>` : ''}${s.detail ? `<span>${esc(s.detail)}</span>` : ''}</div>`;
  }
  async function getPromos() {
    try { return await (await fetch('/venue/promos.json', { cache: 'no-store' })).json(); } catch (e) { return null; }
  }

  /* opts: { when: () => boolean   — true while the app is between acts (promos may play)
             force: () => boolean  — true while the host has pressed "Promos now" (fill the screen)
             onChange: (showing) => {} }
     Between acts the slides take turns with the app's own screen (slide, then the app's screen, then the next
     slide), or fill the screen, as chosen in the host's Promos panel. */
  function promoShow(opts = {}) {
    css('ezp-css', PROMO_CSS);
    const ov = document.createElement('div');
    ov.className = 'ezp-overlay';
    ov.innerHTML = '<div class="ezp-stage"></div>';
    document.body.appendChild(ov);
    const stage = ov.firstChild;
    let data = null, key = '', idx = -1, phase = 'off', until = 0, showing = false;
    const fit = () => { const k = Math.min(innerWidth / 1920, innerHeight / 1080);
      stage.style.transform = `translate(${(innerWidth - 1920 * k) / 2}px,${(innerHeight - 1080 * k) / 2}px) scale(${k})`; };
    fit(); addEventListener('resize', fit);
    const slides = () => (data && data.on ? data.slides.filter(s => s.on) : []);
    async function refresh() {
      data = await getPromos();
      const k = JSON.stringify(slides());
      if (k !== key) {
        key = k;
        stage.innerHTML = slides().map(s => `<div class="ezp-slide">${promoSlideHtml(s)}</div>`).join('');
        idx = -1; if (showing) next();
      }
    }
    function set(on) {
      if (on === showing) return;
      showing = on; ov.classList.toggle('show', on);
      if (opts.onChange) try { opts.onChange(on); } catch (e) {}
    }
    function next() {
      const els = stage.children; if (!els.length) return;
      [...els].forEach(e => e.classList.remove('on'));
      idx = (idx + 1) % els.length; els[idx].classList.add('on');
    }
    function tick() {
      const list = slides(), force = !!(opts.force && opts.force()), between = !!(opts.when && opts.when());
      if (!list.length || (!force && !between)) { phase = 'off'; set(false); return; }
      const now = Date.now(), secs = (data.seconds || 8) * 1000, gap = (data.gap || 12) * 1000;
      const full = force || data.mix === 'full';
      if (phase === 'off') {                       // just became between-acts: in turns mode, let the app's screen show first
        phase = full ? 'slide' : 'gap'; until = now + (full ? secs : Math.min(gap, 6000));
        if (full) { next(); set(true); } else set(false);
        return;
      }
      if (full && phase === 'gap') { phase = 'slide'; until = now + secs; next(); set(true); return; }
      if (now < until) return;
      if (phase === 'slide' && !full) { phase = 'gap'; until = now + gap; set(false); }
      else { phase = 'slide'; until = now + secs; next(); set(true); }
    }
    refresh(); setInterval(refresh, 10000); setInterval(tick, 250);
    return { refresh, get showing() { return showing; } };
  }

  /* The ticker tape set in EZTiger Home / EZTiger Bar (PIN-protected and logged there): a strip scrolling across
     the bottom of the big screen, over everything. Shown only while it is switched on with live messages.
     opts: { bottom: '0px', onChange: (showing) => {} }. While it shows, <body> has the class "ez-ticking". */
  const TICK_CSS = `
  .ezt-tick{position:fixed;left:0;right:0;bottom:0;z-index:2147483000;height:7.5vh;display:flex;align-items:stretch;transform:translateY(105%);
    transition:transform .8s cubic-bezier(.2,.9,.2,1);background:linear-gradient(180deg,rgba(26,13,6,.94),rgba(12,6,3,.97));
    border-top:.35vh solid #f57c1f;box-shadow:0 -1vh 3vh rgba(0,0,0,.5);pointer-events:none}
  .ezt-tick.show{transform:none}
  .ezt-lbl{flex:none;display:grid;place-items:center;padding:0 3.4vw 0 2.2vw;font:italic 900 3vh "Segoe UI Black","Segoe UI",sans-serif;
    letter-spacing:.1em;color:#1a0d02;background:linear-gradient(180deg,#ffb35c,#f57c1f);clip-path:polygon(0 0,100% 0,88% 100%,0 100%)}
  .ezt-run{flex:1;overflow:hidden;position:relative}
  .ezt-track{position:absolute;top:0;bottom:0;left:0;display:flex;align-items:center;white-space:nowrap;will-change:transform;
    font:700 4vh "Segoe UI",sans-serif;color:#fff7e8}
  .ezt-track span{padding:0 3vw}
  .ezt-track i{font-style:normal;color:#e8b34a}
  `;
  function ticker(opts = {}) {
    css('ezt-css', TICK_CSS);
    const el = document.createElement('div');
    el.className = 'ezt-tick'; el.setAttribute('aria-live', 'polite');
    if (opts.bottom) el.style.bottom = opts.bottom;
    el.innerHTML = '<span class="ezt-lbl">★ NEWS ★</span><div class="ezt-run"><div class="ezt-track"></div></div>';
    document.body.appendChild(el);
    const tr = el.querySelector('.ezt-track');
    const esc = s => String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
    let t = null, key = '', x = 0, w = 0, last = performance.now(), showing = false;
    function render() {
      const on = !!t && (!opts.when || !!opts.when());     // opts.when: only at the times the app allows (intervals)
      document.body.classList.toggle('ez-ticking', on); el.classList.toggle('show', on);
      if (on !== showing) { showing = on; if (opts.onChange) try { opts.onChange(on); } catch (e) {} }
      if (!on) { key = ''; return; }
      const k = JSON.stringify(t.items);
      if (k === key) return;
      key = k;
      const one = t.items.map(s => `<span>${esc(s)}</span><i>★</i>`).join('');
      tr.innerHTML = one; w = tr.scrollWidth || 1;
      tr.innerHTML = one.repeat(Math.max(2, Math.ceil(tr.parentNode.clientWidth / w) + 1));   // loops with no gap
      if (x < -w) x = 0;
    }
    async function refresh() {
      try { t = (await (await fetch('/venue/ticker.json', { cache: 'no-store' })).json()).ticker || null; } catch (e) { return; }
      render();
    }
    (function loop(now) {
      const dt = Math.min(.1, (now - last) / 1000); last = now;
      if (t && w) {
        x -= innerHeight * ({ slow: .08, normal: .13, fast: .2 }[t.speed] || .13) * dt;   // speed scales with the screen
        if (x <= -w) x += w;
        tr.style.transform = `translateX(${x}px)`;
      }
      requestAnimationFrame(loop);
    })(performance.now());
    refresh(); setInterval(refresh, 4000); if (opts.when) setInterval(render, 400);
    return { refresh, get showing() { return showing; } };
  }

  /* The host's Promos manager: switch promos on, pick timings, add pictures and text slides, order them. */
  const PROMO_PANEL_CSS = `
  .ezp-panel .ezp-grid{display:flex;flex-wrap:wrap;gap:12px}
  .ezp-panel .ezp-card{width:200px;display:grid;gap:6px;font-size:.82em}
  .ezp-panel .ezp-card.off .ezp-thumb{opacity:.35}
  .ezp-panel .ezp-thumb{position:relative;width:200px;height:112.5px;border-radius:8px;overflow:hidden;border:1px solid rgba(255,255,255,.18);background:#000}
  .ezp-panel .ezp-thumb .ezp-stage{transform:scale(.1041667)}
  .ezp-panel .ezp-card .acts{display:flex;flex-wrap:wrap;gap:4px}
  .ezp-panel .ezp-card .acts button{padding:2px 8px;font-size:.9em}
  .ezp-panel .ezp-form{display:grid;gap:10px;padding:14px;border:1px dashed rgba(255,255,255,.3);border-radius:12px}
  .ezp-panel .ezp-themes{display:flex;flex-wrap:wrap;gap:8px}
  .ezp-panel .ezp-themes button{border-radius:8px;padding:8px 12px;color:#fff;border:2px solid transparent}
  .ezp-panel .ezp-themes button.sel{border-color:#fff}
  .ezp-panel .ezp-big{position:relative;width:min(480px,100%);aspect-ratio:16/9;border-radius:10px;overflow:hidden;border:1px solid rgba(255,255,255,.18)}
  .ezp-panel select{width:auto}
  `;
  function promoPanel(root) {
    css('ezv-panel-css', PANEL_CSS); css('ezp-css', PROMO_CSS); css('ezp-panel-css', PROMO_PANEL_CSS);
    root.classList.add('ezv-panel', 'ezp-panel');
    let p = null, editing = null, msg = '';
    const say = t => { msg = t || ''; const m = root.querySelector('.ezv-msg'); if (m) m.textContent = msg; };
    const uid = () => 't' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
    async function load() { p = await (await fetch('/venue/promos.json', { cache: 'no-store' })).json(); render(); }
    async function save() {
      const res = await post('/venue/promos/save', { on: p.on, seconds: p.seconds, gap: p.gap, mix: p.mix, slides: p.slides });
      if (res.ok) { p = res.promos; render(); } else say(res.error || 'Could not save.');
    }
    const thumb = (s, big) => `<div class="${big ? 'ezp-big' : 'ezp-thumb'}"><div class="ezp-stage" style="${big ? 'transform:scale(.25)' : ''}">${promoSlideHtml(s)}</div></div>`;
    const opt = (v, cur, label) => `<option value="${v}" ${String(v) === String(cur) ? 'selected' : ''}>${label}</option>`;
    function render() {
      const whose = p.venueName ? `for <b>${esc(p.venueName)}</b>` : 'for every night (choose a venue in Venue branding to give each venue its own)';
      root.innerHTML = `
        <label class="ezv-switch"><input type="checkbox" id="ezp-on" ${p.on ? 'checked' : ''}> Show promos on the big screen between acts</label>
        <p class="ezv-note">Promos ${whose}. EZTiger Pro Karaoke, Music Bingo and EZTiger Games all show the same slides.</p>
        <div class="ezv-row">
          <label>Each slide shows for <select id="ezp-secs">${[5, 8, 10, 15, 20, 30].map(n => opt(n, p.seconds, n + ' seconds')).join('')}</select></label>
          <label>Between acts <select id="ezp-mix">${opt('turns', p.mix, 'take turns with the game screen')}${opt('full', p.mix, 'fill the screen')}</select></label>
          ${p.mix === 'turns' ? `<label>Game screen shows for <select id="ezp-gap">${[6, 8, 12, 20, 30, 60].map(n => opt(n, p.gap, n + ' seconds')).join('')}</select></label>` : ''}
        </div>
        <div class="ezp-grid">${p.slides.map((s, i) => `
          <div class="ezp-card ${s.on ? '' : 'off'}">${thumb(s)}
            <div class="acts">
              ${i ? `<button type="button" data-mv="${i}" data-step="-1" title="Earlier">◀</button>` : ''}${i < p.slides.length - 1 ? `<button type="button" data-mv="${i}" data-step="1" title="Later">▶</button>` : ''}
              <button type="button" data-tog="${i}">${s.on ? 'Hide' : 'Show'}</button>
              ${s.kind === 'text' ? `<button type="button" data-ed="${i}">Edit</button>` : ''}
              <button type="button" data-rm="${esc(s.id)}">Remove</button></div></div>`).join('') || '<p class="ezv-note">No slides yet. Add your offers below.</p>'}</div>
        <div class="ezv-row">
          <button type="button" class="main" id="ezp-new">＋ Text slide</button>
          <label class="ezv-add" style="width:auto;height:auto;padding:8px 14px;border-radius:999px">＋ Picture or poster<input type="file" accept="image/*" id="ezp-up" multiple hidden></label>
        </div>
        ${editing ? form(editing) : ''}
        <p class="ezv-msg">${esc(msg)}</p>`;
      wire();
    }
    function form(s) {
      return `<div class="ezp-form">
        <b>${p.slides.some(x => x.id === s.id) ? 'Edit text slide' : 'New text slide'}</b>
        <div class="ezv-row">
          <label>Small line (script) <input type="text" id="ezp-top" maxlength="40" value="${esc(s.top)}" placeholder="Happy Hour"></label>
          <label>Big line <input type="text" id="ezp-main" maxlength="48" value="${esc(s.main)}" placeholder="2 for 1 Cocktails"></label>
          <label>Details <input type="text" id="ezp-detail" maxlength="70" value="${esc(s.detail)}" placeholder="Every day 5–7pm at the pool bar"></label>
        </div>
        <div class="ezp-themes">${Object.entries(PROMO_THEMES).map(([k, t]) => `<button type="button" data-th="${k}" class="${s.theme === k ? 'sel' : ''}" style="background:${t.bg}">${esc(t.name)}</button>`).join('')}</div>
        <div id="ezp-prev">${thumb(s, true)}</div>
        <div class="ezv-row"><button type="button" class="main" id="ezp-keep">Save slide</button><button type="button" id="ezp-cancel">Cancel</button></div></div>`;
    }
    function wire() {
      const $ = s => root.querySelector(s);
      $('#ezp-on').onchange = e => { p.on = e.target.checked; save(); say(p.on ? 'Promos are on.' : 'Promos are off.'); };
      $('#ezp-secs').onchange = e => { p.seconds = +e.target.value; save(); };
      $('#ezp-mix').onchange = e => { p.mix = e.target.value; save(); };
      if ($('#ezp-gap')) $('#ezp-gap').onchange = e => { p.gap = +e.target.value; save(); };
      $('#ezp-new').onclick = () => { editing = { id: uid(), kind: 'text', on: true, top: '', main: '', detail: '', theme: 'cocktails' }; render(); $('#ezp-top').focus(); };
      $('#ezp-up').onchange = async e => {
        for (const f of [...e.target.files]) {
          say(`Adding ${f.name}…`);
          const res = await post('/venue/promos/upload', f, { name: f.name });
          if (!res.ok) { say(res.error); break; }
          p = res.promos; say('Added.');
        }
        render();
      };
      root.querySelectorAll('[data-mv]').forEach(b => b.onclick = () => { const i = +b.dataset.mv, j = i + +b.dataset.step;
        [p.slides[i], p.slides[j]] = [p.slides[j], p.slides[i]]; save(); });
      root.querySelectorAll('[data-tog]').forEach(b => b.onclick = () => { const s = p.slides[+b.dataset.tog]; s.on = !s.on; save(); });
      root.querySelectorAll('[data-ed]').forEach(b => b.onclick = () => { editing = { ...p.slides[+b.dataset.ed] }; render(); });
      root.querySelectorAll('[data-rm]').forEach(b => b.onclick = async () => { const res = await post('/venue/promos/remove', { id: b.dataset.rm }); if (res.ok) { p = res.promos; say('Removed.'); render(); } });
      if (!editing) return;
      const live = () => { editing.top = $('#ezp-top').value; editing.main = $('#ezp-main').value; editing.detail = $('#ezp-detail').value;
        $('#ezp-prev').innerHTML = thumb(editing, true); };
      ['#ezp-top', '#ezp-main', '#ezp-detail'].forEach(id => $(id).oninput = live);
      root.querySelectorAll('[data-th]').forEach(b => b.onclick = () => { live(); editing.theme = b.dataset.th; render(); });
      $('#ezp-cancel').onclick = () => { editing = null; render(); };
      $('#ezp-keep').onclick = () => {
        live();
        if (!(editing.top || editing.main || editing.detail)) return say('Type at least one line.');
        const i = p.slides.findIndex(x => x.id === editing.id);
        if (i >= 0) p.slides[i] = editing; else p.slides.push(editing);
        editing = null; say('Slide saved.'); save();
      };
    }
    load().catch(e => { root.textContent = 'Promos are not available: ' + e.message; });
  }

  /* The interval check: before an interval's adverts reach the big screen, the host sees every promo slide and
     ticker message that will run, hides any that are wrong for tonight, then starts the interval.
     opts: { title, what, go } -> Promise<boolean> (true = start the interval). */
  const CHECK_CSS = `
  .ezi-back{position:fixed;inset:0;z-index:2147483500;background:rgba(0,0,0,.72);display:grid;place-items:center;padding:3vh 3vw}
  .ezi-box{width:min(980px,100%);max-height:94vh;overflow:auto;background:#17110d;color:#fff7e8;border:2px solid #f57c1f;border-radius:16px;
    padding:22px 26px;box-shadow:0 30px 80px rgba(0,0,0,.6);font:15px "Segoe UI",sans-serif;display:grid;gap:14px}
  .ezi-box h2{margin:0;font:italic 900 26px "Segoe UI Black","Segoe UI",sans-serif;color:#ffb35c}
  .ezi-box h3{margin:6px 0 0;font-size:16px;color:#e8b34a;letter-spacing:.04em;text-transform:uppercase}
  .ezi-box p{margin:0;color:#d9cbb8}
  .ezi-grid{display:flex;flex-wrap:wrap;gap:12px}
  .ezi-card{width:210px;display:grid;gap:6px;cursor:pointer;font-size:13px}
  .ezi-card .ezp-thumb{position:relative;width:210px;height:118px;border-radius:8px;overflow:hidden;border:2px solid #3fbf6f;background:#000}
  .ezi-card .ezp-thumb .ezp-stage{transform:scale(.109375)}
  .ezi-card.off .ezp-thumb{border-color:#555;opacity:.35}
  .ezi-card label{display:flex;gap:8px;align-items:center;cursor:pointer}
  .ezi-tick{display:grid;gap:6px;margin:0;padding:0;list-style:none}
  .ezi-tick li{padding:8px 12px;border-radius:8px;background:rgba(255,255,255,.06)}
  .ezi-warn{padding:10px 14px;border-radius:10px;background:rgba(245,124,31,.15);border:1px solid rgba(245,124,31,.5)}
  .ezi-row{display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:flex-end;position:sticky;bottom:-22px;padding:12px 0 2px;background:#17110d}
  .ezi-row button{font:700 16px "Segoe UI",sans-serif;padding:12px 22px;border-radius:999px;border:1px solid #6b5a4a;background:#2a211b;color:#fff7e8;cursor:pointer}
  .ezi-row button.go{background:linear-gradient(180deg,#ffb35c,#f57c1f);color:#1a0d02;border:0}
  `;
  function intervalCheck(opts = {}) {
    css('ezp-css', PROMO_CSS); css('ezi-css', CHECK_CSS);
    return new Promise(resolve => {
      const back = document.createElement('div');
      back.className = 'ezi-back'; back.setAttribute('role', 'dialog'); back.setAttribute('aria-modal', 'true');
      back.innerHTML = '<div class="ezi-box"><p>Loading tonight\'s adverts…</p></div>';
      document.body.appendChild(back);
      const box = back.firstChild;
      let p = null, t = null;
      const done = ok => { back.remove(); removeEventListener('keydown', key); resolve(ok); };
      const key = e => { if (e.key === 'Escape') done(false); };
      addEventListener('keydown', key);
      const save = async () => { const r = await post('/venue/promos/save', { on: p.on, seconds: p.seconds, gap: p.gap, mix: p.mix, slides: p.slides }); if (r.ok) p = r.promos; draw(); };
      function draw() {
        const shown = p.slides.filter(s => s.on).length;
        box.innerHTML = `
          <h2>${esc(opts.title || 'Interval: check the adverts')}</h2>
          <p>${esc(opts.what || 'These go on the big screen during the interval. Untick anything that is wrong for tonight, then start the interval.')}</p>
          ${p.on ? '' : `<p class="ezi-warn">Promo slides are switched off. <label><input type="checkbox" id="ezi-on"> Switch them on for the interval</label></p>`}
          <h3>Slideshow (${shown} of ${p.slides.length} showing)${p.venueName ? ' for ' + esc(p.venueName) : ''}</h3>
          <div class="ezi-grid">${p.slides.map((s, i) => `
            <div class="ezi-card ${s.on ? '' : 'off'}" data-i="${i}">
              <div class="ezp-thumb"><div class="ezp-stage">${promoSlideHtml(s)}</div></div>
              <label><input type="checkbox" ${s.on ? 'checked' : ''} data-i="${i}"> ${s.on ? 'Show' : 'Hidden'}${s.main ? ': ' + esc(s.main) : ''}</label></div>`).join('')
            || '<p>No promo slides yet. Add them in the Promos panel or EZTiger Home.</p>'}</div>
          <h3>Ticker tape</h3>
          ${t && t.items.length ? `<ul class="ezi-tick">${t.items.map(x => `<li>${esc(x)}</li>`).join('')}</ul>
            <p>Ticker messages are changed in EZTiger Home or EZTiger Bar (with a PIN).</p>` : '<p>No ticker messages on at the moment.</p>'}
          <div class="ezi-row"><button type="button" data-no>Not now</button><button type="button" class="go" data-go>${esc(opts.go || '▶ Start the interval')}</button></div>`;
        box.querySelectorAll('input[data-i]').forEach(c => c.onchange = () => { p.slides[+c.dataset.i].on = c.checked; save(); });
        const on = box.querySelector('#ezi-on'); if (on) on.onchange = () => { p.on = on.checked; save(); };
        box.querySelector('[data-no]').onclick = () => done(false);
        box.querySelector('[data-go]').onclick = () => done(true);
        box.querySelector('[data-go]').focus();
      }
      Promise.all([
        fetch('/venue/promos.json', { cache: 'no-store' }).then(r => r.json()),
        fetch('/venue/ticker.json', { cache: 'no-store' }).then(r => r.json()).catch(() => ({})),
      ]).then(([a, b]) => { p = a; t = (b && b.ticker) || null; draw(); })
        .catch(() => { box.innerHTML = '<p>The adverts could not be loaded.</p><div class="ezi-row"><button type="button" class="go" data-go>Start the interval anyway</button><button type="button" data-no>Not now</button></div>';
          box.querySelector('[data-go]').onclick = () => done(true); box.querySelector('[data-no]').onclick = () => done(false); });
    });
  }

  window.EZVenue = { get, watch, applyScreen, badgeHtml, brand, panel, promoPanel, promoShow, promoSlideHtml, ticker, intervalCheck, get current() { return last; } };
})();
