// agent-playbook overview page: progressive enhancement only.
// Classic script, zero dependencies. Without JS the page still reads cleanly.
(function () {
  var reducedMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ── 1. Header border + scroll-spy ────────────────────────────────────
  var nav = document.querySelector('.nav');
  var navLinks = Array.prototype.slice.call(document.querySelectorAll('.nav__links a[href^="#"]'));
  var sections = navLinks.map(function (a) {
    return document.querySelector(a.getAttribute('href'));
  }).filter(Boolean);

  function updateScroll() {
    var y = window.scrollY || 0;
    if (nav) nav.classList.toggle('is-scrolled', y > 10);
    var current = null;
    var offset = (nav ? nav.offsetHeight : 72) + 80;
    for (var i = 0; i < sections.length; i++) {
      if (sections[i].getBoundingClientRect().top <= offset) current = sections[i].id;
    }
    navLinks.forEach(function (a) {
      var active = current && a.getAttribute('href') === '#' + current;
      if (active) a.setAttribute('aria-current', 'location');
      else a.removeAttribute('aria-current');
    });
  }
  window.addEventListener('scroll', updateScroll, { passive: true });
  updateScroll();

  // ── 2. One-shot subtle scroll reveals ────────────────────────────────
  if (!reducedMotion && 'IntersectionObserver' in window) {
    document.documentElement.classList.add('js-reveal');
    var revEls = document.querySelectorAll('[data-reveal]');
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (e.isIntersecting) {
          e.target.classList.add('is-visible');
          io.unobserve(e.target);
        }
      });
    }, { threshold: 0.08, rootMargin: '0px 0px -40px 0px' });
    revEls.forEach(function (el) { io.observe(el); });
  }

  // ── 3. Skills role filter ────────────────────────────────────────────
  var filterBtns = Array.prototype.slice.call(document.querySelectorAll('[data-skill-filter]'));
  var skillCards = Array.prototype.slice.call(document.querySelectorAll('[data-skill-role]'));
  var skillCount = document.querySelector('[data-skill-count]');
  filterBtns.forEach(function (btn) {
    btn.addEventListener('click', function () {
      var filter = btn.getAttribute('data-skill-filter');
      filterBtns.forEach(function (b) { b.setAttribute('aria-pressed', String(b === btn)); });
      var shown = 0;
      skillCards.forEach(function (card) {
        var roles = (card.getAttribute('data-skill-role') || '').split(' ');
        var match = filter === 'all' || roles.indexOf(filter) !== -1;
        card.classList.toggle('is-hidden', !match);
        if (match) shown++;
      });
      if (skillCount) skillCount.textContent = shown + ' of ' + skillCards.length + ' skills shown';
    });
  });

  // ── 4. Quickstart prompt tabs ────────────────────────────────────────
  function wireTabs(tabAttr, panelAttr) {
    var tabs = Array.prototype.slice.call(document.querySelectorAll('[' + tabAttr + ']'));
    var panels = Array.prototype.slice.call(document.querySelectorAll('[' + panelAttr + ']'));
    tabs.forEach(function (tab) {
      tab.addEventListener('click', function () {
        var id = tab.getAttribute(tabAttr);
        tabs.forEach(function (t) { t.setAttribute('aria-selected', String(t === tab)); });
        panels.forEach(function (p) { p.hidden = p.getAttribute(panelAttr) !== id; });
      });
    });
  }
  wireTabs('data-prompt-tab', 'data-prompt-panel');

  // ── 5. Copy-to-clipboard on all code blocks ──────────────────────────
  document.querySelectorAll('[data-copy]').forEach(function (btn) {
    var resetTimer = null;
    var defaultLabel = btn.textContent;
    btn.addEventListener('click', function () {
      var wrap = btn.closest('.code-wrap') || btn.closest('.term');
      var codeEl = wrap ? wrap.querySelector('code, .term__body') : null;
      if (!codeEl) return;
      var text = codeEl.innerText.replace(/^\$ /gm, '').trim();
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(function () {
          btn.textContent = 'Copied';
          btn.classList.add('is-copied');
          clearTimeout(resetTimer);
          resetTimer = setTimeout(function () {
            btn.textContent = defaultLabel;
            btn.classList.remove('is-copied');
          }, 1600);
        });
      }
    });
  });

})();
