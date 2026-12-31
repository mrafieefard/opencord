// Counts the server's ticks, animates, and reports each tick with where it
// is: its scroll, address hash, typed text and whether it is hidden. Its
// count goes into sessionStorage as the page goes hidden. `setSpot` says
// this load put the spot there itself (the address had no #spot), so a page
// that fell back to its entry can't pass for one that came back.
const kept = sessionStorage.getItem('seen');
const setSpot = location.hash !== '#spot';
let seen = Number(kept || '0');
let frames = 0;
const name = document.getElementById('name');
opencord.on('tick', (data) => {
  seen += 1;
  document.getElementById('count').textContent = String(seen);
  opencord.send('report', {
    seen,
    server: data.n,
    y: Math.round(scrollY),
    hash: location.hash,
    typed: name.value,
    frames,
    hidden: document.visibilityState === 'hidden',
    restored: kept !== null,
    setSpot,
  });
});
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') {
    sessionStorage.setItem('seen', String(seen));
  }
});
function spin() {
  frames += 1;
  document.getElementById('spin').style.transform = `rotate(${frames * 3}deg)`;
  requestAnimationFrame(spin);
}
requestAnimationFrame(spin);
addEventListener('load', () => {
  if (setSpot) {
    history.replaceState(null, '', '#spot');
    name.value = 'typed';
    scrollTo(0, 600);
  }
});
