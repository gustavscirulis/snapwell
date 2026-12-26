// Runs inside the page. Shows a short message that removes itself.
export function showToast(message, isError) {
  document.getElementById('snapwell-toast')?.remove();
  const host = document.createElement('div');
  host.id = 'snapwell-toast';
  host.style.cssText = 'all: initial; position: fixed; top: 20px; right: 20px; z-index: 2147483647;';
  const toast = document.createElement('div');
  toast.setAttribute('role', 'status');
  toast.textContent = message;
  toast.style.cssText = `
    max-width: 320px; padding: 11px 16px; border-radius: 14px; background: #1c1c1ef2; color: #fff;
    font: 500 14px/1.35 system-ui; box-shadow: 0 0 0 .5px #ffffff30, 0 8px 28px #0005;`;
  host.attachShadow({ mode: 'closed' }).append(toast);
  document.documentElement.append(host);

  const moves = !matchMedia('(prefers-reduced-motion: reduce)').matches;
  const hidden = { opacity: 0, transform: moves ? 'translateY(-8px)' : 'none' };
  const shown = { opacity: 1, transform: 'none' };
  toast.animate([hidden, shown], { duration: 200, easing: 'ease-out' });
  setTimeout(() => {
    toast.animate([shown, hidden], { duration: 200, easing: 'ease-in', fill: 'forwards' }).onfinish = () => host.remove();
  }, isError ? 5000 : 2500);
}
