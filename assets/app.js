/* 薬局情報ボード – 画面ロジック（外部ライブラリなし） */
(function () {
  'use strict';

  // ---------- データ ----------
  var DATA = (window.YAKKYOKU_DATA && typeof window.YAKKYOKU_DATA === 'object') ? window.YAKKYOKU_DATA : null;
  var ITEMS = DATA && Array.isArray(DATA.items) ? DATA.items : [];
  var SOURCES = DATA && Array.isArray(DATA.sources) ? DATA.sources : [];
  var CATEGORIES = (DATA && Array.isArray(DATA.categories) && DATA.categories.length) ? DATA.categories : [
    { key: 'reimbursement', label: '調剤報酬・疑義解釈' },
    { key: 'safety', label: '安全性・DI' },
    { key: 'supply', label: '供給・出荷調整・回収' },
    { key: 'law', label: '法令・通知・パブコメ' },
    { key: 'admin', label: '行政・団体のお知らせ' },
    { key: 'news', label: '業界ニュース' }
  ];
  var SRC = {};
  SOURCES.forEach(function (s) { SRC[s.key] = s; });
  var CAT = {};
  CATEGORIES.forEach(function (c) { CAT[c.key] = c; });
  var PAGE_SIZE = 150;
  var DAY = 86400000;

  // ---------- ユーティリティ ----------
  function $(sel, root) { return (root || document).querySelector(sel); }
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }
  function norm(s) {
    s = String(s == null ? '' : s);
    try { s = s.normalize('NFKC'); } catch (e) { /* ignore */ }
    return s.toLowerCase();
  }
  function safeHref(u) {
    if (typeof u !== 'string') return '#';
    if (/^https?:\/\//i.test(u)) return u;
    return '#';
  }
  var store = {
    get: function (k, d) { try { var v = localStorage.getItem('yk_' + k); return v == null ? d : JSON.parse(v); } catch (e) { return d; } },
    set: function (k, v) { try { localStorage.setItem('yk_' + k, JSON.stringify(v)); } catch (e) { /* ignore */ } }
  };
  function parseDateLocal(s) {
    if (!s) return NaN;
    var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
    if (m) return new Date(+m[1], +m[2] - 1, +m[3], 12, 0, 0).getTime(); // 日付のみは正午扱い（タイムゾーンずれ防止）
    var t = Date.parse(s);
    return isNaN(t) ? NaN : t;
  }
  var WEEK = ['日', '月', '火', '水', '木', '金', '土'];
  function pad2(n) { return (n < 10 ? '0' : '') + n; }
  function dayKey(ms) { var d = new Date(ms); return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()); }
  function fmtDayLabel(ms) {
    var d = new Date(ms), now = new Date();
    var today = dayKey(now.getTime()), yest = dayKey(now.getTime() - DAY), k = dayKey(ms);
    var base = (d.getMonth() + 1) + '月' + d.getDate() + '日（' + WEEK[d.getDay()] + '）';
    if (d.getFullYear() !== now.getFullYear()) base = d.getFullYear() + '年' + base;
    if (k === today) return '今日 ' + base;
    if (k === yest) return '昨日 ' + base;
    return base;
  }
  function fmtShort(ms, withTime) {
    var d = new Date(ms);
    var s = (d.getMonth() + 1) + '/' + d.getDate();
    if (withTime && (d.getHours() || d.getMinutes())) s += ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
    return s;
  }
  function fmtRelative(ms) {
    var diff = Date.now() - ms;
    if (diff < 60000) return 'たった今';
    if (diff < 3600000) return Math.floor(diff / 60000) + '分前';
    if (diff < DAY) return Math.floor(diff / 3600000) + '時間前';
    return Math.floor(diff / DAY) + '日前';
  }
  function splitTerms(text) {
    return String(text || '').split(/[\s,、，;；\n]+/).map(function (t) { return t.trim(); }).filter(Boolean);
  }
  function highlight(text, terms) {
    text = String(text == null ? '' : text);
    if (!terms || !terms.length) return esc(text);
    var lower = norm(text);
    // NFKC 正規化で長さが変わる場合は安全側でハイライトなし
    if (lower.length !== text.length) return esc(text);
    var marks = [];
    terms.forEach(function (t) {
      var q = norm(t); if (!q) return;
      var idx = 0;
      while ((idx = lower.indexOf(q, idx)) !== -1) { marks.push([idx, idx + q.length]); idx += q.length; }
    });
    if (!marks.length) return esc(text);
    marks.sort(function (a, b) { return a[0] - b[0]; });
    var out = '', pos = 0;
    marks.forEach(function (m) {
      if (m[0] < pos) { if (m[1] > pos) { out += '<mark>' + esc(text.slice(pos, m[1])) + '</mark>'; pos = m[1]; } return; }
      out += esc(text.slice(pos, m[0])) + '<mark>' + esc(text.slice(m[0], m[1])) + '</mark>';
      pos = m[1];
    });
    return out + esc(text.slice(pos));
  }

  // ---------- 状態 ----------
  var state = {
    cat: store.get('cat', 'all'),
    period: store.get('period', '30'),
    q: '',
    onlyImportant: false,
    onlyUnread: false,
    showAll: false,
    srcOff: new Set(store.get('srcOff', [])),
    read: new Set(store.get('read', [])),
    stars: new Set(store.get('stars', [])),
    watch: store.get('watch', []),
    prevVisit: store.get('lastVisit', null),
    limit: PAGE_SIZE
  };
  var sessionStart = new Date().toISOString();
  function commitVisit() { store.set('lastVisit', sessionStart); }
  window.addEventListener('pagehide', commitVisit);
  document.addEventListener('visibilitychange', function () { if (document.visibilityState === 'hidden') commitVisit(); });

  function persistRead() {
    var arr = Array.from(state.read);
    if (arr.length > 6000) arr = arr.slice(arr.length - 6000);
    store.set('read', arr);
  }

  // ---------- アイテム前処理 ----------
  var prevVisitMs = state.prevVisit ? Date.parse(state.prevVisit) : NaN;
  ITEMS.forEach(function (it, i) {
    it._id = it.id || it.link || ('i' + i);
    it._tags = Array.isArray(it.tags) ? it.tags : (it.tags ? [it.tags] : []);
    var dMs = parseDateLocal(it.dateTime || it.date);
    var sMs = parseDateLocal(it.firstSeen);
    if (!isNaN(dMs)) { it._showMs = dMs; it._kind = 'published'; }
    else if (!it.initial && !isNaN(sMs)) { it._showMs = sMs; it._kind = 'seen'; }
    else { it._showMs = NaN; it._kind = 'unknown'; }
    it._seenMs = sMs;
    it._isNew = !isNaN(prevVisitMs) && !isNaN(sMs) && sMs > prevVisitMs;
    var src = SRC[it.source] || {};
    it._search = norm([it.title, it.summary, it.section, src.name, src.short, it._tags.join(' ')].join(' '));
  });
  ITEMS.sort(function (a, b) {
    var ax = isNaN(a._showMs) ? -Infinity : a._showMs, bx = isNaN(b._showMs) ? -Infinity : b._showMs;
    if (bx !== ax) return bx - ax;
    var as = isNaN(a._seenMs) ? 0 : a._seenMs, bs = isNaN(b._seenMs) ? 0 : b._seenMs;
    return bs - as;
  });

  // ---------- フィルタ ----------
  var qTerms = [];
  var watchTerms = [];
  function refreshTerms() {
    qTerms = splitTerms(state.q).map(norm).filter(Boolean);
    watchTerms = (state.watch || []).map(function (t) { return norm(t); }).filter(Boolean);
  }
  function matchesWatch(it) {
    if (!watchTerms.length) return false;
    for (var i = 0; i < watchTerms.length; i++) if (it._search.indexOf(watchTerms[i]) !== -1) return true;
    return false;
  }
  function baseFilter(it) {
    if (!state.showAll && it.relevant === false) return false;
    if (state.srcOff.has(it.source)) return false;
    if (state.period !== 'all') {
      var days = +state.period;
      if (isNaN(it._showMs)) return false;
      var cutoff = new Date(); cutoff.setHours(0, 0, 0, 0);
      cutoff = cutoff.getTime() - (days - 1) * DAY;
      if (it._showMs < cutoff) return false;
    }
    if (state.onlyImportant && !it.important) return false;
    if (state.onlyUnread && state.read.has(it._id)) return false;
    if (qTerms.length) {
      for (var i = 0; i < qTerms.length; i++) if (it._search.indexOf(qTerms[i]) === -1) return false;
    }
    return true;
  }
  function catMatch(it, cat) {
    if (cat === 'all') return true;
    if (cat === 'watch') return matchesWatch(it);
    if (cat === 'star') return state.stars.has(it._id);
    if (it.category === cat) return true;
    // ルールで検出した副次カテゴリ（例：業界ニュースだが内容は調剤報酬）も該当させる
    return Array.isArray(it.topics) && it.topics.indexOf(cat) !== -1;
  }

  // ---------- 描画: カテゴリ ----------
  function renderCats(counts) {
    var nav = $('#catNav');
    var list = [{ key: 'all', label: 'すべて', cls: '' }];
    CATEGORIES.forEach(function (c) { list.push({ key: c.key, label: c.label, cls: 'c-' + c.key }); });
    list.push({ key: 'watch', label: '注目キーワード', cls: '', sep: true });
    list.push({ key: 'star', label: 'お気に入り', cls: '' });
    list.push({ key: 'links', label: '情報源・リンク集', cls: '', sep: true });
    nav.innerHTML = list.map(function (c) {
      var n = counts[c.key];
      var countHtml = (c.key === 'links') ? '' : '<span class="count">' + (n == null ? '' : n) + '</span>';
      var dot = c.key === 'links' ? '🔗' : (c.key === 'star' ? '★' : (c.key === 'watch' ? '◎' : '<span class="dot ' + c.cls + '"></span>'));
      return '<button type="button" class="cat' + (state.cat === c.key ? ' active' : '') + (c.sep ? ' sep' : '') + '" data-cat="' + c.key + '">' +
        '<span class="ico">' + dot + '</span><span class="label">' + esc(c.label) + '</span>' + countHtml + '</button>';
    }).join('');
    nav.querySelectorAll('.cat').forEach(function (b) {
      b.addEventListener('click', function () {
        state.cat = b.getAttribute('data-cat'); store.set('cat', state.cat); state.limit = PAGE_SIZE; render();
      });
    });
  }

  // ---------- 描画: 情報源 ----------
  function renderSources(counts) {
    var box = $('#srcList');
    var groups = [];
    var byGroup = {};
    SOURCES.forEach(function (s) {
      if (s.type === 'link') return;
      var g = s.group || 'その他';
      if (!byGroup[g]) { byGroup[g] = []; groups.push(g); }
      byGroup[g].push(s);
    });
    box.innerHTML = groups.map(function (g) {
      return '<div class="srcgroup"><h3>' + esc(g) + '</h3>' + byGroup[g].map(function (s) {
        var st = s.status || {};
        var cls = st.ok === true ? 'ok' : (st.ok === false ? 'err' : '');
        var title = st.ok === false ? ('取得エラー: ' + (st.error || '')) : (st.ok ? ('取得OK ' + (st.count || 0) + '件') : '未取得');
        return '<label class="src"><input type="checkbox" data-src="' + esc(s.key) + '"' + (state.srcOff.has(s.key) ? '' : ' checked') + '>' +
          '<span class="status ' + cls + '" title="' + esc(title) + '"></span>' +
          '<span class="name" title="' + esc(s.name) + '">' + esc(s.short || s.name) + '</span>' +
          '<span class="count">' + (counts[s.key] || 0) + '</span></label>';
      }).join('') + '</div>';
    }).join('');
    box.querySelectorAll('input[data-src]').forEach(function (cb) {
      cb.addEventListener('change', function () {
        var k = cb.getAttribute('data-src');
        if (cb.checked) state.srcOff.delete(k); else state.srcOff.add(k);
        store.set('srcOff', Array.from(state.srcOff)); state.limit = PAGE_SIZE; render();
      });
    });
  }

  // ---------- 描画: 記事 ----------
  function itemHtml(it) {
    var src = SRC[it.source] || { name: it.source || '', short: it.source || '' };
    var cat = CAT[it.category] || { label: '' };
    var terms = qTerms.concat(watchTerms);
    var unread = !state.read.has(it._id);
    var when;
    if (it._kind === 'published') when = '<span class="time">' + esc(fmtShort(it._showMs, !!it.dateTime)) + '</span>';
    else if (it._kind === 'seen') when = '<span class="time seen" title="掲載日が取得できないため、このページが初めて見つけた日時を表示しています">' + esc(fmtShort(it._showMs, true)) + ' 確認</span>';
    else when = '<span class="time seen" title="掲載日が不明な記事（初回取り込み分）">日付なし</span>';
    var badges = '';
    if (it._isNew) badges += '<span class="badge new">NEW</span>';
    if (it.important) badges += '<span class="badge imp">重要</span>';
    if (matchesWatch(it)) badges += '<span class="badge watch">注目</span>';
    if (it.label) badges += '<span class="badge member">' + esc(it.label) + '</span>';
    var tags = '';
    var tagList = [];
    if (cat.label) tagList.push('<span class="tag cat-' + esc(it.category) + '">' + esc(cat.label) + '</span>');
    it._tags.forEach(function (t) { if (t && t !== cat.label) tagList.push('<span class="tag">' + esc(t) + '</span>'); });
    if (it.section) tagList.push('<span class="tag" title="掲載ページ内の見出し">' + esc(it.section) + '</span>');
    if (tagList.length) tags = '<div class="tags">' + tagList.join('') + '</div>';
    var summary = '';
    if (it.summary) {
      summary = '<p class="summary-text">' + highlight(it.summary, terms) + '</p>';
    }
    return '<article class="item' + (unread ? ' unread' : '') + '" data-id="' + esc(it._id) + '">' +
      '<div class="bar c-' + esc(it.category) + '"></div>' +
      '<div class="body">' +
        '<div class="meta"><span class="src" title="' + esc(src.name) + '">' + esc(src.short || src.name) + '</span>' + when + badges + '</div>' +
        '<h3 class="title"><a href="' + esc(safeHref(it.link)) + '" target="_blank" rel="noopener noreferrer">' + highlight(it.title, terms) + '</a></h3>' +
        summary + tags +
      '</div>' +
      '<div class="side"><button type="button" class="star' + (state.stars.has(it._id) ? ' on' : '') + '" title="お気に入り" aria-label="お気に入り">' + (state.stars.has(it._id) ? '★' : '☆') + '</button></div>' +
    '</article>';
  }

  function renderList(items) {
    var list = $('#list'), more = $('#more');
    if (!items.length) {
      list.innerHTML = '<div class="empty"><h2>該当する記事がありません</h2><p>期間を広げるか、検索語や情報源の選択を見直してください。</p></div>';
      more.innerHTML = '';
      return;
    }
    var shown = items.slice(0, state.limit);
    var html = '', lastKey = null, dayCount = {};
    items.forEach(function (it) { var k = isNaN(it._showMs) ? 'none' : dayKey(it._showMs); dayCount[k] = (dayCount[k] || 0) + 1; });
    shown.forEach(function (it) {
      var k = isNaN(it._showMs) ? 'none' : dayKey(it._showMs);
      if (k !== lastKey) {
        var label = k === 'none' ? '日付不明（初回取り込み分）' : fmtDayLabel(it._showMs);
        html += '<div class="day"><h2>' + esc(label) + '</h2><span class="n">' + dayCount[k] + '件</span></div>';
        lastKey = k;
      }
      html += itemHtml(it);
    });
    list.innerHTML = html;
    more.innerHTML = items.length > shown.length
      ? '<button type="button" class="btn" id="btnMore">さらに表示（残り ' + (items.length - shown.length) + '件）</button>' : '';
    var btnMore = $('#btnMore');
    if (btnMore) btnMore.addEventListener('click', function () { state.limit += PAGE_SIZE; render(); });
  }

  // ---------- 描画: リンク集 ----------
  function renderLinks() {
    var page = $('#linksPage');
    var groups = [], byGroup = {};
    SOURCES.forEach(function (s) {
      var g = s.group || 'その他';
      if (!byGroup[g]) { byGroup[g] = []; groups.push(g); }
      byGroup[g].push(s);
    });
    var html = '<p class="intro">このボードが参照している情報源の一覧です。「自動取得」の情報源は更新時に記事を取り込みます。「リンクのみ」の情報源は自動取得に対応していない（RSS がない、アクセス制限がある等）ため、必要に応じて直接ご確認ください。</p>';
    groups.forEach(function (g) {
      html += '<div class="lgroup"><h2>' + esc(g) + '</h2><div class="lgrid">' + byGroup[g].map(function (s) {
        var st = s.status || {};
        var stat;
        if (s.type === 'link') stat = '<span class="lstat"><span class="status"></span>リンクのみ</span>';
        else if (st.ok === true) stat = '<span class="lstat"><span class="status ok"></span>自動取得 ' + (st.count || 0) + '件' + (st.fetchedAt ? '（' + esc(fmtShort(Date.parse(st.fetchedAt), true)) + '）' : '') + '</span>';
        else if (st.ok === false) stat = '<span class="lstat" title="' + esc(st.error || '') + '"><span class="status err"></span>取得エラー</span>';
        else stat = '<span class="lstat"><span class="status"></span>未取得</span>';
        var links = '<a href="' + esc(safeHref(s.home || s.url)) + '" target="_blank" rel="noopener noreferrer">サイトを開く</a>';
        if (s.type === 'rss' && s.url) links += ' <a href="' + esc(safeHref(s.url)) + '" target="_blank" rel="noopener noreferrer" title="RSS フィード">RSS</a>';
        return '<div class="lcard"><div class="lhead"><span class="lname">' + esc(s.name) + '</span></div>' +
          '<div class="ldesc">' + esc(s.desc || '') + '</div>' +
          (s.note ? '<div class="note">' + esc(s.note) + '</div>' : '') +
          '<div class="lfoot">' + stat + links + '</div></div>';
      }).join('') + '</div></div>';
    });
    page.innerHTML = html;
  }

  // ---------- 描画: 全体 ----------
  function render() {
    refreshTerms();
    var isLinks = state.cat === 'links';
    $('#toolbar').classList.toggle('hidden', isLinks);
    $('#summaryBar').classList.toggle('hidden', isLinks);
    $('#list').classList.toggle('hidden', isLinks);
    $('#more').classList.toggle('hidden', isLinks);
    $('#linksPage').classList.toggle('hidden', !isLinks);

    var base = ITEMS.filter(baseFilter);
    var catCounts = { all: base.length, watch: 0, star: 0 };
    CATEGORIES.forEach(function (c) { catCounts[c.key] = 0; });
    var srcCounts = {};
    base.forEach(function (it) {
      if (catCounts[it.category] != null) catCounts[it.category]++;
      if (Array.isArray(it.topics)) it.topics.forEach(function (t) { if (t !== it.category && catCounts[t] != null) catCounts[t]++; });
      if (matchesWatch(it)) catCounts.watch++;
      if (state.stars.has(it._id)) catCounts.star++;
      srcCounts[it.source] = (srcCounts[it.source] || 0) + 1;
    });
    // 情報源の件数は、情報源チェックを外していても参考値として見せる
    var srcCountsAll = {};
    ITEMS.forEach(function (it) {
      var keepOff = state.srcOff; state.srcOff = new Set();
      var ok = baseFilter(it); state.srcOff = keepOff;
      if (ok) srcCountsAll[it.source] = (srcCountsAll[it.source] || 0) + 1;
    });
    renderCats(catCounts);
    renderSources(srcCountsAll);

    if (isLinks) { renderLinks(); return; }

    var items = base.filter(function (it) { return catMatch(it, state.cat); });
    var unread = 0, imp = 0, nw = 0;
    items.forEach(function (it) { if (!state.read.has(it._id)) unread++; if (it.important) imp++; if (it._isNew) nw++; });
    var sb = $('#summaryBar');
    sb.innerHTML = '<span class="pill">表示 <b>' + items.length + '</b> 件</span>' +
      '<span class="pill">未読 <b>' + unread + '</b></span>' +
      '<span class="pill">NEW <b>' + nw + '</b></span>' +
      '<span class="pill">重要 <b>' + imp + '</b></span>' +
      (state.watch.length ? '<span class="pill watch" title="' + esc(state.watch.join('、')) + '">注目キーワード ' + state.watch.length + ' 語</span>' : '');
    renderList(items);
  }

  // ---------- ヘッダー情報 ----------
  function renderUpdated() {
    var el = $('#updatedInfo');
    if (!DATA || !DATA.generatedAt) { el.textContent = 'データ未取得（「更新.bat」を実行してください）'; return; }
    var t = Date.parse(DATA.generatedAt);
    var errs = SOURCES.filter(function (s) { return s.status && s.status.ok === false; }).length;
    var html = '最終更新 ' + esc(isNaN(t) ? DATA.generatedAt : (fmtShort(t, true) + '（' + fmtRelative(t) + '）')) + '<br>' + ITEMS.length + ' 件を保持';
    if (errs) html += ' / <span class="err">取得エラー ' + errs + ' 件</span>';
    el.innerHTML = html;
  }

  // ---------- 空状態 ----------
  function renderNoData() {
    $('#list').innerHTML = '<div class="empty"><h2>まだデータがありません</h2>' +
      '<p>フォルダ内の <code>更新.bat</code> をダブルクリックして情報を取得してください。取得が終わるとこのページが自動で開き直されます。</p></div>';
    $('#summaryBar').innerHTML = '';
  }

  // ---------- イベント ----------
  function bind() {
    var q = $('#q');
    q.addEventListener('input', function () { state.q = q.value; state.limit = PAGE_SIZE; render(); });
    var period = $('#period');
    period.value = state.period;
    if (period.value !== state.period) { state.period = '30'; period.value = '30'; }
    period.addEventListener('change', function () { state.period = period.value; store.set('period', state.period); state.limit = PAGE_SIZE; render(); });
    ['onlyImportant', 'onlyUnread', 'showAll'].forEach(function (k) {
      var cb = $('#' + k);
      cb.addEventListener('change', function () { state[k] = cb.checked; state.limit = PAGE_SIZE; render(); });
    });
    $('#btnMarkRead').addEventListener('click', function () {
      document.querySelectorAll('#list .item').forEach(function (a) { state.read.add(a.getAttribute('data-id')); });
      // 表示していない分（limit より後ろ）も既読にする
      ITEMS.filter(baseFilter).filter(function (it) { return catMatch(it, state.cat); }).forEach(function (it) { state.read.add(it._id); });
      persistRead(); render();
    });
    $('#btnSrcAll').addEventListener('click', function () { state.srcOff = new Set(); store.set('srcOff', []); render(); });
    $('#btnSrcNone').addEventListener('click', function () {
      state.srcOff = new Set(SOURCES.filter(function (s) { return s.type !== 'link'; }).map(function (s) { return s.key; }));
      store.set('srcOff', Array.from(state.srcOff)); render();
    });
    // 記事クリック（委譲）
    $('#list').addEventListener('click', function (ev) {
      var star = ev.target.closest('.star');
      var art = ev.target.closest('.item');
      if (!art) return;
      var id = art.getAttribute('data-id');
      if (star) {
        if (state.stars.has(id)) state.stars.delete(id); else state.stars.add(id);
        store.set('stars', Array.from(state.stars));
        star.classList.toggle('on', state.stars.has(id)); star.textContent = state.stars.has(id) ? '★' : '☆';
        return;
      }
      var sum = ev.target.closest('.summary-text');
      if (sum) { sum.classList.toggle('open'); return; }
      if (ev.target.closest('a')) {
        if (!state.read.has(id)) { state.read.add(id); persistRead(); art.classList.remove('unread'); }
      }
    });
    $('#list').addEventListener('auxclick', function (ev) {
      var art = ev.target.closest('.item');
      if (art && ev.target.closest('a')) { var id = art.getAttribute('data-id'); if (!state.read.has(id)) { state.read.add(id); persistRead(); art.classList.remove('unread'); } }
    });
    // ダイアログ
    var dlgHow = $('#dlgHowTo');
    $('#btnHowTo').addEventListener('click', function () { if (dlgHow.showModal) dlgHow.showModal(); else alert('フォルダ内の「更新.bat」を実行すると最新情報を取得します。'); });
    var dlgWatch = $('#dlgWatch');
    $('#btnWatch').addEventListener('click', function () {
      $('#watchText').value = state.watch.join(', ');
      if (dlgWatch.showModal) dlgWatch.showModal();
    });
    $('#btnWatchCancel').addEventListener('click', function () { dlgWatch.close(); });
    $('#formWatch').addEventListener('submit', function () {
      state.watch = splitTerms($('#watchText').value);
      store.set('watch', state.watch); render();
    });
    // テーマ
    var theme = store.get('theme', 'auto');
    applyTheme(theme);
    $('#btnTheme').addEventListener('click', function () {
      theme = theme === 'auto' ? 'light' : (theme === 'light' ? 'dark' : 'auto');
      store.set('theme', theme); applyTheme(theme);
    });
    // キーボード
    document.addEventListener('keydown', function (ev) {
      if (ev.key === '/' && document.activeElement !== q && !ev.ctrlKey && !ev.metaKey && !ev.altKey) { ev.preventDefault(); q.focus(); q.select(); }
      if (ev.key === 'Escape' && document.activeElement === q && q.value) { q.value = ''; state.q = ''; render(); }
    });
    // 画面幅が狭いときだけ表示されるボタンで、情報源ボックスを開閉する（表示/非表示は CSS 側）
    var srcbox = $('.srcbox');
    var tgl = document.createElement('button');
    tgl.type = 'button'; tgl.className = 'btn small srctoggle'; tgl.textContent = '情報源の選択';
    srcbox.parentNode.insertBefore(tgl, srcbox);
    tgl.addEventListener('click', function () { srcbox.classList.toggle('open'); });
  }
  function applyTheme(t) {
    var html = document.documentElement;
    if (t === 'auto') html.removeAttribute('data-theme'); else html.setAttribute('data-theme', t);
    var b = $('#btnTheme'); if (b) b.title = '表示モード: ' + (t === 'auto' ? '自動' : (t === 'light' ? 'ライト' : 'ダーク')) + '（クリックで切替）';
  }

  // ---------- 起動 ----------
  // 公開版（GitHub Pages）とローカル版で文言を切り替える（data-when="public" / "local" の要素）
  var isPublic = !!(DATA && DATA.public);
  Array.prototype.forEach.call(document.querySelectorAll('[data-when]'), function (el) {
    if ((el.getAttribute('data-when') === 'public') !== isPublic) el.parentNode.removeChild(el);
  });
  if (isPublic) {
    var hb = $('#btnHowTo'); if (hb) hb.textContent = 'このページについて';
    document.documentElement.classList.add('public');
  }
  bind();
  renderUpdated();
  if (!DATA) {
    renderCats({}); renderSources({}); renderNoData();
  } else {
    render();
  }
})();
