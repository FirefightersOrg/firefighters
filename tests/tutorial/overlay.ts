/**
 * Runs in the page (`addInitScript`): draws the cursor, a ripple on each click and the caption bar,
 * none of which a headless video has. It lives outside <body>, so the app never re-renders it, and
 * keeps its state in sessionStorage to survive full page loads.
 */
export function installOverlay() {
	const start = () => {
		const style = document.createElement('style');
		style.textContent = `
			#tutorial-cursor, #tutorial-caption {
				position: fixed; inset: auto; margin: 0; border: 0; overflow: visible;
				pointer-events: none; z-index: 2147483647;
			}
			#tutorial-cursor { width: 26px; height: 26px; left: 0; top: 0; padding: 0; background: none; }
			.tutorial-ripple {
				position: fixed; pointer-events: none; z-index: 2147483647;
				width: 56px; height: 56px; margin: -28px 0 0 -28px; border-radius: 50%;
				border: 4px solid #f59e0b; background: rgb(245 158 11 / 25%);
				animation: tutorial-ripple 0.6s ease-out forwards;
			}
			@keyframes tutorial-ripple {
				from { transform: scale(0.3); opacity: 1; }
				to { transform: scale(1.2); opacity: 0; }
			}
			#tutorial-caption {
				left: 50%; bottom: 24px; transform: translateX(-50%); width: max-content;
				max-width: 80vw; padding: 14px 24px; border-radius: 10px; background: #111827;
				color: #fff; font: 600 22px/1.35 'IBM Plex Sans', system-ui, sans-serif;
				text-align: center; box-shadow: 0 6px 24px rgb(0 0 0 / 30%);
			}
			#tutorial-caption:empty { display: none; }
			/* A phone: the tab bar and the dialog buttons are at the bottom, so the text goes on top. */
			@media (max-width: 500px) {
				#tutorial-caption {
					top: 8px; bottom: auto; width: calc(100vw - 24px); max-width: none;
					box-sizing: border-box; padding: 10px 14px; font-size: 18px;
				}
			}
		`;
		const cursor = document.createElement('div');
		cursor.id = 'tutorial-cursor';
		cursor.innerHTML =
			'<svg viewBox="0 0 24 24" width="26" height="26"><path d="M4 2l16 11-7 1 4 7-3 1.5-4-7-6 4.5z" fill="#111827" stroke="#fff" stroke-width="1.5"/></svg>';
		const caption = document.createElement('div');
		caption.id = 'tutorial-caption';
		// Popovers live in the top layer, where the app's dialogs are too: z-index is not enough.
		for (const element of [cursor, caption]) element.setAttribute('popover', 'manual');
		document.documentElement.append(style, caption, cursor);

		// Re-showing a popover puts it above whatever entered the top layer since.
		const raise = () => {
			for (const element of [caption, cursor]) {
				if (element.matches(':popover-open')) element.hidePopover();
				element.showPopover();
			}
		};
		const place = (x: number, y: number) => {
			cursor.style.transform = `translate(${x - 5}px, ${y - 2}px)`;
			sessionStorage.setItem('tutorial-cursor', JSON.stringify([x, y]));
		};
		const [x, y] = JSON.parse(
			sessionStorage.getItem('tutorial-cursor') ?? JSON.stringify([innerWidth / 2, innerHeight / 2])
		);
		place(x, y);
		caption.textContent = sessionStorage.getItem('tutorial-caption') ?? '';
		raise();

		addEventListener('mousemove', (e) => place(e.clientX, e.clientY), true);
		addEventListener(
			'mousedown',
			(e) => {
				const ripple = document.createElement('div');
				ripple.className = 'tutorial-ripple';
				ripple.style.left = `${e.clientX}px`;
				ripple.style.top = `${e.clientY}px`;
				(document.querySelector('dialog[open]') ?? document.documentElement).append(ripple);
				setTimeout(() => ripple.remove(), 700);
			},
			true
		);
		addEventListener('tutorial-caption', (e) => {
			const text = (e as CustomEvent<string>).detail;
			sessionStorage.setItem('tutorial-caption', text);
			caption.textContent = text;
			raise();
		});
		addEventListener('tutorial-raise', raise);
	};
	if (document.readyState === 'loading') addEventListener('DOMContentLoaded', start);
	else start();
}
