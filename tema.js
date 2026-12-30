/* ==================================================================
   TEMA LED+ — efeitos do vidro. Só aparência, não mexe em nenhum dado.
   1) o brilho acompanha o dedo (celular) ou o mouse (computador)
   2) na navegação, a seleção vira uma pílula preta que desliza
   Para desligar, remova <script src="tema.js" defer></script> do index.html.
   ================================================================== */
(function () {
  'use strict';
  var parado = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  /* ---------- 1) brilho que segue o toque ---------- */
  var alvo = null;
  function acende(el, x, y) {
    if (!el) return;
    var r = el.getBoundingClientRect();
    el.style.setProperty('--gx', ((x - r.left) / r.width * 100).toFixed(1) + '%');
    el.style.setProperty('--gy', ((y - r.top) / r.height * 100).toFixed(1) + '%');
    if (el !== alvo) { apaga(); alvo = el; el.classList.add('hf-luz'); }
  }
  function apaga() { if (alvo) { alvo.classList.remove('hf-luz'); alvo = null; } }

  function mover(e) {
    var p = e.touches && e.touches[0] ? e.touches[0] : e;
    var sob = document.elementFromPoint(p.clientX, p.clientY);
    var card = sob && sob.closest ? sob.closest('.box, .kpi, .modalcx') : null;
    card ? acende(card, p.clientX, p.clientY) : apaga();
  }
  if (!parado) {
    document.addEventListener('pointermove', mover, { passive: true });
    document.addEventListener('pointerdown', mover, { passive: true });
    document.addEventListener('pointerleave', apaga, { passive: true });
    document.addEventListener('scroll', apaga, { passive: true });
  }

  /* ---------- 2) pílula que desliza na navegação ---------- */
  var barra = document.getElementById('tabs');
  if (!barra) return;

  var gota = document.createElement('i');
  gota.className = 'hf-gota';
  barra.appendChild(gota);
  barra.classList.add('hf-gota-on');

  function posiciona(animar) {
    var sel = barra.querySelector('button.on');
    if (!sel) { gota.style.width = '0'; return; }
    if (!animar) gota.style.transition = 'none';
    gota.style.width = sel.offsetWidth + 'px';
    gota.style.transform = 'translateX(' + sel.offsetLeft + 'px)';
    if (!animar) { void gota.offsetWidth; gota.style.transition = ''; }
  }

  /* reposiciona quando a aba muda, quando a tela gira e ao abrir */
  new MutationObserver(function () { posiciona(!parado); })
    .observe(barra, { subtree: true, attributes: true, attributeFilter: ['class'] });
  window.addEventListener('resize', function () { posiciona(false); }, { passive: true });
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { posiciona(false); });
  posiciona(false);
  setTimeout(function () { posiciona(false); }, 120);
})();

/* 3) o quadro ocupa exatamente o que sobra da tela, sem constante chutada */
(function () {
  function ajusta() {
    var q = document.querySelector('.quadro');
    document.body.classList.toggle('temquadro', !!q);
    if (!q || window.innerWidth > 899) { if (q) q.style.height = ''; return; }
    var topo = q.getBoundingClientRect().top;
    var barra = document.getElementById('tabs');
    var reserva = (barra ? barra.offsetHeight : 64) + 46;   /* barra de baixo + dica */
    var h = window.innerHeight - topo - reserva;
    q.style.height = Math.max(300, h) + 'px';
  }
  var tela = document.getElementById('tela');
  if (tela) new MutationObserver(ajusta).observe(tela, { childList: true, subtree: false });
  window.addEventListener('resize', ajusta);
  window.addEventListener('orientationchange', function () { setTimeout(ajusta, 220); });
  setTimeout(ajusta, 400);
})();
