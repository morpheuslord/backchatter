// The front page's day: drag through 24 hours and read who was talking.
document.querySelectorAll('.day').forEach(day => {
  const scrub = day.querySelector('.scrub'), out = day.querySelector('output'), hand = day.querySelector('.hand');
  const lanes = [...day.querySelectorAll('.lane[data-app]')].map(el => ({el, hits: [...el.children].map(i => [i, +i.dataset.h])}));
  const first = lanes[0].el;
  const clock = h => { const m = Math.round(h * 60); return String(Math.floor(m / 60) % 24).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0'); };
  const draw = () => {
    const to = Math.max(1, +scrub.value), from = to - 1;
    hand.style.left = first.offsetLeft + to / 24 * first.offsetWidth + 'px';
    const heard = lanes.map(l => [l.el.dataset.app, l.hits.filter(([i, h]) => { const on = h >= from && h < to; i.classList.toggle('on', on); return on; }).length]).filter(x => x[1]);
    const b = document.createElement('b');
    b.textContent = `${clock(from)} to ${clock(to)}`;
    out.replaceChildren(b, `Screen ${to <= 7 || from >= 23 ? 'off' : 'on'}. ` + (heard.length ? heard.map(([a, n]) => `${a} ${n}`).join(', ') : 'No contacts') + '.');
  };
  day.classList.add('live');
  scrub.hidden = hand.hidden = false;
  scrub.addEventListener('input', draw);
  day.querySelector('.rows').addEventListener('pointermove', e => {
    const r = first.getBoundingClientRect(), h = (e.clientX - r.left) / r.width * 24;
    if (e.pointerType === 'mouse' && h >= 0 && h <= 24) { scrub.value = h; draw(); }
  });
  addEventListener('resize', draw);
  document.fonts.ready.then(draw);
});
