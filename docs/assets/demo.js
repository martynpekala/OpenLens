const screenshots = document.querySelectorAll('.phone');
const controls = document.querySelector('.controls');
const buttons = controls.querySelectorAll('button');

controls.hidden = false;
buttons.forEach((button, index) => {
  button.onclick = () => {
    buttons.forEach(item => item.setAttribute('aria-pressed', item === button));
    screenshots.forEach((image, i) => image.hidden = i !== index);
  };
});

// Draw fine contour lines at screen resolution behind the device.
const canvas = document.querySelector('canvas');
if ('ResizeObserver' in window) {
  const ctx = canvas.getContext('2d');
  new ResizeObserver(() => {
    const { width, height } = canvas.getBoundingClientRect();
    const scale = Math.min(devicePixelRatio, 2);
    canvas.width = width * scale;
    canvas.height = height * scale;
    ctx.scale(scale, scale);
    ctx.lineWidth = 0.75;
    for (let row = 0; row < 84; row++) {
      const t = row / 84;
      ctx.strokeStyle = 'rgba(116,252,205,' + (0.18 + 0.5 * Math.sin(t * Math.PI)) + ')';
      ctx.beginPath();
      for (let x = 0; x <= width; x += 2) {
        const u = x / width;
        const wave = Math.sin(9 * u + 2.6 * t) * 0.14 + Math.cos(15 * u - 2 * t) * 0.06;
        ctx.lineTo(x, height * (0.32 + t * 0.33 + wave));
      }
      ctx.stroke();
    }
  }).observe(canvas);
}
