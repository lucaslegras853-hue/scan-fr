// Scan FR : repère les planches du manga, demande leur traduction à l'appli
// et pose le texte français par-dessus les bulles. La couche laisse passer le
// toucher, donc on peut scroller normalement.
(function () {
  if (window.__sft) return;
  window.__sft = { enabled: true };

  var MIN = 300;      // taille mini (px) pour qu'une image soit une planche
  var AHEAD = 3;      // on traduit jusqu'à 3 écrans en avance
  var layers = new Map();

  var css =
    '.sft-layer{position:absolute!important;pointer-events:none!important;z-index:2147483000;overflow:hidden;margin:0!important;padding:0!important;border:0!important}' +
    '.sft-b{position:absolute;pointer-events:auto;box-sizing:border-box;display:flex;align-items:center;justify-content:center;' +
    'text-align:center;background:#fff;color:#111;border-radius:8px;padding:1px 2px;overflow:hidden;' +
    'font-family:"Comic Neue","Comic Sans MS","Segoe Print",sans-serif;font-weight:700;line-height:1.08;' +
    'overflow-wrap:break-word;hyphens:auto;-webkit-hyphens:auto;box-shadow:0 0 0 1px rgba(0,0,0,.08)}' +
    '.sft-b.sft-en{background:#fff4c2}' +
    'html.sft-off .sft-layer,html.sft-off #sft-pill{display:none!important}' +
    '.sft-badge{position:absolute;left:6px;top:6px;max-width:80%;pointer-events:auto;font:600 12px/1.3 sans-serif;' +
    'padding:4px 8px;border-radius:10px;background:rgba(20,20,20,.82);color:#fff;transition:opacity .6s}' +
    '.sft-badge.sft-ok{background:rgba(20,110,60,.88)}.sft-badge.sft-err{background:rgba(180,30,30,.92)}' +
    '.sft-badge.sft-hide{opacity:0;pointer-events:none}' +
    '#sft-pill{position:fixed;left:10px;bottom:10px;z-index:2147483001;pointer-events:none;font:600 12px/1 sans-serif;' +
    'padding:6px 10px;border-radius:12px;background:rgba(20,20,20,.75);color:#fff}' +
    // Emplacements de pub classiques
    'ins.adsbygoogle,[id^="div-gpt-ad"],[id^="google_ads"],iframe[src*="ads."],iframe[src*="/ads/"],' +
    'iframe[id^="aswift"],[class*="adsbox"],[id*="popunder"],[class*="popunder"]{display:none!important}';

  var st = document.createElement('style');
  st.textContent = css;
  (document.head || document.documentElement).appendChild(st);

  function attr(img, n) { return img.getAttribute(n) || ''; }

  function realUrl(img) {
    var lazy = attr(img, 'data-src') || attr(img, 'data-lazy-src') ||
      attr(img, 'data-original') || attr(img, 'data-url');
    var cur = img.currentSrc || img.src || '';
    if (img.complete && img.naturalWidth >= MIN) return cur;
    return lazy || cur;
  }

  function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return ''; } }

  function looksLikePage(img) {
    if (img.complete && img.naturalWidth) {
      if (img.naturalWidth >= MIN && img.naturalHeight >= MIN) return true;
    }
    // Image pas encore chargée (chargement paresseux) mais déjà grande dans la page
    return img.offsetWidth >= 250 && !!(attr(img, 'data-src') || attr(img, 'data-lazy-src') ||
      attr(img, 'data-original') || attr(img, 'data-url'));
  }

  function ready() {
    return window.flutter_inappwebview && window.flutter_inappwebview.callHandler;
  }

  function fetchB64(u) {
    return fetch(u, { credentials: 'include' })
      .then(function (r) { return r.ok ? r.blob() : null; })
      .then(function (b) {
        if (!b) return null;
        return new Promise(function (res) {
          var fr = new FileReader();
          fr.onload = function () { res(String(fr.result).split(',')[1] || null); };
          fr.onerror = function () { res(null); };
          fr.readAsDataURL(b);
        });
      })
      .catch(function () { return null; });
  }

  function canvasB64(u) {
    // Dernier recours : l'image se charge avec CORS et on la redessine.
    return new Promise(function (res) {
      var im = new Image();
      im.crossOrigin = 'anonymous';
      im.onload = function () {
        try {
          var c = document.createElement('canvas');
          c.width = im.naturalWidth; c.height = im.naturalHeight;
          c.getContext('2d').drawImage(im, 0, 0);
          res(c.toDataURL('image/jpeg', 0.92).split(',')[1] || null);
        } catch (e) { res(null); }
      };
      im.onerror = function () { res(null); };
      im.src = u + (u.indexOf('?') < 0 ? '?' : '&') + 'sftcors=1';
    });
  }

  function clearImg(img) {
    var l = layers.get(img);
    if (l) l.remove();
    layers.delete(img);
    delete img.dataset.sft;
  }

  function layerFor(img) {
    var layer = layers.get(img);
    if (layer && layer.isConnected) return layer;
    layer = document.createElement('div');
    layer.className = 'sft-layer';
    var anchor = img.parentElement && img.parentElement.tagName === 'PICTURE' ? img.parentElement : img;
    anchor.insertAdjacentElement('afterend', layer);
    layers.set(img, layer);
    place(img, layer, true);
    return layer;
  }

  // Petite étiquette en haut à gauche de chaque planche : où en est la traduction.
  function badge(img, text, kind) {
    var layer = layerFor(img);
    var b = layer.querySelector('.sft-badge');
    if (!b) {
      b = document.createElement('div');
      b.className = 'sft-badge';
      b.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        if (b.classList.contains('sft-err')) clearImg(img); // toucher = réessayer
      });
      layer.appendChild(b);
    }
    b.className = 'sft-badge' + (kind ? ' sft-' + kind : '');
    b.textContent = text;
    clearTimeout(b._t);
    if (kind === 'ok') b._t = setTimeout(function () { b.classList.add('sft-hide'); }, 2500);
  }

  function handle(img, u, res, how) {
    if (img.dataset.sft !== u) return;      // l'image a changé entre temps
    if (img.dataset.sftState === 'done' && !(res && res.bubbles && res.bubbles.length)) return;
    if (!res) { img.dataset.sftState = 'err'; return badge(img, 'Pas de réponse de l\'appli (toucher pour réessayer)', 'err'); }
    if (res.blocked) { img.dataset.sftState = 'err'; return badge(img, 'Image bloquée par le site (toucher pour réessayer)', 'err'); }
    if (res.error) { img.dataset.sftState = 'err'; return badge(img, 'Erreur : ' + String(res.error).slice(0, 120), 'err'); }
    if (res.needBytes) return;               // la suite arrive par une autre réponse
    img.dataset.sftState = 'done';
    if (!res.bubbles || !res.bubbles.length) return badge(img, 'Aucun texte trouvé', 'ok');
    render(img, res);
    var tag = res.engine === 'hors ligne' ? 'hors ligne, qualité moyenne' : (res.engine || how);
    badge(img, '✓ ' + res.bubbles.length + ' bulle' + (res.bubbles.length > 1 ? 's' : '') + (tag ? ' (' + tag + ')' : ''), 'ok');
  }

  function process(img, u) {
    img.dataset.sft = u;
    img.dataset.sftState = 'wait';
    img._sftT = Date.now();
    if (!layers.has(img)) badge(img, 'Traduction…', 'wait');
    var h = window.flutter_inappwebview;
    var how = 'appli';
    h.callHandler('sftImage', { url: u, referer: location.href, ua: navigator.userAgent })
      .then(function (res) {
        if (!(res && res.needBytes)) return res;
        how = 'page';
        return fetchB64(u)
          .then(function (b64) { if (b64) return b64; how = 'canvas'; return canvasB64(u); })
          .then(function (b64) {
            return b64 ? h.callHandler('sftBytes', { url: u, data: b64 }) : { blocked: true };
          });
      })
      .then(function (res) { handle(img, u, res, how); })
      .catch(function (e) {
        if (img.dataset.sftState === 'wait') badge(img, 'Erreur JS : ' + (e && e.message || e), 'err');
      });
  }

  // L'appli envoie aussi chaque résultat directement ici dès qu'il est prêt,
  // au cas où la réponse normale se perde en route.
  window.__sft.deliver = function (u, res) {
    var imgs = document.images;
    for (var i = 0; i < imgs.length; i++) {
      var img = imgs[i];
      if (img.dataset.sft === u || (!img.dataset.sft && abs(realUrl(img)) === u)) {
        img.dataset.sft = u;
        handle(img, u, res, '');
      }
    }
  };

  function over(box) {
    return box.scrollHeight > box.clientHeight + 1 || box.scrollWidth > box.clientWidth + 1;
  }

  // Taille du texte : on réduit jusqu'à une taille encore lisible ; si le
  // français ne tient toujours pas (souvent plus long que l'anglais), on
  // agrandit la bulle autour de son centre au lieu de couper le texte.
  function fit(box) {
    box.style.width = box.dataset.w; box.style.height = box.dataset.h;
    box.style.marginLeft = ''; box.style.marginTop = ''; box.style.minHeight = '';
    var fs = Math.max(9, Math.min(24, box.clientHeight * 0.42));
    box.style.fontSize = fs + 'px';
    var guard = 60;
    while (guard-- > 0 && fs > 9 && over(box)) {
      fs -= 0.5;
      box.style.fontSize = fs + 'px';
    }
    if (!over(box)) return;
    var w0 = box.offsetWidth, h0 = box.offsetHeight;
    var grow = Math.min(w0 * 0.4, 60);
    box.style.width = (w0 + grow) + 'px';
    box.style.marginLeft = (-grow / 2) + 'px';
    box.style.height = 'auto';
    box.style.minHeight = h0 + 'px';
    var h1 = box.offsetHeight;
    box.style.marginTop = (-(h1 - h0) / 2) + 'px';
  }

  function render(img, res) {
    var layer = layerFor(img);
    layer.querySelectorAll('.sft-b').forEach(function (n) { n.remove(); });
    res.bubbles.forEach(function (b) {
      var d = document.createElement('div');
      d.className = 'sft-b';
      d.style.left = (b.x / res.w * 100) + '%';
      d.style.top = (b.y / res.h * 100) + '%';
      d.dataset.w = d.style.width = (b.w / res.w * 100) + '%';
      d.dataset.h = d.style.height = (b.h / res.h * 100) + '%';
      d.textContent = b.fr;
      // Toucher une bulle : voir l'anglais, retoucher : revenir au français
      d.addEventListener('click', function (e) {
        e.preventDefault();
        e.stopPropagation();
        var en = d.classList.toggle('sft-en');
        d.textContent = en ? b.en : b.fr;
        fit(d);
      });
      layer.appendChild(d);
    });
    place(img, layer, true);
  }

  // La couche est posée à côté de l'image avec la même position et la même
  // taille : elle suit donc la page quand on scrolle, sans rien recalculer.
  function place(img, layer, force) {
    if (!img.isConnected) { layer.remove(); layers.delete(img); return; }
    var L = img.offsetLeft, T = img.offsetTop, W = img.offsetWidth, H = img.offsetHeight;
    var key = L + ',' + T + ',' + W + ',' + H;
    if (!force && layer.dataset.k === key) return;
    layer.dataset.k = key;
    layer.style.left = L + 'px';
    layer.style.top = T + 'px';
    layer.style.width = W + 'px';
    layer.style.height = H + 'px';
    layer.querySelectorAll('.sft-b').forEach(fit);
  }

  function pill() {
    var p = document.getElementById('sft-pill');
    if (!p) {
      if (!document.body) return;
      p = document.createElement('div'); p.id = 'sft-pill'; document.body.appendChild(p);
    }
    var n = document.querySelectorAll('img[data-sft]').length;
    var t = !ready() ? 'FR · connexion à l\'appli…' : 'FR · ' + n + ' planche' + (n > 1 ? 's' : '') + ' repérée' + (n > 1 ? 's' : '');
    if (p.textContent !== t) p.textContent = t;
  }

  function scan() {
    layers.forEach(function (layer, img) { place(img, layer, false); });
    pill();
    if (!window.__sft.enabled || !ready()) return;
    var vh = window.innerHeight || 800;
    var imgs = document.images;
    for (var i = 0; i < imgs.length; i++) {
      var img = imgs[i];
      var r = img.getBoundingClientRect();
      if (r.bottom < -vh || r.top > vh * AHEAD || r.width === 0) continue;
      var u = abs(realUrl(img));
      if (!u) continue;
      if (img.dataset.sft) {
        if (img.dataset.sft === u) {
          // Toujours en attente au bout de 8 s : on redemande (sans risque,
          // l'appli ne refait pas le travail déjà en cours ou déjà fait).
          if (img.dataset.sftState === 'wait' && Date.now() - (img._sftT || 0) > 8000) process(img, u);
          continue;
        }
        // Même balise, nouvelle image (lecteurs page par page)
        if (!(img.complete && img.naturalWidth >= MIN)) continue;
        clearImg(img);
      }
      if (!looksLikePage(img)) continue;
      process(img, u);
    }
  }

  window.__sft.setEnabled = function (on) {
    window.__sft.enabled = !!on;
    document.documentElement.classList.toggle('sft-off', !on);
    if (on) scan();
  };

  setInterval(scan, 700);
  window.addEventListener('scroll', function () {
    clearTimeout(window.__sftT);
    window.__sftT = setTimeout(scan, 150);
  }, { passive: true });
  window.addEventListener('flutterInAppWebViewPlatformReady', scan);
  scan();
})();
