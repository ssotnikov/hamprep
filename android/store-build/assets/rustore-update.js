(function () {
  if (window.rustoreUpdate) return;
  const home = document.getElementById('home');
  const settings = home && home.querySelector('.preparation-settings');
  if (!settings) return;

  const style = document.createElement('style');
  style.textContent = `
    #rustore-update {
      --update-background: #f3f7fc;
      --update-border: #b7c8dd;
      --update-secondary: #e6edf8;
      background: var(--update-background);
      border: 1px solid var(--update-border);
      border-radius: 12px;
      padding: 12px;
      margin: 15px 0 0;
    }
    [data-palette="dark"] #rustore-update {
      --update-background: #202b3a;
      --update-border: #516681;
      --update-secondary: #26374c;
    }
    #rustore-update .update-info {
      display: grid;
      grid-template-columns: 31px minmax(0, 1fr);
      align-items: start;
      gap: 9px;
    }
    #rustore-update .update-icon {
      display: grid;
      place-items: center;
      width: 31px;
      height: 31px;
      border-radius: 9px;
      background: var(--primary-container);
      color: var(--primary);
    }
    #rustore-update[data-state="ready"] .update-icon {
      background: var(--positive-container);
      color: var(--positive);
    }
    #rustore-update svg { width: 19px; height: 19px; }
    #rustore-update h2 { font-size: 1rem; line-height: 1.28; font-weight: 720; margin: 0; }
    #rustore-update p { font-size: .8125rem; line-height: 1.4; margin: 4px 0 0; color: var(--on-surface-variant); }
    #rustore-update .update-actions {
      display: grid;
      grid-template-columns: minmax(0, 1.5fr) minmax(0, 1fr);
      gap: 8px;
      margin-top: 11px;
    }
    #rustore-update .update-actions a {
      display: flex;
      align-items: center;
      justify-content: center;
      min-height: 44px;
      padding: 6px 9px;
      font-size: .875rem;
      font-weight: 680;
      border-radius: 9px;
      border: 1px solid transparent;
      background: var(--primary);
      color: var(--on-primary);
      text-decoration: none;
    }
    #rustore-update .update-actions a + a {
      background: var(--update-secondary);
      color: var(--on-surface);
      border-color: var(--update-border);
    }
    #rustore-update .update-actions a:focus-visible { text-decoration: underline; text-underline-offset: 4px; }
    #rustore-update .update-actions a[aria-disabled="true"] { opacity: .65; }
    #rustore-update-status {
      position: absolute;
      width: 1px;
      height: 1px;
      overflow: hidden;
      clip-path: inset(50%);
      white-space: nowrap;
    }
  `;
  document.head.appendChild(style);

  const card = document.createElement('section');
  card.id = 'rustore-update';
  card.hidden = true;
  card.setAttribute('aria-labelledby', 'rustore-update-title');
  card.innerHTML = `
    <div class="update-info">
      <span class="update-icon" aria-hidden="true">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8"
          stroke-linejoin="round" stroke-linecap="round"><path></path></svg>
      </span>
      <div>
        <h2 id="rustore-update-title"></h2>
        <p id="rustore-update-copy"></p>
      </div>
    </div>
    <div class="update-actions">
      <a role="button" aria-describedby="rustore-update-copy"></a>
      <a role="button" href="/__rustore-update/later">Позже</a>
    </div>`;
  settings.before(card);
  const primary = card.querySelector('.update-actions a');
  const later = card.querySelector('.update-actions a + a');
  const path = card.querySelector('path');
  const title = card.querySelector('h2');
  const copy = card.querySelector('p');
  const announcement = document.createElement('div');
  announcement.id = 'rustore-update-status';
  announcement.setAttribute('role', 'status');
  card.after(announcement);
  let state = 'hidden';
  let busy = false;
  let frame = 0;

  function canAct() {
    const header = document.querySelector('.pinned-topbar');
    const top = header ? header.getBoundingClientRect().bottom : 0;
    const page = home.getBoundingClientRect();
    return document.documentElement.dataset.handbookReady === 'true'
      && !document.hidden && page.bottom > top + 32 && page.top < window.innerHeight
      && !document.querySelector('dialog[open], #find-panel:not([hidden]), #home-exam-resume:not([hidden]), #bank-pass-workspace:not([hidden])')
      && !Array.from(document.querySelectorAll('audio')).some(audio => !audio.paused && !audio.ended);
  }

  function refreshVisibility() {
    frame = 0;
    const visible = state !== 'hidden' && canAct();
    if (card.hidden === !visible) return;
    const hadFocus = card.contains(document.activeElement);
    card.hidden = !visible;
    if (visible) announcement.textContent = title.textContent;
    else {
      announcement.textContent = '';
      if (hadFocus && canAct()) {
        const quick = document.getElementById('quick-study-open');
        if (quick) quick.focus({preventScroll: true});
      }
    }
  }

  function scheduleVisibility() {
    if (!frame) frame = requestAnimationFrame(refreshVisibility);
  }

  function render(next, pending) {
    const previous = state;
    state = next;
    busy = pending;
    if (next !== 'hidden') {
      const ready = next === 'ready';
      card.dataset.state = next;
      title.textContent = ready ? 'Обновление готово к установке' : 'Доступно обновление';
      copy.textContent = ready
        ? 'После установки приложение перезапустится. Прогресс подготовки сохранится.'
        : 'Скачайте новую версию из RuStore. Учебу можно продолжить во время загрузки.';
      path.setAttribute('d', ready ? 'm5 12 4 4 10-10' : 'M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4');
      primary.textContent = ready ? 'Установить' : 'Обновить';
      primary.href = ready ? '/__rustore-update/install' : '/__rustore-update/download';
      if (previous !== next && !card.hidden) announcement.textContent = title.textContent;
    }
    [primary, later].forEach(link => link.setAttribute('aria-disabled', String(busy)));
    refreshVisibility();
  }

  [primary, later].forEach(link => {
    link.addEventListener('click', event => {
      if (busy || !canAct()) event.preventDefault();
    });
    link.addEventListener('keydown', event => {
      if (event.key === ' ') {
        event.preventDefault();
        if (!event.repeat && !busy && canAct()) link.click();
      }
    });
  });
  window.addEventListener('scroll', scheduleVisibility, {passive: true});
  window.addEventListener('resize', scheduleVisibility);
  window.addEventListener('hashchange', scheduleVisibility);
  ['visibilitychange', 'play', 'pause', 'ended'].forEach(event =>
    document.addEventListener(event, scheduleVisibility, true));
  const observer = new MutationObserver(scheduleVisibility);
  observer.observe(document.body, {subtree: true, attributes: true, attributeFilter: ['open', 'hidden']});
  observer.observe(document.documentElement, {attributes: true, attributeFilter: ['data-handbook-ready']});
  window.rustoreUpdate = {render, canAct};
})();
