(() => {
  const topbar = document.querySelector('.pinned-topbar');
  const row = topbar.querySelector('.appearance-row');
  const version = row.querySelector('.version-group');
  const actions = row.querySelector('.appearance-actions');

  function fitHeader() {
    // Measure the original row so widening the window can restore the standard layout.
    row.removeAttribute('data-compact-header');
    const requiredWidth = version.getBoundingClientRect().width + actions.getBoundingClientRect().width;
    if (requiredWidth > row.getBoundingClientRect().width) row.setAttribute('data-compact-header', '');
    document.documentElement.style.setProperty('--pinned-top-height', topbar.offsetHeight + 'px');
  }

  fitHeader();
  window.addEventListener('resize', fitHeader);
  if (window.ResizeObserver) {
    const observer = new ResizeObserver(fitHeader);
    observer.observe(topbar);
    observer.observe(row.querySelector('.version-copy'));
  }
})();
